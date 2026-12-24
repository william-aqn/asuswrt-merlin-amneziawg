#!/bin/sh
# Изолированные регрессии: устройства с лимитом скорости в прошивке и политики VPN (1.5.35): sh tests/limiter.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/limiter.sh
# Функции limiter_* берутся из рабочего скрипта. Таблица mangle — файл в том виде, в каком её печатает iptables -S;
# iptables-restore подменён и по-настоящему применяет к файлу то, что ему дали, целиком или никак. Роутер, сеть и права
# root не нужны. То же с настоящими iptables, пакетами и скоростями: tests/lab/limiter.sh (как запускать — в его шапке).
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

mkdir "$TEST_TMP/sbin" "$TEST_TMP/bin"
# The table is the file "table". A restore reads its input whole and then changes the file, or nothing at all.
# "answers": a line for each call, what the program says when it refuses, or "!<command>" = what somebody else
# does to the table right before the commit.
cat > "$TEST_TMP/restore" <<'EOF'
#!/bin/sh
echo "${0#$TEST_TMP/} $*" >> "$TEST_TMP/calls"
cat > "$TEST_TMP/input"
_a=""; [ ! -s "$TEST_TMP/answers" ] || { _a=$(sed -n 1p "$TEST_TMP/answers"); sed 1d "$TEST_TMP/answers" > "$TEST_TMP/rest"; cat "$TEST_TMP/rest" > "$TEST_TMP/answers"; }
case "$_a" in ''|-) ;; '!'*) eval "${_a#!}" ;; *) echo "$_a" >&2; exit 1 ;; esac
awk '
    function bad(w) { print "iptables-restore: line " FNR " failed: " w > "/dev/stderr"; failed = 1; exit 1 }
    function rest(k,   i, s) { s = $0; for (i = 1; i < k; i++) sub(/^[^ ]+ /, "", s); return s }
    FNR == NR {
        if ($1 == "-N") { chain[++nc] = $2; n[$2] = 0 }
        else if ($1 == "-A") { if (!($2 in n)) { chain[++nc] = $2; builtin[$2] = 1; n[$2] = 0 } r[$2, ++n[$2]] = rest(3) }
        else head = head $0 "\n"
        next
    }
    failed || /^#/ { next }
    /^\*mangle$/ { open = 1; next }
    /^COMMIT$/ { done = 1; next }
    !open || done { bad("outside of the table") }
    ($1 == "-D" || $1 == "-I") && !($2 in n) { bad("no chain") }
    $1 == "-I" && !("AWG" in n) { bad("no target AWG") }
    $1 == "-I" { p = $3 + 0; if (p < 1 || p > n[$2] + 1) bad("no such place"); for (i = ++n[$2]; i > p; i--) r[$2, i] = r[$2, i - 1]; r[$2, p] = rest(4); next }
    $1 == "-D" { for (i = 1; i <= n[$2] && r[$2, i] != rest(3); i++); if (i > n[$2]) bad("no such rule"); for (; i < n[$2]; i++) r[$2, i] = r[$2, i + 1]; n[$2]--; next }
    { bad("unknown") }
    END {
        if (failed || !done) exit 1
        printf "%s", head
        for (j = 1; j <= nc; j++) if (!(chain[j] in builtin)) print "-N " chain[j]
        for (j = 1; j <= nc; j++) for (i = 1; i <= n[chain[j]]; i++) print "-A " chain[j] " " r[chain[j], i]
    }' "$TEST_TMP/table" "$TEST_TMP/input" > "$TEST_TMP/after" || exit 1
cat "$TEST_TMP/after" > "$TEST_TMP/table"
EOF
chmod +x "$TEST_TMP/restore"
cp "$TEST_TMP/restore" "$TEST_TMP/sbin/iptables-restore"; cp "$TEST_TMP/restore" "$TEST_TMP/bin/iptables-restore"

cat > "$TEST_TMP/mock.sh" <<'EOF'
PATH="$TEST_TMP/bin:$PATH"
AWG_CHAIN=AWG; LIM_STATE="$TEST_TMP/state"; T="$TEST_TMP/table"; WHOLE=1
# "locked" = so many looks to come find the lock taken
mangle_dump(){ _l=$(cat "$TEST_TMP/locked"); if [ "$_l" -gt 0 ]; then echo $((_l - 1)) > "$TEST_TMP/locked"; return 4; fi; cat "$T"; [ $WHOLE = 1 ]; }
echo 0 > "$TEST_TMP/locked"
sleep(){ echo "(waits $1 s)"; }
log_msg(){ echo "LOG: $*"; }
ON='192.168.50.0/24'
# What the firmware loads: limit <selector>=<mark> …, the selector is an address, a MAC, a range or net:<subnet>
limit(){
    M=${MASK:-0xffffffff}
    echo "-A PREROUTING -s $ON -d 192.168.50.1/32 -j MARK --set-xmark 0x9/$M"; echo "-A PREROUTING -s $ON -d 192.168.50.1/32 -j RETURN"
    for _e in "$@"; do
        _s=${_e%=*}
        case $_s in
            net:*) _s="-s ${_s#net:}" ;;
            *:*) _s="! -d $ON -m mac --mac-source $_s" ;;
            *-*) _s="! -d $ON -m iprange --src-range $_s" ;;
            *) _s="-s $_s/32 ! -d $ON" ;;
        esac
        echo "-A PREROUTING $_s -j MARK --set-xmark ${_e##*=}/$M"; echo "-A PREROUTING $_s -j RETURN"
    done
}
HEAD='-P PREROUTING ACCEPT
-P FORWARD ACCEPT
-N AWG'
# ordinary firmware: the limiter first, then our jump
fw(){ { echo "$HEAD"; echo '-A PREROUTING -i eth0 -j SKIPLOG'; limit "$@"; printf '%s\n' '-A PREROUTING -j AWG' '-A FORWARD -o awg0 -p tcp -j TCPMSS' '-A AWG -m addrtype --dst-type LOCAL -j RETURN'; } > "$T"; }
plan(){ { cat "$T"; echo '# end 0'; } | limiter_plan; }
ours(){ grep '^-A PREROUTING .* -j AWG$' "$T" || echo '(nothing of ours)'; }
order(){ awk '$1 == "-A" && $2 == "PREROUTING" { t = $NF; if (/--set-xmark/) t = "MARK:" $NF; sub(/\/.*/, "", t); printf "%s%s", sep, t; sep = " " } END { print "" }' "$T"; }
A='192.168.50.10=0x1e'; B='192.168.50.11=0x1f'
EOF

# 1. Что нужно изменить в таблице ----------------------------------------------------------------
lib limiter_plan
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fw 192.168.50.10=0x1e AA:BB:CC:DD:EE:FF=0x1f 192.168.50.20-192.168.50.30=0x20 net:192.168.101.0/24=0xa
echo "# all four kinds"; plan
echo "# the listing was cut short, or the lock was taken"; limiter_plan < "$T"; echo "rc $?"; { cat "$T"; echo '# end 4'; } | limiter_plan; echo "rc $?"
q(){ echo "# $1: [$(plan | tr '\n' ';')]"; }
{ echo "$HEAD"; echo '-A PREROUTING -j AWG'; } > "$T"; q 'no limiter'
fw; q 'a limiter without entries'
fw $A; grep -v '^-N AWG$' "$T" > "$T.2"; mv "$T.2" "$T"; q 'our chain is being rebuilt'
{ echo "$HEAD"; printf '%s\n' '-A PREROUTING -s 192.168.50.10/32 -j MARK --set-xmark 0x1e/0xffffffff' '-A PREROUTING -s 192.168.50.10/32 -j RETURN' '-A PREROUTING -j AWG'; } > "$T"; q 'pairs of somebody else, no limiter'
for m in '-i br0 -p tcp -j MARK --set-xmark 0x9/0xffffffff' "-s $ON -d 192.168.50.1/32 -j MARK --set-xmark 0x90/0xffffffff"; do
    { echo "$HEAD"; echo "-A PREROUTING $m"; echo "-A PREROUTING ${m%% -j *} -j RETURN"; limit $A | tail -n 2; } > "$T"; q '... nor does a pair that looks a bit like its first one make a limiter'
done
p(){ plan | grep '^-'; }
echo '# behind the limiter only its own forms count'
fw $A; printf '%s\n' '-A PREROUTING -i br0 -p tcp -j MARK --set-xmark 0x8000/0x8000' '-A PREROUTING -i br0 -p tcp -j RETURN' \
    '-A PREROUTING -s 192.168.50.7/32 -j MARK --set-xmark 0x7/0xffffffff' '-A PREROUTING -s 192.168.50.8/32 -j RETURN' \
    '-A PREROUTING -s 192.168.50.0/24 -d 192.168.50.9/32 -j MARK --set-xmark 0x9/0xffffffff' '-A PREROUTING -s 192.168.50.0/24 -d 192.168.50.9/32 -j RETURN' >> "$T"; p
echo '# lines that end with a blank, as old versions print them; a MAC in small letters'
fw aa:bb:cc:dd:ee:0f=0x1f; sed 's/$/ /' "$T" > "$T.2"; mv "$T.2" "$T"; p
echo '# marks as the oldest versions print them'
fw $A; sed 's/--set-xmark \(0x[0-9a-f]*\).*/--set-mark \1/' "$T" > "$T.2"; mv "$T.2" "$T"; p
echo '# another addon does the same: its jump stands between the two of them as well'
fw $A; sed 's/^\(-A PREROUTING -s 192.168.50.10.*\) -j RETURN$/\1 -j XRAYUI\n&/' "$T" > "$T.2"; mv "$T.2" "$T"; grep -c XRAYUI "$T"; p
echo '# guests in the home network itself: the match is the whole LAN'
fw $A net:192.168.50.0/24=0xa; p
echo '# a guest network on two bands has two pairs with the same match, nothing gets past the first one'
fw net:192.168.101.0/24=0xa net:192.168.101.0/24=0xb $B; plan | grep '^[-#]'
echo '# marks with a mask'
MASK=0x3f; fw $A; MASK=; p
EOF
run_case plan
L='-s 192.168.50.10/32 ! -d 192.168.50.0/24'; M='-s 192.168.50.11/32 ! -d 192.168.50.0/24'
assert_eq "$(cat "$TEST_TMP/result")" "# all four kinds
# 4
*mangle
-I PREROUTING 11 -s 192.168.101.0/24 -j AWG
-I PREROUTING 9 ! -d 192.168.50.0/24 -m iprange --src-range 192.168.50.20-192.168.50.30 -j AWG
-I PREROUTING 7 ! -d 192.168.50.0/24 -m mac --mac-source AA:BB:CC:DD:EE:FF -j AWG
-I PREROUTING 5 $L -j AWG
COMMIT
# the listing was cut short, or the lock was taken
rc 2
rc 4
# no limiter: [# 0;]
# a limiter without entries: [# 0;]
# our chain is being rebuilt: []
# pairs of somebody else, no limiter: [# 0;]
# ... nor does a pair that looks a bit like its first one make a limiter: [# 0;]
# ... nor does a pair that looks a bit like its first one make a limiter: [# 0;]
# behind the limiter only its own forms count
-I PREROUTING 5 $L -j AWG
# lines that end with a blank, as old versions print them; a MAC in small letters
-I PREROUTING 5 ! -d 192.168.50.0/24 -m mac --mac-source aa:bb:cc:dd:ee:0f -j AWG
# marks as the oldest versions print them
-I PREROUTING 5 $L -j AWG
# another addon does the same: its jump stands between the two of them as well
1
-I PREROUTING 5 $L -j AWG
# guests in the home network itself: the match is the whole LAN
-I PREROUTING 7 -s 192.168.50.0/24 -j AWG
-I PREROUTING 5 $L -j AWG
# a guest network on two bands has two pairs with the same match, nothing gets past the first one
# 2
-I PREROUTING 9 $M -j AWG
-I PREROUTING 5 -s 192.168.101.0/24 -j AWG
# marks with a mask
-I PREROUTING 5 $L -j AWG" 'the plan'
echo 'PASS: the plan names the devices of the limiter, and nobody else'

# 2. Вся работа с таблицей: одним коммитом, правила прошивки остаются как были -----------------------
lib limiter_plan limiter_sync
grep -q '/usr/sbin/iptables-restore' "$TEST_TMP/lib.sh" || fail 'the firmware program has moved: point this test to its new place'
sed "s#/usr/sbin/#$TEST_TMP/sbin/#g" "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"; mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
cat >> "$TEST_TMP/mock.sh" <<'EOF'
calls(){ cut -d' ' -f1-3 "$TEST_TMP/calls" 2>/dev/null | sort | uniq -c | sed 's/^ *//' | tr '\n' ';'; rm -f "$TEST_TMP/calls"; }
theirs(){ grep '^-A PREROUTING' "$T" | grep -v '^-A PREROUTING .* -j AWG$'; grep -v '^-A PREROUTING' "$T" | sort; }
# $1 = off: a teardown
sync(){ theirs > "$T.theirs"; limiter_sync "${1:-}"; echo "$(calls) | state: $(cat "$LIM_STATE" 2>/dev/null | cut -c1-40) | $(order)"; [ -n "${MOVES:-}" ] || theirs | cmp -s - "$T.theirs" || echo 'A RULE OF SOMEBODY ELSE HAS CHANGED'; }
fresh(){ rm -f "$LIM_STATE" "$TEST_TMP/calls" "$TEST_TMP/answers"; WHOLE=1; MOVES=""; locked 0; }
locked(){ echo $1 > "$TEST_TMP/locked"; }
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh; fw; echo '# a limiter without entries'; sync; ours
fw $A $B; echo '# two devices'; sync; ours
echo '# once more'; cp "$T" "$T.was"; sync; cmp "$T" "$T.was" && echo same
echo '# somebody has put rules in front and behind: nothing to do'; sed 's/^-A PREROUTING -i eth0.*/&\n-A PREROUTING -i br0 -j AWG_PRIO/; s/^-A PREROUTING -j AWG$/&\n-A PREROUTING -i br0 -j XRAYUI/' "$T" > "$T.2"; mv "$T.2" "$T"; sync
echo '# the firmware has loaded its table anew, with other entries; our chain is back'; fw $B; sync
echo '# our jump stands ahead of its pair, and there it is a second time'; sed "s/^-A PREROUTING -s 192.168.50.0.24 -d 192.168.50.1.32 -j MARK.*/-A PREROUTING -s 192.168.50.11\/32 ! -d 192.168.50.0\/24 -j AWG\n&/" "$T" > "$T.2"; mv "$T.2" "$T"; order; sync
echo '# it stands behind its pair'; { grep -v '^-A PREROUTING .* -j AWG$' "$T"; ours; } > "$T.2"; mv "$T.2" "$T"; order; sync
echo '# another addon has put a jump of its own between the two: ours comes ahead of it, and stays there'
fw $A; sed 's/^\(-A PREROUTING -s 192.168.50.10.*\) -j RETURN$/\1 -j XRAYUI\n&/' "$T" > "$T.2"; mv "$T.2" "$T"; sync; sync
echo '# a multi-WAN build: its rules come behind our jump, the marks have a mask'
{ echo "$HEAD"; echo '-A PREROUTING -j AWG'; MASK=0x3f; limit $A $B; MASK=; } > "$T"; sync
echo '# it takes out one pair, our jump stays between nothing'; grep -v '192.168.50.10/32.*-j [MR]' "$T" > "$T.2"; mv "$T.2" "$T"; order; sync
echo '# it takes out all of them'; grep -v '^-A PREROUTING .*-j [MR]' "$T" > "$T.2"; mv "$T.2" "$T"; order; sync
EOF
run_case table
SAY='LOG: Speed limits of the firmware (QoS -> Bandwidth Limiter)'; TOO='the VPN policies apply to these devices too (inside the tunnel only the download limit holds)'; ONE='1 sbin/iptables-restore --noflush;'
assert_eq "$(cat "$TEST_TMP/result")" "# a limiter without entries
 | state:  | SKIPLOG MARK:0x9 RETURN AWG
(nothing of ours)
# two devices
$SAY: 2, $TOO
$ONE | state: ok 2 | SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG
-A PREROUTING $L -j AWG
-A PREROUTING $M -j AWG
# once more
 | state: ok 2 | SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG
same
# somebody has put rules in front and behind: nothing to do
 | state: ok 2 | SKIPLOG AWG_PRIO MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG XRAYUI
# the firmware has loaded its table anew, with other entries; our chain is back
$SAY: 1, $TOO
$ONE | state: ok 1 | SKIPLOG MARK:0x9 RETURN MARK:0x1f AWG RETURN AWG
# our jump stands ahead of its pair, and there it is a second time
SKIPLOG AWG MARK:0x9 RETURN MARK:0x1f AWG RETURN AWG
$SAY: 1, $TOO
$ONE | state: ok 1 | SKIPLOG MARK:0x9 RETURN MARK:0x1f AWG RETURN AWG
# it stands behind its pair
SKIPLOG MARK:0x9 RETURN MARK:0x1f RETURN AWG AWG
$SAY: 1, $TOO
$ONE | state: ok 1 | SKIPLOG MARK:0x9 RETURN MARK:0x1f AWG RETURN AWG
# another addon has put a jump of its own between the two: ours comes ahead of it, and stays there
$SAY: 1, $TOO
$ONE | state: ok 1 | SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG XRAYUI RETURN AWG
 | state: ok 1 | SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG XRAYUI RETURN AWG
# a multi-WAN build: its rules come behind our jump, the marks have a mask
$SAY: 2, $TOO
$ONE | state: ok 2 | AWG MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN
# it takes out one pair, our jump stays between nothing
AWG MARK:0x9 RETURN AWG MARK:0x1f AWG RETURN
$SAY: 1, $TOO
$ONE | state: ok 1 | AWG MARK:0x9 RETURN MARK:0x1f AWG RETURN
# it takes out all of them
AWG AWG
$SAY are gone, and so are our rules for them
$ONE | state:  | AWG" 'the table'
echo 'PASS: the jumps follow the limiter, in one commit'

# 3. Когда не получается, и когда таблицу меняет ещё кто-то -------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
say(){ printf '%s\n' "$@" > "$TEST_TMP/answers"; }
fresh; fw $A; say 'Resource temporarily unavailable'; echo '# somebody else was changing the table'; sync
fresh; fw $A; say 'unknown option' 'unknown option'; echo '# the program of the firmware will not do'; sync
fresh; fw $A; say no no no no; echo '# the last try gets them in'; sync
fresh; fw $A; locked 3; echo '# the lock is taken while we look'; sync
fresh; fw $A; locked 6; echo '# ... all the time: nothing is known, the next round looks again'; sync; sync
fresh; fw $A; say '!echo 6 > "$TEST_TMP/locked"'; echo '# our rules have gone in, and nobody can look any more: no false alarm'; sync
fresh; fw $A; say '!echo 6 > "$TEST_TMP/locked"; echo taken >&2; exit 4'; echo '# they have not, and nobody can look any more: that has to be said'; sync
fresh; fw $A; cp "$T" "$T.was"; say no no no no no; echo '# neither will do'; sync; cmp "$T" "$T.was" && echo 'the table is as it was'
say no no no no no; echo '# five minutes later'; sync
fresh; { fw $A; limiter_sync; theirs; } > /dev/null; calls > /dev/null; grep -v '0x1e/\|50.10.* -j RETURN' "$T" > "$T.2"; mv "$T.2" "$T"; say no no no no no
echo '# the limits have gone, and the jump that is one too many now will not go: no word about it, it does no harm'; sync
echo '# and once the limiter is off'; fw; sync
say no no no no no; fw $A; sync > /dev/null; echo '# ... or it works again'; sync
WHOLE=0; echo '# the table cannot be listed: nothing is touched, whatever it shows'; fw; sync
WHOLE=1; echo '# it can again'; sync

# Between the look and the commit:
MOVE='!sed "s/^-A PREROUTING -i eth0.*/&\n-A PREROUTING -i eth1 -j ACCEPT/" "$TEST_TMP/table" > "$TEST_TMP/moved"; cat "$TEST_TMP/moved" > "$TEST_TMP/table"'
fresh; MOVES=1; fw $A $B; say "$MOVE"; echo '# somebody puts a rule on top: ours go in one place too early, and are put right at once'; sync
fresh; MOVES=1; fw $A $B; say "$MOVE" "$MOVE" "$MOVE" "$MOVE" "$MOVE"; echo '# ... each time: said once'; sync; say "$MOVE" "$MOVE" "$MOVE" "$MOVE" "$MOVE"; sync | grep -c '^LOG'
echo '# ... and the round after that'; sync
BACK='!cat "$TEST_TMP/table" "$TEST_TMP/jump" > "$TEST_TMP/moved"; cat "$TEST_TMP/moved" > "$TEST_TMP/table"'
fresh; MOVES=1; fw $A; limiter_sync > /dev/null; calls > /dev/null; ours > "$TEST_TMP/jump"; fw; cat "$TEST_TMP/jump" >> "$T"; say "$BACK" "$BACK" "$BACK" "$BACK" "$BACK"
echo '# the limits are gone, and each time somebody puts our jump back: it does no harm, and there is no word about it'; sync
{ echo "$HEAD" | grep -v AWG; limit $B; } > "$TEST_TMP/new"
fresh; MOVES=1; fw $A; say '!cat "$TEST_TMP/new" > "$TEST_TMP/table"'; echo '# the firmware loads its table anew, our chain is gone with the old one'; sync
{ echo "$HEAD"; limit; echo '-A PREROUTING -j AWG'; } > "$TEST_TMP/new"
fresh; MOVES=1; fw $A; limiter_sync > /dev/null; calls > /dev/null; sed 's/^-A PREROUTING -s 192.168.50.10.*-j AWG$//; /^$/d' "$T" > "$T.2"; ours >> "$T.2"; mv "$T.2" "$T"; order
say '!cat "$TEST_TMP/new" > "$TEST_TMP/table"'; echo '# our jump is to move, and is not there any more: refused as a whole'; sync
EOF
run_case failures
NO="WARNING: devices with a speed limit in the firmware (QoS -> Bandwidth Limiter) go past the VPN where a Geo policy or the default policy would send them into it: the rules for them could not be added"
TB='SKIPLOG MARK:0x9 RETURN MARK:0x1e RETURN AWG'; TA='SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG RETURN AWG'; W1='(waits 1 s)'
assert_eq "$(cat "$TEST_TMP/result")" "# somebody else was changing the table
$W1
$SAY: 1, $TOO
2 sbin/iptables-restore --noflush; | state: ok 1 | $TA
# the program of the firmware will not do
$W1
$W1
$SAY: 1, $TOO
1 bin/iptables-restore --noflush;2 sbin/iptables-restore --noflush; | state: ok 1 | $TA
# the last try gets them in
$W1
$W1
$W1
$W1
$SAY: 1, $TOO
3 bin/iptables-restore --noflush;2 sbin/iptables-restore --noflush; | state: ok 1 | $TA
# the lock is taken while we look
$W1
$W1
$W1
$SAY: 1, $TOO
$ONE | state: ok 1 | $TA
# ... all the time: nothing is known, the next round looks again
$W1
$W1
$W1
$W1
 | state:  | $TB
$SAY: 1, $TOO
$ONE | state: ok 1 | $TA
# our rules have gone in, and nobody can look any more: no false alarm
$W1
$W1
$W1
$ONE | state:  | $TA
# they have not, and nobody can look any more: that has to be said
$W1
$W1
$W1
$W1
LOG: $NO (taken )
$ONE | state: $(printf %.40s "$NO") | $TB
# neither will do
$W1
$W1
$W1
$W1
LOG: $NO (no )
3 bin/iptables-restore --noflush;2 sbin/iptables-restore --noflush; | state: $(printf %.40s "$NO") | $TB
the table is as it was
# five minutes later
$W1
$W1
$W1
$W1
3 bin/iptables-restore --noflush;2 sbin/iptables-restore --noflush; | state: $(printf %.40s "$NO") | $TB
# the limits have gone, and the jump that is one too many now will not go: no word about it, it does no harm
$W1
$W1
$W1
$W1
3 bin/iptables-restore --noflush;2 sbin/iptables-restore --noflush; | state: ok 1 | SKIPLOG MARK:0x9 RETURN AWG AWG
# and once the limiter is off
 | state:  | SKIPLOG MARK:0x9 RETURN AWG
# ... or it works again
$SAY: 1, $TOO
1 sbin/iptables-restore --noflush; | state: ok 1 | $TA
# the table cannot be listed: nothing is touched, whatever it shows
$W1
 | state: ok 1 | SKIPLOG MARK:0x9 RETURN AWG
# it can again
 | state:  | SKIPLOG MARK:0x9 RETURN AWG
# somebody puts a rule on top: ours go in one place too early, and are put right at once
$SAY: 2, $TOO
2 sbin/iptables-restore --noflush; | state: ok 2 | SKIPLOG ACCEPT MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG
# ... each time: said once
LOG: $NO (the table keeps changing )
5 sbin/iptables-restore --noflush; | state: $(printf %.40s "$NO") | SKIPLOG ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT MARK:0x9 RETURN AWG MARK:0x1e RETURN AWG MARK:0x1f RETURN AWG
0
# ... and the round after that
$SAY: 2, $TOO
1 sbin/iptables-restore --noflush; | state: ok 2 | SKIPLOG ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT ACCEPT MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG
# the limits are gone, and each time somebody puts our jump back: it does no harm, and there is no word about it
5 sbin/iptables-restore --noflush; | state: ok 1 | SKIPLOG MARK:0x9 RETURN AWG AWG
# the firmware loads its table anew, our chain is gone with the old one
$W1
1 sbin/iptables-restore --noflush; | state:  | MARK:0x9 RETURN MARK:0x1f RETURN
SKIPLOG MARK:0x9 RETURN MARK:0x1e RETURN AWG AWG
# our jump is to move, and is not there any more: refused as a whole
$W1
1 sbin/iptables-restore --noflush; | state:  | MARK:0x9 RETURN AWG" 'failures'
echo 'PASS: a refusal is waited for and reported once; whoever changes the table meanwhile loses nothing'

# 4. Снятие: ни одного нашего перехода, всё чужое на месте ---------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh; fw $A $B; limiter_sync > /dev/null; calls > /dev/null; ours | sed 1q >> "$T"; order; sync off; ours
echo '# nothing there'; sync off
echo '# the table cannot be listed'; fw $A; limiter_sync > /dev/null; calls > /dev/null; WHOLE=0; sync off
EOF
run_case teardown
assert_eq "$(cat "$TEST_TMP/result")" "SKIPLOG MARK:0x9 RETURN MARK:0x1e AWG RETURN MARK:0x1f AWG RETURN AWG AWG
$ONE | state:  | SKIPLOG MARK:0x9 RETURN MARK:0x1e RETURN MARK:0x1f RETURN AWG
(nothing of ours)
# nothing there
 | state:  | SKIPLOG MARK:0x9 RETURN MARK:0x1e RETURN MARK:0x1f RETURN AWG
# the table cannot be listed
$W1
 | state:  | $TA" 'the teardown'
extract do_diag | grep '^ *diag_limiter$' > /dev/null || fail 'the diagnostics do not call diag_limiter'
extract cleanup_firewall | grep -v '^ *#' | sed -n 2p | grep '^ *limiter_sync off ' > /dev/null || fail 'limiter_sync off has to be the first step of cleanup_firewall: a chain that is jumped to cannot be deleted'
echo 'PASS: a teardown leaves nothing of ours behind'

# 5. Кто зовёт limiter_sync и в каком месте: после сборки цепочки, и когда её оставили как есть, тоже ----
between(){ extract "$1" | awk -v a="$2" -v b="$3" 'index($0, a) && !from { from = NR } /^ *limiter_sync$/ { at = NR; n++ } index($0, b) { to = NR } END { exit !(n == 1 && from && from < at && at < to) }' \
    || fail "$1: limiter_sync has to stand once, between \"$2\" and \"$3\""; }
between setup_firewall '# end of the _chain_dirty rebuild block' '# --- Single fwmark rule'      # a hot Apply that skips the block needs it as well
between heal_base_rules 'blk_fw_heal "$_ctx"' 'if [ -n "$AWG_BASE_MISSING" ]'
echo 'PASS: every Apply, every firewall-start and every round of the watchdog looks at the limiter'

# 6. «Напрямую» по адресу под общей политикой: метка туннеля не должна стереть класс скорости -----------
{ extract chain_ipt; echo 'one(){'; extract setup_firewall | sed -n '/# Pass 1:/,/# Pass 2:/p'; echo '}'; } > "$TEST_TMP/lib.sh"
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
CLIENTS_FILE="$TEST_TMP/clients"; printf '%s\n' '192.168.50.11,tv,direct,' '192.168.50.12,ps,vpn_all,' '192.168.50.13,phone,direct,AA:BB:CC:DD:EE:FF' > "$CLIENTS_FILE"
iptables(){ echo "$*"; }; ip_rule_replace(){ echo "ip rule $*"; }; log_msg(){ :; }
for default_policy in vpn_geo direct; do echo "# default policy $default_policy"; one; done
EOF
run_case direct
assert_eq "$(cat "$TEST_TMP/result")" '# default policy vpn_geo
-t mangle -A AWG -s 192.168.50.11 -j RETURN
ip rule from 192.168.50.11 lookup main prio 97
-t mangle -A AWG -m mac --mac-source AA:BB:CC:DD:EE:FF -j RETURN
# default policy direct' 'direct devices'
echo 'PASS: a direct device keeps the mark of its speed class'

# 7. Что об этом говорит диагностика ----------------------------------------------------------------
lib limiter_plan diag_limiter
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh(){ rm -f "$LIM_STATE"; }; fresh
fw; diag_limiter; fw $A; diag_limiter; { sed '/0x1e/q' "$T"; echo '-A PREROUTING -s 192.168.50.10/32 ! -d 192.168.50.0/24 -j AWG'; sed '1,/0x1e/d' "$T"; } > "$T.2"; mv "$T.2" "$T"; diag_limiter
sed '/^-N AWG$/d' "$T" > "$T.2"; mv "$T.2" "$T"; diag_limiter; WHOLE=0; diag_limiter
EOF
run_case diag
assert_eq "$(cat "$TEST_TMP/result")" 'firmware speed limits: none (QoS -> Bandwidth Limiter)
firmware speed limits: 1 (QoS -> Bandwidth Limiter), our jumps for them: MISSING or out of date, such devices go past the VPN (the next round of the watchdog puts that right; so far: -); in the tunnel only the download limit holds
firmware speed limits: 1 (QoS -> Bandwidth Limiter), our jumps for them: in place; in the tunnel only the download limit holds
firmware speed limits: (chain AWG is not there: the tunnel is stopped, or the chain is gone)
firmware speed limits: (the mangle table cannot be listed)' 'the diagnostics'
echo 'PASS: the diagnostics tell the five cases apart'
