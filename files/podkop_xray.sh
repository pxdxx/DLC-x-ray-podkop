# podkop-xray: runs the links sing-box cannot handle through a local Xray.
# Sourced by /usr/bin/podkop. Every such link becomes
#   sing-box socks outbound -> 127.0.0.1:PORT -> Xray -> server
# podkop functions used here: url_get_*, get_outbound_tag_by_section,
# sing_box_cm_add_socks_outbound, log, config_get, config_get_bool.

PX_DIR="${PX_DIR:-/tmp/podkop-xray}"
PX_CONFIG="$PX_DIR/config.json"
PX_BIN="${PX_BIN:-/usr/bin/xray}"
PX_SERVICE="${PX_SERVICE:-/etc/init.d/podkop-xray}"
PX_BASE_PORT=10801
# Same mark as NFT_OUTBOUND_MARK (0x00200000): podkop's nft rules let it pass,
# without it traffic to a server inside a podkop subnet list would loop.
PX_MARK=2097152

px_json() {
    printf '"%s"' "$(printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')"
}

# "h2,http/1.1" -> "h2","http/1.1"
px_json_list() {
    local rest="$1," item out=""
    while [ -n "$rest" ]; do
        item="${rest%%,*}"
        rest="${rest#*,}"
        [ -n "$item" ] && out="$out${out:+,}$(px_json "$item")"
    done
    printf '%s' "$out"
}

# Links for Xray: VLESS over WebSocket (needs TLS fragmentation) and VLESS over
# gRPC with a custom path (sing-box can only request /name/Tun).
px_needs_xray() {
    local url="$1"
    [ "$(url_get_scheme "$url")" = "vless" ] || return 1

    case "$(url_get_query_param "$url" "type")" in
    ws) ;;
    grpc)
        case "$(url_get_query_param "$url" "serviceName")" in
        /*) ;;
        *) return 1 ;;
        esac
        ;;
    *) return 1 ;;
    esac

    if [ ! -x "$PX_BIN" ]; then
        log "xray is not installed, the link is left to sing-box" "warn"
        return 1
    fi
}

px_reset() {
    rm -rf "$PX_DIR"
    (umask 077 && mkdir -p "$PX_DIR")
}

# Xray streamSettings for a link
px_stream_settings() {
    local url="$1" host="$2"
    local type security sni fp alpn insecure value tls transport sockopt

    type=$(url_get_query_param "$url" "type")
    security=$(url_get_query_param "$url" "security")
    sni=$(url_get_query_param "$url" "sni")
    fp=$(url_get_query_param "$url" "fp")
    [ -n "$sni" ] || sni="$host"
    [ -n "$fp" ] || fp="chrome"

    case "$security" in
    tls)
        tls="\"tlsSettings\":{\"serverName\":$(px_json "$sni"),\"fingerprint\":$(px_json "$fp")"
        alpn=$(px_json_list "$(url_get_query_param "$url" "alpn")")
        [ -n "$alpn" ] && tls="$tls,\"alpn\":[$alpn]"
        insecure=$(url_get_query_param "$url" "allowInsecure")
        [ -n "$insecure" ] || insecure=$(url_get_query_param "$url" "insecure")
        [ "$insecure" = "1" ] && tls="$tls,\"allowInsecure\":true"
        tls="$tls},"
        ;;
    reality)
        tls="\"realitySettings\":{\"serverName\":$(px_json "$sni"),\"fingerprint\":$(px_json "$fp")"
        tls="$tls,\"publicKey\":$(px_json "$(url_get_query_param "$url" "pbk")")"
        tls="$tls,\"shortId\":$(px_json "$(url_get_query_param "$url" "sid")")},"
        ;;
    *)
        security="none"
        tls=""
        ;;
    esac

    if [ "$type" = "ws" ]; then
        value=$(url_get_query_param "$url" "host")
        [ -n "$value" ] || value="$sni"
        transport="\"wsSettings\":{\"headers\":{\"Host\":$(px_json "$value")}"
        value=$(url_get_query_param "$url" "path")
        transport="$transport,\"path\":$(px_json "${value:-/}")}"
    else
        transport="\"grpcSettings\":{\"serviceName\":$(px_json "$(url_get_query_param "$url" "serviceName")")"
        transport="$transport,\"authority\":$(px_json "$(url_get_query_param "$url" "authority")")"
        value="false"
        [ "$(url_get_query_param "$url" "mode")" = "multi" ] && value="true"
        transport="$transport,\"multiMode\":$value}"
    fi

    sockopt="\"sockopt\":{\"dialerProxy\":\"dialer\"}"
    printf '{"network":"%s","security":"%s",%s%s,%s}' "$type" "$security" "$tls" "$transport" "$sockopt"
}

# Registers a link in Xray and prints the sing-box config with a socks outbound.
# Called inside $(...), so the state is kept in files, not in variables.
px_add_outbound() {
    local config="$1" section="$2" url="$3"
    local host port uuid n local_port tag

    host=$(url_get_host "$url")
    port=$(url_get_port "$url")
    uuid=$(url_get_userinfo "$url")
    case "$port" in
    '' | *[!0-9]*) port=443 ;;
    esac

    [ -d "$PX_DIR" ] || px_reset
    n=1
    while [ -e "$PX_DIR/$n.out" ]; do n=$((n + 1)); done
    local_port=$((PX_BASE_PORT + n - 1))

    (
        umask 077
        printf '{"tag":"in-%s","listen":"127.0.0.1","port":%s,"protocol":"socks","settings":{"auth":"noauth","udp":true,"ip":"127.0.0.1"}}' \
            "$n" "$local_port" > "$PX_DIR/$n.in"
        printf '{"tag":"out-%s","protocol":"vless","settings":{"vnext":[{"address":%s,"port":%s,"users":[{"id":%s,"encryption":"none"}]}]},"streamSettings":%s}' \
            "$n" "$(px_json "$host")" "$port" "$(px_json "$uuid")" "$(px_stream_settings "$url" "$host")" > "$PX_DIR/$n.out"
        printf '{"type":"field","inboundTag":["in-%s"],"outboundTag":"out-%s"}' "$n" "$n" > "$PX_DIR/$n.rule"
        printf '%s %s %s\n' "$local_port" "$host" "$(url_get_query_param "$url" "type")" >> "$PX_DIR/ports"
    )

    tag=$(get_outbound_tag_by_section "$section")
    log "$tag goes through xray, local port $local_port"
    sing_box_cm_add_socks_outbound "$config" "$tag" "127.0.0.1" "$local_port" "5" "" "" "" ""
}

px_join() {
    local ext="$1" n=1 sep=""
    while [ -e "$PX_DIR/$n.$ext" ]; do
        printf '%s' "$sep"
        cat "$PX_DIR/$n.$ext"
        sep=","
        n=$((n + 1))
    done
}

px_write_config() {
    local dns="$1" fragment="$2" fragment_json=""
    [ "$fragment" = "1" ] &&
        fragment_json=',"fragment":{"packets":"tlshello","length":"50-100","interval":"10-20"}'

    (
        umask 077
        {
            printf '{"log":{"loglevel":"warning"},'
            # Server names are resolved by podkop's bootstrap DNS, not by sing-box
            printf '"dns":{"tag":"dns-in","queryStrategy":"UseIPv4","servers":[%s]},' "$(px_json "$dns")"
            printf '"inbounds":[%s],' "$(px_join in)"
            # The first outbound is the default one: anything unmatched is dropped
            printf '"outbounds":[{"tag":"block","protocol":"blackhole"},'
            printf '{"tag":"dialer","protocol":"freedom","settings":{"domainStrategy":"UseIPv4"%s},"streamSettings":{"sockopt":{"mark":%s,"tcpNoDelay":true}}},' \
                "$fragment_json" "$PX_MARK"
            printf '{"tag":"dns-out","protocol":"freedom","streamSettings":{"sockopt":{"mark":%s}}},' "$PX_MARK"
            printf '%s],' "$(px_join out)"
            printf '"routing":{"domainStrategy":"AsIs","rules":[{"type":"field","inboundTag":["dns-in"],"outboundTag":"dns-out"},%s]}}\n' \
                "$(px_join rule)"
        } > "$PX_CONFIG"
    )
}

# An Xray problem must not stop podkop: servers sing-box handles keep working.
px_start() {
    local dns fragment
    [ -e "$PX_DIR/1.out" ] || return 0

    config_get dns "settings" "bootstrap_dns_server" "77.88.8.8"
    config_get_bool fragment "settings" "xray_fragment" 1
    px_write_config "$dns" "$fragment"

    if ! "$PX_BIN" run -test -c "$PX_CONFIG" > "$PX_DIR/check.log" 2>&1; then
        log "xray configuration is invalid, see $PX_DIR/check.log" "error"
        return 0
    fi
    log "Start xray"
    "$PX_SERVICE" start
}

# For the dashboard: 1 running, 0 stopped, -1 not needed (no links for xray)
px_status() {
    if [ ! -e "$PX_DIR/1.out" ]; then
        echo -1
    elif pgrep -f "$PX_CONFIG" > /dev/null; then
        echo 1
    else
        echo 0
    fi
}

px_stop() {
    # procd complains on stderr when the service was not running
    [ -x "$PX_SERVICE" ] && "$PX_SERVICE" stop 2> /dev/null
    return 0
}
