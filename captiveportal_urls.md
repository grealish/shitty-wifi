# Captive Portal URLs & Endpoints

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
