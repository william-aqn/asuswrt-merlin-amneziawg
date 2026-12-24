#!/bin/sh
# Lab for blocking (awg_blk_*, 1.5.33), for the traffic analysis, for the watchdog and for devices with a speed
# limit in the firmware (limiter_*, 1.5.35, in limiter.sh): the addon's REAL backend (setup_firewall,
# heal_base_rules, cleanup_firewall, do_analyze_start, do_watchdog …) with a real dnsmasq, ipset, iptables and
# tc, and real questions and packets from devices of all policies.
#
# Manual (not part of CI), needs docker:   sh tests/lab/blocking-docker.sh [blocking] [lifecycle] [pause] [besides] [too_long] [drive] [moves] [download] [analyzer_geo] [analyzer_direct] [analyzer_all] [tunnel_dns] [xray] [watchdog] [midway] [lock_taken] [segments] [limiter_ip] [limiter_be] [limiter_default] [limiter_life] [limiter_race] [limiter_wan2] [limiter_guests] [limiter_xray] [limiter_webrtc]
#   V=1 ...                        print every check, and the addon's journal at the end
#   TEST_SOURCE=addon/x.sh ...     another copy of the backend, a path inside the repository
# Each scenario gets a privileged container of its own without any network: the addon writes to /opt,
# /jffs and /tmp there as it does on a router, and nothing outside is touched. The kernel is that of
# the docker host and needs ip_set (hash:net), xt_set, xt_conntrack, REJECT, TPROXY for the two scenarios
# with Xray, xt_mac, xt_iprange, xt_u32, sch_htb, sch_fq_codel, cls_fw and cls_u32 for limiter_*.
# The image awg-blocking-lab is built on the first run (about 100 MB; docker rmi awg-blocking-lab).
#
#   A .10 Geo policy, B .11 direct, C .12 all traffic, D .13 not in the device list (br0, 192.168.50.x),
#   G 192.168.60.10 a guest network (br1); the container itself is the router.
#   wan 203.0.113.2 ("isp") and awg0 10.8.0.2 ("vpn") both lead to S, "the Internet": it answers on any
#   address and tells the client which of the two the request came from.
# Measured 2026-12-24 on kernel 6.6 with dnsmasq 2.92, ipset 7.24 and iptables-legacy 1.8.13: all pass.
set -u
if [ -z "${AWG_LAB_IN:-}" ]; then
    ROOT=$(cd "$(dirname "$0")/../.." && { pwd -W 2>/dev/null || pwd; })
    command -v docker >/dev/null 2>&1 || { echo "MISSING TOOL: docker"; exit 2; }
    docker image inspect awg-blocking-lab >/dev/null 2>&1 || docker build -t awg-blocking-lab - <<'EOF' || exit 2
FROM alpine:3
RUN apk add --no-cache dnsmasq ipset iptables iptables-legacy iproute2 conntrack-tools bind-tools busybox-extras python3 openssl
EOF
    [ $# -gt 0 ] || set -- blocking lifecycle pause besides too_long drive moves download analyzer_geo analyzer_direct analyzer_all tunnel_dns xray watchdog midway lock_taken segments limiter_ip limiter_be limiter_default limiter_life limiter_race limiter_wan2 limiter_guests limiter_xray limiter_webrtc
    OUT=$(mktemp -d) || exit 3; trap 'rm -rf "$OUT"' EXIT
    for s in "$@"; do
        ( MSYS_NO_PATHCONV=1 docker run --rm --privileged --network none -e AWG_LAB_IN="$s" -e V="${V:-}" \
            -e SCRIPT="/src/${TEST_SOURCE:-addon/amneziawg.sh}" -v "$ROOT:/src:ro" awg-blocking-lab \
            sh /src/tests/lab/blocking-docker.sh > "$OUT/$s" 2>&1; echo $? > "$OUT/$s.rc" ) &      # a minute or so
    done; wait
    bad=0
    for s in "$@"; do echo "== $s"; cat "$OUT/$s"; [ "$(cat "$OUT/$s.rc")" = 0 ] || bad=1; done
    [ $bad = 0 ] && echo "ALL PASSED" || echo "FAILED"
    exit $bad
fi

# ================================================================ inside the container: the network
PY="python3 /src/tests/lab/blocking-docker.py"
chmod 0777 /tmp      # like the router's: without the sticky bit (fs.protected_regular of a newer kernel)
for t in iptables ip6tables; do for s in "" -save -restore; do ln -sf /usr/sbin/$t-legacy$s /usr/sbin/$t$s; done; done
mkdir -p /opt/amneziawg/geo/domains /opt/amneziawg/geo/geoip /opt/amneziawg/geo/antifilter /jffs/addons/amneziawg /jffs/configs /jffs/scripts /www/user /tmp/bin /var/lib/misc
for ns in S A B C D G; do ip netns add $ns; ip -n $ns link set lo up; done
ip link set lo up
for b in 0 1; do ip link add br$b type bridge; ip addr add 192.168.$((50 + b * 10)).1/24 dev br$b; ip link set br$b up; done
for d in "A 50.10 br0" "B 50.11 br0" "C 50.12 br0" "D 50.13 br0" "G 60.10 br1"; do
    set -- $d
    ip link add v$1 type veth peer name eth0 netns $1; ip link set v$1 master $3 up
    ip -n $1 addr add 192.168.$2/24 dev eth0; ip -n $1 link set eth0 up; ip -n $1 route add default via 192.168.${2%.*}.1
done
ip link add wan type veth peer name wan netns S; ip addr add 203.0.113.2/24 dev wan; ip link set wan up
ip -n S addr add 203.0.113.1/24 dev wan; ip -n S link set wan up
ip link add awg0 type veth peer name awg netns S; ip addr add 10.8.0.2/24 dev awg0; ip link set awg0 up
ip -n S addr add 10.8.0.1/24 dev awg; ip -n S link set awg up
ip route add default via 203.0.113.1
tunnel_routes(){ for r in 0.0.0.0/1 128.0.0.0/1; do ip route replace $r via 10.8.0.1 dev awg0 table 300; done; }
tunnel_routes
for r in 5.0.0.0/8 9.0.0.0/8 192.0.2.0/24; do ip -n S route add local $r dev lo; done
ip netns exec S sh -c 'for i in all default wan awg lo; do echo 0 > /proc/sys/net/ipv4/conf/$i/rp_filter; done'
echo 1 > /proc/sys/net/ipv4/ip_forward; for i in all default wan awg0 br0; do echo 0 > /proc/sys/net/ipv4/conf/$i/rp_filter; done
for i in /proc/sys/net/bridge/bridge-nf-call-*; do echo 0 > $i; done 2>/dev/null      # the firmware's default
iptables -t nat -A POSTROUTING -o wan -j MASQUERADE; iptables -t nat -A POSTROUTING -o awg0 -j MASQUERADE
# the firmware's FORWARD in miniature, and the two accepts of the tunnel (do_start) above it
fw_forward(){ iptables -A FORWARD -m state --state ESTABLISHED,RELATED -j ACCEPT; iptables -A FORWARD -i br0 -j ACCEPT; iptables -A FORWARD -i br1 -o wan -j ACCEPT; }
iptables -P FORWARD DROP; fw_forward; iptables -I FORWARD -i awg0 -j ACCEPT; iptables -I FORWARD -o awg0 -j ACCEPT
ip netns exec S $PY serve &
# "<name> <ip>" lines: what the provider's DNS says; every other name is 192.0.2.250
upstream(){
    { printf '%s\n' port=53 no-resolv no-hosts bind-interfaces listen-address=9.9.9.9 cache-size=0 'address=/#/192.0.2.250' local-ttl=60
      while read -r n i; do case "$n" in '') ;; *=*) echo "$n" ;; *) echo "address=/$n/$i" ;; esac; done; } > /tmp/up.conf
    ip -n S addr add 9.9.9.9/32 dev lo; cp /usr/sbin/dnsmasq /tmp/bin/updns; ip netns exec S /tmp/bin/updns -C /tmp/up.conf --pid-file=/tmp/up.pid
}
# ================================================================ …and the firmware around the addon
cat > /tmp/bin/nvram <<'X'
#!/bin/sh
case "$1" in get) sed -n "s/^$2=//p" /tmp/nvram | tail -1 ;; show) cat /tmp/nvram ;; esac
X
cat > /tmp/bin/service <<'X'
#!/bin/sh
echo "service $*" >> /tmp/service.log
case "$1" in restart_dnsmasq)
    [ -f /tmp/dm.pid ] && kill $(cat /tmp/dm.pid) 2>/dev/null; n=0; while pidof dnsmasq >/dev/null && [ $n -lt 40 ]; do usleep 25000; n=$((n+1)); done
    [ -f /tmp/before.sh ] && mv /tmp/before.sh /tmp/before.now && sh /tmp/before.now             # what a scenario wants to happen
    { cat /tmp/dnsmasq.base; cat /jffs/configs/dnsmasq.conf.add 2>/dev/null; } > /etc/dnsmasq.conf
    [ -x /jffs/scripts/dnsmasq.postconf ] && /jffs/scripts/dnsmasq.postconf /etc/dnsmasq.conf
    dnsmasq -C /etc/dnsmasq.conf --pid-file=/tmp/dm.pid 2>>/tmp/dm.err
    [ -f /tmp/after.sh ] && mv /tmp/after.sh /tmp/after.now && sh /tmp/after.now ;; esac         # right before that, right after it
X
printf '#!/bin/sh\n' > /tmp/bin/cru; printf '#!/bin/sh\n' > /tmp/bin/logger
chmod +x /tmp/bin/*; export PATH="/tmp/bin:$PATH"
printf 'ipv6_service=disabled\nlan_ipaddr=192.168.50.1\nrc_service=\n' > /tmp/nvram
printf '%s\n' no-resolv server=9.9.9.9 interface=br0 interface=br1 bind-dynamic cache-size=1500 no-hosts host-record=localhost,127.0.0.1,::1 > /tmp/dnsmasq.base
printf '[Interface]\nPrivateKey = x\n[Peer]\nEndpoint = 198.51.100.7:51820\n' > /opt/amneziawg/awg0.conf

# A function of the real script, called the way its dispatcher would: router <function> [args]
router(){ AWG_LIB_MODE=1 sh -c '. "$0"; PATH="/tmp/bin:$PATH"; "$@"' "$SCRIPT" "$@"; }
# …of a tunnel that is up (there is no daemon here)
running(){ AWG_LIB_MODE=1 sh -c '. "$0"; PATH="/tmp/bin:$PATH"; is_running(){ :; }; acquire_lock(){ :; }; release_lock(){ :; }; "$@"' "$SCRIPT" "$@" >/dev/null 2>&1; }
settings(){ cat > /jffs/addons/custom_settings.txt; }
# …until the detached job that restarts dnsmasq is over
# (its lock or a waiter's own directory: none of them on two looks in a row, the job may just be starting)
settle(){
    _q=0; _t=$(up)
    while [ $_q -lt 2 ]; do
        if [ -d /tmp/.awg_dnsreload ] || ls -d /tmp/.awg_dnsreload.n* >/dev/null 2>&1; then _q=0; else _q=$((_q+1)); fi
        [ $(($(up) - _t)) -lt 200 ] || { echo "  the job that restarts dnsmasq does not come to an end"; return; }
        usleep 60000
    done
}
up(){ cut -d. -f1 /proc/uptime; }
apply(){ router setup_firewall >/tmp/apply.out 2>&1; settle; }
stop(){ router cleanup_firewall >/dev/null 2>&1; router reload_dnsmasq >/dev/null 2>&1; usleep 300000; settle; }
dns(){ ip netns exec $1 dig +time=2 +tries=1 ${3:-A} "$2" @192.168.50.1 2>/dev/null; }
rcode(){ dns "$@" | sed -n 's/.*status: \([A-Z]*\).*/\1/p'; }
go(){ ip netns exec $1 $PY try $2 $3 443; }
visit(){ _a=$(dns $1 $2 | awk '$4 == "A" { print $5; exit }'); [ -n "$_a" ] && go $1 tcp $_a || echo nodns; }      # what a browser does
OKS=0; BAD=0
is(){ if [ "$2" = "$3" ]; then OKS=$((OKS+1)); [ -z "$V" ] || echo "  ok   $1: $2"; else BAD=$((BAD+1)); echo "  BAD  $1: got [$2], expected [$3]"; fi; }
journal(){ sed 's/&lt;/</g' /www/user/awg_log.htm; }
restarts(){ grep -c 'restart_dnsmasq' /tmp/service.log; }
intercepted(){ iptables -t nat -S PREROUTING | grep -c 'dport 53 -j DNAT'; }
NO='none refused fast'
DEVICES='awg_default_policy direct
awg_clients 192.168.50.10,laptop,vpn_geo,;192.168.50.11,tv,direct,;192.168.50.12,ps,vpn_all,'
upstream <<X
yt.example 192.0.2.10
bank.example 192.0.2.20
www.bank.example 192.0.2.21
shop.bank.example 192.0.2.22
ads.example 192.0.2.30
www.ads.example 192.0.2.31
plain.example 192.0.2.40
addr.example 5.5.5.5
two.example 5.5.5.5
two.example 192.0.2.41
host-record=edge.cdn.example,192.0.2.70
cname=cn.example,edge.cdn.example
X
service restart_dnsmasq

# ================================================================ scenarios
blocking(){
    GEO='awg_geo_custom_domains yt.example,vid.ads.example,*.star.example
awg_geo_custom_ips 192.0.2.50,5.5.0.0/16
awg_geo_exc_domains bank.example'
    settings <<X
$DEVICES
$GEO
awg_blk_domains ads.example,junk.example
awg_blk_ips 5.5.5.0/24,10.8.0.0/16,192.168.0.0/16
awg_blk_allow good.ads.example,5.5.5.7
X
    apply
    is 'a listed name goes through the VPN' "$(visit A yt.example)" vpn
    is 'a name on no list does not' "$(visit A plain.example)" isp
    for h in A B C D G; do
        is "$h: a blocked name" "$(rcode $h ads.example)" NXDOMAIN
        is "$h: a name below it" "$(rcode $h x.y.ads.example)" NXDOMAIN
        is "$h: its IPv6 address" "$(rcode $h ads.example AAAA)" NXDOMAIN
        is "$h: the allowed name below it" "$(rcode $h good.ads.example)" NOERROR
        is "$h: a blocked address, TCP" "$(go $h tcp 5.5.5.5)" "$NO"
        is "$h: a blocked address, UDP" "$(go $h udp 5.5.5.5)" "$NO"
    done
    is 'the allowed address, Geo device' "$(go A tcp 5.5.5.7)" vpn
    is 'the allowed address, direct' "$(go B tcp 5.5.5.7)" isp
    is 'private addresses stay reachable' "$(ip netns exec A ping -c1 -W1 192.168.60.10 >/dev/null 2>&1; echo $?)" 0
    is 'an entry typed as "*.name" counts' "$(visit A www.star.example)" vpn
    is 'the state for the page' "$(cat /tmp/.awg_block)" "2 0 $(router blk_cap) 0 0 0 ok ok"
    is 'a blocked name is not collected for the VPN' "$(grep -c 'vid.ads.example' /opt/amneziawg/dnsmasq_awg.conf)" 0
    r=$(restarts); rules=$(iptables -S; iptables -t mangle -S); apply
    is 'the same settings once more: rules' "$([ "$rules" = "$(iptables -S; iptables -t mangle -S)" ] && echo same)" same
    is 'the same settings once more: dnsmasq' "$(restarts)" "$r"

    iptables -I FORWARD -i br0 -j ACCEPT
    is 'an accept above ours opens it' "$(go B tcp 5.5.5.5)" isp
    running heal_base_rules test
    is 'the next watchdog round: refused again' "$(go B tcp 5.5.5.5) $(iptables -S FORWARD | grep -c AWG_BLK)" "$NO 1"
    iptables -F FORWARD; iptables -F AWG_BLK; iptables -X AWG_BLK; fw_forward; running heal_base_rules test
    is 'after a wiped filter table' "$(go B tcp 5.5.5.5)" "$NO"
    is '…and the journal says so' "$(journal | grep -c 'was gone (firmware firewall restart')" 1
    running do_firewall_restart; settle; tunnel_routes
    is 'after a full rebuild: address' "$(go B tcp 5.5.5.5)" "$NO"
    is 'after a full rebuild: name' "$(rcode B ads.example)" NXDOMAIN
    router update_status >/dev/null 2>&1
    is 'status for the page' "$(python3 -c "import json; s = json.load(open('/www/user/awg_status.htm')); print(s['blk'], s['geo_domains'], repr(s['dnsgeo_warn']))")" \
        "{'dom': 2, 'ip': 3, 'left': 0, 'cap': $(router blk_cap), 'miss': 0, 'load': False, 'err': ''} 2 ''"

    settings <<X
$DEVICES
$GEO
X
    apply
    is 'lists cleared: the name' "$(visit B ads.example)" isp
    is 'lists cleared: the name on the VPN list below it' "$(visit A vid.ads.example)" vpn
    is 'lists cleared: the address' "$(go B tcp 5.5.5.5)" isp
    is 'lists cleared: nothing left over' "$(iptables -S | grep -c AWG_BLK) $(ipset list -n | grep -c blk) $(ls /tmp/.awg_blk_on /tmp/.awg_block 2>/dev/null | wc -l)" "0 0 0"
}

lifecycle(){
    # a home where everything goes direct and only names are blocked
    settings <<X
awg_default_policy direct
awg_blk_domains ads.example
X
    apply
    is 'names only: blocked' "$(rcode A ads.example)" NXDOMAIN
    is 'names only: DNS is intercepted, no address rule' "$(intercepted) $(iptables -S | grep -c AWG_BLK)" "2 0"
    settings <<X
awg_default_policy direct
X
    r=$(restarts); apply
    is 'cleared: open, one restart of dnsmasq, DNS left alone again' "$(visit A ads.example) $(($(restarts) - r)) $(intercepted)" "isp 1 0"
    r=$(restarts); apply; is 'nothing to do: no restart' "$(($(restarts) - r))" 0
    # names and addresses at once, next to a VPN list
    settings <<X
$DEVICES
awg_geo_custom_domains yt.example
awg_blk_domains ads.example
awg_blk_ips 5.5.5.0/24
X
    apply; is 'on' "$(rcode B ads.example) $(go B tcp 5.5.5.5)" "NXDOMAIN $NO"
    # another program holds the iptables lock during an Apply
    settings <<X
$DEVICES
awg_geo_custom_domains yt.example
X
    apply
    settings <<X
$DEVICES
awg_geo_custom_domains yt.example
awg_blk_ips 5.5.5.0/24
X
    ( exec 9>/run/xtables.lock; flock 9; sleep 7 ) & holder=$!; sleep 0.3; apply; wait $holder
    running heal_base_rules watchdog; is 'a busy lock: put right by the watchdog' "$(go B tcp 5.5.5.5) $(cut -d' ' -f7 /tmp/.awg_block)" "$NO ok"
    # stop, also while the lock is held
    stop; is 'stopped: open' "$(visit B ads.example) $(go B tcp 5.5.5.5)" "isp isp"
    is 'stopped: nothing left over' "$(iptables -S | grep -c AWG) $(ipset list -n | wc -l) $(grep -c awg /jffs/configs/dnsmasq.conf.add)" "0 0 0"
    apply; ( exec 9>/run/xtables.lock; flock 9; sleep 6 ) & holder=$!; sleep 0.3; stop; wait $holder
    is 'stopped under a held lock: open' "$(go B tcp 5.5.5.5)" isp
    apply; is 'started again: refused' "$(go B tcp 5.5.5.5)" "$NO"
    # "Stop" while the job of the "Start" before is still restarting dnsmasq: the DNS interception is the last thing it does
    settings <<X
$DEVICES
awg_blk_domains ads.example,plain.example
X
    router setup_firewall >/dev/null 2>&1; usleep 500000; router do_stop user >/dev/null 2>&1; settle
    is 'stopped in the middle of a start: open, DNS is left alone' "$(visit B plain.example) $(intercepted) $(iptables -S FORWARD | grep -c 'dport 853\|dport 443')" "isp 0 0"
    # ... and in the very moment in which that job puts the interception up, rule by rule. It is held up at the first of them:
    # until the Stop is through, or only until the Stop has taken down what it found (the interface goes later).
    ipt=$(which iptables); ipr=$(which ip); last='-i br0 -d 149.112.112.112 -p udp --dport 443 -j REJECT'
    printf '%s\n' '#!/bin/sh' "case \"\$*\" in *'-C PREROUTING -i br0 -p udp --dport 53 -j DNAT'*) mkdir /tmp/raced 2>/dev/null && { n=0; until sh /tmp/go_on || [ \$n -ge 1000 ]; do usleep 20000; n=\$((n + 1)); done; } ;; esac" "exec $ipt \"\$@\"" > /tmp/bin/iptables
    printf '%s\n' '#!/bin/sh' "[ \"\$*\" != 'link del awg0' ] || [ ! -f /tmp/late ] || { n=0; until $ipt -C FORWARD $last 2>/dev/null || [ \$n -ge 1000 ]; do usleep 20000; n=\$((n + 1)); done; usleep 300000; }" "exec $ipr \"\$@\"" > /tmp/bin/ip
    for r in '[ -f /tmp/stopped ]' '[ ! -f /tmp/.awg_dns_ip ]'; do
        rm -rf /tmp/raced /tmp/stopped /tmp/late; echo "$r" > /tmp/go_on; case "$r" in *stopped*) ;; *) echo > /tmp/late ;; esac
        $ipr link add awg0 type dummy; $ipr link set awg0 up; chmod +x /tmp/bin/iptables /tmp/bin/ip; router setup_firewall >/dev/null 2>&1
        n=0; while [ ! -d /tmp/raced ] && [ $n -lt 200 ]; do usleep 50000; n=$((n+1)); done
        router do_stop user >/dev/null 2>&1; echo > /tmp/stopped; settle
        is "…while the job is putting the interception up, held until $r" "$([ -d /tmp/raced ] || echo 'NOT HIT, ')$(intercepted) $(iptables -S FORWARD | grep -c 'dport 853\|dport 443')" "0 0"
        chmod -x /tmp/bin/iptables /tmp/bin/ip; iptables -t nat -F PREROUTING; iptables -F FORWARD; fw_forward
    done
}

# a home where everything goes direct and one name is blocked, or was
on(){ settings <<X
awg_default_policy direct
awg_blk_domains ads.example
X
}
off(){ on; echo 'awg_blk_off 1' >> /jffs/addons/custom_settings.txt; }
busy(){ sed -i "s/^rc_service=.*/rc_service=${1:-}/" /tmp/nvram; }       # the firmware is at work on something: a restart asked for now would be dropped
# "Pause" while the job of the Apply before is still at work. (With a Geo policy every Apply has dnsmasq look at its rules.)
pause(){
    on; apply; is 'blocked, DNS is intercepted' "$(rcode A ads.example) $(intercepted)" "NXDOMAIN 2"; off; apply
    busy start_awgsaveconf; on; router setup_firewall >/dev/null 2>&1; usleep 300000; off; router setup_firewall >/dev/null 2>&1; : > /tmp/service.log; busy; settle
    is 'paused while the job waits for its turn: open, after one restart' "$(visit A ads.example) $(intercepted) $(restarts)" "isp 0 1"
    on; apply; is 'taken off the pause' "$(rcode A ads.example) $(intercepted)" "NXDOMAIN 2"; off; apply
    printf '%s\n' "sed -i '/^awg_blk_off/d' /jffs/addons/custom_settings.txt; sh /tmp/apply.sh" > /tmp/unpause
    printf '%s\n' "echo 'awg_blk_off 1' >> /jffs/addons/custom_settings.txt; sh /tmp/apply.sh" > /tmp/pause
    echo 'AWG_LIB_MODE=1 sh -c '"'"'. "$0"; PATH="/tmp/bin:$PATH"; setup_firewall'"'"' "$SCRIPT" >/dev/null 2>&1' > /tmp/apply.sh
    cp /tmp/pause /tmp/after.sh; on; apply; is 'paused when dnsmasq has just read the lists' "$(visit A ads.example) $(intercepted)" "isp 0"
    on; apply; is 'taken off this pause' "$(rcode A ads.example) $(intercepted)" "NXDOMAIN 2"; off; apply
    # dnsmasq starts without the lists, and when the job asks it for the first time they are wanted again
    printf '#!/bin/sh\n[ -f /tmp/ask.sh ] && mv /tmp/ask.sh /tmp/ask.now && sh /tmp/ask.now\nexec %s "$@"\n' "$(which nslookup)" > /tmp/bin/nslookup; chmod +x /tmp/bin/nslookup
    cp /tmp/pause /tmp/before.sh; cp /tmp/unpause /tmp/ask.sh; on; apply
    is 'paused and taken off again within one restart' "$(rcode A ads.example) $(intercepted) $(ls /tmp/before.sh /tmp/ask.sh 2>/dev/null | wc -l)" "NXDOMAIN 2 0"
}
# What a restart brings in besides our conf: the interface of our server and the query log of the traffic analysis.
# One of them comes, or goes, when dnsmasq has just read its config for somebody else.
besides(){
    postconf
    lib(){ echo "AWG_LIB_MODE=1 sh -c '. \"\$0\"; PATH=\"/tmp/bin:\$PATH\"; $1' \"\$SCRIPT\" >/dev/null 2>&1"; }
    { echo 'ip link add awgs0 type dummy; ip addr add 10.9.0.1/24 dev awgs0; ip link set awgs0 up'; lib 'rm -f "$DNSRELOAD_SIG"; reload_dnsmasq'; } > /tmp/srv_up      # as do_srv_start
    { echo 'ip link del awgs0'; lib 'rm -f "$DNSRELOAD_SIG"; reload_dnsmasq'; } > /tmp/srv_down                                                                      # as do_srv_stop
    lib analyze_dns_log_on > /tmp/log_on; lib analyze_dns_log_off > /tmp/log_off
    geo(){ settings <<X
$DEVICES
awg_geo_custom_domains yt.example${1:-}
X
    }
    peers(){ echo "$(grep -c '^interface=awgs0' /etc/dnsmasq.conf) $(dig +time=2 +tries=1 plain.example @10.9.0.1 2>/dev/null | sed -n 's/.*status: \([A-Z]*\).*/\1/p')"; }
    seen(){ dns A plain.example >/dev/null; echo "$(grep -c '^conf-file=.*analyze' /etc/dnsmasq.conf) $(grep -c 'query\[A\] plain.example' /tmp/awg_analyze_dns.log 2>/dev/null)"; }
    geo; apply; is 'neither is there' "$(peers) $(seen)" "0  0 "
    cp /tmp/srv_up /tmp/after.sh; geo ,a.example; apply; is 'the server starts: its peers get DNS' "$(peers)" "1 NOERROR"
    cp /tmp/srv_down /tmp/after.sh; geo; apply; is '…and stops' "$(peers)" "0 "
    cp /tmp/log_on /tmp/after.sh; geo ,a.example; apply; is 'the analysis starts: it sees the names' "$(seen)" "1 1"
    cp /tmp/log_off /tmp/after.sh; geo; apply; is '…and stops' "$(seen)" "0 "
    : > /tmp/service.log; apply; is 'nothing has changed: no restart' "$(restarts)" 0
    rm /tmp/.awg_dnsmasq_sig; busy start_something; router reload_dnsmasq >/dev/null 2>&1; usleep 500000; service restart_dnsmasq; : > /tmp/service.log; busy; settle
    apply; is 'the firmware has restarted dnsmasq while the job waited: that will do' "$(restarts)" 0
}
# Lists that are too much for dnsmasq: it dies at once, or some seconds later, while it is still reading.
too_long(){
    mkdir /tmp/heavy; cp "$(readlink -f "$(which python3)")" /tmp/heavy/dnsmasq
    cat > /tmp/bin/dnsmasq <<'X'
#!/bin/sh
case "$*" in *--test*|*--version*) exec /usr/sbin/dnsmasq "$@" ;; esac
grep -q dnsmasq_awg /etc/dnsmasq.conf && grep -q '^local=/' /opt/amneziawg/dnsmasq_awg.conf || exec /usr/sbin/dnsmasq "$@"
/tmp/heavy/dnsmasq -c "import time; time.sleep($(cat /tmp/heavy/secs))" &
X
    chmod +x /tmp/bin/dnsmasq
    for s in 0 5; do
        echo $s > /tmp/heavy/secs; on; apply
        is "dnsmasq dies over the lists after $s s: the home keeps its DNS, the page is told" "$(visit A ads.example) $(cut -d' ' -f1,8 /tmp/.awg_block)" "isp 0 error"
    done
    rm /tmp/bin/dnsmasq; apply; is 'and the next Apply tries again' "$(rcode A ads.example) $(cut -d' ' -f1,8 /tmp/.awg_block)" "NXDOMAIN 1 ok"
}

# The firmware's helper.sh in two lines, and our line in dnsmasq.postconf, from the installer.
postconf(){
    printf '%s\n' 'pc_delete(){ grep -vF "$1" "$2" > "$2.t"; cat "$2.t" > "$2"; }' 'pc_append(){ echo "$1" >> "$2"; }' > /usr/sbin/helper.sh
    { echo '#!/bin/sh'; sed -n "s/^ *echo '\(.*amneziawg dnsmasq guard\)' >> .*/\1/p" "$SCRIPT"; } > /jffs/scripts/dnsmasq.postconf; chmod +x /jffs/scripts/dnsmasq.postconf
}
# The real commands with a daemon that only makes the interface: a USB drive that goes read-only, a power cut, a
# start that fails. Nothing may stay blocked without the VPN.
drive(){
    ip link del awg0; iptables -F FORWARD; fw_forward; iptables -t nat -F POSTROUTING; iptables -t nat -A POSTROUTING -o wan -j MASQUERADE
    for r in 8.0.0.0/8 1.0.0.0/8 149.112.112.0/24; do ip -n S route add local $r dev lo; done      # the hosts of the health check
    mv /opt/amneziawg /tmp/o; mkdir /opt/amneziawg; mount -t tmpfs tmpfs /opt/amneziawg; cp -a /tmp/o/. /opt/amneziawg/
    cat > /opt/amneziawg/amneziawg-go <<'X'
#!/bin/sh
[ "$1" != --version ] || { echo "amneziawg-go v3.1-awg3-awg31"; exit; }
ip link add awg0 type veth peer name awg netns S || exit 1
ip -n S addr add 10.8.0.1/24 dev awg; ip -n S link set awg up; ip netns exec S sh -c 'echo 0 > /proc/sys/net/ipv4/conf/awg/rp_filter'
trap 'ip link del awg0; exit 0' TERM; while :; do sleep 1 & wait $!; done
X
    cat > /opt/amneziawg/awg <<'X'
#!/bin/sh
case "$1 $3" in
    setconf*) [ ! -f /tmp/setconf.fail ] || { echo "Unable to modify interface: Invalid argument" >&2; exit 1; } ;;
    'show latest-handshakes') printf 'PUB\t%s\n' "$(date +%s)" ;;
    show*) ip link show awg0 >/dev/null 2>&1 || exit 1; echo 'interface: awg0' ;;
esac
X
    chmod +x /opt/amneziawg/amneziawg-go /opt/amneziawg/awg
    postconf
    key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    lists(){ settings <<X
awg_iface_p1 $key
awg_peer_p1 $key
awg_peer_endpoint 198.51.100.7:51820
awg_address 10.8.0.2/24
$DEVICES
awg_geo_custom_domains yt.example
awg_blk_domains ads.example
awg_blk_ips 5.5.5.0/24
awg_blk_off $1
X
    }
    vpn(){ sh "$SCRIPT" "$@" >/dev/null 2>&1; settle; }
    home(){ echo "$([ -d /sys/class/net/awg0 ] && echo up || echo down) $(visit B ads.example) $(go B tcp 5.5.5.5 | cut -c1-4)"; }
    lists 0; vpn start; is 'started' "$(home) $(visit A yt.example)" "up nodns none vpn"
    mount -o remount,ro /opt/amneziawg; apply; is 'the drive is read-only: an Apply takes nothing away' "$(home) $(visit A yt.example)" "up nodns none vpn"
    lists 1; apply; is '…paused' "$(home)" "up isp isp"
    lists 0; apply; is '…taken off the pause' "$(home)" "up nodns none"
    vpn stop; is '…stopped' "$(home) $(intercepted)" "down isp isp 0"
    mount -o remount,rw /opt/amneziawg; vpn start; is 'started again' "$(home)" "up nodns none"
    # the power goes: the lists are still on the drive, the start after that fails, and dnsmasq is restarted in the middle of it
    pkill -9 -f "$SCRIPT"; kill -9 $(pidof amneziawg-go) $(pidof dnsmasq); ip link del awg0; for t in filter nat mangle; do iptables -t $t -F; iptables -t $t -X; done
    for s in $(ipset list -n); do ipset destroy $s; done; rm -rf /tmp/.awg*; fw_forward; iptables -t nat -A POSTROUTING -o wan -j MASQUERADE
    service restart_dnsmasq; is 'after a power cut' "$(home) $(grep -c '^local=/' /opt/amneziawg/dnsmasq_awg.conf)" "down isp isp 1"
    touch /tmp/setconf.fail; vpn start & n=0; while [ ! -d /sys/class/net/awg0 ] && [ $n -lt 200 ]; do usleep 50000; n=$((n+1)); done
    is 'the start is on its way' "$(home | cut -d' ' -f1)" up; service restart_dnsmasq; wait $!; is '…and has failed' "$(home)" "down isp isp"
    rm /tmp/setconf.fail; vpn start; is 'and one that does not' "$(home)" "up nodns none"
}

# What a click in the traffic analysis promises to do after "Apply": an address learned from DNS while the
# name was an exclusion must not keep it there.
moves(){
    # $1 = mode, $2 = lists, $3 = exclusions
    lists(){ settings <<X
$DEVICES
awg_geo_mode $1
awg_geo_custom_domains $2
awg_geo_exc_domains $3
X
    }
    where(){ for _n in "$@"; do printf '%s ' "$(visit A $_n)"; done; }
    learned(){ ipset list awg_dst_x | grep -c "^$1 "; }
    for m in vpn direct; do
        if [ $m = vpn ]; then i=vpn; o=isp; else i=isp; o=vpn; fi        # where this mode sends its lists, and where its exclusions
        lists $m yt.example bank.example,ads.example; apply
        is "$m: two exclusions" "$(where bank.example www.bank.example ads.example www.ads.example)" "$o $o $o $o "
        lists $m yt.example bank.example,ads.example,plain.example; apply
        is "$m: a third one costs the others nothing they had learned" "$(learned 192.0.2.21) $(learned 192.0.2.31)" "1 1"
        lists $m yt.example,bank.example ads.example,plain.example; apply
        is "$m: one of them is on the lists now" "$(where bank.example www.bank.example ads.example www.ads.example)" "$i $i $o $o "
        is "$m: the names that stay are back without being asked for" "$(learned 192.0.2.30) $(learned 192.0.2.40) $(learned 192.0.2.20)" "1 1 0"
        lists $m yt.example bank.example,ads.example; apply
        is "$m: and back again" "$(where bank.example www.bank.example shop.bank.example)" "$o $o $o "
        lists $m yt.example,shop.bank.example bank.example,ads.example; apply
        is "$m: only a name below the exclusion moves" "$(where bank.example shop.bank.example www.bank.example)" "$o $i $o "
        # the router is busy: dnsmasq still has the old rules when the next "Apply" comes
        lists $m yt.example bank.example,ads.example; apply; where bank.example www.bank.example >/dev/null
        lists $m yt.example,bank.example ads.example
        sed -i 's/^rc_service=.*/rc_service=start_awgsaveconf/' /tmp/nvram
        router setup_firewall >/dev/null 2>&1; usleep 300000; where bank.example www.bank.example >/dev/null
        router setup_firewall >/dev/null 2>&1; usleep 300000; where bank.example www.bank.example >/dev/null
        sed -i 's/^rc_service=.*/rc_service=/' /tmp/nvram; settle
        is "$m: two Applies in a row on a busy router" "$(where bank.example www.bank.example ads.example)" "$i $i $o "
        # the next one comes when dnsmasq has just been restarted for the one before, and somebody keeps asking for names
        # below the one that leaves (new ones: for what is in its cache dnsmasq does not touch the sets)
        lists $m yt.example,bank.example ads.example; cp /jffs/addons/custom_settings.txt /tmp/second
        lists $m yt.example bank.example,ads.example; apply; lists $m yt.example bank.example,ads.example,plain.example
        echo 'cp /tmp/second /jffs/addons/custom_settings.txt; AWG_LIB_MODE=1 sh -c '"'"'. "$0"; PATH="/tmp/bin:$PATH"; setup_firewall'"'"' "$SCRIPT" >/dev/null 2>&1' > /tmp/after.sh
        ( n=0; while [ ! -f /tmp/enough ]; do n=$((n+1)); dns A n$n.bank.example >/dev/null; usleep 100000; done ) & apply; touch /tmp/enough; wait $!; rm /tmp/enough
        is "$m: two Applies in a row, the second right after the restart for the first" "$(where bank.example www.bank.example ads.example)" "$i $i $o "
        is "$m: nothing left over" "$(ls /tmp/.awg_exc_drop.run 2>/dev/null; cat /tmp/.awg_exc_drop 2>/dev/null)" ""
    done
}

# The first block list comes over a slow line; one of the links was in a policy of 1.5.32 before.
download(){
    cat > /tmp/bin/curl <<'X'
#!/bin/sh
# the list server: three seconds for every answer
o=""; while [ $# -gt 0 ]; do case "$1" in -o) o=$2; shift ;; http*) u=$1 ;; esac; shift; done
echo "$u" >> /tmp/curl.log; sleep 3
case "$u" in */gone*) exit 22 ;; */plain*) echo plain.example > "$o"; exit 0 ;; esac
printf '%s\n' '[Adblock Plus 2.0]' '||ads.example^' '||cdn.example^$third-party,domain=yt.example|bank.example' '@@||good.ads.example^' > "$o"
X
    chmod +x /tmp/bin/curl
    # what the page is told: names in force, lists missing, a download is running
    told(){ router update_status >/dev/null 2>&1; python3 -c "import json; b = json.load(open('/www/user/awg_status.htm'))['blk']; print(b['dom'], b['miss'], b['load'])"; }
    lists(){ settings <<X
awg_default_policy direct
awg_$1 $(printf '%s' "$2" | openssl base64 -A)
X
    }
    fetched(){ _n=0; while [ -d /tmp/.awg_geolock ] && [ $_n -lt 300 ]; do usleep 50000; _n=$((_n+1)); done; settle; }
    d=/opt/amneziawg/geo/domains; old=$(router url_key https://lists.example/old.txt)
    printf '%s\n' ads.example cdn.example yt.example bank.example > $d/userurl_$old.txt      # the filter taken apart word by word
    lists geo_custom_urls https://lists.example/old.txt; apply; running ensure_geo
    is 'an old copy in a policy stays' "$(cat /tmp/curl.log 2>/dev/null)" ""
    lists blk_urls https://lists.example/old.txt; apply
    is 'on the block lists it counts as missing' "$(rcode A yt.example) $(told)" "NOERROR 0 1 False"
    running ensure_geo; sleep 1; is 'being downloaded' "$(told)" "0 1 True"
    fetched; is 'there' "$(told)" "1 0 False"
    is 'and in force' "$(rcode A ads.example) $(rcode A good.ads.example) $(rcode A yt.example)" "NXDOMAIN NOERROR NOERROR"
    running ensure_geo; is 'downloaded once' "$(grep -c . /tmp/curl.log)" 1
    lists blk_urls https://lists.example/gone.txt; apply; running ensure_geo; fetched
    is 'a link that leads nowhere' "$(told) $(grep -c gone /tmp/curl.log)" "0 1 False 1"
    running ensure_geo; is 'not asked for again at once' "$(told) $(grep -c gone /tmp/curl.log)" "0 1 False 1"
    lists blk_urls https://lists.example/plain.txt; apply; running ensure_geo; fetched
    is 'one name per line, no exceptions' "$(rcode A plain.example) $(rcode A yt.example) $(told)" "NXDOMAIN NOERROR 1 0 False"
}

# $1 = device, $2 = its address, $3 = where a listed name goes, $4 = where the others go
analyzer_geo(){ analyzer A 10 vpn direct; }
analyzer_direct(){ analyzer B 11 direct direct; }
analyzer_all(){ analyzer C 12 vpn vpn; }
analyzer(){
    ns=$1; listed=$3; other=$4
    printf '%s\n' 'local=/userlocal.example/' 'server=/silent.example/9.9.9.7' >> /tmp/dnsmasq.base      # (nobody listens there)
    settings <<X
$DEVICES
awg_geo_custom_domains yt.example
awg_blk_domains ads.example,junk.example
awg_blk_ips 5.5.5.0/24
awg_blk_allow good.ads.example
awg_analyze_device 192.168.50.$2
X
    apply; router do_analyze_start >/dev/null 2>&1; usleep 200000; settle
    dns $ns silent.example >/dev/null &
    for n in yt.example x.ads.example good.ads.example plain.example addr.example two.example cn.example userlocal.example; do dns $ns $n >/dev/null; dns $ns $n AAAA >/dev/null; done
    go $ns tcp 192.0.2.70 >/dev/null; go $ns udp 192.0.2.40 >/dev/null; go $ns tcp 5.5.5.5 >/dev/null
    sleep 5
    # name, what it was, where it goes, all its addresses
    row(){ python3 -c "
import json, sys
for e in json.load(open('/www/user/awg_analyze.htm'))['entries']:
    if (e['name'], e['proto'] == 'dns') == (sys.argv[1], sys.argv[2] == 'dns'): print(e['verdict'].replace('geo', 'vpn'), ','.join(sorted(e.get('ips', '').split(','))))" "$1" "$2"; }
    is "a listed name" "$(row yt.example dns)" "$listed 192.0.2.10"
    is "a blocked name" "$(row x.ads.example dns)" "block "
    is "the allowed name below it" "$(row good.ads.example dns)" "$other 192.0.2.30"
    is "a name whose address is blocked" "$(row addr.example dns)" "block 5.5.5.5"
    is "one address of two is blocked" "$(row two.example dns)" "$other 192.0.2.41,5.5.5.5"
    is "the name asked for, not the CDN's" "$(row cn.example dns) / $(row cn.example flow)" "$other 192.0.2.70 / $other "
    is "a name the user's own dnsmasq refuses is not ours, but there is no address" "$(row userlocal.example dns)" "noaddr "
    n=0; while [ -z "$(row silent.example dns)" ] && [ $n -lt 15 ]; do sleep 1; n=$((n+1)); done
    is "a name the DNS server does not answer" "$(row silent.example dns)" "nodns "
    # the query log is cut in place: dnsmasq keeps writing to the file it has open
    log=$(sed -n 's/^log-facility=//p' /opt/amneziawg/dnsmasq_analyze.conf); inode=$(ls -i "$log" | awk '{print $1}')
    awk 'BEGIN { for (i = 0; i < 4000; i++) print "Dec 24 02:00:00 dnsmasq[1]: 9" i " 192.168.50.99/1234 query[A] filler" i ".example from 192.168.50.99" }' >> "$log"
    size=$(wc -c < "$log"); sleep 4
    is "the log was cut in place" "$(ls -i "$log" | awk '{print $1}') $([ $(wc -c < "$log") -lt $size ] && echo smaller)" "$inode smaller"
    dns $ns late.example >/dev/null; sleep 4; is "names asked for after that" "$(row late.example dns | cut -d' ' -f1)" "$other"
    router do_analyze_stop >/dev/null 2>&1; usleep 300000; settle
    is "stopped, nothing left over" "$(ls /tmp/.awg_analyze_map* /tmp/.awg_analyze_seen* 2>/dev/null | wc -l) $(grep -c analyze /jffs/configs/dnsmasq.conf.add)" "0 0"
}

xray(){
    # a transparent proxy that takes every TCP packet from the LAN, wired like XRAYUI
    cp "$(readlink -f "$(which python3)")" /tmp/bin/xray; /tmp/bin/xray /src/tests/lab/blocking-docker.py tproxy & usleep 400000
    ip rule add fwmark 0x10000/0x10000 lookup 77 prio 19; ip route add local default dev lo table 77
    iptables -t mangle -N XRAYUI; iptables -t mangle -A XRAYUI -d 192.168.0.0/16 -j RETURN; iptables -t mangle -A XRAYUI -m addrtype --dst-type LOCAL -j RETURN
    iptables -t mangle -A XRAYUI -p tcp -j TPROXY --on-port 12345 --tproxy-mark 0x10000/0x10000; iptables -t mangle -A PREROUTING -i br0 -j XRAYUI
    is 'the proxy takes everything' "$(go B tcp 192.0.2.40)" xray
    settings <<X
$DEVICES
awg_geo_custom_ips 192.0.2.50
awg_blk_domains ads.example
awg_blk_ips 5.5.5.0/24
awg_blk_allow 5.5.5.7
X
    apply
    is 'a listed address still goes through the VPN' "$(go A tcp 192.0.2.50)" vpn
    is 'a direct device is left to the proxy' "$(go B tcp 192.0.2.40)" xray
    for h in A B C D; do is "$h: a blocked address" "$(go $h tcp 5.5.5.5)" "$NO"; done
    is 'the allowed address is left to the proxy' "$(go B tcp 5.5.5.7)" xray
    iptables -D FORWARD ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK
    is 'the rule in FORWARD is missing: through the tunnel, not past it' "$(go B tcp 5.5.5.5)" vpn
    settings <<X
$DEVICES
awg_geo_custom_ips 192.0.2.50
X
    apply
    is 'lists cleared: the proxy again' "$(go B tcp 5.5.5.5) $(iptables -t mangle -S AWG_PRIO | grep -c awg_blk) $(ipset list -n | grep -c blk)" "xray 0 0"
}

# The chain that marks the packets is gone. The firmware does that when it loads the mangle table anew for traditional
# QoS or the bandwidth limiter, and with "service restart_qos" nobody calls firewall-start afterwards. Nothing of the
# watchdog is replaced here: its own look at the tunnel, the real locks, the real rebuild.
watchdog(){
    cp "$(readlink -f "$(which python3)")" /tmp/bin/amneziawg-go; /tmp/bin/amneziawg-go -c 'import time; time.sleep(600)' &
    settings <<X
$DEVICES
awg_geo_custom_domains yt.example
awg_watchdog_hosts 192.0.2.10
X
    qos(){ printf '%s\n' '*mangle' ':PREROUTING ACCEPT [0:0]' ':FORWARD ACCEPT [0:0]' ':QOSO0 - [0:0]' '-A FORWARD -o wan -j QOSO0' COMMIT | iptables-restore; }
    tick(){ : > /www/user/awg_log.htm; router do_watchdog >/dev/null 2>&1; settle; }
    # how often the rules were put up anew, and what the watchdog had to say about them
    said(){ echo "$(journal | grep -c 'Firewall/routes re-applied') $(journal | sed -n 's/.*WATCHDOG: .*marking \([^,]*\).*/\1/p')"; }
    chains(){ echo "$(iptables -t mangle -S PREROUTING | grep -c -- '^-A PREROUTING -j AWG$') $(iptables -t mangle -S AWG 2>/dev/null | grep -c MARK)"; }
    apply; rules=$(chains); tick                    # the first round puts up the base rules of do_start, which the lab leaves out
    is 'a listed name' "$(visit A yt.example)" vpn
    tick; is 'all is well: nothing to do' "$(journal)" ''
    qos; is 'QoS has loaded the table anew: past the VPN' "$(visit A yt.example) $(chains)" 'isp 0 0'
    tick; is 'one round of the watchdog: rebuilt once' "$(said)" '1 incomplete (mangle chain AWG'
    is '…through the VPN again' "$(visit A yt.example) $(chains)" "vpn $rules"
    tick; is '…and the next round leaves it alone' "$(said)" '0 '
    iptables -t mangle -F; tick; is 'the table was only emptied' "$(said) $(chains)" "1 incomplete (mangle PREROUTING hook $rules"
    qos; : > /www/user/awg_log.htm; router do_firewall_restart fast >/dev/null 2>&1; settle
    is 'the same through the firewall-start script' "$(said) $(visit A yt.example)" '1  vpn'

    # The bandwidth limiter does the same, and takes the devices with a limit out of PREROUTING before our jump is reached
    # (more on that in the scenarios limiter_*).
    restart_qos 192.168.50.10=0:8000:4000 192.168.50.12=1:8000:4000; tick
    is 'the bandwidth limiter: rebuilt once, and a device with a limit goes through the VPN as well' \
        "$(said) $(chains) $(visit A yt.example) $(visit C yt.example)" "1 incomplete (mangle chain AWG $rules vpn vpn"
    restart_qos; tick; is '…switched off again: the firmware only empties the table' "$(said) $(visit A yt.example)" '1 incomplete (mangle PREROUTING hook vpn'

    flock /run/xtables.lock sleep 60 & usleep 200000; tick; kill $(pidof sleep) 2>/dev/null; usleep 200000
    is 'somebody holds the lock of iptables all the time: hands off' "$(said | cut -d: -f1) $(chains)" "0 probe inconclusive (iptables -C rc=4 $rules"

    # Somebody else restarts the firewall at the same time. First: it begins while the watchdog waits for an answer
    # through the tunnel, and takes long enough to have the rules down when the watchdog looks for them.
    other="AWG_LIB_MODE=1 sh -c '. \"\$0\"; PATH=\"/tmp/bin:\$PATH\"; do_firewall_restart' \"\$SCRIPT\" >/dev/null 2>&1"
    cat > /tmp/bin/ping <<X
#!/bin/sh
rm /tmp/bin/ping; ( $other; echo > /tmp/other ) &
n=0; while [ ! -f /tmp/down ] && [ \$n -lt 200 ]; do usleep 50000; n=\$((n+1)); done
exec ping "\$@"
X
    printf '%s\n' '#!/bin/sh' 'iptables -t mangle -S AWG >/dev/null 2>&1 || { rm /tmp/bin/ip; echo > /tmp/down; sleep 8; }' \
        "exec $(which ip) \"\$@\"" > /tmp/bin/ip
    chmod +x /tmp/bin/ping /tmp/bin/ip; tick
    n=0; while [ ! -f /tmp/other ] && [ $n -lt 300 ]; do usleep 100000; n=$((n+1)); done; settle
    is 'an operation has them down: rebuilt once, and not by the watchdog' "$(said) $(journal | grep -c '\[watchdog\]') $(ls /tmp/down) $(chains) $(visit A yt.example)" "1  0 /tmp/down $rules vpn"
    # Then: it comes and goes before the lock is the watchdog's (which gets the block lists ready meanwhile).
    echo 'awg_blk_domains ads.example' >> /jffs/addons/custom_settings.txt; apply; qos
    printf '%s\n' '#!/bin/sh' "case \"\$*\" in *.conf.w*) rm /tmp/bin/mkdir; $other ;; esac" 'exec /bin/mkdir "$@"' > /tmp/bin/mkdir; chmod +x /tmp/bin/mkdir
    tick; is 'an operation has put them up meanwhile: rebuilt once, and not by the watchdog' \
        "$(said) $(journal | grep -c 'nothing to re-apply') $(ls /tmp/bin/mkdir 2>/dev/null) $(chains) $(visit A yt.example)" "1 incomplete (mangle chain AWG 1  $rules vpn"
}

# The firmware restarts its firewall while an operation of ours fills the tables: it empties them as a whole (or spares
# the marks), and its firewall-start script comes when that operation is over, or still at work, or not at all (watchdog).
midway(){
    cp "$(readlink -f "$(which python3)")" /tmp/bin/amneziawg-go; /tmp/bin/amneziawg-go -c 'import time; time.sleep(600)' &
    ipt=$(which iptables); empty="$ipt -t mangle -F"; hook="AWG_LIB_MODE=1 sh -c '. \"\$0\"; PATH=\"/tmp/bin:\$PATH\"; do_firewall_restart fast' \"\$SCRIPT\" >/dev/null 2>&1"
    # $1 = with or without a phone, .13
    devices(){ settings <<X
$DEVICES${1:-}
awg_geo_custom_domains yt.example
awg_watchdog_hosts 192.0.2.10
X
    }
    phone=';192.168.50.13,phone,vpn_geo,'
    clear(){ : > /www/user/awg_log.htm; rm -f /tmp/hit /tmp/hooked; }
    tick(){ router do_watchdog >/dev/null 2>&1; settle; }
    start(){ router do_firewall_restart fast >/dev/null 2>&1; settle; }
    # The next call of program $1 with "$2" in it is the moment; $3 = what the firmware does then.
    hit(){ clear; printf '%s\n' '#!/bin/sh' "case \"\$*\" in *'$2'*) rm /tmp/bin/$1; echo > /tmp/hit; $3 ;; esac" "exec $(which $1) \"\$@\"" > /tmp/bin/$1; chmod +x /tmp/bin/$1; }
    # the rules in the chain, the jump to it, the masquerading of the tunnel; where A and the phone go
    now(){ echo "$(iptables -t mangle -S AWG 2>/dev/null | grep -c '^-A') $(iptables -t mangle -S PREROUTING | grep -c -- '-j AWG$') $(iptables -t nat -S POSTROUTING | grep -c awg0) $(visit A yt.example) $(visit D yt.example)"; }
    was_hit(){ [ -f /tmp/hit ] || echo 'NOT HIT, '; }

    devices "$phone"; apply; tick; whole=$(now)
    is 'undisturbed' "$whole" "$(iptables -t mangle -S AWG | grep -c '^-A') 1 1 vpn vpn"
    for by in start tick; do
        devices; apply; devices "$phone"; hit iptables '-A AWG -s 192.168.50.13' "$empty"; apply
        is "$by: an Apply is hit between two devices: nobody takes that for whole" "$(was_hit)$(now | cut -d' ' -f2-4)" '0 1 isp'
        $by; is "$by: …and it is put right" "$(now)" "$whole"
        hit logger 'Policies unchanged' "$empty"; apply
        is "$by: an Apply that has nothing to change is hit" "$(was_hit)$(journal | grep -c 'Policies unchanged') $(now)" '1 0 0 1 isp isp'
        $by; is "$by: …and it is put right, too" "$(now)" "$whole"
    done
    # The script comes in while the operation is at work, and the masquerading is gone, which that one has put up long
    # ago. $2 = the moment, $3 = what happens to the marks, $4 = how often they are put up, how often found in place
    with_script(){
        hit iptables "$2" "$3; $ipt -t nat -D POSTROUTING -o awg0 -j MASQUERADE; ( $hook; echo > /tmp/hooked ) & sleep 2"
        router do_firewall_restart >/dev/null 2>&1
        n=0; while [ ! -f /tmp/hooked ] && [ $n -lt 400 ]; do usleep 100000; n=$((n+1)); done; settle
        is "$1" "$(was_hit)$(journal | grep -c 'Firewall/routes re-applied') $(journal | grep -c 'nothing to re-apply') $(now)" "$4 $whole"
    }
    with_script 'the script waits for the operation, and puts up anew what that one has lost' '-A AWG -s 192.168.50.13' "$empty" '2 0'
    with_script 'hit before the chain: the operation puts it up whole, the script sees to the masquerading only' '-t mangle -N AWG' "$empty" '1 1'
    with_script 'the firmware spares the marks (3006): the script waits all the same, and sees to the masquerading' '-A AWG -s 192.168.50.13' true '1 1'
}

# Somebody else is at iptables in the very moment in which a marking rule of ours goes in. No program there waits for
# the lock: the call ends with 4. $WHO = which calls find it taken, each of them once; $LONG = for how many seconds.
lock_taken(){
    cp "$(readlink -f "$(which python3)")" /tmp/bin/amneziawg-go; /tmp/bin/amneziawg-go -c 'import time; time.sleep(600)' &
    ipt=$(which iptables); all(){ iptables -t mangle -S AWG | grep '^-A'; }; anew(){ : > /www/user/awg_log.htm; echo > /tmp/.awg_chain_sig; }
    cat > /tmp/bin/iptables <<X
#!/bin/sh
. /tmp/who
case "\$*" in \$WHO) k=/tmp/held/\$LONG.\$(echo "\$*" | md5sum | cut -c1-9); mkdir -p /tmp/held; mkdir \$k 2>/dev/null && { flock /run/xtables.lock sleep \$LONG >/dev/null 2>&1 & usleep 60000; } ;; esac
exec $ipt "\$@"
X
    echo 'WHO=nobody' > /tmp/who; chmod +x /tmp/bin/iptables
    settings <<X
awg_default_policy vpn_geo
awg_clients 192.168.50.10,laptop,vpn_geo,;192.168.50.11,tv,direct,;192.168.50.12,ps,vpn_all,AA:BB:CC:DD:EE:0C;192.168.50.13,phone,vpn_geo,
awg_geo_custom_ips 9.0.0.0/8
awg_watchdog_hosts 192.0.2.10
X
    apply; all > /tmp/whole; n=$(wc -l < /tmp/whole)
    is 'undisturbed' "$([ $n -ge 10 ] && echo many) $(go D tcp 9.0.0.9) $(go D tcp 5.0.0.9)" 'many vpn isp'
    anew; echo "WHO='*-A AWG *'; LONG=0.3" > /tmp/who; apply
    is 'the lock is taken for a moment when each of them goes in: none is lost' "$(ls /tmp/held | wc -l) $(all | cmp - /tmp/whole && echo whole)" "$n whole"
    phone="WHO='*-A AWG -s 192.168.50.13*MARK*'"
    anew; echo "$phone; LONG=4" > /tmp/who; apply
    is 'for longer than anybody waits: the phone goes past the VPN, and that is said' "$(go D tcp 9.0.0.9) $(journal | grep -c 'WARNING: iptables was busy for too long')" 'isp 1'
    apply; is '…the next Apply does not take that for whole' "$(all | cmp - /tmp/whole && echo whole) $(go D tcp 9.0.0.9)" 'whole vpn'
    anew; echo "$phone; LONG=4.1" > /tmp/who; apply; sleep 2; : > /www/user/awg_log.htm; router do_watchdog >/dev/null 2>&1; settle
    is '…nor does the watchdog' "$(all | cmp - /tmp/whole && echo whole) $(journal | grep -c 'WATCHDOG: routing/marking incomplete (a rule of chain AWG')" 'whole 1'
}

# The field case behind 1.5.35: "DNS via tunnel" is on, and the DNS server of the VPN does not answer for some sites (here
# .ru) that go past the tunnel. All the rest is as it should be. Who cannot open them, and who says why?
tunnel_dns(){
    postconf; ip rule add from 10.8.0.2 lookup 300 prio 100
    # the firmware names its DNS servers in files, which our line in dnsmasq.postconf takes out
    echo server=9.9.9.9 > /tmp/resolv.dnsmasq; echo nameserver 9.9.9.9 > /tmp/resolv.conf
    sed -i '/^no-resolv$/d; s#^server=9.9.9.9$#servers-file=/tmp/resolv.dnsmasq\nresolv-file=/tmp/resolv.conf#' /tmp/dnsmasq.base
    ip -n S addr add 100.64.0.1/32 dev lo; ip -n S route add local 100.64.0.0/24 dev lo; echo 100.64.0.1 > /opt/amneziawg/awg0.dns
    printf '%s\n' no-resolv no-hosts bind-interfaces listen-address=100.64.0.1 cache-size=0 local-ttl=60 'address=/#/192.0.2.250' address=/yt.example/192.0.2.10 server=/ru/100.64.0.99 > /tmp/vpn.conf
    ip netns exec S /tmp/bin/updns -C /tmp/vpn.conf --pid-file=/tmp/vpn.pid
    printf '%s\n' '#!/bin/sh' 'for a; do case "$a" in *:443:*) case "$(python3 /src/tests/lab/blocking-docker.py try tcp "${a##*:}" 443)" in isp) printf 200; exit 0 ;; esac; exit 28 ;; esac; done; exit 7' > /tmp/bin/curl; chmod +x /tmp/bin/curl
    report(){ AWG_LIB_MODE=1 sh -c '. "$0"; PATH="/tmp/bin:$PATH"; is_running(){ :; }; diag_tunnel_probes' "$SCRIPT" > /tmp/report 2>&1; }
    everybody(){ for n in A B D; do visit $n ya.ru; done | tr '\n' ' '; }
    with(){ settings <<X
awg_default_policy direct
awg_clients 192.168.50.10,laptop,vpn_geo,;192.168.50.11,tv,direct,
awg_geo_custom_domains yt.example
awg_watchdog_hosts 192.0.2.10
awg_tunnel_dns $1
X
        apply; }
    with 1; is 'a site on the lists' "$(visit A yt.example)" vpn
    is 'a Russian one: the Geo device, one that goes direct, one without a rule' "$(everybody)" 'nodns nodns nodns '
    report; is 'the report compares and says it' "$(grep -c '\.ru : NO ADDRESS; the DNS server on the WAN says 192.0.2.250, and that opens' /tmp/report) $(grep -c 'NOTE: the DNS servers of the VPN (100.64.0.1) gave no usable address for 4 of 4' /tmp/report)" '4 1'
    echo 'server=/ru/9.9.9.9' >> /jffs/configs/dnsmasq.conf.add; service restart_dnsmasq
    is 'the way out that keeps the option: a line of the user, who asks somebody else about .ru' "$(everybody) $(visit A yt.example)" 'isp isp isp  vpn'
    sed -i '/^server=/d' /jffs/configs/dnsmasq.conf.add; service restart_dnsmasq; is '…and without it again' "$(visit D ya.ru)" nodns
    # The other kind, and what the tester had: an address of the VPN's own proxies, the same one for sites on the lists. It
    # opens, but the Geo device takes it through the VPN, and nobody else sees that anything is wrong.
    kill $(cat /tmp/vpn.pid); sed -i 's#^server=/ru/.*#address=/ru/192.0.2.77#; s#^address=/yt.example/.*#address=/yt.example/192.0.2.77#' /tmp/vpn.conf
    ip netns exec S /tmp/bin/updns -C /tmp/vpn.conf --pid-file=/tmp/vpn.pid; service restart_dnsmasq
    is 'the same address for a site on the lists and for Russian ones' "$(visit A yt.example) / $(everybody)" 'vpn / vpn isp isp '
    report; is '…and the report says it' "$(grep -c '\.ru -> 192.0.2.77 : opens (http 200) \[Geo policy 1 sends this address into the VPN, but not 192.0.2.250' /tmp/report) $(grep -c 'NOTE: the DNS servers of the VPN (100.64.0.1) named addresses for 4 of 4 Russian sites' /tmp/report)" '4 1'
    with 0; is 'the option is off' "$(everybody) $(visit A yt.example)" 'isp isp isp  vpn'
    report; is '…and so says the report' "$(grep -c '\.ru -> 192.0.2.250 : opens (http 200)' /tmp/report) $(grep -c NOTE: /tmp/report)" '4 0'
}

# The other networks of the home: the guests (G) and somebody who has come home through the VPN server of the firmware (R,
# 10.8.1.2 behind an interface called tun21). Devices that go into the tunnel have to reach them, and to answer them.
segments(){
    cp "$(readlink -f "$(which python3)")" /tmp/bin/amneziawg-go; /tmp/bin/amneziawg-go -c 'import time; time.sleep(600)' &
    ip netns add R; ip link add tun21 type veth peer name eth0 netns R
    remote(){ ip addr add 10.8.1.1/24 dev tun21; ip link set tun21 up; echo 0 > /proc/sys/net/ipv4/conf/tun21/rp_filter; }
    for d in -i -o; do iptables -I FORWARD $d tun21 -j ACCEPT; done      # as the firmware does for its server
    remote; ip -n R link set lo up; ip -n R addr add 10.8.1.2/24 dev eth0; ip -n R link set eth0 up; ip -n R route add default via 10.8.1.1
    ping1(){ ip netns exec $1 ping -c1 -W1 $2 >/dev/null 2>&1 && printf 'ok ' || printf 'dead '; }
    # R to the devices A, B, C, D, then A and C to the guest
    reach(){ for h in 10 11 12 13; do ping1 R 192.168.50.$h; done; ping1 A 192.168.60.10; ping1 C 192.168.60.10; }
    all='ok ok ok ok ok ok '; is 'before anything of ours' "$(reach)" "$all"
    for m in vpn direct; do for d in direct vpn_all; do
        settings <<X
awg_default_policy $d
awg_clients 192.168.50.10,laptop,vpn_geo,;192.168.50.11,tv,direct,;192.168.50.12,ps,vpn_all,
awg_geo_mode $m
awg_geo_custom_ips 9.0.0.0/8
awg_watchdog_hosts 192.0.2.10
X
        apply; is "Geo mode $m, default policy $d" "$(reach)$(go C tcp 5.0.0.9)" "${all}vpn"
    done; done
    ip link set tun21 down; ip addr flush dev tun21; is 'the VPN server of the firmware is off: its route has gone with it' "$(ip route show table 300 | grep -c tun21)" 0
    remote; router do_watchdog >/dev/null 2>&1; settle; is '…on again: the next round of the watchdog puts it back' "$(reach)" "$all"
    r=$(ip route show table 300); router do_watchdog >/dev/null 2>&1; settle; is '…and the one after that has nothing to do' "$([ "$r" = "$(ip route show table 300)" ] && echo same)" same
    # A row of the device list may name a whole network. It goes by the marks, and the row of a device in it counts more.
    rules(){ ip rule | grep -c 'from 192.168.[56]0.0/24'; }
    settings <<X
awg_default_policy direct
awg_clients 192.168.60.0/24,guests,vpn_all,
awg_watchdog_hosts 192.0.2.10
X
    apply; is 'the guests as one row: all traffic' "$(go G tcp 5.0.0.9) $(go D tcp 5.0.0.9) $(rules)" 'vpn isp 0'
    apply; is '…and after another Apply' "$(go G tcp 5.0.0.9) $(go D tcp 5.0.0.9) $(rules)" 'vpn isp 0'
    sed -i 's/,vpn_all,/,direct,/; s/^awg_default_policy.*/awg_default_policy vpn_all/' /jffs/addons/custom_settings.txt
    apply; is '…directly, against the default policy' "$(go G tcp 5.0.0.9) $(go D tcp 5.0.0.9)" 'isp vpn'
    sed -i 's/^awg_clients.*/awg_clients /' /jffs/addons/custom_settings.txt
    apply; is '…and the row is gone' "$(go G tcp 5.0.0.9)" 'vpn'
    for c in 'direct vpn_all' 'vpn_geo direct' 'vpn_all direct'; do
        settings <<X
awg_default_policy ${c% *}
awg_clients 192.168.50.0/24,home,${c#* },;192.168.50.10,laptop,vpn_geo,;192.168.50.11,tv,direct,;192.168.50.12,ps,vpn_all,
awg_geo_custom_ips 9.0.0.0/8
awg_watchdog_hosts 192.0.2.10
awg_webrtc vpn
X
        apply; [ "${c#* }" = direct ] && n=isp || n=vpn
        is "default ${c% *}, the home network ${c#* }: each device goes by its own row, the others by the network's" \
            "$(go A tcp 9.0.0.9) $(go A tcp 5.0.0.9) $(go A stun 5.0.0.9) $(go B tcp 9.0.0.9) $(go C tcp 5.0.0.9) $(go D tcp 9.0.0.9) $(go D tcp 5.0.0.9)" "vpn isp vpn isp vpn $n $n"
        is '…and the router itself stays out of it' "$(ip route get 5.0.0.9 from 192.168.50.1 | grep -c awg0) $(rules)" '0 0'
    done
    settings <<X
awg_default_policy direct
awg_clients 192.168.50.0/24,home,vpn_all,;192.168.50.8/30,two,direct,;192.168.50.13/24,mask,direct,
awg_watchdog_hosts 192.0.2.10
X
    apply; is 'a smaller network counts more than the one around it, and a device with the mask of its network takes nobody along' "$(go A tcp 5.0.0.9) $(go C tcp 5.0.0.9) $(go D tcp 5.0.0.9)" 'isp vpn vpn'
    settings <<X
awg_default_policy direct
awg_clients 192.168.50.0/24,home,vpn_geo,;192.168.50.12,ps,vpn_all,
awg_geo_custom_ips 9.0.0.0/8
awg_watchdog_hosts 192.0.2.10
awg_webrtc block
X
    apply; is 'STUN is refused to the Geo devices of a network, not to one that goes into the VPN as a whole' "$(go C stun 5.0.0.9) $(go D stun 5.0.0.9 | cut -d' ' -f1) $(go D tcp 9.0.0.9)" 'vpn none vpn'
}

. /src/tests/lab/limiter.sh

"$AWG_LAB_IN"
[ -z "$V" ] || journal | tail -60
echo "$OKS passed, $BAD failed"
[ $BAD = 0 ]; rc=$?
kill $(cat /tmp/up.pid /tmp/dm.pid 2>/dev/null) 2>/dev/null
exit $rc
