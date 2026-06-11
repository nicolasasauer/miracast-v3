#!/bin/bash
# =============================================================================
# PiCast Status - schnelle Diagnose per SSH (192.168.7.2)
# =============================================================================
CTRL_DIR=/var/run/wpa_supplicant_picast
LOG=/var/log/picast/discovery.log

hr() { echo "----------------------------------------------------------------"; }

hr; echo "== Netzwerk-Interfaces =="
ip -br link show | grep -E 'usb0|wlan|p2p' || echo "(keine relevanten Interfaces)"
ip -br addr show usb0 2>/dev/null

hr; echo "== USB-Gadget =="
if [ -d /sys/kernel/config/usb_gadget/picast ]; then
    echo "Gadget aktiv, UDC: $(cat /sys/kernel/config/usb_gadget/picast/UDC 2>/dev/null)"
else
    echo "Gadget NICHT konfiguriert"
fi

hr; echo "== Discovery-Service =="
systemctl is-active picast-discovery.service \
    && systemctl status picast-discovery.service --no-pager -n 0 | head -n 3

hr; echo "== wpa_supplicant (PiCast-Instanz) =="
if [ -d "$CTRL_DIR" ]; then
    P2PIF=$(wpa_cli -p "$CTRL_DIR" interface 2>/dev/null | grep -m1 '^p2p-dev')
    P2PIF="${P2PIF:-wlan0}"
    echo "Steuerinterface: $P2PIF"
    echo "-- status:"
    wpa_cli -p "$CTRL_DIR" -i "$P2PIF" status 2>/dev/null | head -n 8
    echo "-- wifi_display: $(wpa_cli -p "$CTRL_DIR" -i "$P2PIF" get wifi_display 2>/dev/null)"
    echo "-- bekannte Peers:"
    wpa_cli -p "$CTRL_DIR" -i "$P2PIF" p2p_peers 2>/dev/null | while read -r mac; do
        echo "   $mac  $(wpa_cli -p "$CTRL_DIR" -i "$P2PIF" p2p_peer "$mac" 2>/dev/null | grep device_name)"
    done
else
    echo "Keine PiCast-Supplicant-Instanz aktiv ($CTRL_DIR fehlt)"
fi

hr; echo "== Letzte 15 Log-Zeilen ($LOG) =="
tail -n 15 "$LOG" 2>/dev/null || echo "(noch kein Log)"
hr
