#!/bin/sh
# Изолированные регрессии сторожа: видит ли он, что правила маркировки пропали: sh tests/watchdog-marks.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/watchdog-marks.sh
# do_watchdog, do_firewall_restart и проба awg_marks_state берутся из рабочего скрипта целиком. Роутер, сеть
# и права root не нужны: iptables подменён и отвечает кодами и словами версии 1.4.21 из Entware (сверено с
# исходниками её и прошивки, а также с настоящим 1.8.13). Те же случаи с настоящими iptables и ядром —
# tests/lab/blocking-docker.sh watchdog.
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
lib(){ : > "$TEST_TMP/lib.sh"; for _f in "$@"; do extract "$_f" >> "$TEST_TMP/lib.sh"; grep -q "^$_f(){" "$TEST_TMP/lib.sh" || fail "function $_f not found in the script"; done; }
run_case(){ $TEST_SHELL "$TEST_TMP/case.sh" > "$TEST_TMP/result" 2> "$TEST_TMP/errors" || { cat "$TEST_TMP/result" "$TEST_TMP/errors" >&2; fail "case exited ($1)"; }; assert_eq "$(cat "$TEST_TMP/errors")" '' "$1: nothing on stderr"; }

cat > "$TEST_TMP/mock.sh" <<'EOF'
AWG_CHAIN=AWG; AWG_PRIO_CHAIN=AWG_PRIO; RT_TABLE=300; IFACE=awg0; LOCKDIR="$TEST_TMP/lock"; W="$TEST_TMP"; CHAIN_SIG_FILE="$W/sig"
# What the kernel holds: the files chain, jump and route. "odd" = the chain has a rule iptables cannot print.
# "answers" = how the next calls end, one a line: 4 = the lock is taken, 139 = the program dies, - = as usual.
iptables(){
    _a=""; [ ! -s "$W/answers" ] || { _a=$(sed -n 1p "$W/answers"); sed 1d "$W/answers" > "$W/rest"; cat "$W/rest" > "$W/answers"; }
    case "$_a" in
        4) echo 'Another app is currently holding the xtables lock. Perhaps you want to use the -w option?' >&2; return 4 ;;
        139) return 139 ;;
    esac
    case "$*" in
        '-t mangle -C PREROUTING -j AWG')
            [ -f "$W/chain" ] || { echo "iptables v1.4.21: Couldn't load target \`AWG':No such file or directory" >&2; return 2; }
            [ -f "$W/jump" ] || { echo 'iptables: No chain/target/match by that name.' >&2; return 1; } ;;
        '-t mangle -S AWG')
            [ -f "$W/chain" ] || { echo 'iptables: No chain/target/match by that name.' >&2; return 1; }
            echo '-N AWG'
            [ ! -f "$W/odd" ] || { echo "Can't find library for match \`set'" >&2; return 1; } ;;
        '-t mangle -C PREROUTING -j AWG_PRIO') return 1 ;;
    esac
}
ip(){ [ "$*" != 'route show table 300' ] || [ ! -f "$W/route" ] || printf '%s\n' '0.0.0.0/1 dev awg0 scope link' '128.0.0.0/1 dev awg0 scope link'; }
put(){ for _i in "$@"; do echo > "$W/$_i"; done; }
del(){ for _i in "$@"; do rm -f "$W/$_i"; done; }
answers(){ printf '%s\n' "$@" > "$W/answers"; }
lock(){ mkdir -p "$LOCKDIR"; echo "${1:-$PPID}" > "$LOCKDIR/pid"; }              # somebody else, who is alive
unlock(){ rm -rf "$LOCKDIR"; }
fresh(){ del answers odd wd_state sig; unlock; put chain jump route; UP=1; DEAD=""; echo started > "$W/gen"; AWG_BIN=true; AT_PROBE=""; AT_WARM=""; AT_SLEEP=""; SLEPT=""; }
log_msg(){ echo "LOG: $*"; }
# Time passes only here, and something may happen meanwhile.
sleep(){ SLEPT="$SLEPT $1"; _c=$AT_SLEEP; AT_SLEEP=""; eval "$_c"; return 0; }
EOF

# 1. Проба ---------------------------------------------------------------------------------------
lib awg_marks_state
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
p(){ awg_marks_state; echo "$1: $? [$AWG_MARKS_MISSING] [$AWG_MARKS_ERR]"; fresh; }
fresh;                      p 'all there'
del jump;                   p 'the chain is empty and nobody jumps to it (iptables -F)'
del chain jump;             p 'the chain itself is gone (a table loaded anew, or -X)'
del route;                  p 'the route is gone'
echo short > "$W/sig";      p 'the build itself has noted that a rule is missing'
printf abc > "$W/sig";      p 'an ordinary fingerprint'
answers 4 4;                p 'the lock is taken'
answers 4 4; del chain jump; p 'the lock is taken and the chain is gone: not known yet'
answers 4 -;                p 'the lock was taken, the chain is there'
answers 4 -; del chain jump; p 'the lock was taken, the chain is gone'
answers - 4; del chain jump; p 'the second question found the lock taken'
answers 4 -; put odd;       p 'it ends with 1 over a rule it cannot print: the chain is there'
answers 139 139;            p 'the program dies'
EOF
run_case probe
L='iptables -C rc=4: Another app is currently holding the xtables lock. Perhaps you want to use the -w option?'
assert_eq "$(cat "$TEST_TMP/result")" "all there: 0 [] []
the chain is empty and nobody jumps to it (iptables -F): 1 [mangle PREROUTING hook] []
the chain itself is gone (a table loaded anew, or -X): 1 [mangle chain AWG] []
the route is gone: 1 [policy route in table 300] []
the build itself has noted that a rule is missing: 1 [a rule of chain AWG] []
an ordinary fingerprint: 0 [] []
the lock is taken: 2 [] [$L]
the lock is taken and the chain is gone: not known yet: 2 [] [$L]
the lock was taken, the chain is there: 2 [] [$L]
the lock was taken, the chain is gone: 1 [mangle chain AWG] []
the second question found the lock taken: 2 [] [iptables -C rc=2: iptables v1.4.21: Couldn't load target \`AWG':No such file or directory]
it ends with 1 over a rule it cannot print: the chain is there: 2 [] [$L]
the program dies: 2 [] [iptables -C rc=139: ]" 'the probe'
echo 'PASS: the probe tells a chain that is gone from a probe that failed'

# 2. Сторож целиком ------------------------------------------------------------------------------
lib awg_marks_state awg_marks_ok lock_held acquire_lock release_lock do_firewall_restart gen_current_is do_watchdog
grep -q '/tmp/\.awg_wd_beat' "$TEST_TMP/lib.sh" || fail 'the heartbeat has moved: point this test to its new place'
sed "s#/tmp/\.awg_#$TEST_TMP/#g; s#/tmp/\.\${IFACE}_#$TEST_TMP/#g" "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"; mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
grep -q '/tmp/\.' "$TEST_TMP/lib.sh" && fail 'a path of the real machine was left in place'
cat >> "$TEST_TMP/mock.sh" <<'EOF'
is_running(){ [ $UP = 1 ]; }; iface_exists(){ is_running; }; pidof(){ true; }
tunnel_alive(){ eval "$AT_PROBE"; [ -z "$DEAD" ]; }       # takes seconds on a router
do_stop(){ echo "stop [$1] [$2]"; [ "${3:-$(cat "$W/gen")}" = "$(cat "$W/gen")" ] || return 2; echo stopped > "$W/gen"; AWG_GEN_STOPPED=stopped; UP=0; }
do_start(){ echo "start [$1]"; UP=1; }; repin_endpoint_route(){ echo "the route to the VPN server is looked at"; return 1; }; watchdog_hosts(){ echo 8.8.8.8; }; wait_for_pid_exit(){ true; }
blk_warm(){ eval "$AT_WARM"; return 0; }                  # and so may this
locked(){ [ -d "$LOCKDIR" ] || echo "WITHOUT THE LOCK:"; }
cleanup_firewall(){ locked; echo 'taken down'; del chain jump; }; setup_firewall(){ locked; echo 'put up'; put chain jump route; }
heal_base_rules(){ if lock_held; then echo "base rules left alone ($1)"; else echo "base rules checked ($1)"; fi; }
for f in reap_stale_dnsreload get_setting get_lan_net get_endpoint ipt_drain cleanup_ipv6_block setup_ipv6_block tcpmss_in_drain tcpmss_in_assert save_and_set_rp_filter restore_rp_filter; do eval "$f(){ true; }"; done
for f in dns_intercept_active intercept_wanted zapret_active fw_dns_redirect_active xray_redirect_active; do eval "$f(){ return 1; }"; done
round(){ echo "# $1"; do_watchdog; [ ! -d "$LOCKDIR" ] || echo "the lock is there: $(cat "$LOCKDIR/pid" | sed "s/^$PPID\$/the other one/")"; fresh; }
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh; round 'all there'
del chain jump; round 'the chain is gone'
del jump; round 'only the jump is gone'
del chain jump; answers 4 4; round 'the chain is gone, and the first look finds the lock taken'
answers 4 4; round 'the lock was taken for a moment'
answers 4 4 4 4 4 4; round 'the lock stays taken'
del chain jump; AT_SLEEP='put chain jump'; round 'the chain is gone for a moment only'
del chain jump; answers - - 4 4; round 'gone, not known, gone: seen twice'
del chain jump; answers 4 4 4 4; round 'not known, not known, gone: seen only once'
del chain jump; answers - - 4 4 4 4; round 'the chain is gone, and nobody can confirm it'
del chain jump; answers 4 4 4 4 4 4; round 'the lock stays taken, and nobody can tell that the chain is gone'
AT_PROBE='lock; del chain jump'; round 'an operation has begun during the tunnel probe and has the rules down'
del chain jump; AT_SLEEP=lock; round 'an operation begins between the two looks'
AT_PROBE='del chain jump; lock 999999999'; round 'the same, but whoever held the lock is dead'
del chain jump; AT_WARM='lock; AT_SLEEP="put chain jump; unlock"'; round 'an operation comes and goes before the lock is ours: it has put the rules up'
del chain jump; AT_WARM='lock; AT_SLEEP="put chain jump; unlock; answers 4 4"'; round 'the same, and the look under the lock fails at first'
del chain jump; AT_WARM='lock; AT_SLEEP=unlock'; round 'the same, but the rules are still missing'
del chain jump; AT_WARM='answers 4 4 4 4'; round 'and nobody answers under the lock: twice confirmed is enough'
del chain jump; AT_WARM='UP=0'; round 'somebody presses Stop meanwhile'
DEAD=1; round 'nothing passes the tunnel'
DEAD=1; AT_PROBE='UP=0; echo stopped-by-the-user > "$W/gen"'; round 'nothing passes, and somebody presses Stop during the probe'
UP=0; date(){ [ "$1" != +%s ] || echo started-by-the-user > "$W/gen"; echo 1000; }; round 'the interface is gone, and somebody presses Start while the round gets ready'; unset -f date
EOF
run_case watchdog
DET='LOG: Firewall restart detected, re-applying routes and rules'
UPS="taken down
put up
LOG: Firewall/routes re-applied"
INC(){ echo "LOG: WATCHDOG: routing/marking incomplete ($1, confirmed by re-read), re-applying firewall/routes"; }
B='base rules checked (watchdog)'
BACK='LOG: Routes and rules are in place by now — nothing to re-apply'
ALONE='base rules left alone (watchdog)'
assert_eq "$(cat "$TEST_TMP/result")" "# all there
$B
# the chain is gone
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# only the jump is gone
$(INC 'mangle PREROUTING hook')
$DET
$UPS
$B
# the chain is gone, and the first look finds the lock taken
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# the lock was taken for a moment
LOG: WATCHDOG: transient marking-probe failure ($L) — cleared on retry, firewall intact, no action
$B
# the lock stays taken
LOG: WATCHDOG: marking probe inconclusive ($L) — NOT healing on a sick probe; next tick re-checks
$B
# the chain is gone for a moment only
$B
# gone, not known, gone: seen twice
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# not known, not known, gone: seen only once
LOG: WATCHDOG: marking probe inconclusive (mangle chain AWG unconfirmed) — NOT healing on a sick probe; next tick re-checks
$B
# the chain is gone, and nobody can confirm it
LOG: WATCHDOG: marking probe inconclusive ($L) — NOT healing on a sick probe; next tick re-checks
$B
# the lock stays taken, and nobody can tell that the chain is gone
LOG: WATCHDOG: marking probe inconclusive ($L) — NOT healing on a sick probe; next tick re-checks
$B
# an operation has begun during the tunnel probe and has the rules down
$ALONE
the lock is there: the other one
# an operation begins between the two looks
$ALONE
the lock is there: the other one
# the same, but whoever held the lock is dead
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# an operation comes and goes before the lock is ours: it has put the rules up
$(INC 'mangle chain AWG')
$DET
$BACK
$B
# the same, and the look under the lock fails at first
$(INC 'mangle chain AWG')
$DET
$BACK
$B
# the same, but the rules are still missing
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# and nobody answers under the lock: twice confirmed is enough
$(INC 'mangle chain AWG')
$DET
$UPS
$B
# somebody presses Stop meanwhile
$(INC 'mangle chain AWG')
$DET
# nothing passes the tunnel
the route to the VPN server is looked at
LOG: WATCHDOG: tunnel not passing traffic (probed: 8.8.8.8), restarting
LOG:   awg show: 
stop [] [watchdog]
start [stopped]
# nothing passes, and somebody presses Stop during the probe
# the interface is gone, and somebody presses Start while the round gets ready
LOG: WATCHDOG: interface awg0 missing, restarting
stop [] [watchdog]
LOG: WATCHDOG: restart superseded by a newer stop/start — leaving the tunnel as that operation left it" 'the watchdog'
echo 'PASS: the watchdog puts back what is gone, once, and leaves alone what somebody else is at'

# 3. Скрипт firewall-start и обновление списков --------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
restart(){ echo "# $1"; shift; do_firewall_restart "$@"; echo "waited:${SLEPT:- no}"; fresh; }
fresh; restart 'the firmware has spared our rules' fast
del chain jump; restart 'the firmware has loaded the table anew: no second is lost' fast
answers 4 4; restart 'the first look finds the lock taken' fast
answers 4 4 4 4; restart 'and so does the second, but not the one under the lock' fast
answers 4 4 4 4 4 4 4 4; restart 'nobody answers at all: right after a firewall restart the rules are rather gone' fast
lock; AT_SLEEP=unlock; restart 'an operation is at work, and it puts everything up: only the base rules are left to see to' fast
lock; AT_SLEEP='del jump; unlock'; restart 'the firmware has emptied the table in the middle of it' fast
lock; AT_SLEEP='UP=0; unlock'; restart 'that operation is a Stop' fast
lock 999999999; restart 'whoever held the lock is dead' fast
restart 'new lists: rebuilt although everything is there'
EOF
run_case firewall-start
assert_eq "$(cat "$TEST_TMP/result")" "# the firmware has spared our rules
base rules checked (firewall-start)
waited: no
# the firmware has loaded the table anew: no second is lost
$DET
$UPS
waited: no
# the first look finds the lock taken
base rules checked (firewall-start)
waited: 1
# and so does the second, but not the one under the lock
$DET
base rules checked (firewall-start)
$BACK
waited: 1
# nobody answers at all: right after a firewall restart the rules are rather gone
$DET
$UPS
waited: 1 1
# an operation is at work, and it puts everything up: only the base rules are left to see to
$DET
base rules checked (firewall-start)
$BACK
waited: 1
# the firmware has emptied the table in the middle of it
$DET
$UPS
waited: 1
# that operation is a Stop
$DET
waited: 1
# whoever held the lock is dead
base rules checked (firewall-start)
waited: no
# new lists: rebuilt although everything is there
$DET
$UPS
waited: no" 'the restart of the firewall'
echo 'PASS: the firewall-start hook and the update of the lists'

# 4. Базовые правила: пока идёт другая операция, их не трогают -----------------------------------
lib lock_held heal_base_rules
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"; fresh
_heal_base_rule(){ N=$((N + 1)); }; _heal_tcpmss_in(){ N=$((N + 1)); }; blk_fw_heal(){ N=$((N + 1)); }; limiter_sync(){ N=$((N + 1)); }; local_routes_sync(){ N=$((N + 1)); }
h(){ N=0; heal_base_rules test; echo "$1: rc $?, looked at $N"; }
h 'nobody is at work'; lock; h 'an operation is'; unlock; h 'it is over'; lock 999999999; h 'its process is dead'; mkdir -p "$LOCKDIR"; rm -f "$LOCKDIR/pid"; h 'a lock without a pid'
AWG_LOCK_PID=$$; lock $$; h 'the lock is our own'
EOF
run_case 'base rules'
assert_eq "$(cat "$TEST_TMP/result")" 'nobody is at work: rc 0, looked at 9
an operation is: rc 0, looked at 0
it is over: rc 0, looked at 9
its process is dead: rc 0, looked at 9
a lock without a pid: rc 0, looked at 9
the lock is our own: rc 0, looked at 9' 'the base rules'
echo 'PASS: the base rules stand down for a live operation of somebody else only'

# 5. Прошивка чистит таблицу посреди сборки ------------------------------------------------------
# Она чистит её целиком, поэтому переход из PREROUTING, который ещё на месте, доказывает: с тех пор правил никто
# не трогал. По нему судят и сторож, и firewall-start. Верно это, только если он ставится раньше правил и больше
# нигде. Сборка цепочек вырезана из setup_firewall; перед каждым вызовом iptables по очереди таблицу очищают или
# загружают заново. А ещё каждый из этих вызовов по очереди застаёт замок xtables занятым (код 4): на миг, тогда его
# надо повторить, или надолго, тогда о пропущенном правиле надо сказать.
lib ipt_add_once chain_ipt
{ echo 'build(){'; extract setup_firewall | sed -n '/^    if \[ "\$_chain_dirty" = 1 \]; then$/,/^    # --- Single fwmark rule/p'; echo '}'; } >> "$TEST_TMP/lib.sh"
grep -q '^    # --- Single fwmark rule' "$TEST_TMP/lib.sh" || fail 'the build of the chain was not found in setup_firewall'
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"; fresh
NL='
'
# (No device list: its rules go in like all the others, and reading it takes minutes in Git Bash.)
CLIENTS_FILE="$W/none"; FWMARK=0x100; lan_net=192.168.1.0/24; srv_net=10.9.0.0/24; endpoint=198.51.100.7
log_msg(){ true; }; usleep(){ true; }; ip_rule_replace(){ true; }; limiter_sync(){ true; }; geo_policy_of_ref(){ echo 1; }; geo_mode(){ echo include; }; geo_ipset(){ echo awg_dst; }
emit_geo_rules(){ shift; chain_ipt -A AWG "$@" -m set --match-set awg_dst dst -j MARK; chain_ipt -A AWG "$@" -j RETURN; }
webrtc_chain_build(){ chain_ipt -N AWG_RTC || chain_ipt -F AWG_RTC; chain_ipt -A AWG_RTC -j first; chain_ipt -A AWG_RTC -j last; AWG_RTC_MODE=vpn; AWG_RTC_USED=1; AWG_RTC_RETRY=0; }
# The table is one variable, a line for each chain (":name") and each rule. $KIND comes before call number $HIT.
has(){ case "$T" in *"$NL$1$NL"*) return 0 ;; esac; return 1; }
without(){ _t=$T; T=$NL; IFS=$NL; for _l in $_t; do case "$_l" in $1) ;; *) T="$T$_l$NL" ;; esac; done; unset IFS; }
emptied(){ without '[!:]*'; }
loaded_anew(){ T="$NL:PREROUTING$NL"; }
busy(){ return 4; }; busy_for_long(){ HIT=$((HIT + 1)); [ $HIT -gt $((FROM + 25)) ] || return 4; }
iptables(){
    N=$((N + 1)); [ $N != $HIT ] || $KIND || return 4
    shift 2; _op=$1; _ch=$2; shift 2
    if [ "$_op" = -N ]; then if has ":$_ch"; then return 1; fi; T="$T:$_ch$NL"; return 0; fi
    has ":$_ch" || return 1
    case $_op in
        -F) without "$_ch *" ;;
        -A) T="$T$_ch $*$NL" ;;
        -C) [ "$*" != '-j AWG' ] || has :AWG || return 2; has "$_ch $*" ;;
        *) echo "what is $_op?" ;;
    esac
}
once(){ T=$1; HIT=$2; FROM=$2; KIND=$3; N=0; _chain_dirty=1; _chain_sig=print; default_policy=vpn_geo; build; SIG=$(cat "$CHAIN_SIG_FILE"); }
whole(){ IFS=$NL; for _l in $WHOLE; do has "$_l" || { unset IFS; return 1; }; done; unset IFS; }
set -f
once "$NL:PREROUTING$NL" 0; WHOLE=$T; has 'PREROUTING -j AWG' && has 'AWG_RTC -j last' && echo 'undisturbed: the jump and the rules'
for before in "$NL:PREROUTING$NL" "$WHOLE"; do
    once "$before" 0; whole || echo 'BAD: not whole without any disturbance'
    calls=$N; sound=0; seen=0; h=1
    while [ $h -le $calls ]; do
        for kind in emptied loaded_anew; do
            once "$before" $h $kind
            if ! has 'PREROUTING -j AWG'; then seen=$((seen + 1))
            elif whole; then sound=$((sound + 1))
            else echo "BAD: $kind before call $h of $calls, and the jump says that all is well"; fi
        done; h=$((h + 1))
    done
    [ $sound -gt 0 ] && [ $seen -gt $calls ] && echo 'hit before every call in turn: all the rules are there, or the jump is not'
    told=0; h=1
    while [ $h -le $calls ]; do
        once "$before" $h busy; [ $N -gt $calls ] && whole && [ "$SIG" = print ] || echo "BAD: the lock was taken for a moment at call $h of $calls: $SIG"
        once "$before" $h busy_for_long
        if [ "$SIG" = short ] || ! has 'PREROUTING -j AWG'; then told=$((told + 1)); elif ! whole; then echo "BAD: the lock was taken for long at call $h of $calls, a rule is missing and nobody says so"; fi
        h=$((h + 1))
    done
    [ $told -gt $((calls / 2)) ] && echo 'the lock is taken at every call in turn: no rule is lost, or it is said'
done
EOF
run_case 'the firmware comes in between'
assert_eq "$(cat "$TEST_TMP/result")" 'undisturbed: the jump and the rules
hit before every call in turn: all the rules are there, or the jump is not
the lock is taken at every call in turn: no rule is lost, or it is said
hit before every call in turn: all the rules are there, or the jump is not
the lock is taken at every call in turn: no rule is lost, or it is said' 'a table emptied while the chain is being built'
for _f in setup_firewall emit_geo_rules; do extract $_f | grep -v '^ *#' | grep 'iptables -t mangle -[AFINR] "$AWG_CHAIN"' && fail "$_f: a call that fills the chain and does not wait for the lock (chain_ipt)"; done
echo 'PASS: a table emptied in the middle of a build does not pass for a whole one'

# 6. Перехват DNS: пятнадцать правил, и пока их ставят, многое может измениться --------------------
lib ipt_wait ipt_drain ipt_add_once setup_dns_interception cleanup_dns_interception
sed "s#/tmp/\.awg_#$TEST_TMP/#g" "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"; mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
grep -q '/tmp/\.' "$TEST_TMP/lib.sh" && fail 'a path of the real machine was left in place'
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"; W="$TEST_TMP"
log_msg(){ echo "LOG: $*"; }; sleep(){ true; }; get_router_ip(){ echo 192.168.50.1; }
is_running(){ [ ! -e "$W/stopped" ]; }; pidof(){ [ ! -e "$W/restarting" ]; }
intercept_wanted(){ [ ! -e "$W/compat" ] && pidof dnsmasq; }
# The table is a file. AT = with which rule something happens, WHAT = the file that appears then.
iptables(){
    _t=filter; [ "$1" != -t ] || { _t=$2; shift 2; }; _o=$1; shift
    case "$_o" in
        -C) grep -qxF -- "$_t $*" "$W/rules" ;;
        -I) echo "$_t $*" >> "$W/rules"; [ "$(grep -c . "$W/rules")" != "$AT" ] || echo > "$W/$WHAT" ;;
        -D) grep -qxF -- "$_t $*" "$W/rules" || return 1; grep -vxF -- "$_t $*" "$W/rules" > "$W/rules.n"; cat "$W/rules.n" > "$W/rules" ;;
    esac
}
left(){ echo "$1: $(grep -c . "$W/rules") rules"; }
go(){ rm -f "$W/stopped" "$W/compat" "$W/restarting" "$W/dns_ip"; : > "$W/rules"; AT=$2; WHAT=$3; setup_dns_interception; left "$1"; }
go 'undisturbed' 0 x
for n in 1 8 15; do go "a Stop with rule $n" $n stopped; go "the compatibility mode is switched on with rule $n" $n compat; done
go 'somebody restarts dnsmasq with the last rule' 15 restarting
rm -f "$W/restarting"; AT=0; setup_dns_interception; left 'once more'
: > "$W/rules"; echo > "$W/restarting"; setup_dns_interception; left 'no dnsmasq from the start'
EOF
run_case interception
assert_eq "$(cat "$TEST_TMP/result")" 'LOG: DNS interception enabled
undisturbed: 15 rules
a Stop with rule 1: 0 rules
the compatibility mode is switched on with rule 1: 0 rules
a Stop with rule 8: 0 rules
the compatibility mode is switched on with rule 8: 0 rules
a Stop with rule 15: 0 rules
the compatibility mode is switched on with rule 15: 0 rules
LOG: DNS interception enabled
somebody restarts dnsmasq with the last rule: 15 rules
LOG: DNS interception enabled
once more: 15 rules
LOG: WARNING: dnsmasq not running — skipping DNS interception (would break LAN DNS)
no dnsmasq from the start: 0 rules' 'the DNS interception'
echo 'PASS: the DNS interception is there as a whole or not at all, whoever comes in between'

# 7. Остановка, которой не достался iptables ------------------------------------------------------
# Правило с набором осталось, и ядро не даёт удалить набор. Тогда он остаётся и в списке наших: иначе следующий запуск
# примет его за чужой, и его Geo-политика не заработает до перезагрузки.
lib destroy_owned_sets register_owned_set
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"; OWNED_SETS="$TEST_TMP/owned"; EXC_DROP="$TEST_TMP/drop"
geodyn_stash_save(){ true; }; geoset_gen_bump(){ true; }
ipset(){ case "$1 $2" in 'destroy awg_dst2') return 1 ;; 'list awg_dst2') return 0 ;; 'destroy '*|'list '*) [ "$1" = destroy ] && [ "$2" != gone ] ;; esac; }
printf '%s\n' awg_dst awg_dst2 gone awg_dst_x > "$OWNED_SETS"; destroy_owned_sets; echo "still ours: $(cat "$OWNED_SETS")"
printf '%s\n' awg_dst awg_dst_x > "$OWNED_SETS"; destroy_owned_sets; [ -e "$OWNED_SETS" ] || echo 'nothing left, no list'
EOF
run_case 'owned sets'
assert_eq "$(cat "$TEST_TMP/result")" 'still ours: awg_dst2
nothing left, no list' 'the sets of ours'
extract cleanup_firewall | grep 'iptables -t mangle -[FX] "$AWG_CHAIN"' | grep -v 'ipt_wait' && fail 'cleanup_firewall: the chain has to be emptied and deleted through ipt_wait'
echo 'PASS: a set that a teardown could not delete stays ours'
echo 'ALL PASS'
