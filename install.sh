#!/bin/bash
# =============================================================================
# PiCast Phase 0+1 Installer
#
# Auf einem frischen Raspberry Pi OS Lite (Bookworm, 64-bit) ausfuehren:
#   sudo ./install.sh
#
# Idempotent - kann gefahrlos mehrfach laufen.
# Danach: sudo reboot. Ab dann ist der Pi per SSH ueber USB erreichbar
# (192.168.7.2) und der Discovery-Service laeuft automatisch.
# =============================================================================
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "Bitte mit sudo ausfuehren."; exit 1; }

SRC="$(cd "$(dirname "$0")" && pwd)"
BOOTDIR=/boot/firmware
[ -d "$BOOTDIR" ] || BOOTDIR=/boot   # Fallback fuer aeltere Images

step() { echo -e "\n==> $*"; }

# --- 1. Pakete ---------------------------------------------------------------
step "Installiere Pakete (dnsmasq fuer DHCP auf usb0)"
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq rfkill > /dev/null

# --- 2. Boot-Konfiguration fuer USB-Gadget ------------------------------------
step "Konfiguriere $BOOTDIR/config.txt (dwc2 peripheral mode)"
if ! grep -q '^dtoverlay=dwc2' "$BOOTDIR/config.txt"; then
    printf '\n# PiCast: USB-Gadget-Mode fuer Debug-Ethernet\ndtoverlay=dwc2,dr_mode=peripheral\n' >> "$BOOTDIR/config.txt"
    echo "    dtoverlay=dwc2 hinzugefuegt"
else
    echo "    dtoverlay=dwc2 bereits vorhanden"
fi

step "Konfiguriere $BOOTDIR/cmdline.txt (dwc2-Modul laden)"
if ! grep -q 'modules-load=dwc2' "$BOOTDIR/cmdline.txt"; then
    sed -i 's/rootwait/rootwait modules-load=dwc2/' "$BOOTDIR/cmdline.txt"
    echo "    modules-load=dwc2 hinzugefuegt"
else
    echo "    modules-load=dwc2 bereits vorhanden"
fi

# --- 3. Dateien installieren ---------------------------------------------------
step "Installiere Skripte und Konfigurationen"
install -d /usr/local/lib/picast /etc/picast /var/log/picast

install -m 755 "$SRC/usb-gadget/usb-gadget.sh"      /usr/local/lib/picast/
install -m 755 "$SRC/p2p/picast-discovery.sh"       /usr/local/lib/picast/
install -m 755 "$SRC/tools/status.sh"               /usr/local/bin/picast-status
install -m 644 "$SRC/p2p/p2p_supplicant.conf"       /etc/picast/

install -m 600 "$SRC/usb-gadget/usb0.nmconnection"  /etc/NetworkManager/system-connections/
install -m 644 "$SRC/usb-gadget/dnsmasq-usb0.conf"  /etc/dnsmasq.d/usb0.conf

install -m 644 "$SRC/usb-gadget/usb-gadget.service" /etc/systemd/system/
install -m 644 "$SRC/p2p/picast-discovery.service"  /etc/systemd/system/

# --- 4. dnsmasq darf erst starten, wenn usb0 existiert -------------------------
step "Verdrahte dnsmasq mit dem Gadget"
mkdir -p /etc/systemd/system/dnsmasq.service.d
cat > /etc/systemd/system/dnsmasq.service.d/picast.conf <<'EOF'
[Unit]
After=usb-gadget.service
Wants=usb-gadget.service
[Service]
Restart=on-failure
RestartSec=3
EOF

# --- 5. Dienste aktivieren ------------------------------------------------------
step "Aktiviere Dienste"
systemctl daemon-reload
systemctl enable usb-gadget.service dnsmasq.service picast-discovery.service
nmcli connection reload 2>/dev/null || true

step "Fertig!"
cat <<'EOF'

Naechste Schritte:
  1. sudo reboot
  2. Pi per USB-Datenport (der innere Micro-USB!) an den PC anschliessen
  3. ssh <user>@192.168.7.2
  4. Auf dem S23: Quick Panel -> Smart View -> "PiCast" sollte erscheinen
  5. Diagnose jederzeit:  picast-status
     Live-Log:            journalctl -u picast-discovery -f

Hinweis: Solange picast-discovery laeuft, ist normales WLAN auf dem Pi aus
(ein Chip!). Zum Zurueckschalten: sudo systemctl stop picast-discovery
EOF
