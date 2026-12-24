#!/bin/sh
# Network-namespace lab for the WebRTC leak protection (awg_webrtc, 1.5.31): the REAL functions of
# addon/amneziawg.sh build the rules, real packets go through them, and the server on the other
# side says which address each packet came from.
#
# Manual, root-only, Linux (not part of CI):   sudo sh tests/lab/webrtc-netns.sh
#   MODES="vpn" LAYOUTS="device" KINDS="u32" ...   run a part of it
#   TEST_SHELL="busybox ash" ...                   the shell that runs the addon's functions
# Needs iproute2 (netns, veth), python3 and iptables/ip6tables (legacy preferred, as on the routers)
# with the conntrack, u32, string, multiport and addrtype matches. No browser and no ipset: the
# Geo list and the policy's exceptions are one address each, so "-m set --match-set" is "-d" here.
#
#   C (LAN) ---- br0 R wan --------------------- S (Internet)
#   L (LAN 2) -- br1 R awg0 ==== V (VPN) ------- S
#
#   the router's WAN address 203.0.113.2 ("isp"), the VPN server's 198.51.100.7 ("vpn")
#   192.0.2.10 STUN/TURN, 192.0.2.20 a peer, 192.0.2.80 on the Geo list, 192.0.2.90 an exception
#   192.168.50.10 the Geo device, .11 a "direct" one, .12 "all traffic", .13 not in the device list,
#   192.168.60.10 neither, on another LAN segment (a guest network, say)
#   V stands in for a client of a VPN server on the router as well, over IPv6: 2001:db8:8::10
#
# LAYOUTS: device  = .10 has a Geo policy (listed -> VPN), the default policy is "direct"
#          default = the default policy is Geo (listed -> VPN)
#          exclude = the default policy is Geo (everything but the list -> VPN)
# Everything lives in throwaway namespaces that are deleted on exit.
# Measured 2026-12-23 on kernel 6.6 (the matches read the same in the 2.6.36, 4.1 and 4.19 sources
# the routers run): every combination below behaves as in the table of expect().
set -u
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
SRC=${TEST_SOURCE:-"$HERE/../../addon/amneziawg.sh"}
TEST_SHELL=${TEST_SHELL:-sh}
MODES=${MODES:-"off vpn block"}
LAYOUTS=${LAYOUTS:-"device default exclude"}
KINDS=${KINDS:-"u32 string"}
have(){ command -v "$1" >/dev/null 2>&1; }
for t in ip python3; do have "$t" || { echo "MISSING TOOL: $t"; exit 2; }; done
if have iptables-legacy && have ip6tables-legacy; then IPT=iptables-legacy; IP6T=ip6tables-legacy; else IPT=iptables; IP6T=ip6tables; fi
for t in "$IPT" "$IP6T"; do have "$t" || { echo "MISSING TOOL: $t"; exit 2; }; done
modprobe -a xt_u32 xt_string ts_bm iptable_mangle iptable_nat iptable_filter ip6table_filter ip6table_mangle 2>/dev/null
W=$(mktemp -d) || exit 3
pids=""
# Interrupted: the combinations still running get to delete their namespaces first.
trap 'trap "" HUP INT TERM; [ -z "$pids" ] || { kill $pids 2>/dev/null; wait; }; rm -rf "$W"' EXIT
trap 'exit 1' HUP INT TERM

# --- the addon's functions, and the few things around them that a router would provide -----------
for f in webrtc_mode tun_ip4 ipt_wait webrtc_stun_match webrtc_probe webrtc_fail _rtc_add _rtc_refused \
         webrtc_chain_build webrtc_gap webrtc_jump webrtc_live_mode webrtc_chain_drop \
         webrtc_v6_sync webrtc_v6_drop ipt_drain _xray_prio_geo blk_prio_rules setup_xray_priority \
         cleanup_xray_priority emit_geo_rules; do
    sed -n "/^$f(){/,/^}/p" "$SRC" > "$W/one"
    [ -s "$W/one" ] || { echo "function $f not found in $SRC" >&2; exit 3; }
    cat "$W/one"
done | sed 's#"/usr/sbin/$_tool" "/sbin/$_tool"##g' > "$W/lib.sh"      # one program in this lab
grep -q '^emit_geo_rules(){' "$W/lib.sh" || exit 3      # the last one: the loop ran to its end
cat > "$W/router.sh" <<'EOF'
# Runs inside the router's namespace: what setup_firewall does for these policies.
# $1 = off | vpn | block, $2 = layout, $3 = u32 | string (string: this router has no u32),
# $4 = xray (an Xray takes all traffic) or nothing
. "$W/lib.sh"
SETTING=$1; LAYOUT=$2; KIND=$3; XRAY=$4
IFACE=awg0; AWG_CHAIN=AWG; AWG_PRIO_CHAIN=AWG_PRIO; RTC_CHAIN=AWG_RTC; FWMARK=0x100; RT_TABLE=300
RTC_STATE="$D/rtc_state"; CLIENTS_FILE="$D/clients.list"; BLK_ON=/nonexistent/blk
case "$LAYOUT" in device) DEFPOL=direct ;; *) DEFPOL=vpn_geo ;; esac
xt(){      # $1 = program; the sets G (the list) and X (the exceptions) become their only address
    _p=$1; shift; _o=""
    while [ $# -gt 0 ]; do
        case "${1:-} ${2:-} ${3:-} ${4:-} ${5:-}" in
            '-m set --match-set G dst') _o="$_o -d 192.0.2.80"; shift 5; continue ;;
            '-m set --match-set X dst') _o="$_o -d 192.0.2.90"; shift 5; continue ;;
            '-m set ! --match-set X') _o="$_o ! -d 192.0.2.90"; shift 6; continue ;;
            '-m u32 '*) [ "$KIND" = u32 ] || { echo "Couldn't load match \`u32'" >&2; return 2; } ;;
        esac
        _o="$_o $1"; shift
    done
    set -f; "$_p" $_o; _rc=$?; set +f
    return $_rc
}
iptables(){ xt "$IPT" "$@"; }
ip6tables(){ xt "$IP6T" "$@"; }
get_setting(){ case "$1" in awg_webrtc) echo "$SETTING" ;; awg_default_policy) echo "$DEFPOL" ;; esac; }
geo_ipset(){ echo G; }; geo_exc_ipset(){ echo X; }; geo_set_ours(){ :; }; ipset(){ :; }
geo_mode(){ [ "$LAYOUT" = exclude ] && echo direct || echo vpn; }
geo_policy_of_ref(){ echo 1; }; get_lan_net(){ echo 192.168.50.0/24; }; get_endpoint(){ :; }
xray_redirect_active(){ [ "$XRAY" = xray ]; }
log_msg(){ echo "$*" >> "$D/journal"; }
printf '%s\n' '192.168.50.11,tv,direct,' '192.168.50.77/33,typo,direct,' '192.168.50.12,ps5,vpn_all,' > "$CLIENTS_FILE"
[ "$LAYOUT" = device ] && echo '192.168.50.10,laptop,vpn_geo,' >> "$CLIENTS_FILE"

webrtc_chain_build "$DEFPOL"
iptables -t mangle -N AWG 2>/dev/null || iptables -t mangle -F AWG
iptables -t mangle -A AWG -m addrtype --dst-type LOCAL -j RETURN
iptables -t mangle -A AWG -d 192.168.50.0/24 -j RETURN
iptables -t mangle -A AWG -p udp -m multiport --dports 67,68,123 -j RETURN
iptables -t mangle -A AWG -d 224.0.0.0/4 -j RETURN
if [ "$LAYOUT" = device ]; then emit_geo_rules 1 -s 192.168.50.10; else emit_geo_rules 1; fi
iptables -t mangle -C PREROUTING -j AWG 2>/dev/null || iptables -t mangle -A PREROUTING -j AWG
setup_xray_priority
[ -n "$AWG_RTC_MODE" ] || webrtc_chain_drop
webrtc_v6_sync
EOF

# --- one combination -----------------------------------------------------------------------------
# The expected result of a check. $1 = its name; MODE and LAYOUT from the caller.
expect(){
    case "$LAYOUT" in exclude) _rest=vpn; _list=isp; _exc=vpn ;; *) _rest=isp; _list=vpn; _exc=isp ;; esac
    case "$MODE" in off) _stun=$_rest; _listed=$_list ;; vpn) _stun=vpn; _listed=$_list ;; block) _stun=none; _listed=none ;; esac
    case "$1" in
        stun-*|relayed-call|other-flow-of-that-socket|other-software-stun|tailnode-*username-stun|tcp-3478|tcp-5349) echo $_stun ;;
        plain-udp|flow-opened-by-*|tailscale-stun|syncthing-stun|tcp-443) echo $_rest ;;
        listed-stun) echo $_listed ;;
        listed-data) echo $_list ;;
        excepted-stun) echo $_exc ;;
        # An exclude-mode policy sends private addresses into the tunnel too: not this option's doing.
        second-lan-stun) [ "$LAYOUT" = exclude ] && echo none || echo own ;;
        cgnat-stun) [ "$LAYOUT" = exclude ] && echo none || echo isp ;;
        direct-device-stun) echo isp ;;
        vpn-all-device-stun) echo vpn ;;
        unlisted-device-stun|guest-network-call) [ "$LAYOUT" = device ] && echo isp || echo $_stun ;;
        v6-stun|v6-stun-443|v6-tcp-3478|v6-tailnode-username-stun|v6-vpn-client-stun) [ "$MODE" = off ] && echo own || echo none ;;
        v6-*) echo own ;;
        # Likewise the answers of a server in the LAN: such a policy tunnels them with the rest.
        forwarded-stun-server) [ "$LAYOUT" = exclude ] && echo silent || echo answers ;;
        *) echo '?' ;;
    esac
}
# The same next to an Xray that takes all the UDP it gets to see.
expect_xray(){
    case "$1:$MODE:$LAYOUT" in
        call:vpn:exclude) echo 'none, taken by Xray' ;;      # such a policy is left to Xray as a whole
        call:vpn:*) echo vpn ;;
        call:block:*|v6-stun:vpn:*|v6-stun:block:*) echo none ;;
        *) echo 'none, taken by Xray' ;;
    esac
}
combo(){   # $1 = mode, $2 = layout, $3 = kind, $4 = namespace prefix
    MODE=$1; LAYOUT=$2; KIND=$3; P=$4; D="$W/$P"; export W D IPT IP6T; mkdir -p "$D"
    export XTABLES_LOCKFILE="$D/xtables.lock"      # or the combinations wait for one another
    C="${P}c"; L="${P}l"; R="${P}r"; V="${P}v"; S="${P}s"
    for n in $C $L $R $V $S; do ip netns add $n && ip -n $n link set lo up || return 3; done
    link(){ ip link add "$2" netns "$1" type veth peer name "$4" netns "$3"; }
    link $C lan0 $R br0; link $L lan0 $R br1; link $R wan $S isp; link $R awg0 $V tun; link $V out $S dc
    adr(){ _n=$1; _i=$2; shift 2; for _a in "$@"; do case "$_a" in *:*) ip -n $_n addr add $_a dev $_i nodad ;; *) ip -n $_n addr add $_a dev $_i ;; esac; done; ip -n $_n link set $_i up; }
    adr $C lan0 192.168.50.10/24 192.168.50.11/24 192.168.50.12/24 192.168.50.13/24 2001:db8:50::10/64
    adr $L lan0 192.168.60.10/24 2001:db8:60::10/64
    adr $R br0 192.168.50.1/24 2001:db8:50::1/64; adr $R br1 192.168.60.1/24 2001:db8:60::1/64
    adr $R wan 203.0.113.2/24 2001:db8:1::2/64;   adr $R awg0 10.8.0.2/24 2001:db8:8::1/64
    adr $V tun 10.8.0.1/24 2001:db8:8::10/64;      adr $V out 198.51.100.7/24
    adr $S isp 203.0.113.1/24 2001:db8:1::1/64;   adr $S dc 198.51.100.1/24
    adr $S lo 192.0.2.10/32 192.0.2.20/32 192.0.2.80/32 192.0.2.90/32 100.64.0.9/32 2001:db8:2::10/128
    for n in $R $V $S; do ip netns exec $n sh -c 'echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/ipv6/conf/all/forwarding; for f in /proc/sys/net/ipv4/conf/*/rp_filter; do echo 0 > $f; done'; done
    ip -n $C route add default via 192.168.50.1;  ip -n $C -6 route add default via 2001:db8:50::1
    ip -n $L route add default via 192.168.60.1;  ip -n $L -6 route add default via 2001:db8:60::1
    ip -n $R route add default via 203.0.113.1;   ip -n $R -6 route add default via 2001:db8:1::1
    ip -n $V route add default via 198.51.100.1;  ip -n $S -6 route add 2001:db8:50::/64 via 2001:db8:1::2
    ip -n $V -6 route add default via 2001:db8:8::1; ip -n $S -6 route add 2001:db8:8::/64 via 2001:db8:1::2
    # the router, as the addon and the firmware set it up
    ip -n $R route add 0.0.0.0/1 via 10.8.0.1 table 300; ip -n $R route add 128.0.0.0/1 via 10.8.0.1 table 300
    ip -n $R rule add from 192.168.50.11 lookup main prio 97; ip -n $R rule add fwmark 0x100 lookup 300 prio 98
    ip -n $R rule add from 192.168.50.12 lookup 300 prio 99
    r(){ ip netns exec $R "$IPT" "$@"; }
    r -t nat -A POSTROUTING -o wan -j MASQUERADE; r -t nat -A POSTROUTING -o awg0 -j MASQUERADE
    r -P FORWARD DROP; r -A FORWARD -m conntrack --ctstate RELATED,ESTABLISHED,DNAT -j ACCEPT
    r -A FORWARD -i br0 -j ACCEPT; r -A FORWARD -i br1 -j ACCEPT
    for _if in wan awg0; do r -A INPUT -i $_if -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT; r -A INPUT -i $_if -j DROP; done
    r -t nat -A PREROUTING -i wan -p udp --dport 3479 -j DNAT --to-destination 192.168.50.10:3479
    # the VPN server: accepts nothing but the tunnel address inside the tunnel (cryptokey routing)
    ip netns exec $V "$IPT" -A FORWARD -i tun ! -s 10.8.0.2 -j DROP
    ip netns exec $V "$IPT" -A FORWARD -i tun -d 192.168.0.0/16 -j DROP; ip netns exec $V "$IPT" -A FORWARD -i tun -d 100.64.0.0/10 -j DROP
    ip netns exec $V "$IPT" -t nat -A POSTROUTING -o out -j MASQUERADE

    py(){ _ns=$1; shift; ip netns exec $_ns python3 "$HERE/webrtc-netns.py" "$@"; }
    srv(){ _ns=$1; shift; exec ip netns exec $_ns python3 "$HERE/webrtc-netns.py" server "$@"; }   # exec: $! is the server
    XRAY=""; apply(){ ip netns exec $R $TEST_SHELL "$W/router.sh" "$1" "$LAYOUT" "$KIND" "$XRAY" 2>&1; }
    set --
    for a in 192.0.2.10 192.0.2.20 192.0.2.80 192.0.2.90 100.64.0.9; do for p in 3478 19302 443 40000 5000; do set -- "$@" udp:$a:$p; done; done
    for p in 3478 5349 443; do set -- "$@" tcp:192.0.2.10:$p tcp:2001:db8:2::10:$p; done
    srv $S "$D/s.up" "$@" udp:2001:db8:2::10:3478 udp:2001:db8:2::10:443 & _pids=$!
    srv $L "$D/l.up" udp:192.168.60.10:3478 udp:2001:db8:60::10:3478 & _pids="$_pids $!"
    srv $C "$D/c.up" udp:192.168.50.10:3479 & _pids="$_pids $!"
    _i=0; while [ $_i -lt 50 ]; do [ -f "$D/s.up" ] && [ -f "$D/l.up" ] && [ -f "$D/c.up" ] && break; sleep 0.1; _i=$((_i + 1)); done

    _bad=0; _cnt=0
    say(){ _cnt=$((_cnt + 1)); [ "$2" = "$3" ] && return 0; _bad=$((_bad + 1)); echo "    FAIL $1: expected $3, got $2"; }
    echo "[$MODE, $LAYOUT, $KIND]"
    apply "$MODE" | sed 's/^/    router: /'
    if [ "$MODE" = off ]; then say installed "$(cat "$D/rtc_state" 2>/dev/null || echo nothing)" nothing
    else say installed "$(cat "$D/rtc_state" 2>/dev/null || echo nothing)" "$MODE $KIND iptables"; fi
    { py $C client main; py $L client guest; py $V client vpn-client; py $S client inbound; } > "$D/out" 2>&1
    while read -r _name _res; do say "$_name" "$_res" "$(expect "$_name")"; done < "$D/out"
    [ "$(grep -c . "$D/out")" -ge 38 ] || { _bad=$((_bad + 1)); echo "    FAIL a client stopped early:"; tail -n 3 "$D/out"; }
    # A flow that is alive while the rules change under it.
    alive(){   # $1 = before, $2 = after, $3 = expected
        apply "$1" >/dev/null; rm -f "$D/ready" "$D/go"
        py $C flow "$D/ready" "$D/go" > "$D/flow" 2>&1 & _fp=$!
        _i=0; while [ $_i -lt 60 ] && [ ! -f "$D/ready" ]; do sleep 0.05; _i=$((_i + 1)); done
        apply "$2" >/dev/null; : > "$D/go"; wait $_fp
        say "live flow, $1 -> $2" "$(cat "$D/flow")" "$3"
    }
    if [ "$MODE" = vpn ] && [ "$LAYOUT" != exclude ]; then
        alive off vpn 'isp -> isp (last three: isp)'          # stays where it was: a move would cut it
        # Apply rebuilds the chains. (This flow is silent meanwhile. One that sends while its mark is
        # missing goes on through the provider, as any flow of a Geo device does.)
        alive vpn vpn 'vpn -> vpn (last three: vpn)'
        apply vpn >/dev/null; rm -f "$D/ready" "$D/go"
        py $C flow "$D/ready" "$D/go" > "$D/flow" 2>&1 & _fp=$!
        _i=0; while [ $_i -lt 60 ] && [ ! -f "$D/ready" ]; do sleep 0.05; _i=$((_i + 1)); done
        apply off >/dev/null; : > "$D/go"; wait $_fp
        case "$(cat "$D/flow")" in *'(last three: isp)') say 'live flow, vpn -> off' ok ok ;; *) say 'live flow, vpn -> off' "$(cat "$D/flow")" 'recovers through the provider' ;; esac
    fi
    # Xray in "redirect all" mode takes the LAN's traffic in PREROUTING, over IPv4 and IPv6. A rule
    # that drops all UDP does for it: what that rule has counted, Xray would have got.
    for _t in "$IPT" "$IP6T"; do
        ip netns exec $R "$_t" -t mangle -N XRAYUI; ip netns exec $R "$_t" -t mangle -A XRAYUI -i br0 -p udp -j DROP
        ip netns exec $R "$_t" -t mangle -I PREROUTING -j XRAYUI
    done
    XRAY=xray; apply "$MODE" >/dev/null
    for _w in call udp v6-stun v6-udp; do
        case "$_w" in v6-*) _t=$IP6T ;; *) _t=$IPT ;; esac
        ip netns exec $R "$_t" -t mangle -Z XRAYUI
        _res=$(py $C client one $_w)
        ip netns exec $R "$_t" -t mangle -L XRAYUI -v -n -x | grep -q '^ *0 .* DROP ' || _res="$_res, taken by Xray"
        say "next to Xray, $_w" "$_res" "$(expect_xray $_w)"
    done
    left(){ { ip netns exec $R "$IPT" -t mangle -S; ip netns exec $R "$IP6T" -S; ip netns exec $R "$IP6T" -t mangle -S; } | grep -c "$1"; }
    apply off >/dev/null; say 'rules left after switching off next to Xray' "$(left AWG_RTC)" 0
    apply "$MODE" >/dev/null; XRAY=""; apply "$MODE" >/dev/null
    say 'rules left once Xray is gone' "$(left AWG_PRIO) $(ip netns exec $R "$IP6T" -t mangle -S | grep -c AWG_RTC)" '0 0'
    apply off >/dev/null; say 'rules left after switching off' "$(left AWG_RTC)" 0
    echo "    $((_cnt - _bad)) of $_cnt checks passed"
    kill $_pids 2>/dev/null; wait 2>/dev/null
    for n in $C $L $R $V $S; do ip netns del $n 2>/dev/null; done
    [ $_bad -eq 0 ]
}

# --- all of them, JOBS at a time -------------------------------------------------------------------
i=0; rc=0
for m in $MODES; do for l in $LAYOUTS; do for k in $KINDS; do
    i=$((i + 1))
    ( NUM=$i; PFX="rt$$x$NUM"
      trap 'trap "" HUP INT TERM; for n in c l r v s; do ip netns pids "$PFX$n" 2>/dev/null | xargs -r kill -9 2>/dev/null; ip netns del "$PFX$n" 2>/dev/null; done' EXIT
      trap 'exit 1' HUP INT TERM
      combo "$m" "$l" "$k" "$PFX" > "$W/log.$NUM" 2>&1 && echo ok > "$W/ok.$NUM" ) & pids="$pids $!"
    [ $((i % ${JOBS:-6})) -eq 0 ] && { wait $pids; pids=""; }
done; done; done
wait; pids=""
j=0; while [ $j -lt $i ]; do j=$((j + 1)); cat "$W/log.$j"; [ -f "$W/ok.$j" ] || rc=1; done
[ $rc -eq 0 ] && echo "ALL PASSED (kernel $(uname -r), $IPT, functions run by $TEST_SHELL)" || echo "SOME CHECKS FAILED"
exit $rc
