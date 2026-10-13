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

### 4. Test External Connectivity (Ping & Public IP)
Test ICMP reachability to `8.8.8.8` and verify public egress IP via `ifconfig.co/json`:
```bash
./captive_login.sh --test
```
*Output:*
```text
[*] Verifying external connectivity via interface wlP4p1s0...

  [1/2] ICMP Ping Test to Outside Internet (8.8.8.8)
[+] ICMP to outside internet (8.8.8.8): REACHABLE (0% loss, avg 26.545ms)
      64 bytes from 8.8.8.8: icmp_seq=1 ttl=111 time=34.9 ms
      64 bytes from 8.8.8.8: icmp_seq=2 ttl=111 time=22.8 ms
      64 bytes from 8.8.8.8: icmp_seq=3 ttl=111 time=21.9 ms
      3 packets transmitted, 3 received, 0% packet loss, time 2004ms
      rtt min/avg/max/mdev = 21.905/26.545/34.916/5.930 ms

  [2/2] External Public IP Verification (curl ifconfig.co/json)
[+] WiFi External Public IP: 209.35.184.218
      Location: Solidaridad, Quintana Roo, Mexico
      Network:  GigNet, S.A. de C.V. (AS265547)
```

### 5. Force Re-authentication
```bash
./captive_login.sh --force
```

### 6. Log Out
```bash
./captive_login.sh --logout
```

### 7. Background Keep-Alive Daemon Mode
If the connection frequently drops or roams between APs, run in daemon mode to check every 60 seconds (or custom interval) and automatically re-authenticate if disconnected:
```bash
./captive_login.sh --daemon 30
```

---

## ⚙️ CLI Options Reference

| Flag | Long Option | Description |
|---|---|---|
| `-s` | `--surname <NAME>` | Guest surname / key (default: `$HOTEL_SURNAME`) |
| `-r` | `--room <NUM>` | Guest room number / ticket (default: `$HOTEL_ROOM`) |
| `-i` | `--interface <DEV>` | Wireless interface to bind (auto-detected if omitted) |
| `-c` | `--check` | Check status and run connectivity tests |
| `-t` | `--test` | Run external connectivity tests (ICMP ping & ifconfig.co/json) |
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
