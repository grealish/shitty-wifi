#!/usr/bin/env bash
#
# captive_login.sh - Seamless Captive Portal Login for Mikrotik / HMobile Hotspots
# (Iberostar / Playa Hotels & Resorts Mikrotik 1100 Hotspot System)
#
# Automatically detects wireless interface, MAC, IP, gateway, and portal endpoints,
# handles the two-step HMobile PMS guest authentication (Surname + Room number + T&C),
# and directly authenticates against the Mikrotik NAS router.

set -euo pipefail

# Default configuration (can be overridden via CLI flags or ENV)
DEFAULT_SURNAME="${HOTEL_SURNAME:-MURPHY}"
DEFAULT_ROOM="${HOTEL_ROOM:-1000}"
DEFAULT_INTERFACE="${HOTEL_INTERFACE:-}"

SURNAME="$DEFAULT_SURNAME"
ROOM="$DEFAULT_ROOM"
IFACE="$DEFAULT_INTERFACE"
FORCE_LOGIN=0
CHECK_ONLY=0
TEST_ONLY=0
DO_LOGOUT=0
DAEMON_MODE=0
DAEMON_INTERVAL=60

CMS_API_HOST="wifi-america.hmobile.es:3043"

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
Usage: $(basename "$0") [OPTIONS]

Seamless captive portal login for Mikrotik / HMobile hotel WiFi.

Options:
  -s, --surname <NAME>      Guest surname / key (default: "$DEFAULT_SURNAME")
  -r, --room <NUMBER>       Guest room number / ticket (default: "$DEFAULT_ROOM")
  -i, --interface <IFACE>   Network interface to use (auto-detected if omitted)
  -c, --check               Check connection and login status only
  -t, --test                Test external connectivity (ping 8.8.8.8 and ifconfig.co IP)
  -l, --logout              Log out from the Mikrotik hotspot session
  -f, --force               Force re-authentication even if already connected
  -d, --daemon [SECS]       Run in keep-alive daemon mode (check every N sec, default: 60)
  -h, --help                Show this help message and exit

Environment variables:
  HOTEL_SURNAME             Default surname to use
  HOTEL_ROOM                Default room number to use
  HOTEL_INTERFACE           Default interface to use

Examples:
  $(basename "$0")
  $(basename "$0") -s GREALISH -r 1726
  $(basename "$0") --check
  $(basename "$0") --test
  $(basename "$0") --daemon 30
EOF
}

# Parse CLI arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        -s|--surname)
            SURNAME="$2"; shift 2 ;;
        -r|--room)
            ROOM="$2"; shift 2 ;;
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
        *)
            log_error "Unknown option: $1"
            show_help; exit 1 ;;
    esac
done

# URL encode helper using python3
urlencode() {
    python3 -c "import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1]))" "$1"
}

# Auto-detect wireless interface if not specified
detect_interface() {
    if [[ -n "$IFACE" ]]; then
        if ! ip link show "$IFACE" &>/dev/null; then
            log_error "Specified interface '$IFACE' does not exist."
            exit 1
        fi
        return 0
    fi

    # 1. Try finding a wireless interface with an active IPv4 address
    for dev in $(ip -o link show | awk -F': ' '{print $2}' | grep -E '^wl'); do
        if ip -4 addr show dev "$dev" | grep -q 'inet '; then
            IFACE="$dev"
            return 0
        fi
    done

    # 2. Try any interface starting with wl
    IFACE=$(ip -o link show | awk -F': ' '{print $2}' | grep -E '^wl' | head -n1 || true)

    if [[ -z "$IFACE" ]]; then
        # 3. Fallback: default route interface
        IFACE=$(ip route show default | awk '/default/ {print $5}' | head -n1 || true)
    fi

    if [[ -z "$IFACE" ]]; then
        log_error "Could not detect active wireless interface. Specify manually with -i <interface>."
        exit 1
    fi
}

# Retrieve network details for the chosen interface
get_network_details() {
    CLIENT_IP=$(ip -4 addr show dev "$IFACE" | grep -oP 'inet \K[0-9.]+' | head -n1 || true)
    if [[ -z "$CLIENT_IP" ]]; then
        log_error "Interface '$IFACE' does not have an IPv4 address assigned."
        exit 1
    fi

    if [[ -f "/sys/class/net/$IFACE/address" ]]; then
        MAC=$(cat "/sys/class/net/$IFACE/address" | tr '[:lower:]' '[:upper:]')
    else
        MAC=$(ip link show "$IFACE" | awk '/ether/ {print $2}' | tr '[:lower:]' '[:upper:]')
    fi

    GATEWAY=$(ip route show dev "$IFACE" | grep -oP 'default via \K[0-9.]+' | head -n1 || true)
    if [[ -z "$GATEWAY" ]]; then
        # Try routing table fallback
        GATEWAY=$(ip route show | grep "dev $IFACE" | grep -oP 'via \K[0-9.]+' | head -n1 || true)
    fi
    if [[ -z "$GATEWAY" ]]; then
        GATEWAY="10.12.0.1"
    fi
}

# Resolve portal hostname using gateway DNS or internal fallback
resolve_portal_host() {
    local host="$1"
    local resolved=""
    if command -v dig &>/dev/null; then
        resolved=$(dig +short @"$GATEWAY" "$host" 2>/dev/null | grep -E '^[0-9.]+$' | tail -n1 || true)
    fi
    if [[ -z "$resolved" ]]; then
        # Common Mikrotik portal naming pattern fallback
        case "$host" in
            *portaltres*)  resolved="3.3.3.3" ;;
            *portalcuatro*) resolved="3.3.3.4" ;;
            *portalcinco*)  resolved="3.3.3.5" ;;
            *portalseis*)   resolved="3.3.3.6" ;;
            *portalsiete*)  resolved="3.3.3.7" ;;
            *)             resolved="$GATEWAY" ;;
        esac
    fi
    echo "$resolved"
}

# Test if internet is currently working on this interface
test_internet() {
    # Test 1: HTTP 204 connectivity check probe
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" --interface "$IFACE" --connect-timeout 3 "http://connectivity-check.ubuntu.com/" 2>/dev/null || true)
    if [[ "$http_code" == "204" ]]; then
        return 0
    fi

    # Test 2: Ping 8.8.8.8
    if ping -c 1 -W 2 -I "$IFACE" 8.8.8.8 &>/dev/null; then
        return 0
    fi

    return 1
}

# Detailed external connectivity verification (ICMP ping & public IP via ifconfig.co)
test_external_connectivity() {
    echo ""
    log_info "Verifying external connectivity via interface ${BOLD}$IFACE${NC}..."

    # 1. ICMP Ping test to outside internet (8.8.8.8)
    echo -e "\n  ${BOLD}[1/2] ICMP Ping Test to Outside Internet (8.8.8.8)${NC}"
    local ping_output
    if ping_output=$(ping -c 3 -W 2 -I "$IFACE" 8.8.8.8 2>&1); then
        local stats
        stats=$(echo "$ping_output" | grep -A2 "statistics" | tail -n2)
        local loss
        loss=$(echo "$stats" | grep -oP '\d+(?=% packet loss)' || true)
        local rtt
        rtt=$(echo "$stats" | grep -oP 'rtt min/avg/max/mdev = \K[0-9./]+' || echo "$stats" | grep -oP 'round-trip min/avg/max = \K[0-9./]+' || true)
        local avg_rtt=""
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

    # 2. External Public IP check via ifconfig.co/json
    echo -e "\n  ${BOLD}[2/2] External Public IP Verification (curl ifconfig.co/json)${NC}"
    local ifconfig_raw
    ifconfig_raw=$(curl -s --interface "$IFACE" --connect-timeout 6 "https://ifconfig.co/json" 2>/dev/null || true)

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
        plain_ip=$(curl -s --interface "$IFACE" --connect-timeout 5 "https://ifconfig.co" 2>/dev/null | tr -d '\r\n' || true)
        [[ -z "$plain_ip" ]] && plain_ip=$(curl -s --interface "$IFACE" --connect-timeout 5 "https://ifconfig.me" 2>/dev/null | tr -d '\r\n' || true)

        if [[ -n "$plain_ip" && "$plain_ip" =~ ^[0-9.]+$ ]]; then
            log_success "WiFi External Public IP: ${BOLD}$plain_ip${NC}"
        else
            log_error "Failed to retrieve external public IP via $IFACE."
        fi
    fi
    echo ""
}

# Query Mikrotik Hotspot status page
show_hotspot_status() {
    detect_interface
    get_network_details

    # Discover portal host from gateway
    local probe_headers
    probe_headers=$(curl -s -i --interface "$IFACE" --connect-timeout 3 "http://$GATEWAY/" 2>/dev/null || true)
    local portal_url
    portal_url=$(echo "$probe_headers" | grep -i "^location:" | awk '{print $2}' | tr -d '\r\n' || true)

    local portal_host=""
    if [[ -n "$portal_url" ]]; then
        portal_host=$(echo "$portal_url" | awk -F[/:] '{print $4}')
    fi
    [[ -z "$portal_host" ]] && portal_host="portaltres.ib.playa.com"

    local portal_ip
    portal_ip=$(resolve_portal_host "$portal_host")

    log_info "Interface: $IFACE | IP: $CLIENT_IP | MAC: $MAC"
    log_info "Gateway:   $GATEWAY | Portal: $portal_host ($portal_ip)"

    local status_html
    status_html=$(curl -s --interface "$IFACE" --connect-timeout 3 --resolve "$portal_host:80:$portal_ip" "http://$portal_host/status" 2>/dev/null || true)

    if echo "$status_html" | grep -q "Welcome"; then
        local user_line
        user_line=$(echo "$status_html" | grep -oP 'Welcome \K[^!<]+' | head -n1 || true)
        local time_left
        time_left=$(echo "$status_html" | grep -A1 'connected / left' | grep -oP '<td>\K[^<]+' | head -n1 || true)
        local bytes_io
        bytes_io=$(echo "$status_html" | grep -A1 'bytes up/down' | grep -oP '<td>\K[^<]+' | head -n1 || true)

        log_success "Authenticated on Mikrotik HotSpot!"
        echo -e "  ${BOLD}User:${NC}       ${user_line:-Unknown}"
        echo -e "  ${BOLD}Session:${NC}    ${time_left:-Active}"
        echo -e "  ${BOLD}Data I/O:${NC}   ${bytes_io:-N/A}"
    fi

    if test_internet; then
        log_success "Internet connectivity: ONLINE (Verified)"
        test_external_connectivity
        return 0
    else
        log_warn "Hotspot status: NOT LOGGED IN / Captive portal active."
        return 1
    fi
}

# Log out from Mikrotik Hotspot
logout_hotspot() {
    detect_interface
    get_network_details

    local probe_headers
    probe_headers=$(curl -s -i --interface "$IFACE" --connect-timeout 3 "http://$GATEWAY/" 2>/dev/null || true)
    local portal_url
    portal_url=$(echo "$probe_headers" | grep -i "^location:" | awk '{print $2}' | tr -d '\r\n' || true)

    local portal_host=""
    if [[ -n "$portal_url" ]]; then
        portal_host=$(echo "$portal_url" | awk -F[/:] '{print $4}')
    fi
    [[ -z "$portal_host" ]] && portal_host="portaltres.ib.playa.com"

    local portal_ip
    portal_ip=$(resolve_portal_host "$portal_host")

    log_info "Logging out from http://$portal_host/logout on interface $IFACE..."
    curl -s -i --interface "$IFACE" --connect-timeout 4 --resolve "$portal_host:80:$portal_ip" "http://$portal_host/logout" >/dev/null 2>&1 || true
    log_success "Logged out successfully."
}

# Perform the full captive portal login workflow
perform_login() {
    detect_interface
    get_network_details

    log_info "Network Interface: ${BOLD}$IFACE${NC}"
    log_info "Assigned IPv4:     ${BOLD}$CLIENT_IP${NC}"
    log_info "Hardware MAC:      ${BOLD}$MAC${NC}"
    log_info "Default Gateway:   ${BOLD}$GATEWAY${NC}"
    log_info "Guest Surname:     ${BOLD}$SURNAME${NC}"
    log_info "Room Number:       ${BOLD}$ROOM${NC}"

    # Check if already connected unless force flag is given
    if [[ $FORCE_LOGIN -eq 0 ]] && test_internet; then
        log_success "Internet is already connected and active on $IFACE!"
        show_hotspot_status || true
        return 0
    fi

    # 1. Discover Captive Portal endpoints by hitting the gateway IP directly (avoids DNS timeouts)
    log_info "Detecting captive portal redirect from Mikrotik gateway..."
    local probe_headers
    probe_headers=$(curl -s -i --interface "$IFACE" --connect-timeout 4 "http://$GATEWAY/" 2>/dev/null || true)

    local portal_url
    portal_url=$(echo "$probe_headers" | grep -i "^location:" | awk '{print $2}' | tr -d '\r\n' || true)

    local portal_host=""
    if [[ -n "$portal_url" ]]; then
        portal_host=$(echo "$portal_url" | awk -F[/:] '{print $4}')
    fi
    if [[ -z "$portal_host" ]]; then
        portal_host="portaltres.ib.playa.com"
        log_warn "No redirect detected; falling back to default portal host: $portal_host"
    else
        log_info "Discovered Mikrotik portal host: ${BOLD}$portal_host${NC}"
    fi

    local portal_ip
    portal_ip=$(resolve_portal_host "$portal_host")
    log_info "Resolved portal host $portal_host -> $portal_ip"

    # 2. Query Mikrotik login page to retrieve CMS parameters
    log_info "Fetching hotspot parameters from http://$portal_host/login..."
    local login_page_html
    login_page_html=$(curl -s -i --interface "$IFACE" --connect-timeout 4 --resolve "$portal_host:80:$portal_ip" "http://$portal_host/login" 2>/dev/null || true)

    local cms_url
    cms_url=$(echo "$login_page_html" | grep -oP 'https://wifi-america\.hmobile\.es:8443/cms[^\"]+' | head -n1 || true)

    local cms_hotel_id="12"
    local nasid="paraiso-mikrotik-1100-1"
    local loginlink="http://$portal_host/login"
    local link_login_only="http://$portal_host/login"
    local link_logout="http://$portal_host/logout"

    if [[ -n "$cms_url" ]]; then
        cms_hotel_id=$(echo "$cms_url" | grep -oP 'cms_hotel_id=\K[^&]+' || echo "12")
        nasid=$(echo "$cms_url" | grep -oP 'nasid=\K[^&]+' || echo "paraiso-mikrotik-1100-1")
        local parsed_ll
        parsed_ll=$(echo "$cms_url" | grep -oP 'loginlink=\K[^&]+' || true)
        [[ -n "$parsed_ll" ]] && loginlink="$parsed_ll"
        local parsed_llo
        parsed_llo=$(echo "$cms_url" | grep -oP 'link_login_only=\K[^&]+' || true)
        [[ -n "$parsed_llo" ]] && link_login_only="$parsed_llo"
        local parsed_lo
        parsed_lo=$(echo "$cms_url" | grep -oP 'link_logout=\K[^&]+' || true)
        [[ -n "$parsed_lo" ]] && link_logout="$parsed_lo"
    fi

    log_info "CMS Hotel ID: $cms_hotel_id | NAS ID: $nasid"
    log_info "Mikrotik Login Target: $link_login_only"

    # 3. Step 1: Submit Guest Details to Hotel CMS API (login_frontend/login)
    log_info "Step 1: Submitting PMS credentials ($SURNAME, Room $ROOM) to HMobile CMS..."
    local step1_qs="callback=cb&utf8=%E2%9C%93&client-ip=${CLIENT_IP}&cms_hotel_id=${cms_hotel_id}&controller=cms&link_login_only=$(urlencode "$link_login_only")&link_logout=$(urlencode "$link_logout")&loginby=&loginlink=$(urlencode "$loginlink")&mac=$(urlencode "$MAC")&nasid=$(urlencode "$nasid")&orig=&guest_lastname=$(urlencode "$SURNAME")&guest_room_number=$(urlencode "$ROOM")&wrls_accept_use_terms=1&wrls_accept_commercial_terms=1"

    local step1_raw
    step1_raw=$(curl -s -k "https://${CMS_API_HOST}/login_frontend/login?${step1_qs}")

    # Strip JSONP cb(...) wrapper
    local step1_json
    step1_json=$(echo "$step1_raw" | sed -E 's/^[^(]*\((.*)\);?$/\1/')

    local step1_result
    step1_result=$(echo "$step1_json" | jq -r '.result // empty' 2>/dev/null || true)

    if [[ -z "$step1_result" ]]; then
        log_error "Empty or invalid response from CMS login endpoint."
        log_error "Raw response: $step1_raw"
        return 1
    fi

    local guest_token
    guest_token=$(echo "$step1_json" | jq -r '.guest_token // empty' 2>/dev/null || true)
    if [[ -z "$guest_token" || "$guest_token" == "null" ]]; then
        local redir_url
        redir_url=$(echo "$step1_json" | jq -r '.browser_redirect_url // empty' 2>/dev/null || true)
        guest_token=$(echo "$redir_url" | grep -oP 'guest_token=\K[^&]+' || true)
    fi

    log_info "CMS Step 1 Result: ${BOLD}$step1_result${NC} (Guest Token: ${guest_token:-N/A})"

    # 4. Step 2: Activate NAS Connection to receive RADIUS credentials
    local nas_user=""
    local nas_pass=""

    if [[ "$step1_result" == "ok" && -n "$(echo "$step1_json" | jq -r '.user // empty')" ]]; then
        nas_user=$(echo "$step1_json" | jq -r '.user')
        nas_pass=$(echo "$step1_json" | jq -r '.passwd')
    else
        log_info "Step 2: Activating NAS connection for token $guest_token..."
        local step2_qs="callback=cb&action=hotspot_login_ok&authenticated=1&client-ip=${CLIENT_IP}&cms_hotel_id=${cms_hotel_id}&controller=cms&guest_lastname=$(urlencode "$SURNAME")&guest_room_number=$(urlencode "$ROOM")&guest_token=$(urlencode "$guest_token")&link_login_only=$(urlencode "$link_login_only")&link_logout=$(urlencode "$link_logout")&loginby=&loginlink=$(urlencode "$loginlink")&mac=$(urlencode "$MAC")&nasid=$(urlencode "$nasid")&orig=&utf8=%E2%9C%93&wrdelay=false&wrls_accept_commercial_terms=1&wrls_accept_use_terms=1"

        local step2_raw
        step2_raw=$(curl -s -k "https://${CMS_API_HOST}/login_frontend/activate_nas_connection?${step2_qs}")
        local step2_json
        step2_json=$(echo "$step2_raw" | sed -E 's/^[^(]*\((.*)\);?$/\1/')

        local step2_result
        step2_result=$(echo "$step2_json" | jq -r '.result // empty' 2>/dev/null || true)

        if [[ "$step2_result" != "ok" ]]; then
            log_error "NAS activation failed. Result: $step2_result"
            log_error "Details: $(echo "$step2_json" | jq -c '.errors // .' 2>/dev/null || echo "$step2_raw")"
            return 1
        fi

        nas_user=$(echo "$step2_json" | jq -r '.user // empty')
        nas_pass=$(echo "$step2_json" | jq -r '.passwd // empty')
        local pms_id
        pms_id=$(echo "$step2_json" | jq -r '.pms_user_id // empty')
        log_info "PMS Account: ${BOLD}${pms_id:-Verified}${NC}"
    fi

    if [[ -z "$nas_user" || -z "$nas_pass" ]]; then
        log_error "Failed to obtain RADIUS credentials from CMS API."
        return 1
    fi

    log_success "Obtained HotSpot Credentials -> User: ${BOLD}$nas_user${NC} | Password: ${BOLD}******${NC}"

    # 5. Step 3: Directly Authenticate against Mikrotik RouterOS HotSpot
    log_info "Step 3: Authenticating with Mikrotik HotSpot ($link_login_only)..."
    local mikrotik_resp
    mikrotik_resp=$(curl -s -i --interface "$IFACE" --connect-timeout 6 --resolve "$portal_host:80:$portal_ip" "${link_login_only}?username=${nas_user}&password=${nas_pass}" 2>/dev/null || true)

    local callback_url
    callback_url=$(echo "$mikrotik_resp" | grep -i "^location:" | awk '{print $2}' | tr -d '\r\n' || true)

    # 6. Step 4: Finalize Callback (if returned by Mikrotik)
    if [[ -n "$callback_url" ]]; then
        log_info "Step 4: Confirming session callback with CMS..."
        curl -s -k "$callback_url" >/dev/null 2>&1 || true
    fi

    # 7. Verification
    log_info "Verifying internet connectivity..."
    sleep 1

    if test_internet; then
        log_success "=========================================================="
        log_success "  LOGIN SUCCESSFUL! Internet access is now active."
        log_success "=========================================================="
        show_hotspot_status || true
        return 0
    else
        log_error "Login sequence completed but internet probe failed."
        return 1
    fi
}

# Run in keep-alive daemon mode
run_daemon() {
    log_info "Starting daemon mode (checking every ${DAEMON_INTERVAL}s)..."
    while true; do
        if ! test_internet; then
            log_warn "Internet check failed. Attempting automatic captive portal login..."
            perform_login || log_error "Login attempt failed. Retrying in ${DAEMON_INTERVAL}s..."
        fi
        sleep "$DAEMON_INTERVAL"
    done
}

# Main execution dispatch
if [[ $TEST_ONLY -eq 1 ]]; then
    detect_interface
    get_network_details
    test_external_connectivity
    exit 0
elif [[ $CHECK_ONLY -eq 1 ]]; then
    show_hotspot_status
    exit $?
elif [[ $DO_LOGOUT -eq 1 ]]; then
    logout_hotspot
    exit 0
elif [[ $DAEMON_MODE -eq 1 ]]; then
    perform_login || true
    run_daemon
else
    perform_login
fi
