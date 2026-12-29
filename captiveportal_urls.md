# Captive Portal URLs & Endpoints

## Peplink InControl2 (Irish Rail / Iarnród Éireann & Global Rail Providers)
```text
https://captive-portal.peplink.com:8000/cdn/1_6de22f04f2f6d32b8d44ddaf2c9c4cde/portal_cdn.cgi?checksum=10100cdb9e57b283e1ead495dad60c20ed77f165&cp_id=~CP_KEY_YDki5wkvLmwjEZZWxiegUQ&time=1798550629&ip=10.46.69.215&client_mac=EC%3A91%3A61%3A53%3A91%3A69&host_ip=10.46.1.1&ssid=~CP_KEY_YDki5wkvLmwjEZZWxiegUQ&sn=2936-F40C-2307&host_mac=A8%3AC0%3AEA%3A07%3A3A%3A80&browser=generic&orig_url=http%3A%2F%2Fifconfig.co%2F
```

### Peplink Key Endpoints
- **Local Portal Bootstrap**: `https://captive-portal.peplink.com:8000/cdn/<hash>/portal_cdn.cgi?...` (resolves to local gateway `host_ip`, e.g. `10.46.1.1`)
- **Local Login Template**: `https://captive-portal.peplink.com:8000/cdn/<hash>/login.html` (exposes supported `access_mode` forms & InControl2 shard URL)
- **Session Resume / Status**: `GET https://guest<N>.ic.peplink.com/cp/session/resume`
- **Authentication / Resume Login**: `GET/POST https://guest<N>.ic.peplink.com/cp/login` (`access_mode=email|open|guest|token`)
- **Email Skip Bypass (if enabled)**: `POST https://guest<N>.ic.peplink.com/cp/email_skip_signin/`
- **Session Console / Logout**: `POST https://guest<N>.ic.peplink.com/cp/session_console` (`command=logout`)

---

## Boingo Wireless (JFK Airport Terminal 7)
```text
https://retail.boingohotspot.net/jfk.t7/?dst=&link_login_only=https%3A%2F%2Fvia.boingohotspot.net%2Flogin&link_login=https%3A%2F%2Fvia.boingohotspot.net%2Flogin%3Fdst%3D&link_logout=https%3A%2F%2Fvia.boingohotspot.net%2Flogout&link_status=https%3A%2F%2Fvia.boingohotspot.net%2Fstatus&nas_identifier=ccg_jfk-via1&hostname=via.boingohotspot.net&identity=via-2.0&ip=100.121.78.245&mac=44%3AFA%3A66%3AB8%3A48%3A65&GSID=2350d01c-fefa-4080-98b3-6e7bae187c3e&vlan_id=21
```

### Boingo Key Endpoints
- **Portal Initializer**: `https://retail.boingohotspot.net/portal/api/session/init` (Header `GSID: <uuid>`)
- **Promotional Credentials API**: `POST https://retail.boingohotspot.net/portal/api/credentials/bwpromo`
- **Controller Login**: `POST https://via.boingohotspot.net/login`
- **Alive Check**: `https://alive.boingohotspot.net/cgi-bin/alive?1234567` (Returns `1524155677480` when online)
- **Controller Status**: `https://via.boingohotspot.net/status`
- **Controller Logout**: `https://via.boingohotspot.net/logout`

---

## HMobile / Iberostar Hotel (MikroTik RouterOS 1100)
```text
https://wifi-america.hmobile.es:3043/login_frontend/nas_login_ok_callback?loginlink=http://portalseis.ib.playa.com/login&nasid=paraiso-mikrotik-1100-1&link_login_only=http://portalseis.ib.playa.com/login&link_logout=http://portalseis.ib.playa.com/logout&mac=76%3AD8%3AAB%3A72%3A39%3A31&client-ip=10.15.13.76&orig=&loginby=http-pap
```
```text
https://portalcinco.ib.playa.com/login?dst=http%3A%2F%2Ffirefox-portal-detection.com%2Fgenerate_204
```
```text
https://wifi-america.hmobile.es:8443/cms/undefined?username=I13-184634&password=23wpyGbFjB
```
