#!/bin/bash
# =============================================================================
# PiCast Phase 0: USB-Ethernet-Gadget (CDC-NCM) via configfs/libcomposite
#
# Warum NCM statt g_ether/RNDIS:
#   Windows 11 (ab 24H2) liefert keinen RNDIS-Treiber mehr aus. CDC-NCM wird
#   dagegen nativ unterstuetzt (UsbNcm.sys, Inbox-Treiber) - genau wie unter
#   Linux und macOS. Damit ist der Debug-Zugang plug-and-play.
#
# Ergebnis: Interface usb0 auf dem Pi, statische IP 192.168.7.2 (via
#   NetworkManager-Profil), DHCP fuer den Host-PC (192.168.7.1 via dnsmasq).
#   SSH-Zugang IMMER verfuegbar, unabhaengig vom Zustand des WiFi-Chips.
# =============================================================================
set -euo pipefail

GADGET=/sys/kernel/config/usb_gadget/picast

log() { echo "[usb-gadget] $*"; }

modprobe libcomposite

if [ -d "$GADGET" ]; then
    log "Gadget existiert bereits - ueberspringe Anlage."
    exit 0
fi

mkdir -p "$GADGET"
cd "$GADGET"

# Linux Foundation Multifunction Composite Gadget IDs
echo 0x1d6b > idVendor
echo 0x0104 > idProduct
echo 0x0100 > bcdDevice
echo 0x0200 > bcdUSB

mkdir -p strings/0x409
echo "picast-0001"            > strings/0x409/serialnumber
echo "PiCast"                 > strings/0x409/manufacturer
echo "PiCast Debug Ethernet"  > strings/0x409/product

mkdir -p configs/c.1/strings/0x409
echo "NCM Network" > configs/c.1/strings/0x409/configuration
echo 250           > configs/c.1/MaxPower

# NCM-Funktion mit FESTEN MACs -> der Host-PC sieht bei jedem Boot dasselbe
# Geraet und behaelt sein Netzwerkprofil (wichtig fuer Windows).
mkdir -p functions/ncm.usb0
echo "02:50:43:00:00:01" > functions/ncm.usb0/host_addr   # MAC am PC
echo "02:50:43:00:00:02" > functions/ncm.usb0/dev_addr    # MAC am Pi

ln -s functions/ncm.usb0 configs/c.1/

# Gadget am UDC (USB Device Controller) aktivieren
UDC_NAME=$(ls /sys/class/udc | head -n1)
if [ -z "$UDC_NAME" ]; then
    log "FEHLER: Kein UDC gefunden. Ist dtoverlay=dwc2,dr_mode=peripheral in config.txt gesetzt?"
    exit 1
fi
echo "$UDC_NAME" > UDC

log "Gadget aktiv an UDC $UDC_NAME. Warte auf usb0..."
for _ in $(seq 1 20); do
    [ -d /sys/class/net/usb0 ] && { log "usb0 ist da."; exit 0; }
    sleep 0.5
done
log "WARNUNG: usb0 nicht erschienen."
exit 1
