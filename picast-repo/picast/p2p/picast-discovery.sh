#!/bin/bash
# =============================================================================
# PiCast Phase 1: Discovery-Daemon
#
# Macht den Pi als Miracast-Sink "PiCast" im Smart-View-Menue sichtbar.
#
# Ablauf:
#   1. wlan0 von NetworkManager uebernehmen (reversibel beim Stop!)
#   2. Dedizierten wpa_supplicant starten (eigene ctrl-Socket-Dir)
#   3. WFD-IE setzen (Primary Sink, RTSP-Port 7236) + P2P-Listen
#   4. Events im Monitor-Modus mitlesen, strukturiert loggen und auf
#      Verbindungsversuche reagieren (PBC-Antwort = Vorgriff auf Phase 2)
#
# Logs:
#   /var/log/picast/discovery.log        - strukturierte Phasen-Events
#   /var/log/picast/wpa_supplicant.log   - Roh-Debug des Supplicants
#   journalctl -u picast-discovery       - alles nochmal im Journal
# =============================================================================
set -uo pipefail

IFACE="${PICAST_IFACE:-wlan0}"
CTRL_DIR=/var/run/wpa_supplicant_picast
CONF=/etc/picast/p2p_supplicant.conf
LOG_DIR=/var/log/picast
LOG="$LOG_DIR/discovery.log"
WPA_LOG="$LOG_DIR/wpa_supplicant.log"
WPA_DEBUG="${PICAST_WPA_DEBUG:-0}"   # 1 = wpa_supplicant mit -d starten

# WFD Device Information Subelement (Hex):
#   0006        Subelement-ID 0 (Device Info), Laenge 6 Byte
#   0011        dev_info: Bits[1:0]=01 Primary Sink, Bits[5:4]=01 Session verfuegbar
#   1c44        RTSP-Control-Port 7236 (0x1c44)
#   0032        max. Durchsatz 50 Mbit/s
WFD_SUBELEM="000600111c440032"

mkdir -p "$LOG_DIR"

log() {
    local phase="$1"; shift
    echo "$(date '+%Y-%m-%d %H:%M:%S') [$phase] $*" | tee -a "$LOG"
}

wcli() {  # wpa_cli gegen UNSERE Supplicant-Instanz
    wpa_cli -p "$CTRL_DIR" "$@"
}

SUPPLICANT_PID=""
P2PIF=""

cleanup() {
    log SHUTDOWN "Beende Discovery, raeume auf..."
    [ -n "$P2PIF" ] && wcli -i "$P2PIF" p2p_stop_find >/dev/null 2>&1
    if [ -n "$SUPPLICANT_PID" ] && kill -0 "$SUPPLICANT_PID" 2>/dev/null; then
        kill "$SUPPLICANT_PID"; wait "$SUPPLICANT_PID" 2>/dev/null
    fi
    # wlan0 zurueck an NetworkManager -> normales WLAN funktioniert wieder
    nmcli device set "$IFACE" managed yes >/dev/null 2>&1 || true
    log SHUTDOWN "wlan0 zurueck an NetworkManager uebergeben. Bye."
}
trap cleanup EXIT INT TERM

# --- Schritt 1: Interface uebernehmen --------------------------------------
log INIT "PiCast Discovery startet (Interface: $IFACE)"
rfkill unblock wifi 2>/dev/null || true
nmcli device set "$IFACE" managed no >/dev/null 2>&1 \
    && log INIT "$IFACE von NetworkManager uebernommen (managed=no)" \
    || log INIT "WARNUNG: nmcli fehlgeschlagen - laeuft NetworkManager?"
ip link set "$IFACE" up

# --- Schritt 2: Dedizierten Supplicant starten ------------------------------
WPA_ARGS=(-i "$IFACE" -c "$CONF" -D nl80211 -f "$WPA_LOG" -t)
[ "$WPA_DEBUG" = "1" ] && WPA_ARGS+=(-d)
wpa_supplicant "${WPA_ARGS[@]}" &
SUPPLICANT_PID=$!
log INIT "wpa_supplicant gestartet (PID $SUPPLICANT_PID, Debug=$WPA_DEBUG)"

# Auf ctrl-Socket warten
for _ in $(seq 1 20); do
    [ -S "$CTRL_DIR/$IFACE" ] && break
    sleep 0.5
done
if ! kill -0 "$SUPPLICANT_PID" 2>/dev/null; then
    log INIT "FEHLER: wpa_supplicant sofort beendet - siehe $WPA_LOG"
    exit 1
fi

# --- Schritt 3: P2P-Interface finden (brcmfmac erzeugt p2p-dev-wlan0) ------
P2PIF=$(wcli interface 2>/dev/null | grep -m1 '^p2p-dev' || true)
P2PIF="${P2PIF:-$IFACE}"
log INIT "P2P-Steuerinterface: $P2PIF"

# --- Schritt 4: WFD-Sink announcen ------------------------------------------
ok() { [ "$(echo "$1" | tail -n1)" = "OK" ]; }

R=$(wcli -i "$P2PIF" set wifi_display 1);          ok "$R" && log WFD "wifi_display=1 gesetzt" || log WFD "FEHLER bei wifi_display: $R"
R=$(wcli -i "$P2PIF" wfd_subelem_set 0 "$WFD_SUBELEM"); ok "$R" && log WFD "WFD-Subelement gesetzt: $WFD_SUBELEM (Primary Sink, Port 7236)" || log WFD "FEHLER bei wfd_subelem_set: $R"

# Kurzes Find macht uns aktiv sichtbar, danach passiver Listen-Modus
wcli -i "$P2PIF" p2p_find type=progressive >/dev/null
sleep 4
wcli -i "$P2PIF" p2p_stop_find >/dev/null
R=$(wcli -i "$P2PIF" p2p_listen)
ok "$R" && log DISCOVERY "P2P-Listen aktiv - 'PiCast' sollte jetzt im Smart-View-Menue erscheinen" \
        || log DISCOVERY "FEHLER bei p2p_listen: $R"

# --- Schritt 5: Event-Monitor ------------------------------------------------
# Liest Events unserer Supplicant-Instanz, loggt sie mit Phasen-Tags und
# erneuert den Listen-State periodisch (er kann nach Scans/Timeouts abfallen).
log DISCOVERY "Event-Monitor laeuft. Warte auf das S23..."

LAST_LISTEN=$(date +%s)
CONNECTED=0

renew_listen() {
    local now; now=$(date +%s)
    if [ "$CONNECTED" = "0" ] && [ $((now - LAST_LISTEN)) -ge 25 ]; then
        wcli -i "$P2PIF" p2p_listen >/dev/null 2>&1
        LAST_LISTEN=$now
    fi
}

# stdbuf: zeilenweises Lesen ohne Pufferung; read -t als Tick fuer renew_listen
stdbuf -oL wpa_cli -p "$CTRL_DIR" -i "$P2PIF" 2>/dev/null | while true; do
    if ! IFS= read -r -t 5 line; then
        # read-Timeout (kein Event) -> nur Listen-Renewal pruefen
        renew_listen
        # Supplicant noch da?
        kill -0 "$SUPPLICANT_PID" 2>/dev/null || { log INIT "FEHLER: Supplicant weg!"; break; }
        continue
    fi
    case "$line" in
        *P2P-DEVICE-FOUND*)
            mac=$(echo "$line" | grep -oE "([0-9a-f]{2}:){5}[0-9a-f]{2}" | head -n1)
            name=$(echo "$line" | grep -oE "name='[^']*'")
            log DISCOVERY "Geraet gefunden: $mac $name"
            ;;
        *P2P-PROV-DISC-PBC-REQ*)
            mac=$(echo "$line" | grep -oE "([0-9a-f]{2}:){5}[0-9a-f]{2}" | head -n1)
            log GROUP "Verbindungsanfrage (PBC) von $mac - antworte mit p2p_connect"
            R=$(wcli -i "$P2PIF" p2p_connect "$mac" pbc go_intent=15)
            log GROUP "p2p_connect -> $R"
            ;;
        *P2P-GO-NEG-REQUEST*)
            mac=$(echo "$line" | grep -oE "([0-9a-f]{2}:){5}[0-9a-f]{2}" | head -n1)
            log GROUP "GO-Negotiation-Request von $mac"
            ;;
        *P2P-GROUP-STARTED*)
            CONNECTED=1
            log GROUP "P2P-GRUPPE STEHT: $line"
            log GROUP "Phase 2 ab hier: DHCP auf dem Gruppen-Interface starten"
            ;;
        *AP-STA-CONNECTED*)
            log GROUP "Station verbunden: $line"
            ;;
        *AP-STA-DISCONNECTED*|*P2P-GROUP-REMOVED*)
            CONNECTED=0
            log GROUP "Verbindung beendet: $line"
            log DISCOVERY "Zurueck in den Listen-Modus"
            wcli -i "$P2PIF" p2p_listen >/dev/null 2>&1
            LAST_LISTEN=$(date +%s)
            ;;
        *P2P-GROUP-FORMATION-FAILURE*|*P2P-GO-NEG-FAILURE*)
            log GROUP "FEHLER bei Gruppenbildung: $line"
            wcli -i "$P2PIF" p2p_listen >/dev/null 2>&1
            ;;
        \>*|"") ;;  # wpa_cli-Prompt/Leerzeilen ignorieren
        *)
            log EVENT "$line"
            ;;
    esac
    renew_listen
done

log INIT "Monitor-Schleife beendet."
exit 1
