#!/usr/bin/env bash
#
# peplink_login.sh - Automated Captive Portal Login for Peplink InControl2 Wi-Fi
#
# Designed for Peplink / InControl2 captive portals widely deployed across rail
# networks and transit providers worldwide (e.g. Irish Rail / Iarnrod Eireann,
# intercity trains, buses, and ferries).
#
# Features:
#   - Auto-detects wireless interface, IP, MAC, gateway, and captive redirect URL
#   - Dynamically extracts InControl2 cloud backend (guest*.ic.peplink.com/cp)
#     and supported authentication modes from the Peplink portal CDN
#   - Supports session resume, Open Access (click-through), Email Skip, Email
#     sign-in, and Voucher Token modes
#   - Caches session metadata locally for --check and --logout without needing
#     to re-paste the redirect URL
#   - Verifies external connectivity via ICMP ping (8.8.8.8) & ifconfig.co/json
#   - Includes keep-alive daemon mode for moving trains and AP roaming

set -euo pipefail

# Default configuration (override via CLI flags or environment variables)
DEFAULT_EMAIL="${PEPLINK_EMAIL:-passenger@railwifi.ie}"
DEFAULT_INTERFACE="${PEPLINK_INTERFACE:-}"
DEFAULT_MODE="auto"

EMAIL="$DEFAULT_EMAIL"
EMAIL_EXPLICIT=0
IFACE="$DEFAULT_INTERFACE"
AUTH_MODE="$DEFAULT_MODE"
AUTH_TOKEN=""
MARKET_OPT_IN="false"
PORTAL_URL_INPUT=""
FORCE_LOGIN=0
CHECK_ONLY=0
TEST_ONLY=0
DO_LOGOUT=0
DAEMON_MODE=0
DAEMON_INTERVAL=60

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/shittywifi"
STATE_FILE="${CACHE_DIR}/peplink_state.json"

# Runtime network & portal state
CLIENT_IP=""
MAC=""
GATEWAY=""

P_PORTAL_URL=""
P_IC_BASE=""
P_SN=""
P_CP_ID=""
P_SSID=""
P_IP=""
P_CLIENT_MAC=""
P_HOST_IP=""
P_HOST_MAC=""
P_TIME=""
P_CHECKSUM=""
P_BROWSER="generic"
P_ORIG_URL="http://ifconfig.co/"
P_CP_INFO=""
P_PROVIDER_TITLE=""
P_AVAILABLE_MODES=""
P_SKIP_EMAIL="false"

# Colors for terminal output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

log_info()    { echo -e "${CYAN}[*]${NC} $*"; }
log_success() { echo -e "${GREEN}[+]${NC} ${BOLD}$*${NC}"; }
log_warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
log_error()   { echo -e "${RED}[-]${NC} $*" >&2; }

show_help() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS] [CAPTIVE_PORTAL_URL]

Automated captive portal login for Peplink InControl2 Wi-Fi networks
(Irish Rail / Iarnrod Eireann and Peplink-powered rail/transit Wi-Fi worldwide).

Options:
  -u, --url <URL>           Direct Peplink captive portal redirect URL
  -e, --email <EMAIL>       Email address for email-gated portals (default: "$DEFAULT_EMAIL")
  -m, --mode <MODE>         Auth mode: auto, resume, open, email, email_skip, token (default: auto)
  -k, --token <CODE>        Voucher / access token (for token-gated Peplink portals)
      --marketing           Opt in to marketing emails (default: opt out / false)
  -i, --interface <IFACE>   Network interface to bind (auto-detected if omitted)
  -c, --check               Check Peplink session status and external connectivity
  -t, --test                Test external connectivity only (ping 8.8.8.8 & ifconfig.co/json)
  -l, --logout              Sign out from the active Peplink captive portal session
  -f, --force               Force re-authentication even if already online
  -d, --daemon [SECS]       Keep-alive daemon mode for train roaming (default: 60s)
  -h, --help                Show this help message and exit

Environment Variables:
  PEPLINK_EMAIL             Default email address for email-gated portals
  PEPLINK_INTERFACE         Default wireless interface

Examples:
  $(basename "$0")
  $(basename "$0") -e you@example.com
  $(basename "$0") "https://captive-portal.peplink.com:8000/cdn/.../portal_cdn.cgi?..."
  $(basename "$0") --check
  $(basename "$0") --test
  $(basename "$0") --logout
  $(basename "$0") --daemon 30
EOF
}

# Parse CLI arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        -u|--url)
            PORTAL_URL_INPUT="$2"; shift 2 ;;
        -e|--email)
            EMAIL="$2"; EMAIL_EXPLICIT=1; shift 2 ;;
        -m|--mode)
            AUTH_MODE="$2"; shift 2 ;;
        -k|--token)
            AUTH_TOKEN="$2"; shift 2 ;;
        --marketing)
            MARKET_OPT_IN="true"; shift ;;
        -i|--interface)
            IFACE="$2"; shift 2 ;;
        -c|--check)
            CHECK_ONLY=1; shift ;;
        -t|--test)
            TEST_ONLY=1; shift ;;
        -l|--logout)
            DO_LOGOUT=1; shift ;;
        -f|--force)
            FORCE_LOGIN=1; shift ;;
        -d|--daemon)
            DAEMON_MODE=1
            if [[ $# -gt 1 && "$2" =~ ^[0-9]+$ ]]; then
                DAEMON_INTERVAL="$2"
                shift 2
            else
                shift 1
            fi
            ;;
        -h|--help)
            show_help; exit 0 ;;
        https://*|http://*)
            PORTAL_URL_INPUT="$1"; shift ;;
        *)
            log_error "Unknown option: $1"
            show_help; exit 1 ;;
    esac
done

# ==============================================================================
# NETWORK & INTERFACE HELPERS
# ==============================================================================
detect_interface() {
    if [[ -n "$IFACE" ]]; then
        if ! ip link show "$IFACE" &>/dev/null; then
            log_error "Specified interface '$IFACE' does not exist."
            exit 1
        fi
        return 0
    fi

    for dev in $(ip -o link show | awk -F': ' '{print $2}' | grep -E '^wl'); do
        if ip -4 addr show dev "$dev" | grep -q 'inet '; then
            IFACE="$dev"
            return 0
        fi
    done

    IFACE=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^wl' | head -n1 || true)

    if [[ -z "$IFACE" ]]; then
        IFACE=$(ip route show default | awk '/default/ {print $5}' | head -n1 || true)
    fi

    if [[ -z "$IFACE" ]]; then
        log_error "Could not detect active wireless interface. Specify manually with -i <interface>."
        exit 1
    fi
}

get_network_details() {
    CLIENT_IP=$(ip -4 addr show dev "$IFACE" | grep -oP 'inet \K[0-9.]+' | head -n1 || true)
    if [[ -z "$CLIENT_IP" ]]; then
        log_error "Interface '$IFACE' does not have an IPv4 address assigned."
        exit 1
    fi

    if [[ -f "/sys/class/net/$IFACE/address" ]]; then
        MAC=$(tr '[:lower:]' '[:upper:]' < "/sys/class/net/$IFACE/address")
    else
        MAC=$(ip link show "$IFACE" | awk '/ether/ {print $2}' | tr '[:lower:]' '[:upper:]')
    fi

    GATEWAY=$(ip route show dev "$IFACE" | grep -oP 'default via \K[0-9.]+' | head -n1 || true)
    if [[ -z "$GATEWAY" ]]; then
        GATEWAY=$(ip route show | grep "dev $IFACE" | grep -oP 'via \K[0-9.]+' | head -n1 || true)
    fi
}

check_and_fix_dns() {
    if command -v dig &>/dev/null; then
        if dig +time=2 +tries=1 connectivity-check.ubuntu.com &>/dev/null; then
            return 0
        fi
    elif getent hosts connectivity-check.ubuntu.com &>/dev/null; then
        return 0
    fi

    log_warn "DNS resolution on $IFACE appears non-responsive."
    if command -v resolvectl &>/dev/null; then
        log_info "Configuring fallback DNS resolvers (1.1.1.1, 8.8.8.8) on $IFACE via resolvectl..."
        resolvectl dns "$IFACE" 1.1.1.1 8.8.8.8 2>/dev/null || true
    fi
}

test_internet() {
    # 1. HTTP 204 connectivity probe
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" --interface "$IFACE" --connect-timeout 4 --max-time 6 "http://connectivity-check.ubuntu.com/" 2>/dev/null || true)
    if [[ "$http_code" == "204" ]]; then
        return 0
    fi

    # 2. Apple captive probe ("Success")
    local apple_body
    apple_body=$(curl -s --interface "$IFACE" --connect-timeout 4 --max-time 6 "http://captive.apple.com/hotspot-detect.html" 2>/dev/null || true)
    if [[ "$apple_body" == *"Success"* ]]; then
        return 0
    fi

    # 3. ICMP ping fallback
    if ping -c 1 -W 2 -I "$IFACE" 8.8.8.8 &>/dev/null; then
        return 0
    fi

    return 1
}

test_external_connectivity() {
    echo ""
    log_info "Verifying external connectivity via interface ${BOLD}$IFACE${NC}..."

    check_and_fix_dns

    # 1. ICMP Ping Test to Outside Internet (8.8.8.8)
    echo -e "\n  ${BOLD}[1/2] ICMP Ping Test to Outside Internet (8.8.8.8)${NC}"
    local ping_output
    if ping_output=$(ping -c 3 -W 2 -I "$IFACE" 8.8.8.8 2>&1); then
        local stats loss rtt avg_rtt=""
        stats=$(echo "$ping_output" | grep -A2 "statistics" | tail -n2)
        loss=$(echo "$stats" | grep -oP '\d+(?=% packet loss)' || true)
        rtt=$(echo "$stats" | grep -oP 'rtt min/avg/max/mdev = \K[0-9./]+' || echo "$stats" | grep -oP 'round-trip min/avg/max = \K[0-9./]+' || true)
        if [[ -n "$rtt" ]]; then
            avg_rtt=$(echo "$rtt" | awk -F/ '{print $2}')
        fi

        log_success "ICMP to outside internet (8.8.8.8): REACHABLE (${loss:-0}% loss${avg_rtt:+, avg ${avg_rtt}ms})"
        echo "$ping_output" | grep -E '^64 bytes' | sed 's/^/      /'
        echo "$stats" | sed 's/^/      /'
    else
        log_error "ICMP to outside internet (8.8.8.8): BLOCKED / UNREACHABLE"
        echo "$ping_output" | sed 's/^/      /'
    fi

    # 2. External Public IP Verification (curl ifconfig.co/json)
    echo -e "\n  ${BOLD}[2/2] External Public IP Verification (curl ifconfig.co/json)${NC}"
    local ifconfig_raw
    ifconfig_raw=$(curl -s --interface "$IFACE" --connect-timeout 5 --max-time 8 "https://ifconfig.co/json" 2>/dev/null || true)

    if [[ -z "$ifconfig_raw" ]]; then
        ifconfig_raw=$(curl -s --interface "$IFACE" --connect-timeout 5 --max-time 8 --resolve "ifconfig.co:443:104.21.24.128" "https://ifconfig.co/json" 2>/dev/null || true)
    fi

    if [[ -n "$ifconfig_raw" ]] && echo "$ifconfig_raw" | jq -e '.ip' &>/dev/null; then
        local ext_ip ext_country ext_region ext_city ext_asn ext_org
        ext_ip=$(echo "$ifconfig_raw" | jq -r '.ip // empty')
        ext_country=$(echo "$ifconfig_raw" | jq -r '.country // empty')
        ext_region=$(echo "$ifconfig_raw" | jq -r '.region_name // empty')
        ext_city=$(echo "$ifconfig_raw" | jq -r '.city // empty')
        ext_asn=$(echo "$ifconfig_raw" | jq -r '.asn // empty')
        ext_org=$(echo "$ifconfig_raw" | jq -r '.asn_org // empty')

        log_success "WiFi External Public IP: ${BOLD}$ext_ip${NC}"
        [[ -n "$ext_city" || -n "$ext_country" ]] && echo -e "      Location: ${ext_city:+$ext_city, }${ext_region:+$ext_region, }$ext_country"
        [[ -n "$ext_org" || -n "$ext_asn" ]] && echo -e "      Network:  ${ext_org:+$ext_org }${ext_asn:+($ext_asn)}"
    else
        local plain_ip
        plain_ip=$(curl -s --interface "$IFACE" --connect-timeout 5 --max-time 8 "https://ifconfig.co" 2>/dev/null | tr -d '\r\n' || true)
        [[ -z "$plain_ip" ]] && plain_ip=$(curl -s --interface "$IFACE" --connect-timeout 5 --max-time 8 "https://ifconfig.me" 2>/dev/null | tr -d '\r\n' || true)

        if [[ -n "$plain_ip" && "$plain_ip" =~ ^[0-9.]+$ ]]; then
            log_success "WiFi External Public IP: ${BOLD}$plain_ip${NC}"
        else
            log_error "Failed to retrieve external public IP via $IFACE."
        fi
    fi
    echo ""
}

# ==============================================================================
# STATE CACHE HELPERS
# ==============================================================================
save_state() {
    mkdir -p "$CACHE_DIR"
    chmod 700 "$CACHE_DIR" 2>/dev/null || true

    jq -n \
        --arg portal_url "$P_PORTAL_URL" \
        --arg ic_base "$P_IC_BASE" \
        --arg sn "$P_SN" \
        --arg cp_id "$P_CP_ID" \
        --arg ssid "$P_SSID" \
        --arg ip "$P_IP" \
        --arg client_mac "$P_CLIENT_MAC" \
        --arg host_ip "$P_HOST_IP" \
        --arg host_mac "$P_HOST_MAC" \
        --arg time "$P_TIME" \
        --arg checksum "$P_CHECKSUM" \
        --arg browser "$P_BROWSER" \
        --arg orig_url "$P_ORIG_URL" \
        --arg cp_info "$P_CP_INFO" \
        --arg email "$EMAIL" \
        --arg provider_title "$P_PROVIDER_TITLE" \
        '{
            portal_url: $portal_url,
            ic_base: $ic_base,
            sn: $sn,
            cp_id: $cp_id,
            ssid: $ssid,
            ip: $ip,
            client_mac: $client_mac,
            host_ip: $host_ip,
            host_mac: $host_mac,
            time: $time,
            checksum: $checksum,
            browser: $browser,
            orig_url: $orig_url,
            cp_info: $cp_info,
            email: $email,
            provider_title: $provider_title
        }' > "$STATE_FILE"
    chmod 600 "$STATE_FILE" 2>/dev/null || true
}

load_state() {
    [[ -f "$STATE_FILE" ]] || return 1

    local cached_host_ip cached_mac
    cached_host_ip=$(jq -r '.host_ip // empty' "$STATE_FILE" 2>/dev/null || true)
    cached_mac=$(jq -r '.client_mac // empty' "$STATE_FILE" 2>/dev/null || true)

    # Only reuse cached state if it matches current gateway (or if gateway is empty)
    if [[ -n "$GATEWAY" && -n "$cached_host_ip" && "$cached_host_ip" != "$GATEWAY" ]]; then
        return 1
    fi
    if [[ -n "$MAC" && -n "$cached_mac" && "${cached_mac^^}" != "${MAC^^}" ]]; then
        return 1
    fi

    P_PORTAL_URL=$(jq -r '.portal_url // empty' "$STATE_FILE" 2>/dev/null || true)
    P_IC_BASE=$(jq -r '.ic_base // empty' "$STATE_FILE" 2>/dev/null || true)
    P_SN=$(jq -r '.sn // empty' "$STATE_FILE" 2>/dev/null || true)
    P_CP_ID=$(jq -r '.cp_id // empty' "$STATE_FILE" 2>/dev/null || true)
    P_SSID=$(jq -r '.ssid // empty' "$STATE_FILE" 2>/dev/null || true)
    P_IP=$(jq -r '.ip // empty' "$STATE_FILE" 2>/dev/null || true)
    P_CLIENT_MAC=$(jq -r '.client_mac // empty' "$STATE_FILE" 2>/dev/null || true)
    P_HOST_IP=$(jq -r '.host_ip // empty' "$STATE_FILE" 2>/dev/null || true)
    P_HOST_MAC=$(jq -r '.host_mac // empty' "$STATE_FILE" 2>/dev/null || true)
    P_TIME=$(jq -r '.time // empty' "$STATE_FILE" 2>/dev/null || true)
    P_CHECKSUM=$(jq -r '.checksum // empty' "$STATE_FILE" 2>/dev/null || true)
    P_BROWSER=$(jq -r '.browser // "generic"' "$STATE_FILE" 2>/dev/null || true)
    P_ORIG_URL=$(jq -r '.orig_url // "http://ifconfig.co/"' "$STATE_FILE" 2>/dev/null || true)
    P_CP_INFO=$(jq -r '.cp_info // empty' "$STATE_FILE" 2>/dev/null || true)
    P_PROVIDER_TITLE=$(jq -r '.provider_title // empty' "$STATE_FILE" 2>/dev/null || true)

    if [[ $EMAIL_EXPLICIT -eq 0 ]]; then
        local cached_email
        cached_email=$(jq -r '.email // empty' "$STATE_FILE" 2>/dev/null || true)
        [[ -n "$cached_email" ]] && EMAIL="$cached_email"
    fi

    [[ -n "$P_SN" && -n "$P_CHECKSUM" ]]
}

# ==============================================================================
# PEPLINK CAPTIVE PORTAL DISCOVERY & PARSING
# ==============================================================================

# Probe HTTP endpoints to intercept a fresh Peplink captive portal redirect URL
discover_peplink_redirect() {
    local probe_urls=(
        "http://connectivity-check.ubuntu.com/"
        "http://captive.apple.com/hotspot-detect.html"
        "http://ifconfig.co/"
        "http://neverssl.com/"
    )

    local url resp loc
    for url in "${probe_urls[@]}"; do
        resp=$(curl -s -i --interface "$IFACE" --connect-timeout 4 --max-time 6 "$url" 2>/dev/null || true)
        [[ -z "$resp" ]] && continue

        # 1. Check HTTP Location header
        loc=$(echo "$resp" | grep -i "^location:" | head -n1 | sed -E 's/^[Ll]ocation:[[:space:]]*//' | tr -d '\r\n' || true)
        if [[ "$loc" =~ peplink\.com|portal_cdn\.cgi|portal\.cgi ]]; then
            echo "$loc"
            return 0
        fi

        # 2. Check HTML meta refresh or JS redirect
        loc=$(python3 -c '
import re, sys
text = sys.stdin.read()
for pat in [
    r"https?://[^\s\"'\''<>]*peplink\.com[^\s\"'\''<>]*",
    r"https?://[^\s\"'\''<>]*portal_cdn\.cgi[^\s\"'\''<>]*",
    r"url=([^\s\"'\''<>]+)",
    r"location\.href\s*=\s*[\"'\'']([^\"'\'']+)[\"'\'']"
]:
    m = re.search(pat, text, re.IGNORECASE)
    if m:
        val = m.group(1) if m.lastindex else m.group(0)
        if "peplink" in val or "portal" in val:
            print(val)
            sys.exit(0)
' <<< "$resp" 2>/dev/null || true)

        if [[ -n "$loc" ]]; then
            echo "$loc"
            return 0
        fi
    done

    return 1
}

# Parse signed query parameters out of a Peplink portal URL
parse_peplink_url() {
    local url="$1"
    P_PORTAL_URL="$url"

    local parsed_json
    parsed_json=$(python3 - "$url" << 'PYEOF'
import json, sys, urllib.parse

url = sys.argv[1]
u = urllib.parse.urlparse(url)
qs = urllib.parse.parse_qs(u.query, keep_blank_values=True)

def g(key, default=""):
    vals = qs.get(key)
    return vals[0] if vals else default

out = {
    "scheme": u.scheme,
    "host": u.hostname or "",
    "port": str(u.port or (443 if u.scheme == "https" else 80)),
    "path": u.path or "",
    "sn": g("sn"),
    "cp_id": g("cp_id"),
    "ssid": g("ssid"),
    "ip": g("ip"),
    "client_mac": g("client_mac"),
    "host_ip": g("host_ip"),
    "host_mac": g("host_mac"),
    "time": g("time"),
    "checksum": g("checksum"),
    "browser": g("browser", "generic"),
    "orig_url": g("orig_url", "http://ifconfig.co/"),
}
print(json.dumps(out))
PYEOF
)

    P_SN=$(echo "$parsed_json" | jq -r '.sn')
    P_CP_ID=$(echo "$parsed_json" | jq -r '.cp_id')
    P_SSID=$(echo "$parsed_json" | jq -r '.ssid')
    P_IP=$(echo "$parsed_json" | jq -r '.ip')
    P_CLIENT_MAC=$(echo "$parsed_json" | jq -r '.client_mac')
    P_HOST_IP=$(echo "$parsed_json" | jq -r '.host_ip')
    P_HOST_MAC=$(echo "$parsed_json" | jq -r '.host_mac')
    P_TIME=$(echo "$parsed_json" | jq -r '.time')
    P_CHECKSUM=$(echo "$parsed_json" | jq -r '.checksum')
    P_BROWSER=$(echo "$parsed_json" | jq -r '.browser')
    P_ORIG_URL=$(echo "$parsed_json" | jq -r '.orig_url')

    # Fill network defaults if omitted in URL
    [[ -z "$P_IP" ]] && P_IP="$CLIENT_IP"
    [[ -z "$P_CLIENT_MAC" ]] && P_CLIENT_MAC="$MAC"
    [[ -z "$P_HOST_IP" ]] && P_HOST_IP="$GATEWAY"
    [[ -z "$P_SSID" && -n "$P_CP_ID" ]] && P_SSID="$P_CP_ID"
    [[ -z "$P_CP_ID" && -n "$P_SSID" ]] && P_CP_ID="$P_SSID"

    # If the URL already points directly to guest*.ic.peplink.com/cp/...
    if [[ "$url" =~ ^(https://[a-zA-Z0-9.-]+\.ic\.peplink\.com/cp) ]]; then
        P_IC_BASE="${BASH_REMATCH[1]}"
    fi
}

# Fetch a URL hosted on the local Peplink router with --resolve fallback to host_ip
fetch_local_peplink_url() {
    local target_url="$1"
    local host port resolve_ip
    host=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.urlparse(sys.argv[1]).hostname or "")' "$target_url")
    port=$(python3 -c 'import sys, urllib.parse; u=urllib.parse.urlparse(sys.argv[1]); print(u.port or (443 if u.scheme=="https" else 80))' "$target_url")
    resolve_ip="${P_HOST_IP:-$GATEWAY}"

    local body=""
    if [[ -n "$host" && -n "$resolve_ip" && "$host" != "$resolve_ip" ]]; then
        body=$(curl -s -k --interface "$IFACE" --connect-timeout 5 --max-time 8 \
            --resolve "${host}:${port}:${resolve_ip}" \
            "$target_url" 2>/dev/null || true)
    fi

    if [[ -z "$body" ]]; then
        body=$(curl -s -k --interface "$IFACE" --connect-timeout 5 --max-time 8 \
            "$target_url" 2>/dev/null || true)
    fi

    printf '%s' "$body"
}

# Fetch portal_cdn.cgi & login.html to discover InControl2 cloud backend & auth modes
inspect_portal_pages() {
    [[ -z "$P_PORTAL_URL" ]] && return 0

    log_info "Inspecting Peplink portal bootstrap page..."
    local cdn_html
    cdn_html=$(fetch_local_peplink_url "$P_PORTAL_URL")

    if [[ -n "$cdn_html" ]]; then
        # Extract InControl2 backend base URL (e.g. https://guest7.ic.peplink.com/cp)
        local detected_ic
        detected_ic=$(echo "$cdn_html" | grep -oE 'https://[a-zA-Z0-9.-]+\.peplink\.com/cp' | head -n1 || true)
        if [[ -n "$detected_ic" ]]; then
            P_IC_BASE="$detected_ic"
        fi

        # Extract provider title if present
        local title_txt
        title_txt=$(python3 -c '
import re, sys, html
s = sys.stdin.read()
m = re.search(r"class=\"[^\"]*text_title[^\"]*\"[^>]*>([^<]+)<", s)
if m:
    print(html.unescape(m.group(1)).strip())
' <<< "$cdn_html" 2>/dev/null || true)
        [[ -n "$title_txt" ]] && P_PROVIDER_TITLE="$title_txt"
    fi

    # Fetch ./login.html in the same CDN directory to inspect available auth modes
    if [[ "$P_PORTAL_URL" =~ ^(https?://[^?]+/)[^/?]+\.cgi ]]; then
        local login_html_url="${BASH_REMATCH[1]}login.html"
        local login_html
        login_html=$(fetch_local_peplink_url "$login_html_url")

        if [[ -n "$login_html" ]]; then
            if [[ -z "$P_IC_BASE" ]]; then
                local detected_ic2
                detected_ic2=$(echo "$login_html" | grep -oE 'https://[a-zA-Z0-9.-]+\.peplink\.com/cp' | head -n1 || true)
                [[ -n "$detected_ic2" ]] && P_IC_BASE="$detected_ic2"
            fi

            local mode_info
            mode_info=$(python3 -c '
import json, re, sys
html = sys.stdin.read()
modes = re.findall(r"name=[\"\x27]access_mode[\"\x27]\s+value=[\"\x27]([^\"\x27]+)[\"\x27]", html)
seen = []
for m in modes:
    if m not in seen:
        seen.append(m)
skip_email = "false"
m_skip = re.search(r"\"bool_skip_email_sign_in\"\s*:\s*\"?(true|false)\"?", html, re.I)
if m_skip:
    skip_email = m_skip.group(1).lower()
print(json.dumps({"modes": seen, "skip_email": skip_email}))
' <<< "$login_html" 2>/dev/null || true)
            P_AVAILABLE_MODES=$(echo "$mode_info" | jq -r '.modes | join(",")' 2>/dev/null || true)
            P_SKIP_EMAIL=$(echo "$mode_info" | jq -r '.skip_email // "false"' 2>/dev/null || true)
        fi
    fi

    if [[ -z "$P_IC_BASE" ]]; then
        log_warn "Could not auto-detect InControl2 backend from portal HTML; defaulting to https://guest7.ic.peplink.com/cp"
        P_IC_BASE="https://guest7.ic.peplink.com/cp"
    fi
}

# ==============================================================================
# PEPLINK INCONTROL2 API OPERATIONS
# ==============================================================================

# Query /cp/session/resume to check session status & resumability
query_session_resume() {
    [[ -n "$P_IC_BASE" && -n "$P_SN" && -n "$P_CHECKSUM" ]] || return 1

    local ts_ms
    ts_ms="$(date +%s)000"

    curl -s -k --interface "$IFACE" --connect-timeout 6 --max-time 10 -G \
        "${P_IC_BASE}/session/resume" \
        --data-urlencode "client_mac=${P_CLIENT_MAC}" \
        --data-urlencode "sn=${P_SN}" \
        --data-urlencode "ssid=${P_SSID}" \
        --data-urlencode "time=${P_TIME}" \
        --data-urlencode "cp_id=${P_CP_ID}" \
        --data-urlencode "checksum=${P_CHECKSUM}" \
        --data-urlencode "_=${ts_ms}" 2>/dev/null || true
}

# Extract cp_info cookie or hidden form value from headers/body
extract_cp_info() {
    local resp_text="$1"
    local val
    val=$(echo "$resp_text" | grep -ioE 'Set-Cookie:[[:space:]]*cp_info=[^;[:space:]]+' | head -n1 | sed -E 's/.*cp_info=//' || true)
    if [[ -z "$val" ]]; then
        val=$(echo "$resp_text" | grep -oE "name=['\"]cp_info['\"][[:space:]]+value=['\"][^'\"]+['\"]" | head -n1 | sed -E "s/.*value=['\"]([^'\"]+)['\"].*/\1/" || true)
    fi
    echo "$val"
}

# Attempt session resume via GET <ic_base>/login?resume=true&...
perform_resume_login() {
    local resume_json="$1"
    local access_mode market_opt username auto_expired
    access_mode=$(echo "$resume_json" | jq -r '.session.access_mode // "email"' 2>/dev/null || echo "email")
    market_opt=$(echo "$resume_json" | jq -r 'if .user.market_opt_in == null then "" else (.user.market_opt_in | tostring) end' 2>/dev/null || true)
    username=$(echo "$resume_json" | jq -r '.session.username // empty' 2>/dev/null || true)
    auto_expired=$(echo "$resume_json" | jq -r 'if .is_auto_sign_in_expired == null then "" else (.is_auto_sign_in_expired | tostring) end' 2>/dev/null || true)

    local ts_ms
    ts_ms="$(date +%s)000"

    local cookie_jar
    cookie_jar=$(mktemp /tmp/peplink_cookie_XXXXXX.txt)
    trap 'rm -f "${cookie_jar:-}"' RETURN

    log_info "Resuming existing Peplink session (mode: ${BOLD}${access_mode}${NC})..."

    local -a curl_args=(
        -s -i -k -L --max-redirs 5
        --interface "$IFACE"
        --connect-timeout 8 --max-time 15
        -c "$cookie_jar" -b "$cookie_jar"
        -G "${P_IC_BASE}/login"
        --data-urlencode "_=${ts_ms}"
        --data-urlencode "access_mode=${access_mode}"
        --data-urlencode "resume=true"
        --data-urlencode "command=login"
        --data-urlencode "lang=en"
        --data-urlencode "sn=${P_SN}"
        --data-urlencode "ssid=${P_SSID}"
        --data-urlencode "ip=${P_IP}"
        --data-urlencode "client_mac=${P_CLIENT_MAC}"
        --data-urlencode "host_ip=${P_HOST_IP}"
        --data-urlencode "host_mac=${P_HOST_MAC}"
        --data-urlencode "name="
        --data-urlencode "time=${P_TIME}"
        --data-urlencode "cp_id=${P_CP_ID}"
        --data-urlencode "checksum=${P_CHECKSUM}"
        --data-urlencode "orig_url=${P_ORIG_URL}"
        --data-urlencode "browser=${P_BROWSER}"
    )

    [[ -n "$market_opt" ]] && curl_args+=(--data-urlencode "market_opt_in=${market_opt}")
    [[ -n "$username" ]] && curl_args+=(--data-urlencode "username=${username}")
    [[ -n "$auto_expired" ]] && curl_args+=(--data-urlencode "auto_sign_in_expired=${auto_expired}")

    local resp
    resp=$(curl "${curl_args[@]}" 2>/dev/null || true)

    local cp_info
    cp_info=$(extract_cp_info "$resp")
    [[ -n "$cp_info" ]] && P_CP_INFO="$cp_info"

    rm -f "$cookie_jar"
    trap - RETURN

    if [[ -n "$cp_info" ]] || echo "$resp" | grep -qiE 'Thanks for using|You are currently logged in|Start browsing|session_console'; then
        return 0
    fi
    return 1
}

# Submit fresh login POST to InControl2 backend
perform_fresh_login() {
    local mode="$1"
    local endpoint="${P_IC_BASE}/login"

    local cookie_jar
    cookie_jar=$(mktemp /tmp/peplink_cookie_XXXXXX.txt)
    trap 'rm -f "${cookie_jar:-}"' RETURN

    # Mimic login.html access_log call
    curl -s -k --interface "$IFACE" --connect-timeout 4 --max-time 6 -G \
        "${P_IC_BASE}/access_log" \
        --data-urlencode "sn=${P_SN}" \
        --data-urlencode "ssid=${P_SSID}" \
        --data-urlencode "client_mac=${P_CLIENT_MAC}" \
        --data-urlencode "cp_id=${P_CP_ID}" \
        --data-urlencode "ip=${P_IP}" >/dev/null 2>&1 || true

    local -a post_args=(
        -s -i -k -L --max-redirs 5
        --interface "$IFACE"
        --connect-timeout 8 --max-time 15
        -c "$cookie_jar" -b "$cookie_jar"
        -X POST
        --data-urlencode "command=login"
        --data-urlencode "lang=en"
        --data-urlencode "sn=${P_SN}"
        --data-urlencode "ssid=${P_SSID}"
        --data-urlencode "ip=${P_IP}"
        --data-urlencode "client_mac=${P_CLIENT_MAC}"
        --data-urlencode "host_ip=${P_HOST_IP}"
        --data-urlencode "host_mac=${P_HOST_MAC}"
        --data-urlencode "name="
        --data-urlencode "time=${P_TIME}"
        --data-urlencode "cp_id=${P_CP_ID}"
        --data-urlencode "checksum=${P_CHECKSUM}"
        --data-urlencode "orig_url=${P_ORIG_URL}"
        --data-urlencode "browser=${P_BROWSER}"
    )

    case "$mode" in
        open|guest)
            log_info "Submitting Open Access click-through login (${endpoint})..."
            post_args+=(--data-urlencode "access_mode=${mode}")
            ;;
        email_skip)
            endpoint="${P_IC_BASE}/email_skip_signin/"
            log_info "Submitting Email-Skip bypass login (${endpoint})..."
            post_args+=(
                --data-urlencode "access_mode=email_skip"
                --data-urlencode "action=skip"
            )
            ;;
        token)
            if [[ -z "$AUTH_TOKEN" ]]; then
                log_error "Token mode selected, but no token provided. Use -k / --token <CODE>."
                rm -f "$cookie_jar"
                trap - RETURN
                return 1
            fi
            log_info "Submitting Voucher Token login (${endpoint})..."
            post_args+=(
                --data-urlencode "access_mode=token"
                --data-urlencode "token=${AUTH_TOKEN}"
            )
            ;;
        email|*)
            log_info "Submitting E-mail login (${BOLD}${EMAIL}${NC}, marketing=${MARKET_OPT_IN}) to ${endpoint}..."
            post_args+=(
                --data-urlencode "access_mode=email"
                --data-urlencode "market_opt_in=${MARKET_OPT_IN}"
                --data-urlencode "email=${EMAIL}"
            )
            ;;
    esac

    local resp
    resp=$(curl "${post_args[@]}" "$endpoint" 2>/dev/null || true)

    local cp_info
    cp_info=$(extract_cp_info "$resp")
    [[ -n "$cp_info" ]] && P_CP_INFO="$cp_info"

    rm -f "$cookie_jar"
    trap - RETURN

    # 1. Check for success indicators first (note: landing.html embeds all i18n error
    # strings inside var languageSettings = {...}, so never grep raw HTML for errors first)
    if [[ -n "$cp_info" ]] || echo "$resp" | grep -qiE 'Hey you are using! landing\.html|text_start_browsing_btn|You are currently logged in'; then
        log_success "Peplink InControl2 accepted authentication (session cookie issued)."
        return 0
    fi

    # 2. Strip <script> blocks and check visible HTML for explicit Peplink error messages
    local visible_err
    visible_err=$(python3 -c '
import re, sys
text = sys.stdin.read()
text = re.sub(r"<script\b[^>]*>.*?</script>", "", text, flags=re.S | re.I)
text = re.sub(r"<[^>]+>", " ", text)
for pat in [
    r"Sorry, the system cannot communicate[^\n.]+",
    r"Error:\s*[^\n]+",
    r"Invalid sign-in request[^\n]*",
    r"Invalid access token[^\n]*",
    r"quota limit exceeded[^\n]*",
]:
    m = re.search(pat, text, re.I)
    if m:
        print(m.group(0).strip())
        sys.exit(0)
' <<< "$resp" 2>/dev/null || true)

    if [[ -n "$visible_err" ]]; then
        log_error "Peplink portal returned an error: $visible_err"
        return 1
    fi

    local status_line
    status_line=$(echo "$resp" | grep -i '^HTTP/' | tail -n1 | tr -d '\r\n' || true)
    log_warn "Unexpected portal response (${status_line:-empty}); will still verify internet connectivity."
    return 0
}

# ==============================================================================
# STATUS, LOGIN, LOGOUT & DAEMON WORKFLOWS
# ==============================================================================
show_peplink_status() {
    detect_interface
    get_network_details

    echo -e "${CYAN}[*]${NC} Interface: ${BOLD}$IFACE${NC} | IP: ${BOLD}$CLIENT_IP${NC} | MAC: ${BOLD}$MAC${NC}"
    echo -e "${CYAN}[*]${NC} Gateway:   ${BOLD}${GATEWAY:-unknown}${NC} | Provider: ${BOLD}Peplink InControl2 Captive Portal${NC}"

    if [[ -z "$P_IC_BASE" || -z "$P_SN" ]]; then
        if [[ -n "$PORTAL_URL_INPUT" ]]; then
            parse_peplink_url "$PORTAL_URL_INPUT"
            inspect_portal_pages
        else
            load_state || true
        fi
    fi

    if [[ -n "$P_SN" && -n "$P_CHECKSUM" && -n "$P_IC_BASE" ]]; then
        local resume_json
        resume_json=$(query_session_resume)
        if [[ -n "$resume_json" ]] && echo "$resume_json" | jq -e '.session' &>/dev/null; then
            local status mode expiry remain_sec user_email dev_reply quota_exceed
            status=$(echo "$resume_json" | jq -r '.session.status // "unknown"')
            mode=$(echo "$resume_json" | jq -r '.session.access_mode // "unknown"')
            expiry=$(echo "$resume_json" | jq -r '.session.expiry_date // "unknown"')
            remain_sec=$(echo "$resume_json" | jq -r '.session.remain_time // -1')
            user_email=$(echo "$resume_json" | jq -r '.user.id.email // empty')
            dev_reply=$(echo "$resume_json" | jq -r '.session.device_reply_login // false')
            quota_exceed=$(echo "$resume_json" | jq -r '.quota_exceed // false')

            [[ -n "$P_PROVIDER_TITLE" ]] && echo -e "  Service:    $P_PROVIDER_TITLE"
            echo -e "  Router S/N: ${BOLD}$P_SN${NC} (Cloud: ${P_IC_BASE})"
            echo -e "  Session:    ${BOLD}${status}${NC} (mode: ${mode}, router-ack: ${dev_reply}, quota-exceeded: ${quota_exceed})"
            [[ -n "$user_email" ]] && echo -e "  Account:    $user_email"
            if [[ "$remain_sec" -gt 0 ]] 2>/dev/null; then
                local hrs=$((remain_sec / 3600))
                local mins=$(((remain_sec % 3600) / 60))
                echo -e "  Remaining:  ${hrs}h ${mins}m (expires: ${expiry})"
            else
                echo -e "  Expires:    ${expiry}"
            fi
        else
            log_warn "No active Peplink cloud session returned by ${P_IC_BASE}/session/resume."
        fi
    else
        log_warn "No cached Peplink session metadata found (pass portal URL or run login first for cloud session details)."
    fi

    if test_internet; then
        log_success "Internet Status: ONLINE & ACTIVE"
        return 0
    else
        log_warn "Internet Status: OFFLINE / CAPTIVE"
        return 1
    fi
}

logout_peplink() {
    detect_interface
    get_network_details

    if [[ -n "$PORTAL_URL_INPUT" ]]; then
        parse_peplink_url "$PORTAL_URL_INPUT"
        inspect_portal_pages
    elif ! load_state; then
        log_error "No cached Peplink session found. Pass the Peplink portal URL with -u <URL> to log out."
        exit 1
    fi

    [[ -z "$P_IC_BASE" ]] && P_IC_BASE="https://guest7.ic.peplink.com/cp"

    local mac_dash
    mac_dash=$(echo "${P_CLIENT_MAC:-$MAC}" | tr ':' '-')

    log_info "Signing out from Peplink portal (${P_IC_BASE}/session_console) for MAC ${BOLD}${mac_dash}${NC}..."

    local resp
    if [[ -n "$P_CP_INFO" ]]; then
        resp=$(curl -s -i -k --interface "$IFACE" --connect-timeout 6 --max-time 10 -G \
            "${P_IC_BASE}/" \
            --data-urlencode "command=logout" \
            --data-urlencode "cp_info=${P_CP_INFO}" 2>/dev/null || true)
    fi

    # Also invoke session_console POST logout (works with signed router params)
    resp=$(curl -s -i -k --interface "$IFACE" --connect-timeout 6 --max-time 10 -X POST \
        "${P_IC_BASE}/session_console" \
        --data-urlencode "lang=en" \
        --data-urlencode "checksum=${P_CHECKSUM}" \
        --data-urlencode "access_mode=guest" \
        --data-urlencode "sn=${P_SN}" \
        --data-urlencode "ssid=${P_SSID}" \
        --data-urlencode "client_mac=${mac_dash}" \
        --data-urlencode "cp_id=${P_CP_ID}" \
        --data-urlencode "command=logout" 2>/dev/null || true)

    if echo "$resp" | grep -qiE 'Signed out|Sign In Again|200 OK|302 Found'; then
        log_success "Peplink logout request completed."
    else
        log_warn "Logout sent, but portal response was unexpected."
    fi
}

perform_login() {
    detect_interface
    get_network_details

    log_info "Network Interface: ${BOLD}$IFACE${NC}"
    log_info "Assigned IPv4:     ${BOLD}$CLIENT_IP${NC}"
    log_info "Hardware MAC:      ${BOLD}$MAC${NC}"
    log_info "Default Gateway:   ${BOLD}${GATEWAY:-unknown}${NC}"

    # Check if already online unless --force is specified
    if [[ $FORCE_LOGIN -eq 0 ]] && test_internet; then
        log_success "Internet is already connected and active on $IFACE!"
        show_peplink_status || true
        return 0
    fi

    # 1. Obtain Peplink captive portal URL (CLI > live redirect probe > cache)
    local portal_url="$PORTAL_URL_INPUT"
    if [[ -z "$portal_url" ]]; then
        log_info "Probing network for Peplink captive portal redirect..."
        portal_url=$(discover_peplink_redirect || true)
    fi

    if [[ -n "$portal_url" ]]; then
        log_info "Captured Peplink Portal URL:"
        echo -e "      ${BLUE}${portal_url:0:120}...${NC}"
        parse_peplink_url "$portal_url"
        inspect_portal_pages
    elif load_state; then
        log_warn "No live redirect intercepted; falling back to cached Peplink portal parameters."
        [[ -z "$P_IC_BASE" ]] && inspect_portal_pages
    else
        log_error "Could not intercept a Peplink captive portal redirect URL."
        log_error "Pass the redirect URL directly: $(basename "$0") \"https://captive-portal.peplink.com:8000/...\""
        return 1
    fi

    if [[ -z "$P_SN" || -z "$P_CHECKSUM" ]]; then
        log_error "Portal URL is missing required Peplink signed parameters (sn / checksum)."
        return 1
    fi

    [[ -n "$P_PROVIDER_TITLE" ]] && log_info "Portal Service:    ${BOLD}$P_PROVIDER_TITLE${NC}"
    log_info "Router Serial:     ${BOLD}$P_SN${NC} | Portal ID: ${BOLD}$P_CP_ID${NC}"
    log_info "InControl2 Cloud:  ${BOLD}$P_IC_BASE${NC}"
    [[ -n "$P_AVAILABLE_MODES" ]] && log_info "Detected Modes:    ${BOLD}$P_AVAILABLE_MODES${NC} (email_skip=${P_SKIP_EMAIL})"

    # 2. Step 1: Query /cp/session/resume unless user forced a specific fresh mode
    local resume_json=""
    local resumed=0

    if [[ "$AUTH_MODE" == "auto" || "$AUTH_MODE" == "resume" ]]; then
        log_info "Checking Peplink cloud for resumable session (session/resume)..."
        resume_json=$(query_session_resume)

        if [[ -n "$resume_json" ]] && echo "$resume_json" | jq -e '.session' &>/dev/null; then
            local client_logout quota_exceed existing_email
            client_logout=$(echo "$resume_json" | jq -r '.session.client_logout // false')
            quota_exceed=$(echo "$resume_json" | jq -r '.quota_exceed // false')
            existing_email=$(echo "$resume_json" | jq -r '.user.id.email // empty')

            if [[ $EMAIL_EXPLICIT -eq 0 && -n "$existing_email" ]]; then
                EMAIL="$existing_email"
            fi

            if [[ "$quota_exceed" == "true" ]]; then
                log_warn "Peplink reports quota exceeded for this session; attempting fresh login..."
            elif [[ "$client_logout" != "true" ]] && [[ $FORCE_LOGIN -eq 0 || "$AUTH_MODE" == "resume" ]]; then
                if perform_resume_login "$resume_json"; then
                    resumed=1
                    log_success "Resumed existing Peplink session!"
                else
                    log_warn "Session resume did not complete; falling back to fresh login..."
                fi
            fi
        fi
    fi

    # 3. Step 2: Fresh login if not resumed
    if [[ $resumed -eq 0 ]]; then
        local chosen_mode="$AUTH_MODE"
        if [[ "$chosen_mode" == "auto" || "$chosen_mode" == "resume" ]]; then
            if [[ -n "$AUTH_TOKEN" ]]; then
                chosen_mode="token"
            elif [[ ",${P_AVAILABLE_MODES}," == *",open,"* ]]; then
                chosen_mode="open"
            elif [[ ",${P_AVAILABLE_MODES}," == *",guest,"* && ",${P_AVAILABLE_MODES}," != *",email,"* ]]; then
                chosen_mode="guest"
            elif [[ "$P_SKIP_EMAIL" == "true" && $EMAIL_EXPLICIT -eq 0 ]]; then
                chosen_mode="email_skip"
            else
                chosen_mode="email"
            fi
        fi

        perform_fresh_login "$chosen_mode" || return 1
    fi

    # Persist portal metadata & cp_info cookie for future --check / --logout
    save_state

    # 4. Step 3: Verify Internet Connectivity
    log_info "Verifying internet connectivity..."
    sleep 1
    check_and_fix_dns

    local attempt
    for attempt in 1 2 3; do
        if test_internet; then
            log_success "============================================================="
            log_success "  PEPLINK LOGIN SUCCESSFUL! Internet access is now active.  "
            log_success "============================================================="
            show_peplink_status || true
            return 0
        fi
        sleep 1
    done

    log_error "Login sequence completed, but internet connectivity probe failed."
    log_warn "If this portal requires clicking an email verification link, check inbox for: $EMAIL"
    return 1
}

run_daemon() {
    log_info "Starting Peplink keep-alive daemon (checking every ${DAEMON_INTERVAL}s)..."
    while true; do
        detect_interface
        get_network_details
        if ! test_internet; then
            log_warn "[$(date '+%H:%M:%S')] Connectivity lost on $IFACE. Re-authenticating with Peplink..."
            FORCE_LOGIN=1
            perform_login || log_error "[$(date '+%H:%M:%S')] Re-authentication attempt failed; will retry in ${DAEMON_INTERVAL}s."
        fi
        sleep "$DAEMON_INTERVAL"
    done
}

# ==============================================================================
# MAIN EXECUTION
# ==============================================================================
for dep in curl jq python3 ip; do
    if ! command -v "$dep" &>/dev/null; then
        log_error "Required dependency '$dep' is missing. Please install it."
        exit 1
    fi
done

if [[ $TEST_ONLY -eq 1 ]]; then
    detect_interface
    get_network_details
    test_external_connectivity
    exit 0
fi

if [[ $DO_LOGOUT -eq 1 ]]; then
    logout_peplink
    exit 0
fi

if [[ $CHECK_ONLY -eq 1 ]]; then
    show_peplink_status || true
    test_external_connectivity
    exit 0
fi

if [[ $DAEMON_MODE -eq 1 ]]; then
    perform_login || true
    run_daemon
else
    perform_login
    test_external_connectivity
fi
