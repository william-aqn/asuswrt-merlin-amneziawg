#!/bin/sh
# Изолированные регрессии: таблица 300 и остальные сети дома (1.5.35): sh tests/local-routes.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/local-routes.sh
# Функции берутся из рабочего скрипта, ip подменён и отвечает словами iproute2. Роутер, сеть и права root не нужны.
# То же с настоящими маршрутами и пакетами: sh tests/lab/blocking-docker.sh segments
set -eu
REPO=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
SRC=${TEST_SOURCE:-"$REPO/addon/amneziawg.sh"}
TEST_SHELL=${TEST_SHELL:-sh}
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT
trap 'exit 1' HUP INT TERM
LC_ALL=C; export TEST_TMP LC_ALL

fail(){ echo "FAIL: $*" >&2; exit 1; }
assert_eq(){ [ "$1" = "$2" ] || fail "$3: expected
[$2]
got
[$1]"; }
extract(){ sed -n "/^$1(){/,/^}/p" "$SRC"; }
run_case(){ $TEST_SHELL "$TEST_TMP/case.sh" > "$TEST_TMP/result" 2> "$TEST_TMP/errors" || { cat "$TEST_TMP/result" "$TEST_TMP/errors" >&2; fail "case exited ($1)"; }; assert_eq "$(cat "$TEST_TMP/errors")" '' "$1: nothing on stderr"; }

# 1. Какие маршруты попадают в таблицу туннеля ------------------------------------------------------
{ extract local_routes_sync; echo "RT_TABLE=300; T=$TEST_TMP"; } > "$TEST_TMP/case.sh"
grep -q '^local_routes_sync(){' "$TEST_TMP/case.sh" || fail 'local_routes_sync not found in the script'
cat >> "$TEST_TMP/case.sh" <<'EOF'
ip(){
    case "$*" in
        'route show table main') cat "$T/main" ;;
        'route show table 300') cat "$T/300" ;;
        'route replace '*' table 300') shift 2; echo "+ $*"; echo "${*% table 300} scope link" >> "$T/300" ;;
        *) echo "what is: ip $*?" ;;
    esac
}
cat > "$T/300" <<X
0.0.0.0/1 dev awg0 scope link
128.0.0.0/1 dev awg0 scope link
192.168.50.0/24 dev br0 scope link
blackhole default metric 1000
X
cat > "$T/main" <<X
default via 100.64.0.1 dev eth0
10.0.0.0/8 via 10.55.0.1 dev vlan835
10.6.0.2 dev wgs1 scope link
10.8.0.0/24 dev tun21 proto kernel scope link src 10.8.0.1
10.9.0.0/24 dev awgs0 proto kernel scope link src 10.9.0.1
10.14.0.2 dev awg0 proto kernel scope link src 10.14.0.2
10.77.0.0/16 dev wgc1 scope link
10.8.8.0/24 dev tun11 proto kernel scope link src 10.8.8.2
100.64.0.0/24 dev eth0 proto kernel scope link src 100.64.0.7
127.0.0.0/8 dev lo scope link
172.20.0.0/24 via 10.8.0.2 dev tun21
192.168.50.0/24 dev br0 proto kernel scope link src 192.168.50.1
192.168.101.0/24 dev br1 proto kernel scope link src 192.168.101.1
192.168.52.0/24 dev br52 proto kernel scope link src 192.168.52.1
192.168.2.0/24 dev wl0.1 proto kernel scope link src 192.168.2.1
192.168.2.0/24 dev wl1.1 proto kernel scope link src 192.168.2.2 metric 5
203.0.113.9 via 100.64.0.1 dev eth0
X
echo '# the networks of the home, and nothing that leads outside'; local_routes_sync; echo "rc $?"
echo '# once more'; local_routes_sync
echo '# a home without any'; grep -v 'dev \(wgs1\|tun21\|br1\|br52\|wl[01].1\)' "$T/main" > "$T/few"; cat "$T/few" > "$T/main"; local_routes_sync
echo '# the tables cannot be listed'; ip(){ [ "$2" != show ] || return 2; echo "+ $*"; }; local_routes_sync; echo "rc $?"
EOF
grep -q 'wl1.1' "$TEST_TMP/case.sh" || fail 'the second way to one network is not in the table'
run_case routes
assert_eq "$(cat "$TEST_TMP/result")" '# the networks of the home, and nothing that leads outside
+ 10.6.0.2 dev wgs1 table 300
+ 10.8.0.0/24 dev tun21 table 300
+ 172.20.0.0/24 via 10.8.0.2 dev tun21 table 300
+ 192.168.101.0/24 dev br1 table 300
+ 192.168.52.0/24 dev br52 table 300
+ 192.168.2.0/24 dev wl0.1 table 300
rc 0
# once more
# a home without any
# the tables cannot be listed
rc 0' 'the routes'
echo 'PASS: guest networks and the clients of the VPN servers of the firmware get into table 300, nothing else does'

# 2. Кто об этом заботится: каждый запуск и «Применить», каждый firewall-start и каждый обход сторожа ----
for _f in setup_firewall heal_base_rules; do
    [ "$(extract $_f | grep -c '^    local_routes_sync$')" = 1 ] || fail "$_f has to call local_routes_sync once"
done
echo 'PASS: a network that comes later is seen to as well'

# 3. Строка списка устройств может назвать целую сеть. Она работает метками, после устройств: правило ip rule на всю
#    сеть было бы сильнее строки устройства из неё и забирало бы в туннель ответы самого роутера ------------------
{ extract save_clients; extract server_peer_policy_entries; echo 'wanted(){'; extract setup_firewall | sed -n '/^        if \[ -f "\$CLIENTS_FILE" \]; then$/,/^        fi$/p'; echo '}'
  echo 'rules(){'; extract setup_firewall | sed -n '/^    # --- Per-device rules/,/^    # --- Default policy/p'; echo '}'; } > "$TEST_TMP/case.sh"
grep -q 'prio 97' "$TEST_TMP/case.sh" || fail 'the list of the wanted ip rules was not found in setup_firewall'
cat >> "$TEST_TMP/case.sh" <<'EOF'
RT_TABLE=300; AWG_CHAIN=AWG; FWMARK=0x100; CLIENTS_FILE="$TEST_TMP/clients"
get_setting(){ [ "$1" != awg_clients ] || echo "$ROWS"; }
log_msg(){ case "$*" in WARNING*) echo "$*" ;; esac; }; geo_policy_of_ref(){ echo 1; }; geo_mode(){ echo vpn; }; emit_geo_rules(){ shift; echo "chain: $* -> Geo"; }
chain_ipt(){ echo "chain: $*"; }; ip_rule_replace(){ echo "rule: $*"; }
say(){ for default_policy in direct vpn_geo; do echo "# default $default_policy: $1"; ROWS=$2; save_clients; rules; echo '- wanted'; wanted; done; }
say 'networks and devices in them' '192.168.50.0/24,home,vpn_all;192.168.61.0/24,office,direct;192.168.50.11,tv,direct;192.168.50.12,ps,vpn_all;192.168.50.13,phone,vpn_geo'
say 'no network' '192.168.50.11,tv,direct;192.168.50.x,typo,vpn_all'
echo '# the more exact row counts more'; ROWS='0.0.0.0/0,all,direct;192.168.50.0/24,home,vpn_all;192.168.50.7,cam,direct;192.168.50.128/25,iot,direct;192.168.50.9/32,tv,vpn_geo;192.168.0.0/16,x,direct;192.168.60.0/24,guests,vpn_all;10.0.0.0/8,y,direct'; save_clients; cat "$CLIENTS_FILE"
echo '# one device with the mask of its network'; default_policy=vpn_geo; ROWS=' 192.168.50.11/24 ,tv, direct;192.168.50.12/24,ps,vpn_all;192.168.50.13/24,phone,vpn_geo;192.168.50.130/25,x,direct;192.168.50.128/25,iot,direct;192.168.50.0/33,typo,direct;192.168.300.0/24,typo,vpn_all;192.168.60.0/255.255.255.0,mask,vpn_all;192.168.50.14/24,pc,direct,AA:BB:CC:DD:EE:FF;192.168.50.15,laptop,direct'; save_clients; rules; echo '- wanted'; wanted
echo '# nothing else in the list'; ROWS='192.168.50.11/24,tv,direct'; save_clients; echo "[$(cat "$CLIENTS_FILE")]"
echo '# awk is of no use'; awk(){ return 139; }; ROWS='192.168.50.0/24,home,vpn_all;192.168.50.11,tv,direct'; save_clients; cat "$CLIENTS_FILE"
EOF
run_case rows
assert_eq "$(cat "$TEST_TMP/result")" '# default direct: networks and devices in them
chain: -A AWG -s 192.168.50.11 -j RETURN
rule: from 192.168.50.12 lookup 300 prio 99
chain: -s 192.168.50.13 -> Geo
chain: -A AWG -s 192.168.50.0/24 -j MARK --set-mark 0x100
chain: -A AWG -s 192.168.61.0/24 -j RETURN
- wanted
from 192.168.50.12 lookup 300 prio 99
# default vpn_geo: networks and devices in them
chain: -A AWG -s 192.168.50.11 -j RETURN
rule: from 192.168.50.11 lookup main prio 97
rule: from 192.168.50.12 lookup 300 prio 99
chain: -s 192.168.50.13 -> Geo
chain: -A AWG -s 192.168.50.0/24 -j MARK --set-mark 0x100
chain: -A AWG -s 192.168.61.0/24 -j RETURN
- wanted
from 192.168.50.11 lookup main prio 97
from 192.168.50.12 lookup 300 prio 99
# default direct: no network
rule: from 192.168.50.x lookup 300 prio 99
- wanted
# default vpn_geo: no network
chain: -A AWG -s 192.168.50.11 -j RETURN
rule: from 192.168.50.11 lookup main prio 97
rule: from 192.168.50.x lookup 300 prio 99
- wanted
from 192.168.50.11 lookup main prio 97
# the more exact row counts more
192.168.50.7,cam,direct
192.168.50.9/32,tv,vpn_geo
192.168.50.128/25,iot,direct
192.168.50.0/24,home,vpn_all
192.168.60.0/24,guests,vpn_all
192.168.0.0/16,x,direct
10.0.0.0/8,y,direct
0.0.0.0/0,all,direct
# one device with the mask of its network
WARNING: 192.168.50.11/24 in the device list is left out: that is one device with the mask of its network. Write 192.168.50.11 for the device, or 192.168.50.0/24 for the whole network
WARNING: 192.168.50.12/24 in the device list is left out: that is one device with the mask of its network. Write 192.168.50.12 for the device, or 192.168.50.0/24 for the whole network
WARNING: 192.168.50.130/25 in the device list is left out: that is one device with the mask of its network. Write 192.168.50.130 for the device, or 192.168.50.128/25 for the whole network
WARNING: 192.168.50.0/33 in the device list is left out: it cannot be read as a network. Write one like 192.168.50.0/24
WARNING: 192.168.300.0/24 in the device list is left out: it cannot be read as a network. Write one like 192.168.50.0/24
WARNING: 192.168.60.0/255.255.255.0 in the device list is left out: it cannot be read as a network. Write one like 192.168.50.0/24
chain: -A AWG -m mac --mac-source AA:BB:CC:DD:EE:FF -j RETURN
chain: -A AWG -s 192.168.50.15 -j RETURN
rule: from 192.168.50.15 lookup main prio 97
chain: -A AWG -s 192.168.50.128/25 -j RETURN
chain: -s 192.168.50.13/24 -> Geo
- wanted
from 192.168.50.15 lookup main prio 97
# nothing else in the list
WARNING: 192.168.50.11/24 in the device list is left out: that is one device with the mask of its network. Write 192.168.50.11 for the device, or 192.168.50.0/24 for the whole network
[]
# awk is of no use
192.168.50.0/24,home,vpn_all
192.168.50.11,tv,direct' 'rows of whole networks'
echo 'PASS: a row for a whole network goes by the marks, behind the devices in it and the smaller networks; a device with a mask is no network'
echo 'ALL PASS'
