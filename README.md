# ShittyWiFi - Automated Captive Portal Auto-Login

Automated, resilient bash script to seamlessly authenticate through crappy captive portals without needing a browser.

Supports:
1. **Boingo Wireless Free Airport Wi-Fi** (e.g. JFK Airport Terminal 7, and standard Boingo venue networks).
2. **HMobile / Iberostar & Playa Resorts** (MikroTik RouterOS 1100 NAS + HMobile CMS).

Includes automatic portal provider detection, broken-DNS workarounds, keep-alive daemon mode, and comprehensive external connectivity verification.

---

## 🛫 Boingo Wireless Airport Wi-Fi Support

### The Problem
Boingo airport networks often exhibit:
- Sluggish or broken captive portal redirects in desktop browsers.
- **Broken DHCP DNS**: Airport DHCP servers (e.g. `100.121.0.31`, `100.121.0.32`) may fail or time out on port 53 before authentication, preventing the browser from even loading `retail.boingohotspot.net` or `via.boingohotspot.net`.
- Promotional free-access flows require multiple API calls, session cookies, and form submissions.

### How ShittyWiFi Solves It
1. **Direct URL or Auto-Detection**:
   Pass the captive portal redirect URL directly, or let the script auto-probe the local gateway:
   ```bash
   ./captive_login.sh "https://retail.boingohotspot.net/jfk.t7/?dst=&link_login_only=https%3A%2F%2Fvia.boingohotspot.net%2Flogin..."
   ```
2. **DNS Bypass via `--resolve`**:
   Uses hardcoded fallback IP mappings (`retail.boingohotspot.net` -> `34.54.125.66`, `via.boingohotspot.net` -> `100.121.0.10`, `alive.boingohotspot.net` -> `44.197.87.244`) so login succeeds even when local DNS is dead.
3. **Automated 3-Step Handshake**:
   - `GET /portal/api/session/init` with `GSID` header initializes session cookie.
   - `POST /portal/api/credentials/bwpromo` requests promotional RADIUS credentials.
   - Virtual form `POST` to controller `link_login_only` (`via.boingohotspot.net/login`).
4. **Auto-Fix System DNS**:
   Upon authentication, applies unprivileged `resolvectl dns <interface> 1.1.1.1 8.8.8.8` to restore system-wide DNS resolution.

---

## 🏨 Hotel / Resort Wi-Fi (MikroTik 1100 + HMobile)

### Root Cause Analysis: Why the Browser Login Failed
Inspecting the hotel's JavaScript bundle (`wifirevol_common.js` and `hmobile_mikrotik1100.js`):
1. **The Frontend Bug**:
   ```javascript
   var s = t.link_login_only + "?username=" + o + "&password=" + i;
   window.location = s;
   ```
2. **Missing `link_login_only`**:
   During `activate_nas_connection`, `t.link_login_only` evaluated to JavaScript `undefined`.
3. **The 404 Failure**:
   The browser navigated to relative URL `https://wifi-america.hmobile.es:8443/cms/undefined?username=...&password=...` resulting in a 404, and **the MikroTik router never received the credentials**.

### How ShittyWiFi Solves It
Directly executes the 4-step handshake:
- Step 1: Submits `guest_lastname` (e.g. `GREALISH`) and `guest_room_number` (e.g. `1726`) to retrieve PMS guest token.
- Step 2: Generates individual RADIUS credentials (`user` and `passwd`) via HMobile CMS.
- Step 3: Directly posts to the MikroTik RouterOS controller (`http://<portal_host>/login?username=...&password=...`).
- Step 4: Callback confirmation and connectivity probe.

---

## 🚀 Usage

### 1. Auto-Login (Detects Network Automatically)
```bash
./captive_login.sh
# or via symlink:
./shittywifi.sh
```

### 2. Login by Passing Captive Portal URL Directly
```bash
./captive_login.sh "https://retail.boingohotspot.net/jfk.t7/?dst=&link_login_only=https%3A%2F%2Fvia.boingohotspot.net%2Flogin..."
```

### 3. Hotel Wi-Fi with Custom Surname and Room Number
```bash
./captive_login.sh -s GREALISH -r 1726
```

### 4. Check Connection & Session Status
```bash
./captive_login.sh --check
```

### 5. Test External Connectivity (Ping & Public IP)
Performs ICMP reachability to `8.8.8.8` and fetches external egress IP via `ifconfig.co/json`:
```bash
./captive_login.sh --test
```
*Example Output on Boingo (JFK Airport):*
```text
[*] Verifying external connectivity via interface wlP4p1s0...

  [1/2] ICMP Ping Test to Outside Internet (8.8.8.8)
[+] ICMP to outside internet (8.8.8.8): REACHABLE (0% loss, avg 6.943ms)
      64 bytes from 8.8.8.8: icmp_seq=1 ttl=118 time=6.47 ms
      64 bytes from 8.8.8.8: icmp_seq=2 ttl=118 time=5.54 ms
      64 bytes from 8.8.8.8: icmp_seq=3 ttl=118 time=8.81 ms
      3 packets transmitted, 3 received, 0% packet loss, time 2003ms
      rtt min/avg/max/mdev = 5.544/6.943/8.812/1.374 ms

  [2/2] External Public IP Verification (curl ifconfig.co/json)
[+] WiFi External Public IP: 12.11.109.230
      Location: New York, New York, United States
      Network:  ATT-INTERNET4 (AS7018)
```

### 6. Force Re-authentication
```bash
./captive_login.sh --force
# or with a specific URL:
./captive_login.sh --force "https://retail.boingohotspot.net/..."
```

### 7. Log Out
```bash
./captive_login.sh --logout
```

### 8. Background Keep-Alive Daemon Mode
Automatically monitors connectivity and re-authenticates whenever disconnected:
```bash
./captive_login.sh --daemon 60
```

---

## ⚙️ CLI Options Reference

| Option | Argument | Description |
|---|---|---|
| `[URL]` | Positional | Captive portal redirect URL (Boingo or HMobile) |
| `-s`, `--surname` | `<NAME>` | Guest surname / key for hotel portals (default: `GREALISH`) |
| `-r`, `--room` | `<NUM>` | Room number / ticket for hotel portals (default: `1726`) |
| `-i`, `--interface` | `<DEV>` | Wireless interface to bind (auto-detected if omitted) |
| `-c`, `--check` | | Check status and run connectivity tests |
| `-t`, `--test` | | Run external connectivity tests (ICMP ping & ifconfig.co/json) |
| `-l`, `--logout` | | Log out of current captive session |
| `-f`, `--force` | `[URL]` | Force re-login even if already online |
| `-d`, `--daemon` | `[SECS]` | Keep-alive loop mode (default check interval: 60s) |
| `-h`, `--help` | | Show help screen |

---

## 🔄 Systemd Service for Auto-Login on Boot / Reconnect

To have ShittyWiFi run continuously in the background:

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
