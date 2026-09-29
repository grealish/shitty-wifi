# ShittyWiFi - Automated Captive Portal Login (Mikrotik + HMobile)

Automated script to seamlessly authenticate through the Iberostar / Playa Resorts captive portal (Mikrotik 1100 NAS + HMobile CMS) without needing a browser.

---

## 🔍 Root Cause Analysis: Why the Browser Login Failed

When analyzing the URLs dropped in `captiveportal_urls.md` and inspecting the hotel's JavaScript bundle (`wifirevol_common.js` and `hmobile_mikrotik1100.js`):

1. **The Bug in `hmobile_mikrotik1100.js`**:
   The hotel's frontend code attempts to redirect the browser to the Mikrotik router's login page using:
   ```javascript
   var s = t.link_login_only + "?username=" + o + "&password=" + i;
   window.location = s;
   ```
2. **Missing `link_login_only`**:
   During the second step (`activate_nas_connection`), the response parameters object `t` did not have `link_login_only` populated as an absolute URL. Consequently, `t.link_login_only` evaluated to JavaScript `undefined`.
3. **The 404 Failure**:
   Because the page was running on `https://wifi-america.hmobile.es:8443/cms/`, the browser attempted to navigate to relative URL `"undefined?username=...&password=..."`:
   ```text
   https://wifi-america.hmobile.es:8443/cms/undefined?username=I13-184634&password=23wpyGbFjB
   ```
   This resulted in a 404 error, and **the Mikrotik router never received the RADIUS credentials**, leaving the client captive and blocked.

---

## 🛠️ How `captive_login.sh` Fixes This

`captive_login.sh` bypasses the buggy web frontend entirely by automating the full API handshake directly:

1. **Hardware & Network Discovery**:
   - Auto-detects the active wireless interface (`wlP4p1s0`).
   - Retrieves the assigned IP (`10.12.0.92`) and active hardware MAC (`9A:CD:79:8C:AA:FB`).
   - Discovers the Mikrotik gateway (`10.12.0.1`) and local portal hostname (`portaltres.ib.playa.com` -> `3.3.3.3`).
2. **Step 1 — PMS Guest Authentication**:
   - Submits `guest_lastname` (e.g. `GREALISH`), `guest_room_number` (e.g. `1726`), accepts T&C (`wrls_accept_use_terms=1`), and retrieves the PMS guest token.
3. **Step 2 — NAS Activation**:
   - Calls the HMobile CMS activation endpoint with the guest token to generate individual RADIUS credentials (`user` and `passwd`).
4. **Step 3 — Mikrotik RouterOS HotSpot Login**:
   - Sends the credentials directly to `http://<portal_host>/login?username=<user>&password=<passwd>` bound to the WiFi interface.
5. **Step 4 — Callback Confirmation**:
   - Finalizes the session callback and verifies end-to-end internet connectivity (HTTP 204 & ICMP).

---

## 🚀 Usage

### 1. Basic Login (using defaults: GREALISH, Room 1726)
```bash
./captive_login.sh
# or via symlink:
./shittywifi.sh
```

### 2. Custom Surname and Room Number
```bash
./captive_login.sh -s SMITH -r 1204
```

### 3. Check Connection & Session Status
```bash
./captive_login.sh --check
```
*Output:*
```text
[*] Interface: wlP4p1s0 | IP: 10.12.0.92 | MAC: 9A:CD:79:8C:AA:FB
[*] Gateway:   10.12.0.1 | Portal: portaltres.ib.playa.com (3.3.3.3)
[+] Authenticated on Mikrotik HotSpot!
  User:       I13-184599
  Session:    8m12s / 6d23h51m48s
  Data I/O:   37.7 KiB / 119.2 KiB
[+] Internet connectivity: ONLINE (Verified)
```

### 4. Force Re-authentication
```bash
./captive_login.sh --force
```

### 5. Log Out
```bash
./captive_login.sh --logout
```

### 6. Background Keep-Alive Daemon Mode
If the connection frequently drops or roams between APs, run in daemon mode to check every 60 seconds (or custom interval) and automatically re-authenticate if disconnected:
```bash
./captive_login.sh --daemon 30
```

---

## ⚙️ CLI Options Reference

| Flag | Long Option | Description |
|---|---|---|
| `-s` | `--surname <NAME>` | Guest surname / key (default: `GREALISH` or `$HOTEL_SURNAME`) |
| `-r` | `--room <NUM>` | Guest room number / ticket (default: `1726` or `$HOTEL_ROOM`) |
| `-i` | `--interface <DEV>` | Wireless interface to bind (auto-detected if omitted) |
| `-c` | `--check` | Check status only, do not log in |
| `-l` | `--logout` | Log out of Mikrotik hotspot session |
| `-f` | `--force` | Force re-login even if already online |
| `-d` | `--daemon [SECS]` | Keep-alive loop mode (default check interval: 60s) |
| `-h` | `--help` | Show help screen |

---

## 🔄 Optional: Systemd Service for Auto-Login on Boot / Reconnect

To have this run automatically in the background as a user service:

Create `~/.config/systemd/user/shittywifi.service`:
```ini
[Unit]
Description=ShittyWiFi Captive Portal Auto-Login
After=network.target

[Service]
Type=simple
ExecStart=/home/darragh/dev/shittywifi/captive_login.sh --daemon 60
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
```

Enable and start:
```bash
systemctl --user daemon-reload
systemctl --user enable --now shittywifi.service
```
