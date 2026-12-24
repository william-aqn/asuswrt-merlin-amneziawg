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
203.0.113.9 via 100.64.0.1 dev eth0
X
echo '# the networks of the home, and nothing that leads outside'; local_routes_sync; echo "rc $?"
echo '# once more'; local_routes_sync
echo '# a home without any'; grep -v 'dev \(wgs1\|tun21\|br1\|br52\|wl0.1\)' "$T/main" > "$T/few"; cat "$T/few" > "$T/main"; local_routes_sync
echo '# the tables cannot be listed'; ip(){ [ "$2" != show ] || return 2; echo "+ $*"; }; local_routes_sync; echo "rc $?"
EOF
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

# 3. Строка списка устройств может назвать целую сеть: её правило не считается устаревшим -----------------
{ echo 'wanted(){'; extract setup_firewall | sed -n '/^        if \[ -f "\$CLIENTS_FILE" \]; then$/,/^        fi$/p'; echo '}'; } > "$TEST_TMP/case.sh"
grep -q 'prio 97' "$TEST_TMP/case.sh" || fail 'the list of the wanted ip rules was not found in setup_firewall'
cat >> "$TEST_TMP/case.sh" <<'EOF'
RT_TABLE=300; CLIENTS_FILE="$TEST_TMP/clients"
printf '%s\n' '192.168.50.11,tv,direct,' '192.168.60.0/24,guests,vpn_all,' '192.168.61.0/24,office,direct,' '192.168.50.12,ps,vpn_all,AA:BB:CC:DD:EE:FF' '192.168.50.x,typo,vpn_all,' '192.168.50.13,phone,vpn_geo,' > "$CLIENTS_FILE"
for default_policy in direct vpn_geo; do echo "# $default_policy"; wanted; done
EOF
run_case rows
assert_eq "$(cat "$TEST_TMP/result")" '# direct
from 192.168.60.0/24 lookup 300 prio 99
# vpn_geo
from 192.168.50.11 lookup main prio 97
from 192.168.60.0/24 lookup 300 prio 99
from 192.168.61.0/24 lookup main prio 97' 'the wanted rules'
echo 'PASS: a row for a whole network keeps its rule'
echo 'ALL PASS'
