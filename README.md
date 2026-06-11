# PiCast — Phase 0+1: Debug-Infrastruktur & Miracast-Discovery

Raspberry Pi Zero 2W als Miracast-Sink. Dieses Paket deckt **Phase 0**
(USB-Debug-Zugang) und **Phase 1** (Sichtbarkeit im Smart-View-Menü) ab.

## Voraussetzungen

- Raspberry Pi Zero 2W
- Raspberry Pi OS **Lite, Bookworm, 64-bit** (im Imager: SSH aktivieren,
  Benutzer anlegen, WLAN-Zugangsdaten eintragen — das WLAN brauchst du
  einmalig für die Installation)
- Micro-USB-Datenkabel (am **inneren** USB-Port des Pi, nicht am PWR-Port)

## Installation

Solange der Pi noch im normalen WLAN ist (Erstinstallation):

```bash
ssh <user>@<pi-ip>
sudo apt install -y git
git clone https://github.com/nicolasasauer/picast.git
cd picast
sudo bash install.sh
sudo reboot
```

Spätere Updates laufen über den USB-Debug-Link — dafür muss der
Discovery-Service kurz pausieren, damit der Pi wieder Internet hat:

```bash
ssh <user>@192.168.7.2
sudo systemctl stop picast-discovery     # wlan0 zurück an NetworkManager
cd ~/picast && git pull
sudo bash install.sh                        # idempotent, kopiert nur neu
sudo systemctl start picast-discovery
```

## Was danach läuft

| Komponente | Funktion |
|---|---|
| `usb-gadget.service` | CDC-NCM-Ethernet über USB. Pi = `192.168.7.2`, PC bekommt per DHCP `192.168.7.1`. **NCM statt RNDIS**, weil Windows 11 (24H2+) RNDIS nicht mehr unterstützt — NCM läuft mit dem Inbox-Treiber. |
| `dnsmasq` | DHCP nur auf `usb0` — PC einstecken, fertig, kein manuelles IP-Setzen. |
| `picast-discovery.service` | Übernimmt `wlan0` von NetworkManager, startet dedizierten `wpa_supplicant`, announct den Pi als WFD Primary Sink („PiCast", RTSP-Port 7236) und hält den P2P-Listen-Modus aufrecht. |

**Wichtig (Single-Chip!):** Solange der Discovery-Service läuft, hat der Pi
kein normales WLAN. Debug-Zugang ist dann ausschließlich
`ssh <user>@192.168.7.2` über das USB-Kabel. Zum Umschalten:

```bash
sudo systemctl stop picast-discovery    # wlan0 geht zurück an NetworkManager
sudo systemctl start picast-discovery   # wieder Miracast-Modus
```

## SSH über USB — Schritt für Schritt

Der Pi meldet sich am PC als USB-Netzwerkkarte (CDC-NCM) an. SSH läuft dann
über dieses Kabel-Netzwerk — völlig unabhängig vom Zustand des WiFi-Chips.

1. **Richtiges Kabel & Port:** Micro-USB-**Daten**kabel in den **inneren**
   USB-Port des Pi (Beschriftung „USB", nicht „PWR IN"). Der Pi wird über
   diesen Port auch gleich mitversorgt — ein Kabel reicht.
2. **Einstecken und ~30 s warten** (Boot + Gadget-Initialisierung).
3. **Windows:** Es erscheint automatisch ein neuer Netzwerkadapter
   („UsbNcm Host Device" im Geräte-Manager, Inbox-Treiber, keine
   Installation nötig). Der PC bekommt per DHCP die `192.168.7.1`.
   Prüfen: `ipconfig` → Adapter mit `192.168.7.1` muss auftauchen.
4. **Linux/macOS:** Interface erscheint als `enx…`/USB-Ethernet und bekommt
   die IP ebenfalls per DHCP.
5. **Verbinden:**
   ```
   ssh <user>@192.168.7.2
   ```
   `<user>` ist der im Raspberry Pi Imager angelegte Benutzer.
6. Das funktioniert **immer** — egal ob der Discovery-Service läuft, gerade
   ein P2P-Verbindungsversuch passiert oder das WLAN-Setup kaputtkonfiguriert
   wurde. Genau dafür ist dieser Kanal da.

Schnelltest vom PC aus: `ping 192.168.7.2`. Antwortet der Pi nicht, siehe
Troubleshooting unten (`usb0` fehlt / Windows erkennt das Gadget nicht).

Tipp für bequemes Arbeiten — in `~/.ssh/config` auf dem PC:

```
Host picast
    HostName 192.168.7.2
    User <user>
```

Danach reicht `ssh picast`.

## Phase-1-Test (Erfolgskriterium)

1. Pi per USB an den PC, `ssh <user>@192.168.7.2`
2. Live-Log öffnen: `journalctl -u picast-discovery -f`
3. Auf dem S23: Quick Panel aufziehen → **Smart View** antippen
4. Erwartung: **„PiCast"** erscheint in der Geräteliste (TV-Icon)
5. Im Log erscheinen `[DISCOVERY] Geraet gefunden: <MAC des S23>`-Zeilen

Tippst du PiCast an, antwortet der Daemon bereits mit `p2p_connect pbc`
(Vorgriff auf Phase 2). Eine `P2P-GROUP-STARTED`-Zeile im Log wäre ein
Bonus — der Verbindungsaufbau am Handy schlägt dann trotzdem noch fehl,
weil DHCP/RTSP erst in Phase 2/3 kommen. **Für Phase 1 zählt nur: PiCast
ist sichtbar.**

## Diagnose-Werkzeuge

```bash
picast-status                              # Gesamtüberblick auf einen Blick
journalctl -u picast-discovery -f          # Live-Events
tail -f /var/log/picast/discovery.log      # dito, nur Phasen-Log
less /var/log/picast/wpa_supplicant.log    # Supplicant-Rohlog
```

Mehr Supplicant-Detail (für die brcmfmac-Risikoanalyse):

```bash
sudo systemctl edit picast-discovery
# [Service]
# Environment=PICAST_WPA_DEBUG=1
sudo systemctl restart picast-discovery
```

Manuell im laufenden Betrieb stochern:

```bash
sudo wpa_cli -p /var/run/wpa_supplicant_picast -i p2p-dev-wlan0
> p2p_peers          # wen haben wir gesehen?
> p2p_peer <MAC>     # Details inkl. WFD-IE des Handys
```

## Troubleshooting

**`usb0` fehlt / kein SSH über USB:**
`dmesg | grep -i dwc2` prüfen. Falls leer: `config.txt`/`cmdline.txt`-Einträge
kontrollieren (macht der Installer, aber bei manuellen Boot-Partitionen
prüfen, ob `/boot/firmware` vs. `/boot` korrekt war). Falsches Kabel
(reines Ladekabel) ist der Klassiker.

**Windows erkennt das Gadget nicht:**
Geräte-Manager → es muss ein „UsbNcm"-Netzwerkadapter auftauchen. Tut es das
nicht, Windows-Build prüfen — NCM braucht Windows 10 ab 1809 bzw. jedes
Windows 11.

**PiCast erscheint nicht im Smart-View-Menü:**
1. `picast-status` → läuft die Supplicant-Instanz, ist `wifi_display=1`?
2. Im Log nach `FEHLER bei wfd_subelem_set` suchen → wäre ein Hinweis, dass
   der wpa_supplicant-Build ohne `CONFIG_WIFI_DISPLAY` kompiliert wurde
   (bei Bookworm-Paketen normalerweise aktiv).
3. `P2P-DEVICE-FOUND`-Events vorhanden, aber S23 sieht nichts? → Das ist das
   bekannte brcmfmac-Risiko. Nächste Eskalationsstufe: `PICAST_WPA_DEBUG=1`
   und prüfen, ob Probe Requests des S23 beantwortet werden. Falls der
   Treiber hier blockt → Fallback-Entscheidung (Bullseye-Image) wie im Plan.
4. Smart View findet Geräte generell nur bei aktivem WLAN am Handy (muss
   mit keinem Netz verbunden sein, aber eingeschaltet).

**Service-Neustart-Schleife:**
`systemctl status picast-discovery` + `journalctl -u picast-discovery -n 50`.
Häufigste Ursache: NetworkManager hat `wlan0` nicht freigegeben (Race beim
Boot) — der Service restartet dann automatisch nach 5 s und fängt sich.

## Dateien

```
picast/
├── .github/workflows/lint.yml     # CI: ShellCheck + Syntax + Unit-Check
├── LICENSE                        # MIT
├── install.sh                     # Idempotenter Installer
├── usb-gadget/
│   ├── usb-gadget.sh               # NCM-Gadget via configfs
│   ├── usb-gadget.service
│   ├── usb0.nmconnection           # Statische IP 192.168.7.2
│   └── dnsmasq-usb0.conf           # DHCP für den PC
├── p2p/
│   ├── p2p_supplicant.conf         # P2P-Identität (PiCast, Display/TV, PBC)
│   ├── picast-discovery.sh         # Discovery-Daemon + Event-Monitor
│   └── picast-discovery.service
└── tools/
    └── status.sh                   # → installiert als `picast-status`
```

## Ausblick Phase 2

Der Event-Handler loggt bei `P2P-GROUP-STARTED` bereits den Einstiegspunkt:
Auf dem entstehenden Gruppen-Interface (`p2p-wlan0-0`) müssen dann statische
IP `192.168.173.1` + udhcpd/dnsmasq-DHCP aktiviert werden, damit das S23
eine Adresse bekommt und den RTSP-Connect auf Port 7236 versuchen kann.
