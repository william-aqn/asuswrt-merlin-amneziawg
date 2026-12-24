#!/bin/sh
# Изолированные регрессии защиты от утечки WebRTC (1.5.31): sh tests/webrtc.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/webrtc.sh
# Функции извлекаются из рабочего скрипта; iptables, ip6tables, ipset и настройки подменены —
# роутер, сеть и права root не нужны. Здесь проверяется, КАКИЕ правила ставятся, в каком порядке
# и что бывает при сбоях; что эти правила делают с пакетами — tests/lab/webrtc-netns.sh.
set -eu
REPO=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
SRC=${TEST_SOURCE:-"$REPO/addon/amneziawg.sh"}
TEST_SHELL=${TEST_SHELL:-sh}
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT
trap 'exit 1' HUP INT TERM
export TEST_TMP

fail(){ echo "FAIL: $*" >&2; exit 1; }
assert_eq(){ [ "$1" = "$2" ] || fail "$3: expected
[$2]
got
[$1]"; }
assert_has(){ case "$1" in *"$2"*) ;; *) fail "$3: [$2] not found in: $1" ;; esac; }
assert_not(){ case "$1" in *"$2"*) fail "$3: unexpected [$2] in: $1" ;; esac; }
extract(){ sed -n "/^$1(){/,/^}/p" "$SRC"; }
lib(){ : > "$TEST_TMP/lib.sh"; for _f in "$@"; do extract "$_f" >> "$TEST_TMP/lib.sh"; grep -q "^$_f(){" "$TEST_TMP/lib.sh" || fail "function $_f not found in the script"; done; }
run_case(){ $TEST_SHELL "$TEST_TMP/case.sh" > "$TEST_TMP/result" 2> "$TEST_TMP/errors" || { cat "$TEST_TMP/result" "$TEST_TMP/errors" >&2; fail "case exited ($1)"; }; assert_eq "$(cat "$TEST_TMP/errors")" '' "$1: nothing on stderr"; }

lib webrtc_mode ipt_wait chain_ipt webrtc_stun_match webrtc_probe webrtc_fail _rtc_add _rtc_refused webrtc_chain_build \
    webrtc_gap webrtc_jump webrtc_live_mode webrtc_chain_drop webrtc_v6_sync webrtc_v6_follow_xray webrtc_v6_drop \
    setup_ipv6_block emit_geo_rules _xray_prio_geo blk_prio_rules setup_xray_priority cleanup_xray_priority ipt_drain chain_state_sig diag_webrtc
# The probe also tries the firmware's own programs by absolute path. Point it at the doubles
# below: the machine running this test may have real ones there.
grep -q '"/usr/sbin/$_tool" "/sbin/$_tool"' "$TEST_TMP/lib.sh" || fail 'the probe no longer lists the firmware paths'
sed -e 's#"/usr/sbin/$_tool" "/sbin/$_tool"#"$TEST_TMP/fw/$_tool" "/nonexistent/$_tool"#g' \
    -e 's#/proc/net/ip6_tables_names#"$TEST_TMP/tables6"#g' "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"
grep -q '/usr/sbin\|/proc/net' "$TEST_TMP/lib2.sh" && fail 'a path of the real machine was left in place'
mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"

# One double for all four programs: $1 = path4 | fw4 | path6 | fw6 (the iptables/ip6tables found on
# PATH and the firmware's), the rest = its command line. Chain names in chains<4|6|6m>, rules as
# "<chain> <tokens>" in rules<4|6|6m> (IPv4 mangle, IPv6 filter, IPv6 mangle). noadd.<program> /
# nolist.<program> = the matches it cannot add / cannot list (no library, or a revision the kernel
# does not have). An address it cannot read (x.300, a "typo" for a MAC) is refused with code 2.
mkdir -p "$TEST_TMP/fw"
cat > "$TEST_TMP/ipt" <<'IPT'
#!/bin/sh
prog=$1; v=${1#path}; v=${v#fw}; shift
R="$TEST_TMP/rules$v"; C="$TEST_TMP/chains$v"
echo "$prog $*" >> "$TEST_TMP/calls"
tb=filter; if [ "$1" = -t ]; then tb=$2; shift 2; fi
case "$v:$tb" in 4:mangle|6:filter) ;; 6:mangle) R="${R}m"; C="${C}m" ;; *) echo "wrong table $tb" >&2; exit 2 ;; esac
op=$1; ch=$2; shift 2
if [ -s "$TEST_TMP/busy" ]; then      # another program holds the xtables lock for the next N calls
    read -r n < "$TEST_TMP/busy"
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$TEST_TMP/busy"; echo 'Another app is currently holding the xtables lock.' >&2; exit 4; fi
fi
none(){ echo 'No chain/target/match by that name.' >&2; exit 1; }
lk=$(cat "$TEST_TMP/busyrule" 2>/dev/null)      # and while certain calls are made
[ -z "$lk" ] || case "$op $ch $*" in $lk) echo 'Another app is currently holding the xtables lock.' >&2; exit 4 ;; esac
case " $* " in *' -s '*.300' '*|*' --mac-source typo '*) echo 'host/network not found' >&2; exit 2 ;; esac
del(){ awk -v k="$1" '!d && $0 == k { d = 1; next } { print }' "$R" > "$R.n"; mv "$R.n" "$R"; }
case "$op" in
    -N) grep -qx "$ch" "$C" && { echo 'Chain already exists.' >&2; exit 1; }; echo "$ch" >> "$C" ;;
    -F) grep -qx "$ch" "$C" || none
        [ "$ch" = "$(cat "$TEST_TMP/noflush" 2>/dev/null)" ] && { echo 'Resource temporarily unavailable.' >&2; exit 4; }
        grep -v "^$ch " "$R" > "$R.n"; mv "$R.n" "$R" ;;
    -X) grep -qx "$ch" "$C" || none
        grep -q "^$ch \| -j $ch\$" "$R" && { echo 'Too many links.' >&2; exit 1; }
        grep -vx "$ch" "$C" > "$C.n"; mv "$C.n" "$C" ;;
    -A|-I)
        grep -qx "$ch" "$C" || none
        for m in $(cat "$TEST_TMP/noadd.$prog" 2>/dev/null); do
            case " $* " in *" -m $m "*) printf '%s\n' "Couldn't load match \`$m'" "Try \`iptables -h' for more information." >&2; exit 2 ;; esac
        done
        if [ -s "$TEST_TMP/badrule" ]; then
            bad=$(cat "$TEST_TMP/badrule")
            case "$ch $*" in $bad) echo 'Invalid argument.' >&2; exit 1 ;; esac
        fi
        for t in "$@"; do last=$t; [ "${prev:-}" = -j ] && tgt=$t; prev=$t; done
        case "${tgt:-}" in AWG*) grep -qx "$tgt" "$C" || { echo "Couldn't load target \`$tgt'" >&2; exit 2; } ;; esac
        echo "$ch $*" >> "$R" ;;
    -C) grep -qxF -- "$ch $*" "$R" || exit 1 ;;
    -D) grep -qxF -- "$ch $*" "$R" || exit 1; del "$ch $*" ;;
    -S) grep -qx "$ch" "$C" || none
        for m in $(cat "$TEST_TMP/nolist.$prog" 2>/dev/null); do
            if grep "^$ch " "$R" | grep -q -- "-m $m "; then echo "Can't find library for match \`$m'" >&2; exit 1; fi
        done
        sed -n "s/^$ch /-A $ch /p" "$R" ;;
    *)  echo "unexpected $op" >&2; exit 2 ;;
esac
exit 0
IPT
printf '#!/bin/sh\nexec sh "$TEST_TMP/ipt" fw4 "$@"\n' > "$TEST_TMP/fw/iptables"
printf '#!/bin/sh\nexec sh "$TEST_TMP/ipt" fw6 "$@"\n' > "$TEST_TMP/fw/ip6tables"
chmod +x "$TEST_TMP/fw/iptables" "$TEST_TMP/fw/ip6tables"

cat > "$TEST_TMP/mock.sh" <<'EOF'
RULES="$TEST_TMP/rules4"; CHAINS="$TEST_TMP/chains4"; V6="$TEST_TMP/rules6"; V6M="$TEST_TMP/rules6m"; CALLS="$TEST_TMP/calls"
AWG_CHAIN=AWG; AWG_PRIO_CHAIN=AWG_PRIO; RTC_CHAIN=AWG_RTC; FWMARK=0x100; RT_TABLE=300; IFACE=awg0
RTC_STATE="$TEST_TMP/rtc_state"; CLIENTS_FILE="$TEST_TMP/clients.list"; CHAIN_SIG_FILE="$TEST_TMP/sig"
BLK_ON=/nonexistent/blk      # nothing is blocked here (tests/blocking.sh)
iptables(){ sh "$TEST_TMP/ipt" path4 "$@"; }
ip6tables(){ sh "$TEST_TMP/ipt" path6 "$@"; }
reset(){
    : > "$RULES"; : > "$V6"; : > "$V6M"; : > "$CALLS"; : > "$CLIENTS_FILE"
    rm -f "$RTC_STATE" "$TEST_TMP/busy" "$TEST_TMP/busyrule" "$TEST_TMP/badrule" "$TEST_TMP/noflush" "$TEST_TMP"/noadd.* "$TEST_TMP"/nolist.*
    printf 'PREROUTING\nAWG\nAWG_PRIO\n' > "$CHAINS"; echo FORWARD > "$TEST_TMP/chains6"; echo PREROUTING > "$TEST_TMP/chains6m"
    printf 'filter\nmangle\n' > "$TEST_TMP/tables6"
    SETTING=""; DEFPOL=vpn_geo; GMODE=vpn; TIP=10.8.0.2; HAVE_EXC=1; XRAY=0
}
xray_redirect_active(){ [ "$XRAY" = 1 ]; }
noadd(){ echo "$2" > "$TEST_TMP/noadd.$1"; }
nolist(){ echo "$2" > "$TEST_TMP/nolist.$1"; }
busy(){ echo "$1" > "$TEST_TMP/busy"; }
busyrule(){ echo "$1" > "$TEST_TMP/busyrule"; }
badrule(){ echo "$1" > "$TEST_TMP/badrule"; }
# One Geo policy (id 1): sets G (list) and X (exceptions).
geo_ids(){ echo 1; }
geo_ipset(){ echo G; }
geo_exc_ipset(){ echo X; }
geo_mode(){ echo "$GMODE"; }
geo_set_ours(){ :; }
ipset(){ [ "$2" = G ] || { [ "$2" = X ] && [ "$HAVE_EXC" = 1 ]; }; }
get_setting(){ case "$1" in awg_webrtc) echo "$SETTING" ;; awg_default_policy) echo "$DEFPOL" ;; esac; }
tun_ip4(){ echo "$TIP"; }
log_msg(){ echo "LOG: $*"; }
sleep(){ echo "sleep $1" >> "$CALLS"; }
rules(){ sed -n "s/^$1 //p" "$RULES"; }
state(){ cat "$RTC_STATE" 2>/dev/null || echo none; }
build(){ if webrtc_chain_build "$DEFPOL"; then _r=0; else _r=$?; fi; echo "build rc=$_r mode=[$AWG_RTC_MODE] retry=$AWG_RTC_RETRY state=[$(state)]"; }
EOF

# The STUN match as the script writes it: the cookie, minus the requests Tailscale and Syncthing sign.
U4='-m u32 --u32 0>>22&0x3C@12=0x2112A442 -m u32 ! --u32 0>>22&0x3C@28=0x80220008&&0>>22&0x3C@32=0x7461696C&&0>>22&0x3C@36=0x6E6F6465 -m u32 ! --u32 0>>22&0x3C@28=0x80220000'
S4='-m string --algo bm --from 32 --to 36 --hex-string |2112a442| -m string ! --hex-string |80220008|tailnode --algo bm --from 48 --to 60 -m string ! --hex-string |80220000| --algo bm --from 48 --to 52'
U6='-m u32 --u32 52=0x2112A442 -m u32 ! --u32 68=0x80220008&&72=0x7461696C&&76=0x6E6F6465 -m u32 ! --u32 68=0x80220000'
S6='-m string --algo bm --from 52 --to 56 --hex-string |2112a442| -m string ! --hex-string |80220008|tailnode --algo bm --from 68 --to 80 -m string ! --hex-string |80220000| --algo bm --from 68 --to 72'
PRIV='-d 10.0.0.0/8,100.64.0.0/10,169.254.0.0/16,172.16.0.0/12,192.168.0.0/16,198.18.0.0/15 -j RETURN'
TCPJ='-p tcp -m multiport --dports 3478,5349 -j AWG_RTC'

# ---------------------------------------------------------------------------------------------
# 1. Настройка выключена (или в ней мусор): ни одного лишнего вызова и ни одного лишнего правила.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
reset
for SETTING in '' 0 1 VPN 'vpn;reboot' vpn block; do echo "[$SETTING]=$(webrtc_mode)"; done
SETTING=0; echo 'leftover error' > "$RTC_STATE"
build; echo "calls=$(grep -c . "$CALLS" || true)"
sig0=$(chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4)
SETTING=''; [ "$(chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4)" = "$sig0" ] && echo 'sig: off = unset'
SETTING=vpn; sigv=$(chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4); [ "$sigv" != "$sig0" ] && echo 'sig: vpn differs'
SETTING=block; [ "$(chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4)" != "$sigv" ] && echo 'sig: block differs'
SETTING=vpn; TIP=10.8.0.77; [ "$(chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4)" != "$sigv" ] && echo 'sig: follows the tunnel address'
md5sum(){ cat > "$TEST_TMP/sigtext"; echo 'x -'; }      # what the fingerprint is taken of
SETTING=0; chain_state_sig vpn_geo 192.168.1.0/24 '' 1.2.3.4 >/dev/null; echo "sig text: $(head -n 2 "$TEST_TMP/sigtext" | tr '\n' ' ')"
SETTING=0; AWG_RTC_MODE=""; emit_geo_rules 1 -s 192.168.1.20; emit_geo_rules 1; GMODE=direct; emit_geo_rules 1
echo '--- AWG'; rules AWG
EOF
run_case off
R=$(cat "$TEST_TMP/result")
for _w in '[]=off' '[0]=off' '[1]=off' '[VPN]=off' '[vpn;reboot]=off' '[vpn]=vpn' '[block]=block'; do assert_has "$R" "$_w" 'webrtc_mode accepts only its two values'; done
assert_has "$R" 'build rc=0 mode=[] retry=0 state=[none]' 'off: nothing installed, a stale state file is gone'
assert_has "$R" 'calls=0' 'off: not a single iptables call'
for _w in 'off = unset' 'vpn differs' 'block differs' 'follows the tunnel address'; do assert_has "$R" "sig: $_w" 'chain fingerprint'; done
# И с версиями, где этой настройки не было: у тех, кто её не включал, не меняется ничего.
assert_has "$R" 'sig text: v2|vpn_geo|192.168.1.0/24||1.2.3.4|0x100|300|AWG geo|1|vpn|G|ok|exc' 'off: nothing about the option in the fingerprint'
assert_eq "${R#*--- AWG
}" "-s 192.168.1.20 -m set --match-set X dst -j RETURN
-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -j RETURN
-m set --match-set X dst -j RETURN
-m set --match-set G dst -j MARK --set-mark 0x100
-m set --match-set X dst -j MARK --set-mark 0x100
-m set --match-set G dst -j RETURN
-j MARK --set-mark 0x100" 'off: the Geo rules are what they were before the option existed'
echo 'PASS: switched off — no calls, no rules, same fingerprint'

# ---------------------------------------------------------------------------------------------
# 2. Содержимое цепочки и место переходов в правилах Geo.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
reset; SETTING=vpn
cat > "$CLIENTS_FILE" <<'C'
192.168.1.10,TV,direct,
192.168.1.11,PS5,vpn_all,
192.168.1.12,phone,vpn_all,AA:BB:CC:DD:EE:01
192.168.1.13,pc,direct,AA:BB:CC:DD:EE:02
192.168.1.20,laptop,vpn_geo,
C
build
echo '--- vpn chain'; rules AWG_RTC
echo '--- scratch'; grep -c '^AWG_RTC_T' "$CHAINS" || true
emit_geo_rules 1 -s 192.168.1.20; emit_geo_rules 1
echo '--- vpn include'; rules AWG
iptables -t mangle -F AWG; GMODE=direct; AWG_RTC_USED=0
emit_geo_rules 1 -s 192.168.1.20; emit_geo_rules 1
echo "--- vpn exclude used=$AWG_RTC_USED"; rules AWG
iptables -t mangle -F AWG; SETTING=block; build >/dev/null
echo '--- block chain'; rules AWG_RTC
emit_geo_rules 1 -s 192.168.1.20
echo '--- block exclude'; rules AWG
iptables -t mangle -F AWG; GMODE=vpn; emit_geo_rules 1 -s 192.168.1.20
echo '--- block include'; rules AWG
DEFPOL=direct; build >/dev/null; echo '--- direct default'; rules AWG_RTC
echo '192.168.1.0/24,home, vpn_geo_2,' >> "$CLIENTS_FILE"; build >/dev/null; echo '--- direct default and a network with Geo'; rules AWG_RTC
DEFPOL=vpn_geo; HAVE_EXC=0; iptables -t mangle -F AWG; emit_geo_rules 1
echo '--- no exceptions'; rules AWG
echo '--- end'
EOF
run_case chain
R=$(cat "$TEST_TMP/result")
part(){ sed -n "/^--- $1\$/,/^--- /p" "$TEST_TMP/result" | sed '1d;$d'; }
assert_has "$R" 'build rc=0 mode=[vpn] retry=0 state=[vpn u32 iptables]' 'vpn installed'
assert_eq "$(part 'vpn chain')" "-m mark --mark 0x100 -j RETURN
-m conntrack --ctrepldst 10.8.0.2 -j MARK --set-mark 0x100
-m conntrack --ctstatus CONFIRMED -j RETURN
$PRIV
-s 192.168.1.10 -j RETURN
-s 192.168.1.11 -j RETURN
-p udp -m conntrack --ctstate NEW $U4 -j MARK --set-mark 0x100
-p tcp -m conntrack --ctstate NEW -j MARK --set-mark 0x100" 'vpn: the flow is recognised first, then only its first packet can decide'
assert_eq "$(part scratch)" '0' 'the scratch chain of the probe is gone'
assert_eq "$(part 'vpn include')" "-s 192.168.1.20 -m set --match-set X dst -j RETURN
-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -p udp -j AWG_RTC
-s 192.168.1.20 $TCPJ
-s 192.168.1.20 -j RETURN
-m set --match-set X dst -j RETURN
-m set --match-set G dst -j MARK --set-mark 0x100
-p udp -j AWG_RTC
$TCPJ" 'vpn: after the lists, before the terminal RETURN'
assert_eq "$(part 'vpn exclude used=0')" "-s 192.168.1.20 -m set --match-set X dst -j MARK --set-mark 0x100
-s 192.168.1.20 -m set --match-set G dst -j RETURN
-s 192.168.1.20 -j MARK --set-mark 0x100
-m set --match-set X dst -j MARK --set-mark 0x100
-m set --match-set G dst -j RETURN
-j MARK --set-mark 0x100" 'vpn: an exclude-mode policy tunnels STUN already, nothing is added'
assert_eq "$(part 'block chain')" "-m mark --mark 0x100 -j RETURN
-m conntrack --ctstatus CONFIRMED -j RETURN
$PRIV
-s 192.168.1.10 -j RETURN
-s 192.168.1.11 -j RETURN
-p udp -m conntrack --ctstate NEW $U4 -j DROP
-p tcp -m conntrack --ctstate NEW -j DROP" 'block: no tunnel rule, first packets dropped'
assert_eq "$(part 'block exclude')" "-s 192.168.1.20 -m set --match-set X dst -j MARK --set-mark 0x100
-s 192.168.1.20 -p udp -j AWG_RTC
-s 192.168.1.20 $TCPJ
-s 192.168.1.20 -m set --match-set G dst -j RETURN
-s 192.168.1.20 -j MARK --set-mark 0x100" 'block: covers exclude-mode policies too'
assert_eq "$(part 'block include')" "-s 192.168.1.20 -m set --match-set X dst -j RETURN
-s 192.168.1.20 -p udp -j AWG_RTC
-s 192.168.1.20 $TCPJ
-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -j RETURN" 'block: before the list, so listed STUN servers are blocked as well'
assert_not "$(part 'direct default')" '-s 192.168' 'no device exemptions without a Geo default policy'
assert_eq "$(part 'direct default and a network with Geo' | grep -- '-s ')" "-s 192.168.1.10 -j RETURN
-s 192.168.1.11 -j RETURN" 'a Geo row for a whole network: the devices in it that are no Geo devices stay out of it'
assert_eq "$(part 'no exceptions')" "-p udp -j AWG_RTC
$TCPJ
-m set --match-set G dst -j MARK --set-mark 0x100" 'a policy without exceptions'
echo 'PASS: chain contents and jump positions — include, exclude, default policy, exceptions'

# ---------------------------------------------------------------------------------------------
# 3. Чем этот роутер умеет распознавать STUN; занятая блокировка; правило, которое не встало.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
clean(){ echo "$1 left: rules=$(grep -c '^AWG_RTC' "$RULES" || true) scratch=$(grep -c '^AWG_RTC_T' "$CHAINS" || true)"; }
new(){ reset; SETTING=vpn; }
new; noadd path4 u32; noadd fw4 u32; echo "A $(build)"; rules AWG_RTC | grep 'NEW' | head -n 1; clean A
new; noadd path4 'u32 string'; noadd fw4 'u32 string'; echo "B $(build)"; clean B
# RT-AC68U with Entware's iptables on PATH: it can list a conntrack rule but not add one.
new; noadd path4 conntrack; printf 'C '; build; clean C
echo "C by firmware=$(grep -c '^fw4 -t mangle -A AWG_RTC ' "$CALLS") by path=$(grep -c '^path4 -t mangle -A AWG_RTC ' "$CALLS" || true)"
emit_geo_rules 1 -s 192.168.1.20; echo "C jumps by path=$(grep -c '^path4 -t mangle -A AWG .*-j AWG_RTC$' "$CALLS")"
new; noadd path4 conntrack; noadd fw4 conntrack; echo "D $(build)"; clean D
# Addable, but some program on the box could not list it any more.
new; nolist fw4 u32; echo "E $(build)"
new; nolist path4 'u32 string'; echo "F $(build)"; clean F
# The lock is busy for a while: waited out, no verdict about the router.
new; busy 3; echo "G $(build)"; echo "G sleeps=$(grep -c '^sleep 1$' "$CALLS")"
new; busy 9999; echo "H $(build)"; echo "H sleeps=$(grep -c '^sleep 1$' "$CALLS")"; busy 0; clean H
new; busy 10; echo "H2 $(build)"; clean H2
new; busyrule '-A AWG_RTC_T * -m u32 *'; echo "T $(build)"; clean T
# It is taken in the middle and stays: one wait in vain, and no further rule is tried — a chain that
# will be thrown away is not worth 4 seconds a rule.
new; busyrule '-A AWG_RTC *CONFIRMED*'; echo "U $(build)"; clean U
echo "U sleeps=$(grep -c '^sleep 1$' "$CALLS") tried=$(grep -- ' -A AWG_RTC ' "$CALLS" | sort -u | grep -c .)"
# The jumps: two devices wait, 8 seconds in all, the others do not. A call that gets through ends that,
# and the next passing lock is waited out as ever.
new; build >/dev/null; : > "$CALLS"; busyrule '-A AWG *-j AWG_RTC'; for i in 21 22 23 24; do emit_geo_rules 1 -s 192.168.1.$i; done
echo "V sleeps=$(grep -c '^sleep 1$' "$CALLS") retry=$AWG_RTC_RETRY err=[$AWG_RTC_ERR]"
rm -f "$TEST_TMP/busyrule"; ipt_wait iptables -t mangle -F AWG; busy 2; ipt_wait iptables -t mangle -F AWG; echo "V then rc=$? sleeps=$(grep -c '^sleep 1$' "$CALLS")"
# A rule in the middle is refused: the chain is emptied, nothing jumps to it, the next Apply retries.
new; badrule 'AWG_RTC *CONFIRMED*'; echo "I $(build)"; build >/dev/null; clean I
emit_geo_rules 1 -s 192.168.1.20; echo "I jumps=$(grep -c 'AWG_RTC$' "$RULES" || true)"
# The tunnel has no address yet (Apply during a start).
new; TIP=''; echo "J $(build)"
new; SETTING=block; TIP=''; echo "K $(build)"
# The jump itself is refused.
new; build >/dev/null; badrule 'AWG * -p tcp *AWG_RTC'; emit_geo_rules 1 -s 192.168.1.20 || true
echo "L used=$AWG_RTC_USED retry=$AWG_RTC_RETRY err=[$AWG_RTC_ERR] state=[$(state)]"; rules AWG | tail -n 1
emit_geo_rules 1 -s 192.168.1.21 || true; echo "L again state=[$(state)] live=[$(webrtc_live_mode)]"
badrule 'nothing'; build >/dev/null; echo "L rebuilt state=[$(state)]"
# A second build replaces the first one instead of piling up.
new; build >/dev/null; n1=$(rules AWG_RTC | grep -c .); build >/dev/null; echo "M same=$([ "$(rules AWG_RTC | grep -c .)" = "$n1" ] && echo yes)"
# Dropping: refused while a jump exists, clean afterwards.
emit_geo_rules 1; webrtc_chain_drop; echo "N kept=$(grep -cx AWG_RTC "$CHAINS")"
iptables -t mangle -F AWG; build >/dev/null; webrtc_chain_drop; echo "N gone=$(grep -cx AWG_RTC "$CHAINS" || true)"
# The old chain cannot be emptied when the mode changes: its rules would decide before the new ones.
new; build >/dev/null; SETTING=block; echo AWG_RTC > "$TEST_TMP/noflush"; echo "O $(build)"
rm -f "$TEST_TMP/noflush"; echo "O then $(build)"; echo "O marks=$(rules AWG_RTC | grep -c 'MARK --set-mark' || true)"
# A device row whose address iptables cannot read: left out, the others stay protected, no retry.
new; printf '192.168.1.300,typo,direct,\n192.168.1.10,TV,direct,\n' > "$CLIENTS_FILE"; echo "P $(build)"; rules AWG_RTC | grep -- '-s '
build >/dev/null; for s in '-s 192.168.1.300' '-m mac --mac-source typo' '-s 192.168.1.20'; do emit_geo_rules 1 $s 2>/dev/null; done
echo "P used=$AWG_RTC_USED retry=$AWG_RTC_RETRY state=[$(state)] jumps=$(rules AWG | grep -c 'AWG_RTC$')"
webrtc_jump AWG -s 192.168.1.300 > /dev/null; echo "P rc=$?"
# The same code for another reason (no such match, no such chain) is a failure like any other.
new; build >/dev/null; noadd path4 multiport; webrtc_jump AWG; echo "Q rc=$? retry=$AWG_RTC_RETRY state=[$(state)]"
new; build >/dev/null; noadd path4 multiport; webrtc_jump AWG -s 192.168.1.20; echo "R rc=$? retry=$AWG_RTC_RETRY state=[$(state)]"
new; build >/dev/null; webrtc_chain_drop; webrtc_jump AWG -s 192.168.1.20; echo "S rc=$? retry=$AWG_RTC_RETRY err=[$AWG_RTC_ERR] state=[$(state)]"
EOF
run_case probe
R=$(cat "$TEST_TMP/result")
assert_has "$R" 'A build rc=0 mode=[vpn] retry=0 state=[vpn string iptables]' 'no u32: string matching takes over'
assert_has "$R" "-p udp -m conntrack --ctstate NEW $S4 -j MARK --set-mark 0x100" 'the string rule'
assert_has "$R" 'A left: rules=6 scratch=0' 'the scratch chain is removed after a failed attempt too'
assert_has "$R" "B LOG: WARNING: WebRTC protection is NOT active — this router's iptables cannot recognise STUN (iptables u32: Couldn't load match \`u32'; iptables string: Couldn't load match \`string'; $TEST_TMP/fw/iptables u32: Couldn't load match \`u32'; $TEST_TMP/fw/iptables string: Couldn't load match \`string')" 'every attempt is named, in one line'
assert_has "$R" 'build rc=1 mode=[] retry=0 state=[vpn nomatch]' 'neither match: not installed, and a retry would not help'
assert_has "$R" 'B left: rules=0 scratch=0' 'nothing is left behind'
assert_has "$R" "C build rc=0 mode=[vpn] retry=0 state=[vpn u32 $TEST_TMP/fw/iptables]" 'the firmware program steps in'
assert_has "$R" 'C left: rules=6 scratch=0' 'with the whole chain'
assert_has "$R" 'C by firmware=6 by path=0' 'every rule of the chain is added by the program that can'
assert_has "$R" 'C jumps by path=2' 'the jumps are ordinary rules'
assert_has "$R" 'D LOG: WARNING: WebRTC protection is NOT active' 'no program has the conntrack match'
assert_has "$R" 'D left: rules=0 scratch=0' 'nothing is left behind'
assert_has "$R" 'E build rc=0 mode=[vpn] retry=0 state=[vpn string iptables]' 'a match the firmware cannot list is not used'
assert_has "$R" 'F LOG: WARNING: WebRTC protection is NOT active' 'no listable match at all'
assert_has "$R" 'F left: rules=0 scratch=0' 'nothing is left behind'
assert_has "$R" 'G build rc=0 mode=[vpn] retry=0 state=[vpn u32 iptables]' 'a passing lock changes nothing'
assert_has "$R" 'G sleeps=3' 'it is waited out'
assert_has "$R" 'H LOG: WARNING: WebRTC protection is NOT active — iptables stayed locked by another program' 'a lasting lock is named'
assert_has "$R" 'build rc=1 mode=[] retry=1 state=[vpn error]' 'and leaves the next Apply to retry'
assert_has "$R" 'H sleeps=8' 'without waiting anew for every program and match'
assert_has "$R" 'H2 LOG: WARNING: WebRTC protection is NOT active — iptables stayed locked by another program; press Apply again
build rc=1 mode=[] retry=1 state=[vpn error]' 'free again in the middle of the tryout: the next Apply is the retry, not the second-best match'
assert_has "$R" 'T LOG: WARNING: WebRTC protection is NOT active — iptables stayed locked by another program; press Apply again
build rc=1 mode=[] retry=1 state=[vpn error]' 'a match that was locked out does not count as missing: the other one is not taken for it'
assert_has "$R" 'T left: rules=0 scratch=0' 'nothing is left behind'
assert_has "$R" 'U LOG: WARNING: WebRTC protection is NOT active — a rule could not be added (Another app is currently holding the xtables lock.); press Apply again
build rc=1 mode=[] retry=1 state=[vpn error]' 'a lock taken in the middle is named as the cause'
assert_has "$R" 'U left: rules=0 scratch=0' 'half a chain is not kept'
assert_has "$R" 'U sleeps=4 tried=3' 'waited for once; the rules after it are not tried'
assert_has "$R" 'V sleeps=8 retry=1 err=[Another app is currently holding the xtables lock.]' 'not 4 seconds for every device'
assert_has "$R" 'V then rc=0 sleeps=10' 'a call that got through restores the patience'
assert_has "$R" 'I LOG: WARNING: WebRTC protection is NOT active — a rule could not be added (Invalid argument.)' 'a refused rule is named'
assert_has "$R" 'I left: rules=0 scratch=0' 'half a chain is not kept'
assert_has "$R" 'I jumps=0' 'and nothing jumps to it'
assert_has "$R" 'J LOG: WARNING: WebRTC protection is NOT active — awg0 has no IPv4 address yet' 'no tunnel address'
assert_has "$R" 'K build rc=0 mode=[block] retry=0 state=[block u32 iptables]' 'block does not need the address'
assert_has "$R" 'L used=0 retry=1 err=[Invalid argument.] state=[vpn u32 iptables no-jump]' 'a refused jump asks for a retry and is noted for the page'
assert_has "$R" 'L again state=[vpn u32 iptables no-jump] live=[vpn]' 'noted once, and the protection counts as installed'
assert_has "$R" 'L rebuilt state=[vpn u32 iptables]' 'the next build starts clean'
assert_has "$R" '
-s 192.168.1.20 -j RETURN' 'the device rules are completed all the same'
assert_has "$R" 'M same=yes' 'a rebuild does not pile up'
assert_has "$R" 'N kept=1' 'a chain in use stays'
assert_has "$R" 'N gone=0' 'an unused one goes'
assert_has "$R" 'O LOG: WARNING: WebRTC protection is NOT active — a rule could not be added (Resource temporarily unavailable.); press Apply again
build rc=1 mode=[] retry=1 state=[block error]' 'an old chain that stays is a failure'
assert_has "$R" 'O then build rc=0 mode=[block] retry=0 state=[block u32 iptables]' 'the next Apply repairs it'
assert_has "$R" 'O marks=0' 'without a trace of the old mode'
assert_has "$R" 'P LOG: WebRTC protection: a device is left out, iptables does not accept its address (host/network not found)
build rc=0 mode=[vpn] retry=0 state=[vpn u32 iptables]
-s 192.168.1.10 -j RETURN' 'a typo in one row does not take the protection from the others'
assert_has "$R" 'P used=1 retry=0 state=[vpn u32 iptables] jumps=2' 'the same for a row with a Geo policy, by address and by MAC'
assert_has "$R" 'P rc=0' 'which is not a failure'
assert_eq "$(grep -c 'a device is left out' "$TEST_TMP/result")" 3 'each such row is said once'
assert_has "$R" 'Q rc=1 retry=1 state=[vpn u32 iptables no-jump]' 'a missing match is a failure'
assert_has "$R" 'R rc=1 retry=1 state=[vpn u32 iptables no-jump]' 'and is not taken for a bad address'
assert_has "$R" "S rc=1 retry=1 err=[Couldn't load target \`AWG_RTC'] state=[vpn u32 iptables no-jump]" 'nor is a missing chain'
echo 'PASS: recognition fallback, choice of program, busy lock, refused rules, bad device rows, teardown'

# ---------------------------------------------------------------------------------------------
# 4. IPv6: отказ для STUN на выходе из роутера — своя цепочка и один переход, без дублей, снимается
#    целиком. Рядом с Xray — ещё одна, чтобы он не забрал эти пакеты раньше отказа.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
n(){ echo "jumps=$(grep -c '^FORWARD ' "$V6" || true) rules=$(grep -c '^AWG_RTC ' "$V6" || true) chains=$(grep -c '^AWG_RTC' "$TEST_TMP/chains6" || true)"; }
x(){ echo "$(n) xray: jumps=$(grep -c '^PREROUTING ' "$V6M" || true) rules=$(grep -c '^AWG_RTC ' "$V6M" || true) chains=$(grep -c '^AWG_RTC' "$TEST_TMP/chains6m" || true)"; }
reset; echo filter > "$TEST_TMP/tables6"; SETTING=vpn; webrtc_v6_sync; echo "A $(n)"
build >/dev/null; webrtc_v6_sync; echo "B $(n)"; cat "$V6"
: > "$CALLS"; webrtc_v6_sync; echo "C $(n) writes=$(grep -c -- ' -[AIDFNX] ' "$CALLS" || true)"
# Nothing on record with the option on = an Apply is building the IPv4 side just now: the refusal stays.
mv "$RTC_STATE" "$RTC_STATE.t"; webrtc_v6_sync; echo "C2 $(n)"; SETTING=0; webrtc_v6_sync; echo "C3 $(n)"
SETTING=vpn; mv "$RTC_STATE.t" "$RTC_STATE"; webrtc_v6_sync
webrtc_v6_drop; echo "D $(n)"
noadd path6 u32; noadd fw6 u32; webrtc_v6_sync; echo "E $(n)"; grep udp "$V6"
rm -f "$TEST_TMP"/noadd.*; webrtc_v6_drop; noadd path6 conntrack; webrtc_v6_sync; echo "F $(n)"
webrtc_v6_sync; echo "G $(n)"; webrtc_v6_drop; echo "H $(n)"; rm -f "$TEST_TMP"/noadd.*
# A wipe caught in the middle: the jump alone, or the chain alone, is completed, not doubled.
webrtc_v6_sync; ip6tables -F AWG_RTC; webrtc_v6_sync; echo "I $(n)"
ip6tables -D FORWARD ! -o br+ -j AWG_RTC; webrtc_v6_sync; echo "J $(n)"
sed '/^AWG_RTC -p tcp /d' "$V6" > "$V6.n"; mv "$V6.n" "$V6"; webrtc_v6_sync; echo "J2 $(n)"
ip6tables -A FORWARD ! -o br+ -j AWG_RTC; webrtc_v6_drop; echo "J3 $(n)"; webrtc_v6_sync
# Nobody uses the VPN any more; then a device does.
DEFPOL=direct; echo '192.168.1.10,vpn_tv,direct,' > "$CLIENTS_FILE"; webrtc_v6_sync; echo "K $(n)"
echo '192.168.1.11,PC,vpn_geo_2,' >> "$CLIENTS_FILE"; webrtc_v6_sync; echo "L $(n)"
DEFPOL=''; webrtc_v6_sync; echo "M $(n)"
echo 'vpn nomatch' > "$RTC_STATE"; webrtc_v6_sync; echo "N $(n)"
# It cannot be installed: said, and nothing is left — above all no jump into half a chain.
echo 'vpn u32 iptables' > "$RTC_STATE"; noadd path6 'u32 string'; noadd fw6 'u32 string'; webrtc_v6_sync; echo "O $(n) state=[$(state)]"
rm -f "$TEST_TMP"/noadd.*; badrule 'AWG_RTC -p udp *'; webrtc_v6_sync; echo "P $(n) state=[$(state)]"
# What was missing is forgotten once it is there, or no longer needed: IPv6 switched off.
badrule nothing; webrtc_v6_sync; echo "Q $(n) state=[$(state)]"
# Per key, like the real one; what was asked for is written down. ('' = no answer.) The second WAN's
# setting exists on every router, as "disabled".
nvram(){ echo "$2" >> "$TEST_TMP/asked"; case "$2" in ipv6_service) echo "$IP6SVC" ;; ipv61_service) echo "$IP6SVC2" ;; esac; }
IP6SVC2=disabled
echo 'vpn u32 iptables no-xray no-ipv6' > "$RTC_STATE"
IP6SVC=disabled; setup_ipv6_block; echo "R state=[$(state)]"
webrtc_v6_drop; IP6SVC=native; setup_ipv6_block; echo "S $(n) state=[$(state)]"
echo 'vpn nomatch' > "$RTC_STATE"; webrtc_gap no-ipv6 1; echo "T state=[$(state)]"
echo 'vpn u32 iptables no-ipv6' > "$RTC_STATE"; _d=$DEFPOL; DEFPOL=direct; : > "$CLIENTS_FILE"; webrtc_v6_sync; echo "T2 state=[$(state)]"; DEFPOL=$_d
rm -f "$RTC_STATE"; webrtc_gap no-ipv6 1; echo "U state=[$(state)]"
echo '--- next to Xray'
# "Next to Xray" = AWG_PRIO is hooked in. (XRAY stays 0 here: it may be away for a moment.)
prio(){ iptables -t mangle -D PREROUTING -j AWG_PRIO 2>/dev/null; [ "$1" = 0 ] || iptables -t mangle -A PREROUTING -j AWG_PRIO; }
reset; SETTING=vpn; build >/dev/null; prio 1; : > "$CALLS"; webrtc_v6_sync; echo "V $(x)"; cat "$V6M"
grep -- ' -I ' "$CALLS" | sed 's/^path6 /order: /'
: > "$CALLS"; webrtc_v6_sync; echo "W $(x) writes=$(grep -c -- ' -[AIDFNX] ' "$CALLS" || true)"
ip6tables -t mangle -F AWG_RTC; webrtc_v6_sync; echo "X $(x)"
ip6tables -F AWG_RTC; : > "$CALLS"; webrtc_v6_sync; echo "X2 $(x) first: $(grep -m 1 -- ' -[DIAFX] ' "$CALLS")"
prio 0; webrtc_v6_follow_xray; echo "Y $(x)"
prio 1; webrtc_v6_follow_xray; echo "Y2 $(x)"
prio 0; busyrule '-C PREROUTING -j AWG_PRIO'; webrtc_v6_sync; echo "Y3 $(x)"
webrtc_v6_drop mangle; webrtc_v6_sync; echo "Y4 $(x) state=[$(state)]"; rm -f "$TEST_TMP/busyrule"; webrtc_v6_sync; echo "Y5 $(x)"
prio 1; webrtc_v6_drop; echo "Z $(x)"; webrtc_v6_follow_xray; echo "Z0 $(x)"
# Either part refused. The way past Xray never stands without the refusal behind it.
badrule 'AWG_RTC * REJECT *'; webrtc_v6_sync; echo "Z1 $(x) state=[$(state)]"
badrule 'AWG_RTC * ACCEPT'; webrtc_v6_sync; echo "Z2 $(x) state=[$(state)]"
badrule nothing; webrtc_v6_sync; echo "Z3 $(x) state=[$(state)]"
# Without Xray, a table that nobody uses is not even looked into.
webrtc_v6_drop; prio 0; echo filter > "$TEST_TMP/tables6"; : > "$CALLS"; webrtc_v6_sync; webrtc_v6_drop; echo "Z4 mangle calls=$(grep -c '^path6 -t mangle' "$CALLS" || true)"
# IPv6 is switched off on the router: nothing stays, whatever the firmware has wiped. No answer from
# nvram is not a reason to take a working refusal down; with no table loaded there is nothing to look for.
prio 1; IP6SVC=native; setup_ipv6_block; echo filter > "$TEST_TMP/tables6"; echo mangle >> "$TEST_TMP/tables6"
IP6SVC=''; setup_ipv6_block; echo "Z5 $(x)"
ip6tables -F FORWARD; ip6tables -F AWG_RTC; ip6tables -X AWG_RTC
IP6SVC=disabled; setup_ipv6_block; echo "Z6 $(x)"
IP6SVC=native; setup_ipv6_block; echo "Z7 $(x)"; IP6SVC=disabled; setup_ipv6_block; echo "Z8 $(x)"
rm -f "$TEST_TMP/tables6"; : > "$CALLS"; setup_ipv6_block; echo "Z9 calls=$(grep -c . "$CALLS" || true)"
echo '--- IPv6 on for the second WAN only'
# A firmware that lets IPv6 be set up for every WAN gives the LAN the second one's when the first is off.
KINDS6='dhcp6 ipv6pt flets 6in4 6to4 6rd other static6'
second(){ IP6SVC=$1; IP6SVC2=$2; : > "$TEST_TMP/asked"; : > "$CALLS"; setup_ipv6_block; }
asked(){ echo $(cat "$TEST_TMP/asked"); }
reset; SETTING=vpn; build >/dev/null; prio 1; second disabled dhcp6; echo "2A $(x) state=[$(state)] asked=[$(asked)]"
second disabled dhcp6; echo "2B $(x) writes=$(grep -c -- ' -[AIDFNX] ' "$CALLS" || true)"
second '' dhcp6; echo "2C $(x) asked=[$(asked)]"
second disabled ''; echo "2D $(x)"; second disabled disabled; second disabled ''; echo "2D2 $(x)"
for k in $KINDS6; do second disabled disabled; echo "2E $k: $(x)"; second disabled $k; echo "2F $k: $(x)"; done
second disabled disabled; badrule 'AWG_RTC * REJECT *'; second disabled 6rd; echo "2G $(x) state=[$(state)]"
second disabled ''; echo "2G2 $(x) state=[$(state)]"
second disabled disabled; echo "2H $(x) state=[$(state)]"; badrule nothing
second disabled other; echo "2I $(x)"; SETTING=0; second disabled other; echo "2I2 $(x) asked=[$(asked)]"
SETTING=block; build >/dev/null; second disabled dhcp6; echo "2K $(x) state=[$(state)]"
SETTING=vpn; second native dhcp6; echo "2J $(x) asked=[$(asked)]"
EOF
run_case ipv6
R=$(cat "$TEST_TMP/result")
assert_has "$R" 'A jumps=0 rules=0 chains=0' 'nothing before the IPv4 side is in place'
assert_has "$R" "B jumps=1 rules=2 chains=1
AWG_RTC -p tcp -m multiport --dports 3478,5349 -m conntrack --ctstate NEW -j REJECT --reject-with icmp6-adm-prohibited
AWG_RTC -p udp -m conntrack --ctstate NEW $U6 -j REJECT --reject-with icmp6-adm-prohibited
FORWARD ! -o br+ -j AWG_RTC" 'the chain first, its only jump last; from wherever it comes, unless it goes to the LAN'
assert_has "$R" 'C jumps=1 rules=2 chains=1 writes=0' 'an intact chain is left alone'
assert_has "$R" 'C2 jumps=1 rules=2 chains=1' 'an Apply at work in another process: not touched'
assert_has "$R" 'C3 jumps=0 rules=0 chains=0' 'switched off: gone'
assert_has "$R" 'D jumps=0 rules=0 chains=0' 'dropped completely'
assert_has "$R" "E jumps=1 rules=2 chains=1
AWG_RTC -p udp -m conntrack --ctstate NEW $S6 -j REJECT --reject-with icmp6-adm-prohibited" 'ip6tables without u32 falls back to string on its own'
assert_has "$R" 'F jumps=1 rules=2 chains=1' 'the firmware program steps in'
assert_has "$R" 'G jumps=1 rules=2 chains=1' 'and its chain is recognised as intact'
assert_has "$R" 'H jumps=0 rules=0 chains=0' 'and removed by the other program'
assert_has "$R" 'I jumps=1 rules=2 chains=1' 'an emptied chain is refilled'
assert_has "$R" 'J jumps=1 rules=2 chains=1' 'a lost jump is restored'
assert_has "$R" 'J2 jumps=1 rules=2 chains=1' 'a lost rule too'
assert_has "$R" 'J3 jumps=0 rules=0 chains=0' 'every copy of the jump is removed'
assert_has "$R" 'K jumps=0 rules=0 chains=0' 'no VPN device, no rule'
assert_has "$R" 'L jumps=1 rules=2 chains=1' 'a Geo device brings it back'
assert_has "$R" 'M jumps=1 rules=2 chains=1' 'an unset default policy means direct'
assert_has "$R" 'N jumps=0 rules=0 chains=0' 'not without the IPv4 side'
assert_has "$R" 'O jumps=0 rules=0 chains=0 state=[vpn u32 iptables no-ipv6]' 'not installable: nothing left, noted for the page'
assert_has "$R" 'P jumps=0 rules=0 chains=0 state=[vpn u32 iptables no-ipv6]' 'half installable: nothing left'
assert_has "$R" 'Q jumps=1 rules=2 chains=1 state=[vpn u32 iptables]' 'the next success clears the note'
assert_has "$R" 'R state=[vpn u32 iptables no-xray]' 'IPv6 switched off: nothing is missing there, other notes stay'
assert_has "$R" 'S jumps=3 rules=2 chains=1 state=[vpn u32 iptables no-xray]' 'setup_ipv6_block brings the rules along'
assert_has "$R" 'T state=[vpn nomatch]' 'no notes about a protection that is not installed'
assert_has "$R" 'T2 state=[vpn u32 iptables]' 'nor about rules that nobody needs'
assert_has "$R" 'U state=[none]' 'and none when it is off'
OK6='jumps=1 rules=2 chains=1'; NO6='jumps=0 rules=0 chains=0'
assert_has "$R" "V $OK6 xray: $OK6
AWG_RTC -p tcp -m multiport --dports 3478,5349 -m conntrack --ctstate NEW -j ACCEPT
AWG_RTC -p udp -m conntrack --ctstate NEW $U6 -j ACCEPT
PREROUTING -j AWG_RTC
order: -t filter -I FORWARD ! -o br+ -j AWG_RTC
order: -t mangle -I PREROUTING -j AWG_RTC" 'next to Xray: the same packets are let past it, once the refusal stands'
assert_has "$R" "W $OK6 xray: $OK6 writes=0" 'both intact: left alone'
assert_has "$R" "X $OK6 xray: $OK6" 'an emptied chain is refilled'
assert_has "$R" "X2 $OK6 xray: $OK6 first: path6 -t mangle -D PREROUTING -j AWG_RTC" 'the refusal is built anew: the way past Xray is closed meanwhile'
assert_has "$R" "Y $OK6 xray: $NO6" 'Xray is gone: only the refusal stays'
assert_has "$R" "Y2 $OK6 xray: $OK6" 'Xray is back'
assert_has "$R" "Y3 $OK6 xray: $OK6" 'the lock is taken, whether the hook is there is not known: the part stays'
assert_has "$R" "Y4 $OK6 xray: $OK6 state=[vpn u32 iptables]" 'or is built — a gap that nobody speaks of would be worse than two rules too many'
assert_has "$R" "Y5 $OK6 xray: $NO6" 'known again: no hook, no part'
assert_has "$R" "Z0 $NO6 xray: $NO6" 'the watchdog leaves a router without the refusal (IPv6 off) alone'
assert_has "$R" "Z $NO6 xray: $NO6" 'both are dropped'
assert_has "$R" "Z1 $NO6 xray: $NO6 state=[vpn u32 iptables no-ipv6]" 'no refusal, no way past Xray'
assert_has "$R" "Z2 $OK6 xray: $NO6 state=[vpn u32 iptables no-ipv6]" 'the way past Xray refused: noted for the page'
assert_has "$R" "Z3 $OK6 xray: $OK6 state=[vpn u32 iptables]" 'and forgotten once it is there'
assert_has "$R" 'Z4 mangle calls=0' 'an unused table is not loaded'
assert_has "$R" "Z5 jumps=3 rules=2 chains=1 xray: $OK6" 'no answer from nvram: a working refusal stays'
assert_has "$R" "Z6 $NO6 xray: $NO6" 'IPv6 switched off, the refusal wiped with it: no way past Xray is left behind'
assert_has "$R" "Z7 jumps=3 rules=2 chains=1 xray: $OK6" 'IPv6 is back: so are both parts'
assert_has "$R" "Z8 jumps=2 rules=0 chains=0 xray: $NO6" 'IPv6 switched off, nothing wiped: both parts go'
assert_has "$R" 'Z9 calls=0' 'IPv6 off and no table loaded: not one call'
assert_has "$R" "2A $OK6 xray: $OK6 state=[vpn u32 iptables] asked=[ipv6_service ipv61_service]" 'IPv6 on for the second WAN only: refused as well, next to Xray too'
assert_has "$R" "2B $OK6 xray: $OK6 writes=0" 'and left alone by the next Apply'
assert_has "$R" "2C $OK6 xray: $OK6 asked=[ipv6_service]" 'no answer about the first WAN: nothing is touched, nothing more is asked'
assert_has "$R" "2D $OK6 xray: $OK6" 'no answer about the second: a working refusal stays'
assert_has "$R" "2D2 $NO6 xray: $NO6" 'and where there is none, none is put in'
for k in dhcp6 ipv6pt flets 6in4 6to4 6rd other static6; do
    assert_has "$R" "2E $k: $NO6 xray: $NO6" 'off for both, as on an ordinary router: both parts go'
    assert_has "$R" "2F $k: $OK6 xray: $OK6" "every kind of IPv6 counts: $k"
done
assert_has "$R" "2G $NO6 xray: $NO6 state=[vpn u32 iptables no-ipv6]" 'the refusal cannot be added: noted for the page'
assert_has "$R" "2G2 $NO6 xray: $NO6 state=[vpn u32 iptables no-ipv6]" 'no answer about the second: the note stays as well'
assert_has "$R" "2H $NO6 xray: $NO6 state=[vpn u32 iptables]" 'and forgotten once IPv6 is off'
assert_has "$R" "2I $OK6 xray: $OK6" 'in place again'
assert_has "$R" "2I2 $NO6 xray: $NO6 asked=[ipv6_service]" 'the protection is switched off: gone, and the second WAN is not asked about'
assert_has "$R" "2K $OK6 xray: $OK6 state=[block u32 iptables]" 'the same in the mode without WebRTC'
assert_has "$R" "2J jumps=3 rules=2 chains=1 xray: $OK6 asked=[ipv6_service]" 'on for the first WAN: that is enough'
assert_eq "$(grep -c 'LOG: WARNING: WebRTC protection covers IPv4 only' "$TEST_TMP/result")" 5 'every failure is said'
echo 'PASS: IPv6 refusal — one chain, one jump, own choice of match and program, past Xray'

# ---------------------------------------------------------------------------------------------
# 5. Рядом с Xray (AWG_PRIO): те же места, исключения политики не нарушаются.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
reset; SETTING=vpn; _xray_prio_geo 1 -s 192.168.1.20; echo '--- not installed'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; build >/dev/null; _xray_prio_geo 1 -s 192.168.1.20; echo '--- vpn'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; HAVE_EXC=0; _xray_prio_geo 1; echo '--- vpn default, no exceptions'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; HAVE_EXC=1; SETTING=block; build >/dev/null; _xray_prio_geo 1 -s 192.168.1.20; echo '--- block'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; GMODE=direct; _xray_prio_geo 1 -s 192.168.1.20 > "$TEST_TMP/notes"; echo '--- block exclude'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; SETTING=vpn; build >/dev/null; _xray_prio_geo 1 -s 192.168.1.20 >> "$TEST_TMP/notes"; echo '--- vpn exclude'; rules AWG_PRIO
iptables -t mangle -F AWG_PRIO; SETTING=0; build >/dev/null; _xray_prio_geo 1 -s 192.168.1.20 >> "$TEST_TMP/notes"; echo '--- off exclude'; rules AWG_PRIO
echo '--- end'; cat "$TEST_TMP/notes"; GMODE=vpn
# A refused jump is said at once (the summary of setup_firewall comes earlier) and noted for the page;
# the next run, or the end of Xray, clears the note.
get_lan_net(){ :; }; get_endpoint(){ :; }; geo_policy_of_ref(){ echo 1; }
iptables -t mangle -F AWG_PRIO; SETTING=vpn; build >/dev/null; badrule 'AWG_PRIO *-j AWG_RTC'
XRAY=1; setup_xray_priority; echo "A state=[$(state)] retry=$AWG_RTC_RETRY"
badrule nothing; setup_xray_priority; echo "B state=[$(state)]"
echo 'vpn u32 iptables no-jump no-xray' > "$RTC_STATE"; XRAY=0; setup_xray_priority; echo "C state=[$(state)]"
# RTC_CHAIN only marks: a lost ACCEPT hands the packet to Xray, so it is noted like a lost jump. And
# a refused TCP jump does not take the ACCEPT, i.e. UDP, along.
XRAY=1; badrule 'AWG_PRIO *--mark 0x100 -j ACCEPT'; setup_xray_priority; echo "D state=[$(state)] retry=$AWG_RTC_RETRY"
badrule 'AWG_PRIO *-p tcp *'; setup_xray_priority; echo "E state=[$(state)] udp=$(rules AWG_PRIO | grep -c -- '-p udp -j AWG_RTC') accept=$(rules AWG_PRIO | grep -c -- '--mark 0x100 -j ACCEPT')"
badrule nothing; SETTING=block; build >/dev/null; setup_xray_priority; echo "F state=[$(state)] accept=$(rules AWG_PRIO | grep -c -- '--mark 0x100 -j ACCEPT' || true)"
EOF
run_case xray
R=$(cat "$TEST_TMP/result")
assert_has "$R" 'LOG: WARNING: WebRTC protection next to Xray does not cover every Geo device — a rule could not be added (Invalid argument.); press Apply again' 'a refused jump next to Xray is named'
assert_has "$R" 'A state=[vpn u32 iptables no-xray] retry=1' 'and noted'
assert_has "$R" 'B state=[vpn u32 iptables]' 'until the next run succeeds'
assert_has "$R" 'C state=[vpn u32 iptables no-jump]' 'or Xray is gone; the other note stays'
assert_has "$R" 'D state=[vpn u32 iptables no-jump no-xray] retry=1' 'the way out past Xray refused: noted'
assert_eq "$(grep -c 'LOG: WARNING: WebRTC protection next to Xray' "$TEST_TMP/result")" 3 'every failure is said'
assert_has "$R" 'E state=[vpn u32 iptables no-jump no-xray] udp=1 accept=1' 'TCP refused: UDP is still covered'
assert_has "$R" 'F state=[block u32 iptables] accept=0' 'block has nothing to let out'
assert_eq "$(part 'not installed')" "-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -m set --match-set G dst -j ACCEPT
-s 192.168.1.20 -j RETURN" 'without the protection the Xray chain is unchanged'
NX='-m set ! --match-set X dst'
assert_eq "$(part vpn)" "-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -m set --match-set G dst -j ACCEPT
-s 192.168.1.20 $NX -p udp -j AWG_RTC
-s 192.168.1.20 $NX $TCPJ
-s 192.168.1.20 $NX -m mark --mark 0x100 -j ACCEPT
-s 192.168.1.20 -j RETURN" 'vpn: what the chain marked is kept from Xray'
assert_eq "$(part 'vpn default, no exceptions')" "-m set --match-set G dst -j MARK --set-mark 0x100
-m set --match-set G dst -j ACCEPT
-p udp -j AWG_RTC
$TCPJ
-m mark --mark 0x100 -j ACCEPT" 'vpn: the default policy'
assert_eq "$(part block)" "-s 192.168.1.20 $NX -p udp -j AWG_RTC
-s 192.168.1.20 $NX $TCPJ
-s 192.168.1.20 -m set --match-set G dst -j MARK --set-mark 0x100
-s 192.168.1.20 -m set --match-set G dst -j ACCEPT
-s 192.168.1.20 -j RETURN" 'block: before the list'
assert_eq "$(part 'block exclude')" "-s 192.168.1.20 $NX -p udp -j AWG_RTC
-s 192.168.1.20 $NX $TCPJ" 'block: an exclude-mode policy, otherwise left to Xray, is covered as well'
assert_eq "$(part 'vpn exclude')$(part 'off exclude')" '' 'vpn: such a policy is left to Xray as a whole'
assert_eq "$(grep 'exclude-mode' "$TEST_TMP/result" | sed 's/.*(//')" 'its traffic keeps using Xray, except STUN: it is dropped)
its traffic keeps using Xray, STUN included)
its traffic keeps using Xray)' 'and the journal says which'
# Под --ctrepldst подходят и ОТВЕТЫ, пришедшие из туннеля. Метка увела бы их в таблицу 300, где дороги
# назад может и не быть, и звонок оттуда бы оглох. Поэтому первое правило обеих цепочек —
# «адресовано самому роутеру».
for _w in 'setup_firewall AWG_CHAIN' 'setup_xray_priority AWG_PRIO_CHAIN'; do
    assert_eq "$(extract "${_w% *}" | grep -F -- "-A \"\$${_w#* }\" " | sed -n '1s/^ *//; 1s/^chain_ipt //; 1s/^iptables -t mangle //; 1p')" \
        "-A \"\$${_w#* }\" -m addrtype --dst-type LOCAL -j RETURN" "${_w% *}: the first rule"
done
# Xray that starts or stops after us is noticed by the watchdog, and the IPv6 half depends on it too:
# the last part of do_watchdog, run on its own.
{ cat "$TEST_TMP/lib.sh"; extract lock_held; echo 'tick(){'; extract do_watchdog | sed -n '/^    if is_running && ! lock_held; then$/,$p'; } > "$TEST_TMP/lib2.sh"
grep -q 'WATCHDOG: xray no longer capturing' "$TEST_TMP/lib2.sh" || fail 'the Xray part of do_watchdog was not found'
mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
LOCKDIR="$TEST_TMP/lock"; is_running(){ :; }; get_lan_net(){ :; }; get_endpoint(){ :; }; geo_policy_of_ref(){ echo 1; }
iptables(){ [ "$*" != '-t mangle -I PREROUTING 1 -j AWG_PRIO' ] || set -- -t mangle -I PREROUTING -j AWG_PRIO; sh "$TEST_TMP/ipt" path4 "$@"; }
w(){ echo "prio=$(grep -c '^PREROUTING -j AWG_PRIO$' "$RULES" || true) refusal=$(grep -c '^FORWARD ' "$V6" || true) past=$(grep -c '^PREROUTING ' "$V6M" || true) writes=$(grep -c -- ' -[AIDFNX] ' "$CALLS" || true) state=[$(state)]"; : > "$CALLS"; }
reset; SETTING=vpn; build >/dev/null; webrtc_v6_sync; : > "$CALLS"; tick; echo "A $(w)"
XRAY=1; tick; echo "B $(w)"; tick; echo "C $(w)"
# A firewall restart while Xray is away for a moment: the part past it is put back all the same.
webrtc_v6_drop; XRAY=0; : > "$CALLS"; webrtc_v6_sync; XRAY=1; echo "D $(w)"; tick; echo "D2 $(w)"
# It cannot be built: one warning, then peace until the next Apply.
XRAY=0; tick; XRAY=1; badrule 'AWG_RTC * ACCEPT'; tick; echo "E $(w)"; tick; echo "F $(w)"
badrule nothing; webrtc_v6_sync; : > "$CALLS"
# An operation holds the lock: it builds all this itself. A dead holder does not count.
mkdir "$LOCKDIR"; echo $$ > "$LOCKDIR/pid"; XRAY=0; tick; echo "G $(w)"
echo 999999999 > "$LOCKDIR/pid"; tick; echo "H $(w)"; rm -rf "$LOCKDIR"
# Switched off: no IPv6 rules, and no IPv6 call on an ordinary tick.
reset; XRAY=1; tick; : > "$CALLS"; tick; echo "I v6 calls=$(grep -c '^path6' "$CALLS" || true) $(w)"
EOF
run_case watchdog
R=$(cat "$TEST_TMP/result")
assert_has "$R" 'A prio=0 refusal=1 past=0 writes=0 state=[vpn u32 iptables]' 'no Xray: nothing to do'
assert_has "$R" 'B prio=1 refusal=1 past=1 ' 'Xray has come: both chains follow'
assert_has "$R" 'C prio=1 refusal=1 past=1 writes=0 ' 'and are left alone afterwards'
assert_has "$R" 'D prio=1 refusal=1 past=1 ' 'the IPv6 rules are rebuilt as a whole even while Xray is not seen'
assert_has "$R" 'D2 prio=1 refusal=1 past=1 writes=0 ' 'and the watchdog finds nothing to do'
assert_has "$R" 'E prio=1 refusal=1 past=0 ' 'it cannot be built'
assert_has "$R" 'F prio=1 refusal=1 past=0 writes=0 state=[vpn u32 iptables no-ipv6]' 'noted, and not tried on every tick'
assert_eq "$(grep -c 'LOG: WARNING: WebRTC protection covers IPv4 only' "$TEST_TMP/result")" 1 'said once'
assert_has "$R" 'G prio=1 refusal=1 past=1 writes=0 ' 'an operation is under way: hands off'
assert_has "$R" 'H prio=0 refusal=1 past=0 ' 'Xray is gone: so are its chain and the part past it'
assert_has "$R" 'I v6 calls=0 prio=1 refusal=0 past=0 writes=0 state=[none]' 'switched off: IPv6 is left alone'
echo 'PASS: next to Xray — same places, exceptions respected; answers are never marked; the watchdog'

# ---------------------------------------------------------------------------------------------
# 6. Что видят статус, диагностика и анализатор.
# ---------------------------------------------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
reset
for s in 'vpn u32 iptables' 'block string /usr/sbin/iptables' 'vpn u32 iptables no-jump no-ipv6' 'vpn nomatch' 'vpn error' ''; do
    if [ -n "$s" ]; then echo "$s" > "$RTC_STATE"; else rm -f "$RTC_STATE"; fi
    echo "live [$s] = [$(webrtc_live_mode)]"
done
mangle_chain_counters(){ cat <<'C'
Chain AWG_RTC (4 references)
    pkts      bytes target     prot opt in     out     source               destination
     900   810000 RETURN     all  --  *      *       0.0.0.0/0            0.0.0.0/0            mark match 0x100
    1234   999999 MARK       all  --  *      *       0.0.0.0/0            0.0.0.0/0            ctrepldst 10.8.0.2 MARK set 0x100
      77     9999 RETURN     all  --  *      *       0.0.0.0/0            0.0.0.0/0            ctstatus CONFIRMED
      12      576 MARK       udp  --  *      *       0.0.0.0/0            0.0.0.0/0            ctstate NEW u32 "0x0>>0x16&0x3c@0xc=0x2112a442" MARK set 0x100
       3      180 MARK       tcp  --  *      *       0.0.0.0/0            0.0.0.0/0            ctstate NEW MARK set 0x100
C
}
mangle_dump(){ printf '%s\n' '-A AWG -s 192.168.1.20/32 -p udp -j AWG_RTC' '-A AWG -s 192.168.1.20/32 -p tcp -m multiport --dports 3478,5349 -j AWG_RTC' '-A AWG -j RETURN'; }
ip6tables(){ echo '      5      300 REJECT     udp      br+    !br+    ::/0                 ::/0                 u32 "0x34=0x2112a442" ctstate NEW reject-with icmp6-adm-prohibited'; }
SETTING=''; diag_webrtc; echo ---
SETTING=vpn; echo 'vpn u32 iptables' > "$RTC_STATE"; diag_webrtc; echo ---
mangle_chain_counters(){ printf '%s\n' '      8      384 DROP       udp  --  *      *       0.0.0.0/0            0.0.0.0/0            ctstate NEW STRING match  "|2112a442|" ALGO name bm FROM 32 TO 36' '      2      120 DROP       tcp  --  *      *       0.0.0.0/0            0.0.0.0/0            ctstate NEW'; }
ip6tables(){ :; }
SETTING=block; echo 'block string /usr/sbin/iptables' > "$RTC_STATE"; diag_webrtc; echo ---
mangle_chain_counters(){ return 1; }
SETTING=vpn; echo 'vpn nomatch' > "$RTC_STATE"; diag_webrtc
EOF
run_case reports
R=$(cat "$TEST_TMP/result")
for _w in '[vpn u32 iptables] = [vpn]' '[block string /usr/sbin/iptables] = [block]' '[vpn u32 iptables no-jump no-ipv6] = [vpn]' '[vpn nomatch] = []' '[vpn error] = []' '[] = []'; do assert_has "$R" "live $_w" 'live mode'; done
assert_has "$R" 'setting=off, installed=nothing
---' 'off is one line'
assert_has "$R" 'setting=vpn, installed=vpn u32 iptables
  packets of flows kept in the tunnel: 1234
  STUN flows    sent into the tunnel: 12
  TURN over TCP sent into the tunnel: 3
  jumps from the Geo rules: 2
  STUN refused over IPv6: 5 packet(s)' 'the counters of the vpn mode'
assert_has "$R" 'setting=block, installed=block string /usr/sbin/iptables
  STUN flows    dropped: 8
  TURN over TCP dropped: 2' 'the counters of the block mode'
assert_has "$R" 'STUN refused over IPv6: no rule' 'no IPv6 rule is said, not counted as zero'
assert_has "$R" 'setting=vpn, installed=vpn nomatch
  (chain AWG_RTC is absent)' 'an uninstallable protection'

# The status field, cut out of update_status: what the page's note depends on.
{
    printf '. "$TEST_TMP/mock.sh"\n_field(){ local _rtcm="" _rtck="" _rtcx="" webrtc=""\n'
    sed -n '/{ read -r _rtcm _rtck _rtcx < /,/^        esac/p' "$SRC"
    printf 'echo "[$1] -> [$webrtc]"; }\n'
    cat <<'EOF'
for s in 'vpn u32 iptables' 'block string /usr/sbin/iptables' 'vpn u32 iptables no-jump' 'block string /usr/sbin/iptables no-xray no-ipv6' 'vpn nomatch' 'block error'; do
    echo "$s" > "$RTC_STATE"; _field "$s"
done
rm -f "$RTC_STATE"; _field off
EOF
} > "$TEST_TMP/case.sh"
run_case status
assert_eq "$(cat "$TEST_TMP/result")" '[vpn u32 iptables] -> [vpn]
[block string /usr/sbin/iptables] -> [block]
[vpn u32 iptables no-jump] -> [partial]
[block string /usr/sbin/iptables no-xray no-ipv6] -> [partial]
[vpn nomatch] -> [nomatch]
[block error] -> [error]
[off] -> []' 'the status field'

# The analyzer: the 4th column is where the flow really left, "-" stands for a missing port.
lib analyze_flows
cat > "$TEST_TMP/conntrack" <<'EOF'
ipv4     2 udp      17 29 src=192.168.1.20 dst=198.51.100.9 sport=50000 dport=3478 src=198.51.100.9 dst=10.8.0.2 sport=3478 dport=50000 [ASSURED] mark=0 use=2
ipv4     2 tcp      6 431 ESTABLISHED src=192.168.1.20 dst=203.0.113.80 sport=50001 dport=443 src=203.0.113.80 dst=100.70.1.2 sport=443 dport=50001 [ASSURED] mark=0 use=2
ipv4     2 icmp     1 29 src=192.168.1.20 dst=203.0.113.81 type=8 code=0 id=1 src=203.0.113.81 dst=100.70.1.2 type=0 code=0 id=1 mark=0 use=2
ipv4     2 unknown  47 599 src=192.168.1.20 dst=203.0.113.82 [UNREPLIED] src=203.0.113.82 dst=100.70.1.2 mark=0 use=2
ipv4     2 udp      17 29 src=192.168.1.201 dst=198.51.100.10 sport=1 dport=2 src=198.51.100.10 dst=100.70.1.2 sport=2 dport=1 mark=0 use=2
EOF
sed "s#/proc/net/nf_conntrack#\$TEST_TMP/conntrack#g" "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"
grep -q 'TEST_TMP/conntrack' "$TEST_TMP/lib2.sh" || fail 'the conntrack path was not replaced'
mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
printf '. "$TEST_TMP/lib.sh"\nanalyze_flows 192.168.1.20\n' > "$TEST_TMP/case.sh"
run_case analyzer
assert_eq "$(cat "$TEST_TMP/result")" "udp 198.51.100.9 3478 10.8.0.2
tcp 203.0.113.80 443 100.70.1.2
icmp 203.0.113.81 - 100.70.1.2
ip 203.0.113.82 - 100.70.1.2" 'flows with the address they left with'
echo 'PASS: status, diagnostics, analyzer'

# ---------------------------------------------------------------------------------------------
# 7. Те, кто всё это вызывает: порядок в setup_firewall и cleanup_firewall, журнал, блокировка IPv6,
#    адрес туннеля, вторая политика Geo по умолчанию, один проход анализатора.
# ---------------------------------------------------------------------------------------------
line(){ extract "$1" | grep -n -F -- "$2" | head -n 1 | cut -d: -f1; }
before(){ _a=$(line "$1" "$2"); _b=$(line "$1" "$3"); [ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ] || fail "$1: [$2] (line ${_a:-none}) must come before [$3] (line ${_b:-none})"; }
before setup_firewall 'webrtc_chain_build "$default_policy"' '-F "$AWG_CHAIN"'
before setup_firewall 'webrtc_chain_build "$default_policy"' 'emit_geo_rules '
before setup_firewall 'setup_xray_priority' 'if [ "$_chain_dirty" = 1 ] && [ -z "$AWG_RTC_MODE" ]; then webrtc_chain_drop; fi'
before setup_firewall 'setup_xray_priority' 'setup_ipv6_block'
assert_has "$(extract setup_firewall)" 'elif [ "$AWG_RTC_RETRY" != 1 ]; then printf '"'%s'"' "$_chain_sig" > "$CHAIN_SIG_FILE"; fi' 'an unfinished chain is not taken for finished'
before cleanup_firewall 'cleanup_xray_priority' 'webrtc_chain_drop'
before cleanup_firewall 'webrtc_chain_drop' 'rm -f "$RTC_STATE"'
before do_diag 'diag_marks' 'diag_webrtc'

lib webrtc_mode ipt_wait chain_ipt webrtc_stun_match webrtc_probe webrtc_fail webrtc_gap _rtc_add _rtc_refused webrtc_chain_build webrtc_jump \
    webrtc_live_mode emit_geo_rules setup_ipv6_block cleanup_ipv6_block analyze_flows analyze_loop blk_covers
sed -e 's#"/usr/sbin/$_tool" "/sbin/$_tool"##g' -e 's#/proc/net/nf_conntrack#$TEST_TMP/conntrack#g' "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"
{ cat "$TEST_TMP/lib2.sh"; printf 'summary(){\n'; extract setup_firewall | sed -n '/^    case "${AWG_RTC_MODE}:/,/^    esac/p'; echo '}'; } > "$TEST_TMP/lib.sh"
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
. "$TEST_TMP/mock.sh"
# What the journal says about each outcome.
for s in ':0:0' ':0:1' vpn:1:0 vpn:0:0 vpn:1:1 vpn:0:1 block:1:0 block:0:0; do
    IFS=: read -r AWG_RTC_MODE AWG_RTC_USED AWG_RTC_RETRY <<S
$s
S
    AWG_RTC_ERR=''; echo "[$s]=$(summary)"
done
# The second Geo policy as the default one; spaces in the device list, as an old page wrote them.
reset; SETTING=vpn; DEFPOL=vpn_geo_2; printf '192.168.1.10 ,TV, direct ,\n' > "$CLIENTS_FILE"; build
echo "exempt=$(rules AWG_RTC | grep -c -- '^-s 192.168.1.10 -j RETURN$')"; emit_geo_rules 1; echo "used=$AWG_RTC_USED"
# The IPv6 half hangs on the IPv6 block.
nvram(){ echo native; }; webrtc_v6_sync(){ echo 'v6 sync'; }; webrtc_v6_drop(){ echo 'v6 drop'; }
setup_ipv6_block; cleanup_ipv6_block
# The analyzer: a direct address that left with the tunnel's address was taken by the protection.
for v in FLAG ENTRIES SEEN MAP DNS_LOG PID; do eval "ANALYZE_$v=\$TEST_TMP/an.$v"; : > "$TEST_TMP/an.$v"; done
ANALYZE_MAX_SECONDS=600; ANALYZE_MAX_ENTRIES=200; rm -f "$ANALYZE_DNS_LOG"
get_router_ip(){ echo 192.168.1.1; }; analyze_build_map(){ :; }; analyze_dns_queries(){ :; }; analyze_write(){ :; }; analyze_dns_log_off(){ :; }
analyze_verdict(){ echo direct; }; sleep(){ rm -f "$ANALYZE_FLAG"; }; date(){ [ "$1" = +%s ] && echo 1000 || echo 12:00:00; }
analyze_loop 192.168.1.20 vpn_geo 1000; cat "$ANALYZE_ENTRIES"
EOF
run_case callers
R=$(cat "$TEST_TMP/result")
assert_has "$R" '[:0:0]=
[:0:1]=
[vpn:1:0]=LOG: WebRTC protection: STUN of Geo devices, and the calls it opens, go through the VPN
[vpn:0:0]=LOG: WebRTC protection: no rule installed over IPv4 — no working Geo policy sends only the listed addresses through the VPN (one that sends everything else there needs none: only a STUN server on its lists is asked directly)
[vpn:1:1]=LOG: WARNING: WebRTC protection does not cover every Geo device — a rule could not be added (no message); press Apply again
[vpn:0:1]=LOG: WARNING: WebRTC protection does not cover every Geo device — a rule could not be added (no message); press Apply again
[block:1:0]=LOG: WebRTC protection: STUN of Geo devices is dropped — calls in the browser do not work or go on over TCP past the VPN
[block:0:0]=LOG: WebRTC protection: no rule installed over IPv4 — no working Geo policy' 'the journal'
assert_has "$R" 'exempt=1
used=1' 'the second Geo policy as the default one, spaces in the device list'
assert_has "$R" 'v6 sync
v6 drop' 'the IPv6 half goes up and down with the IPv6 block'
assert_has "$R" '"ip":"198.51.100.9","proto":"udp","port":"3478","verdict":"vpn"' 'a flow that left with the tunnel address'
assert_has "$R" '"ip":"203.0.113.80","proto":"tcp","port":"443","verdict":"direct"' 'one that did not'
assert_has "$R" '"ip":"203.0.113.81","proto":"icmp","port":"","verdict":"direct"' 'a flow without ports'

lib tun_ip4
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/lib.sh"
IFACE=awg0
ip(){ [ "$*" = '-4 addr show awg0' ] || return 1; printf '%s\n' '9: awg0: <POINTOPOINT,UP>' '    inet 10.8.0.2/24 scope global awg0' '    inet 10.8.0.3/32 scope global secondary awg0'; }
tun_ip4
EOF
run_case tun_ip4
assert_eq "$(cat "$TEST_TMP/result")" 10.8.0.2 'the first address of the tunnel, without its prefix'
echo 'PASS: the callers — order, journal, IPv6 block, analyzer'

# ---------------------------------------------------------------------------------------------
# 8. Страница: значения списка совпадают с теми, что понимает скрипт, обе локали на месте.
# ---------------------------------------------------------------------------------------------
PAGE=${TEST_PAGE:-"$REPO/addon/amneziawg_page.asp"}
_row=$(sed -n '/<select id="awg_webrtc"/,/<\/select>/p' "$PAGE")
assert_eq "$(printf '%s\n' "$_row" | sed -n 's/.*<option value="\([^"]*\)".*/\1/p' | tr '\n' ' ')" '0 vpn block ' 'the option values'
for _w in TH_WEBRTC ARIA_WEBRTC OPT_WEBRTC_OFF OPT_WEBRTC_VPN OPT_WEBRTC_BLOCK HINT_WEBRTC_HTML WEBRTC_NOMATCH WEBRTC_ERROR WEBRTC_PARTIAL; do
    assert_eq "$(grep -c "^    $_w: \"" "$PAGE")" 2 "string $_w in both languages"
done
assert_has "$(cat "$PAGE")" "custom_settings.awg_webrtc = document.getElementById('awg_webrtc').value;" 'the page saves it'
assert_has "$(cat "$PAGE")" "wr.value = /^(vpn|block)\$/.test(custom_settings.awg_webrtc || '') ? custom_settings.awg_webrtc : '0';" 'and shows what was saved'
assert_has "$(grep -c '"webrtc":"${webrtc}"' "$SRC")" 1 'the status carries it'
assert_has "$(sed -n '/^function updateStatusUI/,/^}/p' "$PAGE")" 'renderWebrtcNote(s);' 'the note follows the status'
if command -v node >/dev/null 2>&1; then
    sed -n '/^function renderWebrtcNote/,/^}/p' "$PAGE" > "$TEST_TMP/note.js"
    cat >> "$TEST_TMP/note.js" <<'EOF'
var el = { style: {} }, document = { getElementById: function(){ return el; } }, T = function(k){ return k; };
function show(name, s){ renderWebrtcNote(s); console.log(name + '=' + el.textContent + '/' + el.style.display); }
['vpn', 'block', 'nomatch', 'error', 'partial', ''].forEach(function(w){ show(w, { running: true, webrtc: w }); });
show('stopped', { running: false, webrtc: 'error' });
show('starting', { running: true, starting: true, webrtc: 'error' });
show('no status', null);
EOF
    assert_eq "$(node "$TEST_TMP/note.js")" 'vpn=/none
block=/none
nomatch=WEBRTC_NOMATCH/
error=WEBRTC_ERROR/
partial=WEBRTC_PARTIAL/
=/none
stopped=/none
starting=/none
no status=/none' 'the note under the select'
fi
echo 'PASS: page — option values, both languages, the note'
