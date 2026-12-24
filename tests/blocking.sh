#!/bin/sh
# Изолированные регрессии блокировки (awg_blk_*, 1.5.33) и разбора списков: sh tests/blocking.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/blocking.sh
# Функции извлекаются из рабочего скрипта; iptables, ipset, dnsmasq и настройки подменены — роутер,
# сеть и права root не нужны. Здесь проверяется, ЧТО попадает в конфиг dnsmasq и в правила; что с
# этим делают настоящие dnsmasq и ядро — tests/lab/blocking-docker.sh.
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
assert_has(){ case "$1" in *"$2"*) ;; *) fail "$3: [$2] not found in: $1" ;; esac; }
assert_not(){ case "$1" in *"$2"*) fail "$3: unexpected [$2] in: $1" ;; esac; }
extract(){ sed -n "/^$1(){/,/^}/p" "$SRC"; }
lib(){ : > "$TEST_TMP/lib.sh"; for _f in "$@"; do extract "$_f" >> "$TEST_TMP/lib.sh"; grep -q "^$_f(){" "$TEST_TMP/lib.sh" || fail "function $_f not found in the script"; done; }
run_case(){ $TEST_SHELL "$TEST_TMP/case.sh" > "$TEST_TMP/result" 2> "$TEST_TMP/errors" || { cat "$TEST_TMP/result" "$TEST_TMP/errors" >&2; fail "case exited ($1)"; }; assert_eq "$(cat "$TEST_TMP/errors")" '' "$1: nothing on stderr"; }
W="$TEST_TMP/w"; export W

# The settings are the file SET ("key value"), like the router's.
cat > "$TEST_TMP/mock.sh" <<'EOF'
SETTINGS="$TEST_TMP/set"; GEO_DIR="$TEST_TMP/geo"; DNSMASQ_AWG_CONF="$TEST_TMP/awg.conf"; DNSMASQ_INCLUDE="$TEST_TMP/conf.add"
BLK_SET=awg_blk; BLK_ALLOW_SET=awg_blk_x; BLK_CHAIN=AWG_BLK; BLK_ON="$TEST_TMP/on"; BLK_STATE="$TEST_TMP/state"
BLK_JUMP="! -o br+ -m set --match-set $BLK_SET dst -j $BLK_CHAIN"
TUNNEL_DNS_FLAG="$TEST_TMP/tdns"; AWG_PRIO_CHAIN=AWG_PRIO; FWMARK=0x100
get_setting(){ sed -n "s/^$1 //p" "$SETTINGS"; }
log_msg(){ echo "LOG: $*"; }
fresh(){ rm -rf "$W" "$GEO_DIR" "$BLK_STATE" "$BLK_ON" "$DNSMASQ_AWG_CONF" "$TEST_TMP"/awg.conf.*; mkdir -p "$W" "$GEO_DIR/domains" "$GEO_DIR/geoip"; : > "$SETTINGS"; }
set_(){ echo "$1 $2" >> "$SETTINGS"; }
EOF

# 1. Разбор списков -----------------------------------------------------------------------------
lib classify_user_list
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
one(){
    rm -f "$W".*; printf '%s\n' "$1" > "$W.in"
    _c=$(classify_user_list "$W.in" "$W.d" "$W.c" "$W.x")
    echo "$1 => $_c [$(cat "$W.d" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')] [$(cat "$W.c" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')] [$(cat "$W.x" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')]"
}
while IFS= read -r l; do one "$l"; done < "$TEST_TMP/lines"
EOF
# Counts: IPv4, domains, IPv6, unrecognized, zones, exceptions.
cat > "$TEST_TMP/table" <<'EOF'
example.com => 0 1 0 0 0 0 [example.com] [] []
Ads.Example.COM => 0 1 0 0 0 0 [ads.example.com] [] []
example.com # a comment => 0 1 0 0 0 0 [example.com] [] []
# example.com => 0 0 0 0 0 0 [] [] []
! Title: a list => 0 0 0 0 0 0 [] [] []
[Adblock Plus 2.0] => 0 0 0 0 0 0 [] [] []
[uBlock Origin] => 0 0 0 0 0 0 [] [] []
[2001:db8::1] => 0 0 1 0 0 0 [] [] []
["a.example.com","b.example.com"] => 0 2 0 0 0 0 [a.example.com b.example.com] [] []
["91.108.4.0/22", "149.154.160.0/20"], => 2 0 0 0 0 0 [] [91.108.4.0/22 149.154.160.0/20] []
[Telegram] 91.108.4.0/22 => 1 0 0 1 0 0 [] [91.108.4.0/22] []
[RU] example.com => 0 1 0 1 0 0 [example.com] [] []
example.com ; costs $5 => 0 1 0 2 0 0 [example.com] [] []
Netflix ($$$): example.com => 0 1 0 2 0 0 [example.com] [] []
["a.example.com","b.example.com","^ads$"] => 0 2 0 1 0 0 [a.example.com b.example.com] [] []
[a.example.com, b.example.com] => 0 2 0 0 0 0 [a.example.com b.example.com] [] []
[example.com] => 0 1 0 0 0 0 [example.com] [] []
||ads.example.com^ => 0 1 0 0 0 0 [ads.example.com] [] []
||Ads.example.com^| => 0 1 0 0 0 0 [ads.example.com] [] []
||ads.example.com^$important => 0 1 0 0 0 0 [ads.example.com] [] []
||ads.example.com^$third-party => 0 0 0 1 0 0 [] [] []
||ads.example.com^$badfilter => 0 0 0 1 0 0 [] [] []
||yandex.ru/ads/* => 0 0 0 1 0 0 [] [] []
||ads.*.example.com^ => 0 0 0 1 0 0 [] [] []
@@||good.example.com^ => 0 0 0 0 0 1 [] [] [good.example.com]
@@||good.example.com^| => 0 0 0 0 0 1 [] [] [good.example.com]
@@||good.example.com^$important => 0 0 0 0 0 1 [] [] [good.example.com]
@@||good.example.com^$document => 0 0 0 1 0 0 [] [] []
yandex.ru,vk.com##.banner => 0 0 0 1 0 0 [] [] []
yandex.ru#@#.banner => 0 0 0 1 0 0 [] [] []
yandex.ru#%#//scriptlet('x') => 0 0 0 1 0 0 [] [] []
/banner/ads.js => 0 0 0 1 0 0 [] [] []
/^https?:\/\/x\.com/$script => 0 0 0 1 0 0 [] [] []
|https://ads.example.com| => 0 0 0 1 0 0 [] [] []
0.0.0.0 ads.example.com => 0 1 0 0 0 0 [ads.example.com] [] []
127.0.0.1 ads.example.com # x => 0 1 0 0 0 0 [ads.example.com] [] []
0.0.0.0 a.example.com b.example.com => 0 2 0 0 0 0 [a.example.com b.example.com] [] []
0.0.0.0 0.0.0.0 => 0 0 0 0 0 0 [] [] []
0.0.0.0 => 1 0 0 0 0 0 [] [0.0.0.0] []
local=/ads.example.com/ => 0 1 0 0 0 0 [ads.example.com] [] []
local=/a.example.com/b.example.com/ => 0 2 0 0 0 0 [a.example.com b.example.com] [] []
server=/ads.example.com/ => 0 1 0 0 0 0 [ads.example.com] [] []
server=/ads.example.com/9.9.9.9 => 0 1 0 0 0 0 [ads.example.com] [] []
server=/good.example.com/# => 0 0 0 0 0 1 [] [] [good.example.com]
server=/a.example.com/B.example.com/com/# => 0 0 0 0 0 2 [] [] [a.example.com b.example.com]
address=/ads.example.com/ => 0 1 0 0 0 0 [ads.example.com] [] []
address=/ads.example.com/0.0.0.0 => 0 1 0 0 0 0 [ads.example.com] [] []
address=/ads.example.com/:: => 0 1 0 0 0 0 [ads.example.com] [] []
address=/ads.example.com/# => 0 1 0 0 0 0 [ads.example.com] [] []
address=/router.example.com/192.168.1.5 => 0 0 0 1 0 0 [] [] []
ipset=/a.example.com/b.example.com/awg_dst => 0 2 0 0 0 0 [a.example.com b.example.com] [] []
DOMAIN-SUFFIX,ads.example.com => 0 1 0 1 0 0 [ads.example.com] [] []
*.ads.example.com => 0 1 0 0 0 0 [ads.example.com] [] []
https://ads.example.com/x?y=1 => 0 1 0 0 0 0 [ads.example.com] [] []
1.2.3.0/24 => 1 0 0 0 0 0 [] [1.2.3.0/24] []
1.2.3.4 ; SBL123 => 1 0 0 1 0 0 [] [1.2.3.4] []
2001:db8::/32 => 0 0 1 0 0 0 [] [] []
91.108.4.0/22,RU => 1 0 0 1 0 0 [] [91.108.4.0/22] []
ru => 0 1 0 0 1 0 [ru] [] []
EOF
sed 's/ => .*//' "$TEST_TMP/table" > "$TEST_TMP/lines"
run_case 'the parser'
assert_eq "$(cat "$TEST_TMP/result")" "$(cat "$TEST_TMP/table")" 'one line of a list at a time'
echo 'PASS: list parsing — hosts, dnsmasq and ad-blocker formats, exceptions'

# 2. Имена: чьё слово решает -------------------------------------------------------------------
lib geo_key policy_urls policy_url_keys blk_names blk_names_whole blk_cap blk_warm blk_own_lists setting_is_cut classify_user_list blk_covers blk_drop_covered blk_in_use blk_names_live blk_url_ok dnsreload_self
cat > "$TEST_TMP/names.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
watchdog_hosts(){ echo "8.8.8.8 check.guard.net"; }
profile_configured_slots(){ echo 1 3; }
pf_slot_get(){ case "$1" in 1) echo '198.51.100.7:51820' ;; 3) echo 'vpn.ads.com:443' ;; esac; }
b64d(){ cat; }
url_key(){ echo "$1"; }
policy_url_keys(){ get_setting awg_blk_urls | tr ',' ' '; }      # keys instead of links
cat_(){ _f="$GEO_DIR/domains/v2fly_$1.txt"; shift; printf '%s\n' "$@" > "$_f"; }
url_(){ _f="$GEO_DIR/domains/userurl_$1"; shift; printf '%s\n' "$@" > "$_f.txt"; touch "$_f.exc"; }
exc_(){ _f="$GEO_DIR/domains/userurl_$1.exc"; shift; printf '%s\n' "$@" > "$_f"; }
go(){ blk_own_lists "$W"; blk_names "$W" "${1:-0}"; }
show(){ cat "$W/block"; echo "stat $(head -n 1 "$W/stat")"; }
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/names.sh"
fresh
set_ awg_blk_v2fly ads,with-attr; set_ awg_blk_domains own.com,deep.keep.org,Mixed.Case.NET; set_ awg_blk_allow good.ads.com,keep.org; set_ awg_blk_urls u1
cat_ ads ads.com sub.ads.com ru moscow bad_ok.com 'a..b.com' tracker.io good.tracker.io
cat_ with-attr 'attr.com:@ads'
url_ u1 list.com x.keep.org own.com very.good.ads.com ads.com
exc_ u1 fine.list.com good.tracker.io
go; show
echo "marks $(sort "$W/marks" | tr '\t\n' ': ')"
EOF
run_case 'names'
# ads.com is blocked with everything below, except what the user allows (good.ads.com and its own
# children) and the server of profile 3; sub.ads.com needs no line of its own; "ru" and "moscow" are
# zones; the list's own exception loses only to a more exact name.
assert_eq "$(cat "$TEST_TMP/result")" 'local=/own.com/deep.keep.org/mixed.case.net/ads.com/bad_ok.com/tracker.io/attr.com/list.com/use-application-dns.net/
server=/vpn.ads.com/good.ads.com/fine.list.com/good.tracker.io/#
stat 8 0 2 1
marks A:fine.list.com A:good.ads.com A:good.tracker.io A:vpn.ads.com B:ads.com B:attr.com B:bad_ok.com B:deep.keep.org B:list.com B:mixed.case.net B:own.com B:tracker.io B:use-application-dns.net ' 'who decides about a name'

cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/names.sh"
fresh; set_ awg_blk_allow a.com
blk_in_use && echo used || echo unused
fresh; set_ awg_blk_domains quad9.net,check.guard.net,vpn.ads.com,ads.com,x.com; set_ awg_blk_allow x.com; go; show
echo "--- a typed address among the names, a name among the addresses"
fresh; set_ awg_blk_domains 'a.com,1.2.3.0/24,https://b.com/x'; set_ awg_blk_ips '5.6.7.8,c.com,::1,junk!'; go; show; sort "$W/own.c"
echo "--- nothing blocked: no sign for browsers either"
fresh; set_ awg_blk_v2fly empty; cat_ empty ru com; go; show
echo "--- the sign can be switched off"
fresh; set_ awg_blk_domains a.com; set_ awg_blk_allow use-application-dns.net; go; show
echo "--- the limit: the user's names do not count"
fresh; set_ awg_blk_domains o1.com,o2.com; set_ awg_blk_v2fly big; cat_ big n1.com n2.com n3.com n4.com n5.com; go 3; show
echo "--- a missing list is no error"
fresh; set_ awg_blk_v2fly gone; set_ awg_blk_urls nokey; go; show
echo "--- a copy made by 1.5.32 (no .exc, or an older one: it was gone back to for a while): an ad filter was taken apart word by word then"
fresh; set_ awg_blk_urls u1,u2,u3; url_ u1 ads.com; url_ u2 google.com; rm "$GEO_DIR/domains/userurl_u2.exc"; url_ u3 youtube.com; touch -d '2020-01-01 00:00' "$GEO_DIR/domains/userurl_u3.exc"; go; show
echo "--- cut by the firmware: the half entry at the end does not count (/24 cut to /2 is a quarter of the Internet)"
fresh; set_ awg_blk_ips "$(awk 'BEGIN { s = "1.1.1.1,"; t = ",9.9.9.0/2"; while (length(s t) < 2999) s = s "2.2.2.2,"; print substr(s, 1, 2999 - length(t)) t }')"; blk_own_lists "$W" >/dev/null; sort -u "$W/own.c" | grep -v '^2'
EOF
run_case 'names: corner cases'
assert_eq "$(cat "$TEST_TMP/result")" 'unused
local=/ads.com/use-application-dns.net/
server=/vpn.ads.com/#
stat 1 0 0 0 quad9.net check.guard.net vpn.ads.com
--- a typed address among the names, a name among the addresses
LOG: WARNING: the block lists: 1 IPv6 address(es) (not supported) and 1 unreadable entry(ies) among those you typed are ignored
local=/a.com/b.com/c.com/use-application-dns.net/
stat 3 0 0 0
1.2.3.0/24
5.6.7.8
--- nothing blocked: no sign for browsers either
stat 0 0 2 0
--- the sign can be switched off
local=/a.com/
stat 1 0 0 0
--- the limit: the user'"'"'s names do not count
local=/o1.com/o2.com/n1.com/n2.com/n3.com/use-application-dns.net/
stat 5 2 0 0
--- a missing list is no error
stat 0 0 0 0
--- a copy made by 1.5.32 (no .exc, or an older one: it was gone back to for a while): an ad filter was taken apart word by word then
local=/ads.com/use-application-dns.net/
server=/vpn.ads.com/#
stat 1 0 0 0
--- cut by the firmware: the half entry at the end does not count (/24 cut to /2 is a quarter of the Internet)
1.1.1.1' 'corner cases'

# Every name of a random tree against a plain reading of the rule; no name in two kinds of lines.
cat > "$TEST_TMP/gen.awk" <<'EOF'
function r(n){ return int(rand() * n) }
BEGIN {
    srand(seed); split("a b c d", L, " "); split("com net", T, " ")
    n = 0
    for (x = 1; x <= 2; x++) { P[++n] = T[x]; for (i = 1; i <= 4; i++) { u = L[i] "." T[x]; P[++n] = u
        for (j = 1; j <= 4; j++) { v = L[j] "." u; P[++n] = v; for (k = 1; k <= 4; k++) P[++n] = L[k] "." v } } }
    for (i = 1; i <= n; i++) {
        print P[i] > (dir "/all")
        if (!index(P[i], ".")) continue
        z = r(20)
        if (z == 0) { print P[i] > (dir "/own.d"); continue }
        if (z == 1) { print P[i] > (dir "/allow.d"); continue }
        if (z == 2) print P[i] > (dir "/exc")
        if (z >= 2 && z <= 6) print P[i] > (dir "/list")
    }
    # the plain rule
    while ((getline l < (dir "/own.d")) > 0) O[l] = 1
    while ((getline l < (dir "/allow.d")) > 0) A[l] = 1
    while ((getline l < (dir "/exc")) > 0) E[l] = 1
    while ((getline l < (dir "/list")) > 0) B[l] = 1
}
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/names.sh"
blk_own_lists(){ :; }
s=1
while [ $s -le 12 ]; do
    fresh; set_ awg_blk_urls r
    awk -v seed=$s -v dir="$W" -f "$TEST_TMP/gen.awk" /dev/null
    [ -f "$W/list" ] && mv "$W/list" "$GEO_DIR/domains/userurl_r.txt"; [ -f "$W/exc" ] && mv "$W/exc" "$GEO_DIR/domains/userurl_r.exc"; touch "$GEO_DIR/domains/userurl_r.exc"
    [ -f "$W/own.d" ] || : > "$W/own.d"; [ -f "$W/allow.d" ] || : > "$W/allow.d"
    go
    cp "$W/block" "$DNSMASQ_AWG_CONF"
    blk_covers "$W/all" | cut -f1 | sort > "$W/got"
    # the user's most exact entry decides; without one the most exact name of the lists does (a tie: the exception)
    awk -v o="$W/own.d" -v a="$W/allow.d" -v e="$GEO_DIR/domains/userurl_r.exc" -v b="$GEO_DIR/domains/userurl_r.txt" '
        BEGIN { while ((getline l < o) > 0) O[l] = 1; while ((getline l < a) > 0) A[l] = 1; while ((getline l < e) > 0) E[l] = 1; while ((getline l < b) > 0) B[l] = 1 }
        { u = ""; w = ""; q = $1
          while (1) { if (u == "" && (q in A)) u = "A"; if (u == "" && (q in O)) u = "O"; if (w == "" && (q in E)) w = "a"; if (w == "" && (q in B)) w = "B"
                      if (!(j = index(q, "."))) break; q = substr(q, j + 1) }
          if (u == "O" || (u == "" && w == "B")) print $1 }' "$W/all" | sort > "$W/want"
    cmp -s "$W/got" "$W/want" || { echo "seed $s differs"; diff "$W/want" "$W/got" | head; }
    [ "$(tr '/' '\n' < "$W/block" | grep '\.' | sort | uniq -d | wc -l)" -eq 0 ] || echo "seed $s: a name stands in two lines"
    s=$((s + 1))
done
echo done
EOF
run_case 'random trees'
assert_eq "$(cat "$TEST_TMP/result")" 'done' 'random trees against the plain rule'

cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/names.sh"
fresh; set_ awg_blk_v2fly long
awk 'BEGIN { for (i = 0; i < 400; i++) { s = sprintf("%05d", i); while (length(s) < 60) s = s "x"; print s ".long-names.example.com" } }' > "$GEO_DIR/domains/v2fly_long.txt"
L64=$(awk 'BEGIN { while (length(s) < 64) s = s "l"; print s }')
printf '%s\n' "$L64.com" "ok.$L64" "$(awk 'BEGIN { while (length(s) < 260) s = s "ab."; print s "com" }')" 'sp ace.com' 'UPPER.Example.Org.' '.lead.example.org' >> "$GEO_DIR/domains/v2fly_long.txt"
go; awk '{ if (length($0) > m) m = length($0) } END { print (m <= 1000 ? "short enough" : "too long " m) }' "$W/block"
grep -o 'upper.example.org\|lead.example.org' "$W/block"; head -n 1 "$W/stat"
echo '# a big result is kept for the next Apply, until something changes'
awk 'BEGIN { for (i = 0; i < 9000; i++) print "n" i ".example.com" }' > "$GEO_DIR/domains/v2fly_long.txt"
go; cp "$W/block" "$W/first"; sed 's/n17\.example/N17.EXAMPLE/' "$W/first" > "$GEO_DIR/.blk/block"; go; cmp -s "$W/block" "$W/first" && echo computed || echo 'kept one'; head -n 1 "$W/stat"
set_ awg_blk_allow n5.example.com; go; grep -c N17 "$W/block"; go 100; head -n 1 "$W/stat"
echo '# cut short on a full drive: neither kept nor used'
go; echo x >> "$GEO_DIR/.blk/block"; go; cmp -s "$W/block" "$GEO_DIR/.blk/block" && echo 'computed again'
wc(){ echo 17; }; blk_names "$W" 0; echo "rc $? $(ls "$W/stat" 2>/dev/null | grep -c .)"; unset -f wc
echo '# two runs at once (one of them without the lock)'
CP=$(which cp); MV=$(which mv); go >/dev/null; sed 's/n17\.example/N17.EXAMPLE/' "$W/block" > "$W/x"; cat "$W/x" > "$GEO_DIR/.blk/block"
cp(){ "$CP" "$@"; [ -d "$GEO_DIR/.blk" ] && echo other > "$GEO_DIR/.blk/sig"; }; go; echo "exchanged while it was copied: $(grep -c N17 "$W/block") of it used"; unset -f cp
set_ awg_blk_allow n6.example.com; mv(){ mkdir -p "$GEO_DIR/.blk"; echo theirs > "$GEO_DIR/.blk/sig"; "$MV" "$@"; }; go; echo "the other one was faster: $(cat "$GEO_DIR/.blk/sig") $(ls "$GEO_DIR/.blk" | grep -c keep)"; unset -f mv
echo a.com > "$GEO_DIR/domains/v2fly_long.txt"; go; ls -d "$GEO_DIR/.blk" 2>/dev/null
echo '# how many: by the version of dnsmasq, the RAM and the way it is counted'
AWK=$(which awk); dnsmasq(){ echo "Dnsmasq version $DM  Copyright (c) 2000"; }
awk(){ case "$*" in */proc/meminfo) echo "$KB" ;; */overcommit_memory) echo "$OVER" ;; *) "$AWK" "$@" ;; esac; }
for t in '2.85 2000000 0' '2.90 250000 0' '2.90 500000 0' '2.90 1000000 0' '3.0 1000000 0' '2.90 250000 2' '2.90 500000 2' '2.90 1000000 2' '2.90  0'; do set -- $t; DM=$1 KB=$2 OVER=$3; echo "$t: $(blk_cap)"; done
unset -f awk
echo '# ahead of a full rebuild: the result is there before the rules go down'
awk 'BEGIN { for (i = 0; i < 9000; i++) print "n" i ".example.com" }' > "$GEO_DIR/domains/v2fly_long.txt"; set_ awg_blk_ips junk!
build_geosite_domains(){ echo 'categories extracted'; }; blk_cap(){ echo 0; }; blk_own_lists_="$(blk_own_lists "$W")"
blk_warm; echo "extracted: $GS_BUILT"; ls "$GEO_DIR/.blk"; ls -a "$GEO_DIR" | grep -c 'conf\.w'; rm -rf "$W"; mkdir -p "$W"
sed 's/n17\.example/N17.EXAMPLE/' "$GEO_DIR/.blk/block" > "$W/x"; cat "$W/x" > "$GEO_DIR/.blk/block"; go >/dev/null; grep -c N17 "$W/block"
set_ awg_blk_off 1; blk_warm; echo "paused: rc $? [$GS_BUILT]"
EOF
run_case 'long names'
assert_eq "$(cat "$TEST_TMP/result")" 'short enough
upper.example.org
lead.example.org
402 0 1 3
# a big result is kept for the next Apply, until something changes
kept one
9000 0 0 0
0
100 8899 0 0
# cut short on a full drive: neither kept nor used
computed again
rc 1 0
# two runs at once (one of them without the lock)
exchanged while it was copied: 0 of it used
the other one was faster: theirs 0
# how many: by the version of dnsmasq, the RAM and the way it is counted
2.85 2000000 0: 5000
2.90 250000 0: 20000
2.90 500000 0: 100000
2.90 1000000 0: 250000
3.0 1000000 0: 250000
2.90 250000 2: 20000
2.90 500000 2: 20000
2.90 1000000 2: 100000
2.90  0: 20000
# ahead of a full rebuild: the result is there before the rules go down
categories extracted
extracted: 1
block
marks
sig
stat
0
1
paused: rc 0 []' 'line length, malformed names, the kept result'
echo 'PASS: names — whose word counts, zones, the limit, malformed names'

# 3. Что закрывает имя; пары для ipset ---------------------------------------------------------
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/names.sh"
fresh
printf '%s\n' '# x' 'filter-AAAA' 'ipset=/ads.com/vpn.org/awg_dst' 'local=/ads.com/own.com/' 'server=/good.ads.com/#' 'no-resolv' 'server=10.0.0.1@awg0' > "$DNSMASQ_AWG_CONF"
printf '%s\n' ads.com x.ads.com good.ads.com y.good.ads.com notads.com com OWN.com vpn.org > "$W/n"
blk_covers "$W/n" | tr '\t' '<'
: > "$W/n"; blk_covers "$W/n"; blk_covers "$W/none"
echo --- pairs
printf 'B\tads.com\nB\tsentry.io\nA\tok.sentry.io\n' > "$W/marks"
printf '%s\n' 'ads.com	awg_dst' 'x.ads.com	awg_dst' 'sentry.io	awg_dst	o' 'other.sentry.io	awg_dst' 'ok.sentry.io	awg_dst2' 'a.ok.sentry.io	awg_dst' 'free.com	awg_dst' 'Ads.Com	awg_dst2' > "$W/pairs"
blk_drop_covered "$W/marks" "$W/pairs" | tr '\t' '>'
EOF
run_case 'covers'
assert_eq "$(cat "$TEST_TMP/result")" 'ads.com<ads.com
x.ads.com<ads.com
OWN.com<own.com
--- pairs
sentry.io>awg_dst>o
ok.sentry.io>awg_dst2
a.ok.sentry.io>awg_dst
free.com>awg_dst' 'what a conf denies; which routing entries stay'

lib ds_group ds_pairs exc_lost
cat > "$TEST_TMP/old.awk" <<'EOF'
{ dom=$1; set=$2
  if (!(dom in S)) { S[dom]=set; next }
  cur=S[dom]; n=split(cur,a,","); found=0
  for(i=1;i<=n;i++) if(a[i]==set){found=1;break}
  if(!found) S[dom]=cur","set }
END {
  for (dom in S) { sig=S[dom]; G[sig]=G[sig] " " dom }
  for (sig in G) {
    cnt=0; line="ipset=/"
    m=split(G[sig], dd, " ")
    for(i=1;i<=m;i++){
      if(dd[i]=="") continue
      line=line dd[i] "/"; cnt++
      if(cnt>=20){ print line sig; line="ipset=/"; cnt=0 }
    }
    if(cnt>0) print line sig
  }
}
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh
P1='awg_dst 1 inc awg_dst_x 1 exc'; P2="$P1 awg_dst2 2 inc awg_dst2_x 2 exc"
g(){ sort | ds_group "$1" | sort; }
echo '# one policy without exclusions: byte for byte what it has been'
awk 'BEGIN { srand(3); for (i = 0; i < 700; i++) print "n" int(rand() * 500) ".example" (i % 7) ".com\tawg_dst" }' > "$W/p"
sort "$W/p" | ds_group "$P1" | sort > "$W/new"; sort "$W/p" | awk -F'\t' -f "$TEST_TMP/old.awk" | sort > "$W/old"
cmp "$W/new" "$W/old" && echo same
echo '# an excluded name keeps the lists of the other tab'
printf 'youtube.com\tawg_dst2\nwww.youtube.com\tawg_dst_x\to\n' | g "$P2"
echo '# an exclusion takes what a list names below it, not what the user typed'
printf 'mail.ya.ru\tawg_dst\nya.ru\tawg_dst_x\to\nmy.ya.ru\tawg_dst\to\n' | g "$P1"
echo '# the same name on the list and among the exclusions'
printf 'ya.ru\tawg_dst\nya.ru\tawg_dst_x\to\n' | g "$P1"
echo '# another tab'\''s exclusion does not touch this one'
printf 'mail.ya.ru\tawg_dst\nya.ru\tawg_dst2_x\to\n' | g "$P2"
echo '# case does not matter to dnsmasq'
printf 'Google.com\tawg_dst\ngoogle.com\tawg_dst2\n' | g "$P2"
echo '# from the lists: what a name may look like; the user'\''s own are marked'
printf '%s\n' '# x' '' 'a.com' '*.b.com' '+.c.com' '.d.com' 'e.com.' 'F.com:@cn' 'g.com ' 'bad*.com' 'x..com' "$(awk 'BEGIN { while (length(s) < 64) s = s "l"; print s }').com" > "$W/v2fly_x.txt"
ds_pairs "$W/v2fly_x.txt" S | tr '\t\n' '> '; cp "$W/v2fly_x.txt" "$W/custom_exc_p2.txt"; ds_pairs "$W/custom_exc_p2.txt" S | head -n 2 | tr '\t\n' '> '; echo
echo '# lines dnsmasq can read'
awk 'BEGIN { for (i = 0; i < 60; i++) { s = sprintf("%03d", i); while (length(s) < 62) s = s "x"; print s "." s ".example.com\tawg_dst" } }' | g "$P1" | awk '{ if (length($0) > m) m = length($0); n += gsub(/\//, "/") - 1 } END { print (m <= 1024) " " n }'
EOF
run_case 'grouping'
assert_eq "$(cat "$TEST_TMP/result")" '# one policy without exclusions: byte for byte what it has been
same
# an excluded name keeps the lists of the other tab
ipset=/www.youtube.com/awg_dst2,awg_dst_x
ipset=/youtube.com/awg_dst2
# an exclusion takes what a list names below it, not what the user typed
ipset=/mail.ya.ru/awg_dst,awg_dst_x
ipset=/my.ya.ru/awg_dst
ipset=/ya.ru/awg_dst_x
# the same name on the list and among the exclusions
ipset=/ya.ru/awg_dst,awg_dst_x
# another tab'"'"'s exclusion does not touch this one
ipset=/mail.ya.ru/awg_dst,awg_dst2_x
ipset=/ya.ru/awg_dst2_x
# case does not matter to dnsmasq
ipset=/google.com/awg_dst,awg_dst2
# from the lists: what a name may look like; the user'"'"'s own are marked
a.com>S b.com>S c.com>S d.com>S e.com>S F.com>S g.com>S x..com>S a.com>S>o b.com>S>o 
# lines dnsmasq can read
1 60' 'ipset lines'
echo 'PASS: ipset lines — several tabs, exclusions, blocked names, line length'

# An Apply carries over what a set has learned from DNS. Which exclusion sets must not: the ones a name has left.
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh
was(){ printf '%s\n' "$@" > "$DNSMASQ_AWG_CONF"; }
now(){ _t="$1"; shift; printf '%s\n' "$@" > "$W/ipset"; echo "$_t: $(exc_lost "$W/ipset" 'awg_dst_x awg_dst2_x' | sort | tr '\n' ' ')"; }
A='ipset=/yt.com/awg_dst'
was filter-AAAA "$A" 'ipset=/bank.com/shop.com/awg_dst_x' 'local=/ads.com/' 'server=1.1.1.1@awg0'
now 'nothing changed' "$A" 'ipset=/bank.com/shop.com/awg_dst_x'
now 'one more' "$A" 'ipset=/bank.com/shop.com/new.com/awg_dst_x'
now 'one gone' "$A" 'ipset=/shop.com/awg_dst_x'
now 'one moved to the lists' "$A" 'ipset=/bank.com/awg_dst' 'ipset=/shop.com/awg_dst_x'
now 'on the lists as well' "$A" 'ipset=/bank.com/awg_dst,awg_dst_x' 'ipset=/shop.com/awg_dst_x'
now 'a parent instead' "$A" 'ipset=/com/awg_dst_x'
now 'a name below goes its own way' "$A" 'ipset=/bank.com/shop.com/awg_dst_x' 'ipset=/www.bank.com/awg_dst'
now 'a name below, still excluded' "$A" 'ipset=/bank.com/shop.com/awg_dst_x' 'ipset=/www.bank.com/awg_dst,awg_dst_x'
now 'moved to the other policy' "$A" 'ipset=/bank.com/awg_dst2_x' 'ipset=/shop.com/awg_dst_x'
now 'all gone' "$A"
rm "$W/ipset"; echo "no domain rules left: $(exc_lost "$W/ipset" 'awg_dst_x awg_dst2_x')"
was 'ipset=/bank.com/awg_dst_x' 'ipset=/www.bank.com/awg_dst' 'ipset=/a.shop.com/shop.com/awg_dst2_x'
now 'it went its own way before' 'ipset=/bank.com/awg_dst_x' 'ipset=/www.bank.com/awg_dst' 'ipset=/shop.com/awg_dst2_x'
now 'and so did what is below it' 'ipset=/bank.com/awg_dst_x' 'ipset=/www.bank.com/img.www.bank.com/awg_dst' 'ipset=/shop.com/awg_dst2_x'
now 'both policies' 'ipset=/bank.com/shop.com/awg_dst'
was "$A"; now 'there were none' 'ipset=/bank.com/awg_dst_x'
rm "$DNSMASQ_AWG_CONF"; now 'the first start' "$A"
EOF
run_case 'exclusions left'
assert_eq "$(cat "$TEST_TMP/result")" 'nothing changed: 
one more: 
one gone: awg_dst_x 
one moved to the lists: awg_dst_x 
on the lists as well: 
a parent instead: 
a name below goes its own way: awg_dst_x 
a name below, still excluded: 
moved to the other policy: awg_dst_x 
all gone: awg_dst_x 
no domain rules left: awg_dst_x
it went its own way before: 
and so did what is below it: 
both policies: awg_dst2_x awg_dst_x 
there were none: 
the first start: ' 'which exclusion sets a name has left'
lib exc_forget
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
EXC_DROP="$TEST_TMP/drop"; left(){ ls "$TEST_TMP" | grep '^drop' | wc -l | tr -d ' '; }
geo_set_ours(){ [ "$2" != theirs_x ]; }; geoset_gen_bump(){ echo 'the pre-resolve starts anew'; }
ipset(){ case "$1" in
    save) echo "create $2 hash:net family inet hashsize 1024 maxelem 8192 timeout 86400"; printf "add $2 %s\n" '1.1.1.1 timeout 80000' '2.2.2.0/24 timeout 0' '3.3.3.3 timeout 5' ;;
    restore) cat ;;
esac; }
dnsmasq_conf_sig(){ echo "$CONF"; }; CONF=new
exc_forget new; echo "nothing to do: $(left)"
printf '%s\n' a_x theirs_x a_x > "$EXC_DROP"; echo b_x > "$EXC_DROP.run"      # b_x: the job before was killed here
exc_forget old; exc_forget '?'; echo "dnsmasq has the conf before this one: $(left)"
exc_forget new; echo "left: $(left)"
EOF
run_case 'exclusions forgotten'
assert_eq "$(cat "$TEST_TMP/result")" 'nothing to do: 0
dnsmasq has the conf before this one: 1
del a_x 1.1.1.1
del a_x 3.3.3.3
LOG: A name has left the exclusions: what a_x had learned from DNS is dropped and learned anew
del b_x 1.1.1.1
del b_x 3.3.3.3
LOG: A name has left the exclusions: what b_x had learned from DNS is dropped and learned anew
the pre-resolve starts anew
left: 0' 'what such a set forgets'
echo 'PASS: exclusions — a set forgets what it has learned when a name leaves it, and only then'

# 4. Конфиг dnsmasq по частям, строка подключения ----------------------------------------------
lib awg_conf_assemble dnsmasq_include_add dnsmasq_include_del awg_conf_remove dnsmasq_conf_sig blk_names_live blk_conf_strip
sed "s#/sys/class/net/#$TEST_TMP/net/#" "$TEST_TMP/lib.sh" > "$TEST_TMP/t" && mv "$TEST_TMP/t" "$TEST_TMP/lib.sh"; mkdir -p "$TEST_TMP/net"
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
which(){ [ -n "$REJECT" ]; }
dnsmasq(){ for _a in "$@"; do case "$_a" in --conf-file=*) grep -q "$REJECT" "${_a#*=}" && { echo "dnsmasq: bad option at line 1"; return 1; } ;; esac; done; return 0; }
conf(){ sed 1d "$DNSMASQ_AWG_CONF" | tr '\n' ' ' | sed 's/ $//'; echo; }
fresh; REJECT=""
echo filter-AAAA > "$W/aaaa"; echo 'ipset=/a.com/awg_dst' > "$W/ipset"; echo 'local=/b.com/' > "$W/block"; echo 'server=1.1.1.1@awg0' > "$W/tdns"
awg_conf_assemble "$W"; echo "rc $? dropped [$AWG_CONF_DROPPED]"; conf
for REJECT in filter-AAAA ipset= local= server=; do awg_conf_assemble "$W" | sed 's/^LOG: ERROR: \(.\{30\}\).*/LOG \1/'; awg_conf_assemble "$W" >/dev/null; echo "without $REJECT: rc $? dropped [$AWG_CONF_DROPPED] kept: $(ls "$TEST_TMP" | grep 'conf.bad')"; conf; done
echo '--- cannot be written: the old one stands'
REJECT=""; awg_conf_assemble "$W"; mv(){ return 1; }; echo 'local=/c.com/' > "$W/block"; awg_conf_assemble "$W" >/dev/null; echo "rc $?"; unset -f mv; conf
echo '--- the include line'
printf 'dhcp-option=3' > "$DNSMASQ_INCLUDE"; dnsmasq_include_add /x/awg.conf; dnsmasq_include_add /x/awg.conf; cat "$DNSMASQ_INCLUDE"
rm -f "$DNSMASQ_INCLUDE"; dnsmasq_include_add /x/awg.conf; cat "$DNSMASQ_INCLUDE"
echo '--- a full /jffs: the user file stays whole'
printf 'dhcp-option=3\n' > "$DNSMASQ_INCLUDE"; awk(){ command awk "$@" | head -c 5; }; tail(){ echo; }; dnsmasq_include_add /x/awg.conf; echo "rc $?"; unset -f awk tail; cat "$DNSMASQ_INCLUDE"; ls "$TEST_TMP" | grep -c awgadd
echo '--- removal'
printf 'one\nconf-file=%s\ntwo\n' "$DNSMASQ_AWG_CONF" > "$DNSMASQ_INCLUDE"; touch "$TUNNEL_DNS_FLAG"; awg_conf_remove; cat "$DNSMASQ_INCLUDE"; ls "$DNSMASQ_AWG_CONF" "$TUNNEL_DNS_FLAG" 2>/dev/null
echo "conf-file=$DNSMASQ_AWG_CONF" > "$DNSMASQ_INCLUDE"; echo x > "$DNSMASQ_AWG_CONF"; awg_conf_remove; echo "ours was the only line: $(wc -c < "$DNSMASQ_INCLUDE" | tr -d ' ') bytes left, $(ls "$DNSMASQ_AWG_CONF" 2>/dev/null | wc -l | tr -d ' ') file"
printf 'one\nconf-file=%s\ntwo\n' "$DNSMASQ_AWG_CONF" > "$DNSMASQ_INCLUDE"; cp "$DNSMASQ_INCLUDE" "$W/i"; echo 'local=/b.com/' > "$DNSMASQ_AWG_CONF"
grep(){ case "$1" in -vF) if [ -f "$W/full" ]; then rm "$W/full"; command grep "$@" | head -c 5; return; fi ;; esac; command grep "$@"; }
: > "$W/full"; awg_conf_remove; unset -f grep
cmp "$DNSMASQ_INCLUDE" "$W/i" && echo "a full /jffs: the user file is whole, ours names $(grep -c '^local' "$DNSMASQ_AWG_CONF") rules, $(ls "$TEST_TMP" | grep -c awgdel) copies left"
echo '--- what a dnsmasq started now would read'
sig(){ case "$(dnsmasq_conf_sig)" in '') echo nothing ;; none) echo none ;; "$(md5sum "$DNSMASQ_AWG_CONF" 2>/dev/null | cut -d' ' -f1)") echo conf ;; *) echo '?' ;; esac; }
mkdir -p "$TEST_TMP/net/awg0"; echo 'local=/b.com/' > "$DNSMASQ_AWG_CONF"; a=$(sig); rmdir "$TEST_TMP/net/awg0"; b=$(sig); echo 'ipset=/b.com/awg_dst' > "$DNSMASQ_AWG_CONF"; c=$(sig); rm "$DNSMASQ_AWG_CONF"; d=$(sig)
echo 'ipset=/b.com/awg_dst' > "$DNSMASQ_AWG_CONF"; echo one > "$DNSMASQ_INCLUDE"; echo "block lists: $a, without a tunnel: $b, no block lists: $c, no file: $d, not included: $(sig)"; rm "$DNSMASQ_AWG_CONF"
echo '--- names in force?'
blk_names_live && echo yes || echo no; echo '5 0 100 0 0 0 - ok' > "$BLK_STATE"; blk_names_live && echo yes || echo no
: > "$DNSMASQ_AWG_CONF"; blk_names_live && echo yes || echo no; echo '0 0 100 0 0 0 ok -' > "$BLK_STATE"; blk_names_live && echo yes || echo no
echo '--- dnsmasq does not come up: the block lists go, the rest stays'
awg_incident(){ :; }; echo '5 1 100 2 3 4 ok ok' > "$BLK_STATE"
printf '%s\n' '# x' filter-AAAA 'ipset=/a.com/awg_dst' 'local=/b.com/c.com/' 'server=/ok.b.com/#' 'server=1.1.1.1@awg0' > "$DNSMASQ_AWG_CONF"
blk_conf_strip > "$W/said"; cut -c1-61 "$W/said"; conf; cat "$BLK_STATE"; blk_conf_strip; echo "nothing to take out: rc $?"
EOF
run_case 'conf'
assert_eq "$(cat "$TEST_TMP/result")" "rc 0 dropped []
filter-AAAA ipset=/a.com/awg_dst local=/b.com/ server=1.1.1.1@awg0
LOG dnsmasq does not take the 'aaa
without filter-AAAA: rc 0 dropped [ aaaa] kept: awg.conf.bad.aaaa
ipset=/a.com/awg_dst local=/b.com/ server=1.1.1.1@awg0
LOG dnsmasq does not take the 'ips
without ipset=: rc 0 dropped [ ipset] kept: awg.conf.bad.ipset
filter-AAAA local=/b.com/ server=1.1.1.1@awg0
LOG dnsmasq does not take the 'blo
without local=: rc 0 dropped [ block] kept: awg.conf.bad.block
filter-AAAA ipset=/a.com/awg_dst server=1.1.1.1@awg0
LOG dnsmasq does not take the 'tdn
without server=: rc 0 dropped [ tdns] kept: awg.conf.bad.tdns
filter-AAAA ipset=/a.com/awg_dst local=/b.com/
--- cannot be written: the old one stands
rc 1
filter-AAAA ipset=/a.com/awg_dst local=/b.com/ server=1.1.1.1@awg0
--- the include line
dhcp-option=3
conf-file=/x/awg.conf
conf-file=/x/awg.conf
--- a full /jffs: the user file stays whole
LOG: ERROR: $TEST_TMP/conf.add could not be written (is /jffs full?) — the domain rules are not loaded
rc 1
dhcp-option=3
0
--- removal
one
two
ours was the only line: 0 bytes left, 0 file
a full /jffs: the user file is whole, ours names 0 rules, 0 copies left
--- what a dnsmasq started now would read
block lists: conf, without a tunnel: none, no block lists: conf, no file: nothing, not included: none
--- names in force?
no
no
yes
no
--- dnsmasq does not come up: the block lists go, the rest stays
LOG: ERROR: dnsmasq does not come up with the block lists (ou
filter-AAAA ipset=/a.com/awg_dst server=1.1.1.1@awg0
0 1 100 2 3 4 ok error
nothing to take out: rc 1" 'the conf in parts, the include line'
echo 'PASS: dnsmasq conf — a rejected part does not take the others with it, the include line is safe'

# The line in dnsmasq.postconf: our conf is on the USB drive and outlives a reboot, the tunnel does not.
grep -F "echo '. /usr/sbin/helper.sh" "$SRC" | sed "s/^ *echo '//; s/  # amneziawg dnsmasq guard' >>.*//
s#/usr/sbin/helper.sh#$TEST_TMP/helper.sh#; s#/sys/class/net/#$TEST_TMP/net/#g; s#/opt/amneziawg/#$TEST_TMP/opt/#g; s#/tmp/.awg_tunnel_dns#$TEST_TMP/hook.tdns#" > "$TEST_TMP/hook.sh"
printf '%s\n' 'pc_delete(){ echo "delete $1 in $2"; }' 'pc_append(){ echo "append $1 to $2"; }' > "$TEST_TMP/helper.sh"
mkdir -p "$TEST_TMP/opt" "$TEST_TMP/net"
hook(){ $TEST_SHELL "$TEST_TMP/hook.sh" gen.conf 2>&1 | sed "s#$TEST_TMP/##" | grep -v analyze || echo 'left as it is'; }
AC="$TEST_TMP/opt/dnsmasq_awg.conf"; GONE='delete conf-file=opt/dnsmasq_awg.conf in gen.conf'
assert_eq "$(hook)" "$GONE" 'hook: the file is not there'
printf 'ipset=/a.com/awg_dst\n' > "$AC"; assert_eq "$(hook)" 'left as it is' 'hook: no blocked names, no tunnel'
printf 'ipset=/a.com/awg_dst\nlocal=/ads.com/\n' > "$AC"; assert_eq "$(hook)" "$GONE" 'hook: blocked names, no tunnel'
mkdir "$TEST_TMP/net/awg0"; assert_eq "$(hook)" 'left as it is' 'hook: blocked names, the tunnel is there'
echo 'PASS: dnsmasq.postconf — after a reboot without the VPN no name stays blocked'

# 5. Правило в FORWARD --------------------------------------------------------------------------
lib ipt_wait blk_hook_state blk_fw_apply blk_fw_drop blk_fw_sync blk_fw_heal blk_prio_rules blk_refuses
grep -q '/usr/sbin/iptables-restore' "$TEST_TMP/lib.sh" || fail 'the firmware program is no longer tried'
sed 's#/usr/sbin/iptables-restore#"$TEST_TMP/fw-restore"#g' "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"; mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
mkdir -p "$TEST_TMP/bin"
cat > "$TEST_TMP/bin/iptables-restore" <<'EOF'
#!/bin/sh
# Refuses as many times as the file "refuse" says; what it takes is kept, and the jump is in place then.
echo "${0##*/} $*" >> "$TEST_TMP/calls"
cat > "$TEST_TMP/given"
read -r n < "$TEST_TMP/refuse"
[ "$n" -eq 0 ] || { echo $((n - 1)) > "$TEST_TMP/refuse"; echo "${0##*/}: line 5 failed"; exit 1; }
{ echo '-P FORWARD DROP'; echo '-A FORWARD ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK '; echo '-A FORWARD -i br0 -j ACCEPT'; } > "$TEST_TMP/fwd"
EOF
cp "$TEST_TMP/bin/iptables-restore" "$TEST_TMP/fw-restore"; chmod +x "$TEST_TMP/bin/iptables-restore" "$TEST_TMP/fw-restore"
cat > "$TEST_TMP/rules.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
PATH="$TEST_TMP/bin:$PATH"
J='-A FORWARD ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK '      # an old iptables ends its lines with a blank
sleep(){ echo "sleep $1" >> "$TEST_TMP/calls"; }
list(){ printf '%s\n' "$@" > "$TEST_TMP/fwd"; }
calls(){ sed 's/ --match-set awg_blk\(_x\)* dst/ {blk\1}/g' "$TEST_TMP/calls" | tr '\n' ';'; : > "$TEST_TMP/calls"; }
iptables(){
    echo "iptables $*" >> "$TEST_TMP/calls"
    case "$*" in
        '-S FORWARD') cat "$TEST_TMP/fwd" ;;
        '-C FORWARD '*) [ "$LOCK" = 1 ] && return 4; grep -q 'AWG_BLK' "$TEST_TMP/fwd" ;;
        '-D FORWARD '*) [ "$LOCK" = 1 ] && { echo 'Another app is currently holding the xtables lock' >&2; return 4; }
            grep -q 'AWG_BLK' "$TEST_TMP/fwd" || return 1; grep -v 'AWG_BLK' "$TEST_TMP/fwd" > "$TEST_TMP/fwd.n"; mv "$TEST_TMP/fwd.n" "$TEST_TMP/fwd" ;;
    esac
}
LOCK=0; echo 0 > "$TEST_TMP/refuse"; : > "$TEST_TMP/calls"; IPT_SLEPT=0
EOF
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/rules.sh"
echo '# where it stands'
s(){ blk_hook_state; echo "$1: $?"; }
list '-P FORWARD DROP' "$J" '-A FORWARD -i br0 -j ACCEPT'; s 'on top'
list '-P FORWARD DROP' '-A FORWARD -m state --state INVALID -j DROP' "$J" '-A FORWARD -i br0 -j ACCEPT'; s 'below a DROP'
list '-P FORWARD DROP' '-A FORWARD -o awg0 -j ACCEPT ' "$J"; s 'below an accept'
list '-P FORWARD DROP' '-A FORWARD -i br0 -j ACCEPT'; s 'nowhere'
: > "$TEST_TMP/fwd"; s 'no answer'
calls >/dev/null
echo '# put in place'
rm -f "$BLK_ON"; list '-P FORWARD DROP' '-A FORWARD -i br0 -j ACCEPT'
blk_fw_sync 0; echo "$BLK_IP $(ls "$BLK_ON" | wc -l) $(calls)"; cat "$TEST_TMP/given"
echo '# already there: nothing is touched'
blk_fw_sync 0; echo "$BLK_IP $(calls)"
echo '# it has sunk: up again, in one commit'
list '-P FORWARD DROP' '-A FORWARD -o awg0 -j ACCEPT ' "$J"; blk_fw_heal; echo "$? $(calls)"; grep -n 'FORWARD' "$TEST_TMP/given"
echo '# wiped: back, and the journal says who noticed'
list '-P FORWARD DROP' '-A FORWARD -i br0 -j ACCEPT'; blk_fw_heal watchdog; calls >/dev/null; blk_fw_heal watchdog; echo "again: $? $(calls)"
echo '# the listing fails twice: hands off'
: > "$TEST_TMP/fwd"; blk_fw_heal watchdog; echo "$? $(calls)"
echo '# the program on PATH refuses, the firmware'\''s takes it'
list '-P FORWARD DROP'; echo 1 > "$TEST_TMP/refuse"; blk_fw_heal watchdog; echo "$? $(calls)"
echo '# nobody takes it'
list '-P FORWARD DROP'; echo 9 > "$TEST_TMP/refuse"; blk_fw_heal watchdog; echo "$?"; calls >/dev/null; echo 9 > "$TEST_TMP/refuse"; blk_fw_sync 0; echo "$BLK_IP on=$(ls "$BLK_ON" 2>/dev/null | wc -l)"
echo '# the lock stays taken'
calls >/dev/null; echo 0 > "$TEST_TMP/refuse"; LOCK=1; blk_fw_sync 0; echo "$BLK_IP on=$(ls "$BLK_ON" 2>/dev/null | wc -l)"
echo "3 0 100 0 0 0 $BLK_IP ok" > "$BLK_STATE"; LOCK=0; blk_fw_heal watchdog; echo "later: $? $(cat "$BLK_STATE")"
echo '# …or is let go just when everything is taken down: the flag must not go with it'
rm -f "$BLK_ON"; list '-P FORWARD DROP'; LOCK=1; sleep(){ N=$((${N:-0} + 1)); [ $N -ge 3 ] && LOCK=0; }
eval "$(sed -n '/^iptables(){/,/^}/p' "$TEST_TMP/rules.sh" | sed 's/^iptables(){/_ipt(){/')"; iptables(){ case "$*" in '-C FORWARD '*) return 4 ;; esac; _ipt "$@"; }
blk_fw_sync 0; echo "$BLK_IP on=$(ls "$BLK_ON" 2>/dev/null | wc -l)"; iptables(){ _ipt "$@"; }; echo "3 0 100 0 0 0 $BLK_IP ok" > "$BLK_STATE"; blk_fw_heal watchdog; echo "later: $? $(cat "$BLK_STATE")"
sleep(){ echo "sleep $1" >> "$TEST_TMP/calls"; }
echo '# no address left; the set failed'
LOCK=0; touch "$BLK_ON"; list '-P FORWARD DROP' "$J" "$J" '-A FORWARD -i br0 -j ACCEPT'; calls >/dev/null; blk_fw_sync 1; echo "$BLK_IP on=$(ls "$BLK_ON" 2>/dev/null | wc -l) $(calls)"
blk_fw_sync 2; echo "$BLK_IP $(calls)"; blk_fw_heal watchdog; echo "nothing blocked: $? $(calls)"; blk_prio_rules; echo "Xray: $(calls)"
echo '# the lock is let go when the jump has been given up on: a chain emptied now would refuse nothing after the next start'
touch "$BLK_ON"; list '-P FORWARD DROP' "$J" '-A FORWARD -i br0 -j ACCEPT'; LOCK=0; IPT_SLEPT=0; calls >/dev/null
iptables(){ case "$*" in '-D FORWARD '*) echo x >> "$TEST_TMP/d"; [ "$(grep -c x "$TEST_TMP/d")" -gt 5 ] || return 4 ;; esac; _ipt "$@"; }; blk_fw_drop
echo "on=$(ls "$BLK_ON" 2>/dev/null | wc -l) $(calls | tr ';' '\n' | grep -c -- '-[FX] AWG_BLK') jump $(grep -c AWG_BLK "$TEST_TMP/fwd")"
blk_fw_drop; echo "on=$(ls "$BLK_ON" 2>/dev/null | wc -l) $(calls | tr ';' '\n' | grep -c -- '-[FX] AWG_BLK') jump $(grep -c AWG_BLK "$TEST_TMP/fwd")"
echo '# next to Xray; what the analyzer asks'
touch "$BLK_ON"; blk_prio_rules; calls; echo
ipset(){ case "$2 $3" in 'awg_blk 1.1.1.1'|'awg_blk 10.0.0.1'|'awg_blk_x 10.0.0.1') return 0 ;; esac; return 1; }
for a in 1.1.1.1 10.0.0.1 2.2.2.2; do blk_refuses $a && echo "$a refused" || echo "$a passes"; done; rm -f "$BLK_ON"; blk_refuses 1.1.1.1 && echo refused || echo 'not in force: passes'
EOF
run_case 'rules'
assert_eq "$(cat "$TEST_TMP/result")" '# where it stands
on top: 0
below a DROP: 0
below an accept: 3
nowhere: 1
no answer: 2
# put in place
ok 1 iptables -C FORWARD ! -o br+ -m set {blk} -j AWG_BLK;iptables-restore --noflush;
*filter
:AWG_BLK - [0:0]
-A AWG_BLK -m set --match-set awg_blk_x dst -j RETURN
-A AWG_BLK -p tcp -j REJECT --reject-with tcp-reset
-A AWG_BLK -j REJECT
-I FORWARD 1 ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK
COMMIT
# already there: nothing is touched
ok iptables -S FORWARD;
# it has sunk: up again, in one commit
0 iptables -S FORWARD;iptables -C FORWARD ! -o br+ -m set {blk} -j AWG_BLK;iptables-restore --noflush;
6:-D FORWARD ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK
7:-I FORWARD 1 ! -o br+ -m set --match-set awg_blk dst -j AWG_BLK
# wiped: back, and the journal says who noticed
LOG: The rule that refuses blocked addresses was gone (firmware firewall restart?) — back in place [watchdog]
again: 0 iptables -S FORWARD;
# the listing fails twice: hands off
1 iptables -S FORWARD;sleep 1;iptables -S FORWARD;
# the program on PATH refuses, the firmware'"'"'s takes it
LOG: The rule that refuses blocked addresses was gone (firmware firewall restart?) — back in place [watchdog]
0 iptables -S FORWARD;iptables -C FORWARD ! -o br+ -m set {blk} -j AWG_BLK;iptables-restore --noflush;sleep 1;iptables -C FORWARD ! -o br+ -m set {blk} -j AWG_BLK;fw-restore --noflush;
# nobody takes it
LOG: WARNING: the rule that refuses blocked addresses is missing and could not be put back: fw-restore: line 5 failed
1
LOG: ERROR: the rule that refuses blocked addresses could not be installed: fw-restore: line 5 failed
error on=0
# the lock stays taken
LOG: ERROR: the rule that refuses blocked addresses could not be installed: another program holds the iptables lock
error on=1
LOG: The rule that refuses blocked addresses was gone (firmware firewall restart?) — back in place [watchdog]
later: 0 3 0 100 0 0 0 ok ok
# …or is let go just when everything is taken down: the flag must not go with it
LOG: ERROR: the rule that refuses blocked addresses could not be installed: another program holds the iptables lock
error on=1
LOG: The rule that refuses blocked addresses was gone (firmware firewall restart?) — back in place [watchdog]
later: 0 3 0 100 0 0 0 ok ok
# no address left; the set failed
- on=0 iptables -D FORWARD ! -o br+ -m set {blk} -j AWG_BLK;iptables -D FORWARD ! -o br+ -m set {blk} -j AWG_BLK;iptables -F AWG_BLK;iptables -X AWG_BLK;
error 
nothing blocked: 0 
Xray: 
# the lock is let go when the jump has been given up on: a chain emptied now would refuse nothing after the next start
on=1 0 jump 1
on=0 2 jump 0
# next to Xray; what the analyzer asks
iptables -t mangle -A AWG_PRIO -m set ! {blk_x} -m set {blk} -j MARK --set-mark 0x100;iptables -t mangle -A AWG_PRIO -m set ! {blk_x} -m set {blk} -j ACCEPT;
1.1.1.1 refused
10.0.0.1 passes
2.2.2.2 passes
not in force: passes' 'the rule in FORWARD'
echo 'PASS: the rule in FORWARD — one commit, always above the accepts, healed, taken away'

# 6. Наборы адресов -----------------------------------------------------------------------------
lib blk_sets ipset_load_file ipset_commit_staged ipv4_restore_lines selected_geoip geo_key blk_url_ok
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
policy_url_keys(){ get_setting awg_blk_urls; }; register_owned_set(){ :; }; unregister_owned_set(){ :; }; geoset_gen_bump(){ echo 'pre-resolve starts anew'; }
S="$TEST_TMP/sets"
ipset(){
    case "$1" in
        create) [ "$2" = "$NO" ] && { echo 'ipset v7.6: Kernel error received: Cannot allocate memory' >&2; return 1; }; echo "$9" > "$S/$2.max"; : > "$S/$2" ;;
        list) [ -f "$S/$2" ] || return 1; echo "Number of entries: $(grep -c . "$S/$2")" ;;
        destroy) rm -f "$S/$2" "$S/$2.max" ;;
        restore) [ -z "$DEAF" ] || { cat >/dev/null; return 1; }; while read -r _o _s _e _x; do echo "$_e" >> "$S/$_s"; done ;;
        test) grep -qx '192.168.0.0/16' "$S/$2" ;;
        swap) mv "$S/$2" "$S/x"; mv "$S/$3" "$S/$2"; mv "$S/x" "$S/$3"; mv "$S/$2.max" "$S/x"; mv "$S/$3.max" "$S/$2.max"; mv "$S/x" "$S/$3.max"; echo "commit $3" ;;
    esac
}
new(){ fresh; rm -rf "$S"; mkdir -p "$S"; NO=""; DEAF=""; }
show(){ echo "rc $1"; for f in $(ls "$S" | grep -v max); do echo "$f($(cat "$S/$f.max")): $(sort "$S/$f" | tr '\n' ' ' | sed 's/ $//')"; done; }
new; blk_sets "$W" 5; show $?
echo '# from all sources'
new; echo 5.5.5.0/24 > "$W/own.c"; echo 5.5.5.7 > "$W/allow.c"; echo '1.2.3.0/24' > "$GEO_DIR/geoip/v2fly_tor.cidr"; printf '9.9.9.9 # x\n2001:db8::/32\n0.0.0.0/0\n10.0.0.0/8\n' > "$GEO_DIR/geoip/userurl_k.cidr"; : > "$GEO_DIR/domains/userurl_k.exc"; echo 7.7.7.7 > "$GEO_DIR/geoip/userurl_old.cidr"; echo 7.7.7.8 > "$GEO_DIR/geoip/userurl_back.cidr"; touch -d '2020-01-01 00:00' "$GEO_DIR/domains/userurl_back.exc"
set_ awg_blk_v2fly_ip TOR,none; set_ awg_blk_urls 'k old back'; blk_sets "$W" 5; show $?
echo '# again, one address less: a swap'
rm "$W/own.c"; blk_sets "$W" 5; show $?
echo '# more than fits'
blk_sets "$W" 2 | tail -1
echo '# no memory for the set; a kernel that does not take the entries'
new; echo 5.5.5.5 > "$W/own.c"; NO=awg_blk_x_t; blk_sets "$W" 5; echo "rc $?"
new; echo 5.5.5.5 > "$W/own.c"; DEAF=1; blk_sets "$W" 5; echo "rc $?"
EOF
run_case 'sets'
P='100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 198.18.0.0/15 224.0.0.0/3'
assert_eq "$(cat "$TEST_TMP/result")" "rc 1
# from all sources
commit awg_blk_x
commit awg_blk
rc 0
awg_blk(5): 1.2.3.0/24 10.0.0.0/8 5.5.5.0/24 9.9.9.9
awg_blk_x(5): 0.0.0.0/8 10.0.0.0/8 $P 5.5.5.7
# again, one address less: a swap
commit awg_blk_x
commit awg_blk
rc 0
awg_blk(5): 1.2.3.0/24 10.0.0.0/8 9.9.9.9
awg_blk_x(5): 0.0.0.0/8 10.0.0.0/8 $P 5.5.5.7
# more than fits
LOG: WARNING: the block list holds more addresses than this router takes (2) — the rest is not blocked
# no memory for the set; a kernel that does not take the entries
LOG: ERROR: ipset awg_blk_x could not be created — addresses are not blocked: ipset v7.6: Kernel error received: Cannot allocate memory
rc 2
LOG: ERROR: the block list's addresses could not be loaded — addresses are not blocked
rc 2" 'the address sets'
echo 'PASS: address sets — sources, private ranges never refused, failures'

# 7. Анализатор ---------------------------------------------------------------------------------
lib analyze_build_map analyze_dns_queries analyze_verdict analyze_loop analyze_flows blk_covers blk_refuses
sed 's#/proc/net/nf_conntrack#$TEST_TMP/conntrack#g' "$TEST_TMP/lib.sh" > "$TEST_TMP/lib2.sh"; mv "$TEST_TMP/lib2.sh" "$TEST_TMP/lib.sh"
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
fresh
for v in FLAG ENTRIES SEEN MAP DNS_LOG PID; do eval "ANALYZE_$v=\$TEST_TMP/an.$v"; : > "$TEST_TMP/an.$v"; done
ANALYZE_MAX_SECONDS=600; ANALYZE_MAX_ENTRIES=200; : > "$TEST_TMP/conntrack"
get_router_ip(){ echo 192.168.1.1; }; tun_ip4(){ :; }; analyze_write(){ :; }; analyze_dns_log_off(){ :; }; sleep(){ N=$((N - 1)); [ $N -gt 0 ] || rm -f "$ANALYZE_FLAG"; }; date(){ [ "$1" = +%s ] && echo 1000 || echo 12:00:00; }
geo_policy_of_ref(){ echo 1; }; geo_ipset(){ echo G; }; geo_exc_ipset(){ echo X; }; geo_mode(){ echo vpn; }
ipset(){ case "$2 $3" in 'awg_blk 5.5.5.5'|'G 192.0.2.80') return 0 ;; esac; return 1; }
touch "$BLK_ON"
printf '%s\n' 'local=/ads.com/' 'server=/good.ads.com/#' > "$DNSMASQ_AWG_CONF"
q(){ echo "Dec 23 22:38:37 dnsmasq[866]: $1 192.168.1.20/4141 $2" >> "$ANALYZE_DNS_LOG"; }
q 1 'query[A] shop.example from 192.168.1.20'; q 1 'forwarded shop.example to 9.9.9.9'; q 1 'reply shop.example is <CNAME>'; q 1 'reply shop.cdn.example is 192.0.2.70'; q 1 'reply shop.cdn.example is 192.0.2.71'
q 2 'query[AAAA] shop.example from 192.168.1.20'; q 2 'config shop.example is NODATA-IPv6'
q 3 'query[A] ads.com from 192.168.1.20'; q 3 'config ads.com is NXDOMAIN'
q 4 'query[A] x.y.Ads.com from 192.168.1.20'; q 4 'config x.y.Ads.com is NXDOMAIN'
q 5 'query[A] nosuch.lan from 192.168.1.20'; q 5 'config nosuch.lan is NXDOMAIN'
q 6 'query[A] good.ads.com from 192.168.1.20'; q 6 'cached good.ads.com is 192.0.2.80'
q 7 'query[A] refused.example from 192.168.1.20'; q 7 'reply refused.example is 5.5.5.5'
q 8 'query[A] half.example from 192.168.1.20'; q 8 'reply half.example is 5.5.5.5'; q 8 'reply half.example is 192.0.2.9'
q 9 'query[A] other.example from 192.168.1.33'; q 9 'reply other.example is 192.0.2.33'
q 10 'query[A] wait.example from 192.168.1.20'
q 11 'query[A] a<b"c\.example from 192.168.1.20'; q 11 'reply a<b"c\.example is 192.0.2.11'
q 23 'query[A] both.example from 192.168.1.33'; q 23 'forwarded both.example to 9.9.9.9#53'; q 24 'query[A] both.example from 192.168.1.20'; q 24 'reply query is duplicate'; q 23 'reply both.example is <CNAME>'; q 23 'reply both.cdn.example is 192.0.2.61'      # two devices at the same moment: one answer in the log
q 25 'query[A] neither.example from 192.168.1.33'; q 26 'query[A] neither.example from 192.168.1.20'; q 26 'reply query is duplicate'; q 25 'reply neither.example is NXDOMAIN'
q 12 'query[A] use-application-dns.net from 192.168.1.20'; q 12 'config use-application-dns.net is NXDOMAIN'      # Firefox asks whether somebody filters here: no site
q 14 'query[A] gone.example from 192.168.1.20'; q 14 'forwarded gone.example to 9.9.9.9'; q 14 'reply gone.example is NXDOMAIN'
q 15 'query[HTTPS] six.example from 192.168.1.20'; q 15 'reply six.example is NODATA'; q 16 'query[AAAA] six.example from 192.168.1.20'; q 16 'reply six.example is NODATA-IPv6'
q 17 'query[A] refuses.example from 192.168.1.20'; q 17 'reply error is SERVFAIL'
q 19 'query[A] mask.icloud.com from 192.168.1.20'; q 19 'config mask.icloud.com is NXDOMAIN'; q 20 'query[type=64] _dns.resolver.arpa from 192.168.1.20'; q 20 'config _dns.resolver.arpa is NXDOMAIN'      # …and Apple's: the firmware's own answer
q 21 'query[HTTPS] w.ads.com from 192.168.1.20'; q 21 'config w.ads.com is NXDOMAIN'; q 22 'query[HTTPS] h.lan from 192.168.1.20'; q 22 'config h.lan is NXDOMAIN'      # nobody asked for an address
q 27 'query[A] www.asusrouter.com from 192.168.1.20'; q 27 '/etc/hosts www.asusrouter.com is 192.168.1.1'; q 28 'query[A] nas.lan from 192.168.1.20'; q 28 'DHCP nas.lan is 192.168.1.77'; q 29 'query[A] cam.lan from 192.168.1.20'; q 29 'config cam.lan is 192.168.1.78'      # names the router itself has the answer to
q 30 'query[A] signed.example from 192.168.1.33'; q 31 'query[A] signed.example from 192.168.1.20'; q 31 'reply query is duplicate'; q 30 'reply signed.example is 192.0.2.62 (DNSSEC signed)'
echo 'ipv4 2 tcp 6 431999 ESTABLISHED src=192.168.1.20 dst=192.0.2.70 sport=5 dport=443 src=192.0.2.70 dst=203.0.113.2 sport=443 dport=5 [ASSURED] mark=0 use=2' > "$TEST_TMP/conntrack"
echo 'ipv4 2 tcp 6 431999 ESTABLISHED src=192.168.1.20 dst=192.0.2.62 sport=6 dport=443 src=192.0.2.62 dst=203.0.113.2 sport=443 dport=6 [ASSURED] mark=0 use=2' >> "$TEST_TMP/conntrack"
round(){ N=${2:-1}; : > "$ANALYZE_FLAG"; analyze_loop 192.168.1.20 "$1" 1000; cat "$ANALYZE_ENTRIES"; : > "$ANALYZE_ENTRIES"; }
echo '# a Geo device'; round vpn_geo
q 10 'reply wait.example is 192.0.2.80'
echo '# the next round'; round vpn_geo
echo '# four rounds: one name is still without an answer'; round vpn_geo 4; echo '# five: that is said, and once is enough'; round vpn_geo 12
echo '# it answers after all'; q 18 'query[A] refuses.example from 192.168.1.20'; q 18 'reply refuses.example is 192.0.2.60'; round vpn_geo
echo '# a direct one'; : > "$ANALYZE_SEEN"; round direct | sed 's/.*"name":"\([^"]*\)".*"verdict":"\([^"]*\)".*/\1 \2/'
echo '# asked and connected in the middle of a round: its row waits for the next one, for that one knows the name'
blk_covers(){ [ -f "$TEST_TMP/late" ] || { q 13 'query[A] late.example from 192.168.1.20'; q 13 'reply late.example is 192.0.2.90'; sed 's/192.0.2.70/192.0.2.90/g' "$TEST_TMP/conntrack" > "$TEST_TMP/late"; cat "$TEST_TMP/late" > "$TEST_TMP/conntrack"; }; }
round vpn_geo; echo '# (the next one)'; round vpn_geo
ls "$TEST_TMP" | grep 'an.MAP\..' | wc -l
EOF
run_case 'analyzer'
assert_eq "$(cat "$TEST_TMP/result")" '# a Geo device
{"t":"12:00:00","name":"shop.example","ip":"192.0.2.70","ips":"192.0.2.70,192.0.2.71","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"ads.com","ip":"","ips":"","proto":"dns","port":"","verdict":"block"}
{"t":"12:00:00","name":"x.y.Ads.com","ip":"","ips":"","proto":"dns","port":"","verdict":"block"}
{"t":"12:00:00","name":"nosuch.lan","ip":"","ips":"","proto":"dns","port":"","verdict":"noaddr"}
{"t":"12:00:00","name":"good.ads.com","ip":"192.0.2.80","ips":"192.0.2.80","proto":"dns","port":"","verdict":"geo"}
{"t":"12:00:00","name":"refused.example","ip":"5.5.5.5","ips":"5.5.5.5","proto":"dns","port":"","verdict":"block"}
{"t":"12:00:00","name":"half.example","ip":"5.5.5.5","ips":"5.5.5.5,192.0.2.9","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"abc.example","ip":"192.0.2.11","ips":"192.0.2.11","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"both.example","ip":"192.0.2.61","ips":"192.0.2.61","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"neither.example","ip":"","ips":"","proto":"dns","port":"","verdict":"noaddr"}
{"t":"12:00:00","name":"gone.example","ip":"","ips":"","proto":"dns","port":"","verdict":"noaddr"}
{"t":"12:00:00","name":"w.ads.com","ip":"","ips":"","proto":"dns","port":"","verdict":"block"}
{"t":"12:00:00","name":"signed.example","ip":"192.0.2.62","ips":"192.0.2.62","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"shop.example","ip":"192.0.2.70","proto":"tcp","port":"443","verdict":"direct"}
{"t":"12:00:00","name":"signed.example","ip":"192.0.2.62","proto":"tcp","port":"443","verdict":"direct"}
# the next round
{"t":"12:00:00","name":"wait.example","ip":"192.0.2.80","ips":"192.0.2.80","proto":"dns","port":"","verdict":"geo"}
# four rounds: one name is still without an answer
# five: that is said, and once is enough
{"t":"12:00:00","name":"refuses.example","ip":"","ips":"","proto":"dns","port":"","verdict":"nodns"}
# it answers after all
{"t":"12:00:00","name":"refuses.example","ip":"192.0.2.60","ips":"192.0.2.60","proto":"dns","port":"","verdict":"direct"}
# a direct one
shop.example direct
ads.com block
x.y.Ads.com block
nosuch.lan noaddr
good.ads.com direct
refused.example block
half.example direct
wait.example direct
abc.example direct
both.example direct
neither.example noaddr
gone.example noaddr
six.example direct
refuses.example direct
w.ads.com block
h.lan direct
www.asusrouter.com direct
nas.lan direct
cam.lan direct
signed.example direct
shop.example direct
signed.example direct
# asked and connected in the middle of a round: its row waits for the next one, for that one knows the name
# (the next one)
{"t":"12:00:00","name":"late.example","ip":"192.0.2.90","ips":"192.0.2.90","proto":"dns","port":"","verdict":"direct"}
{"t":"12:00:00","name":"late.example","ip":"192.0.2.90","proto":"tcp","port":"443","verdict":"direct"}
0' 'the analyzer'
echo 'PASS: analyzer — blocked names and addresses, all addresses of a name, the asked name instead of the CDN, names without an address'

# 8. Те, кто всё это вызывает -------------------------------------------------------------------
line(){ extract "$1" | grep -n -F -- "$2" | head -n 1 | cut -d: -f1; }
before(){ _a=$(line "$1" "$2"); _b=$(line "$1" "$3"); [ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ] || fail "$1: [$2] (line ${_a:-none}) must come before [$3] (line ${_b:-none})"; }
before setup_firewall 'geo_swap_window_close' 'blk_sets "$f"'
before download_custom_urls 'classify_user_list "$tmp"' 'touch "$tmp.x"; mv "$tmp.x"'
before setup_firewall 'f=/tmp/.awg_blk_own' 'blk_own_lists "$f"'
before setup_firewall 'if [ $_blk = 0 ] && grep -q' 'awg_conf_remove; domain_count=0; want_aaaa=0; _tdns_on=0'
before setup_firewall 'exc_lost "$_cd/ipset"' 'awg_conf_assemble "$_cd"'
before setup_firewall 'awg_conf_assemble "$_cd"' '>> "$EXC_DROP"'
extract setup_firewall | grep -F 'grep -qsxF "$_exset" "$EXC_DROP" "$EXC_DROP.run" || ipset_replay_dynamic "$_exset"' > /dev/null || fail 'an Apply carries over what a set is just being made to forget'
[ "$(extract blk_sets | grep 'ipset create' | grep -vc 'timeout 86400')" = 0 ] || fail 'a set with "timeout 0" by default is looked through by the kernel every second'
before do_firewall_restart 'blk_warm' 'acquire_lock ||'
before do_service_event 'is_running && blk_warm' 'if acquire_lock; then'
before ensure_geo 'is_running && { blk_warm; acquire_lock; }' 'is_running && setup_firewall'
before setup_firewall '[ -n "$GS_BUILT" ] || build_geosite_domains' 'blk_names "$_cd"'
before reload_dnsmasq 'service restart_dnsmasq >' 'exc_forget "$_sig"'
before reload_dnsmasq '_rc_settle; _sig=$(dnsmasq_conf_sig)' '_beat strip'
before reload_dnsmasq '_mark(){ echo restarting 2>/dev/null > "$DNSRELOAD_SIG"; }' '# a restart by somebody else counts from the mark on only'
before reload_dnsmasq '# a restart by somebody else counts from the mark on only' '_beat restart; _mark'
before reload_dnsmasq 'if [ "$_s" != "$_sig" ]; then' '_beat restart; _mark'
before reload_dnsmasq '_beat restart; _mark' 'service restart_dnsmasq >'
before reload_dnsmasq 'service restart_dnsmasq >' '[ "$(dnsmasq_conf_sig)" = "$_sig" ] || _sig="?"'
before setup_firewall '[ -d /tmp/.awg_dnsreload ] && _stale=1 ;;' '|| [ $_stale = 1 ]; then'
before reload_dnsmasq 'service restart_dnsmasq >' '[ -n "$_sig" ] && [ -f "$DNSRELOAD_SIG" ] && echo "${newpid}|${_sig}" > "$DNSRELOAD_SIG"'
before reload_dnsmasq 'wait_for_dns $_dw' '1) is_running && intercept_wanted && setup_dns_interception ;;'
before setup_dns_interception '-d "$doh_ip" -p udp --dport 443 -j REJECT' 'then log_msg "DNS interception enabled"; else cleanup_dns_interception; fi'      # (tests/watchdog-marks.sh, part 6)
before reload_dnsmasq 'wait_for_dns $_dw' '0) dns_intercept_active && ! intercept_wanted && cleanup_dns_interception ;;'
before do_start 'awg_conf_remove' 'if ! wait_for_iface "$IFACE" 10; then'
before do_stop 'ip link del "$IFACE"' '    cleanup_dns_interception'      # whether /tmp/.awg_dns_ip is there or not
before setup_firewall '- $_bw" > "$BLK_STATE"' '! intercept_wanted; then'
before setup_firewall 'blk_names "$_cd"' 'blk_drop_covered "$_cd/marks"'
before setup_firewall 'blk_fw_sync "$_blk_rc"' 'reload_dnsmasq "$_want_intercept"'
before setup_firewall 'blk_fw_sync "$_blk_rc"' 'setup_xray_priority'
before setup_firewall 'blk_fw_sync "$_blk_rc"' 'reconcile_owned_sets $_desired_sets'
before setup_xray_priority 'blk_prio_rules' '_xray_prio_geo '
before cleanup_firewall 'cleanup_xray_priority' 'blk_fw_drop'
before cleanup_firewall 'blk_fw_drop' 'destroy_owned_sets'
before do_uninstall 'do_stop user' 'if [ -f "$BLK_STATE" ]; then'
before do_uninstall 'if [ -f "$BLK_STATE" ]; then' 'blk_fw_drop'
before reload_dnsmasq 'service restart_dnsmasq >' '&& blk_conf_strip'
before reload_dnsmasq '&& blk_conf_strip' 'if [ "$_took" = 1 ]; then'
before reload_dnsmasq 'nslookup localhost' '&& blk_conf_strip; then'
before reload_dnsmasq '&& blk_conf_strip; then' 'dnsmasq down after reload'
before heal_base_rules 'MASQUERADE' 'blk_fw_heal "$_ctx"'
SRV="$(dirname "$SRC")/amneziawg_server.sh"
[ "$(sed -n '/^srv_setup_firewall(){/,/^}/p' "$SRV" | grep -v '^ *#' | tail -n 2 | head -n 1 | tr -d ' ')" = blk_fw_heal ] || fail 'the server puts its accepts above the refusal and leaves it there'

lib do_firewall_restart geo_key geo_ids geo_union_geosite build_geosite_domains blk_warm dnsreload_self
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
echo '# somebody presses Stop while the lists are being prepared: nothing is put up for a tunnel that is gone'
UP=1; is_running(){ [ $UP = 1 ]; }; acquire_lock(){ echo lock; }; release_lock(){ echo 'lock given back'; }
for f in ipt_drain cleanup_ipv6_block tcpmss_in_drain get_lan_net cleanup_firewall get_endpoint restore_rp_filter save_and_set_rp_filter ip iptables setup_ipv6_block tcpmss_in_assert setup_firewall; do eval "$f(){ echo 'touched'; }"; done
blk_warm(){ echo prepared; UP=0; }; do_firewall_restart; echo "rc $?"
echo '# the categories, extracted without the lock: never half a file, nothing left behind'
fresh; set_ awg_blk_v2fly ads,cn; echo old.com > "$GEO_DIR/domains/v2fly_gone.txt"
printf '%s\n' 'lists:' '  - name: "ads"' '    length: 2' '    rules:' '      - "domain:a.com"' '      - "full:b.com:@x"' '      - "regexp:^c"' '  - name: cn' '    rules:' '      - domain:d.cn' > "$GEO_DIR/v2fly_all.yml"
build_geosite_domains; for f in ads cn gone; do echo "$f: $(cat "$GEO_DIR/domains/v2fly_$f.txt" 2>/dev/null | tr '\n' ' ')"; done; ls -a "$GEO_DIR" | grep 'conf\.g' | wc -l | tr -d ' '
echo '# two background jobs of one process at it together: $$ is the same in both, their directories are not'
. "$TEST_TMP/lib.sh"; blk_in_use(){ true; }; blk_cap(){ echo 0; }; blk_own_lists(){ sleep 1; }; blk_names(){ true; }
MKDIR=$(which mkdir); mkdir(){ echo "$*" >> "$TEST_TMP/made"; "$MKDIR" "$@"; }
( blk_warm ) & ( blk_warm ) & wait; unset -f mkdir
for f in g w; do grep "conf\.$f" "$TEST_TMP/made" | sort -u | grep -c .; done
EOF
run_case 'without the lock'
assert_eq "$(cat "$TEST_TMP/result")" '# somebody presses Stop while the lists are being prepared: nothing is put up for a tunnel that is gone
LOG: Firewall restart detected, re-applying routes and rules
prepared
lock
lock given back
rc 0
# the categories, extracted without the lock: never half a file, nothing left behind
ads: a.com b.com:@x 
cn: d.cn 
gone: 
0
# two background jobs of one process at it together: $$ is the same in both, their directories are not
2
2' 'what is done before the lock is taken'

lib geo_key geo_ids geo_union_geosite geo_union_geoip geo_union_urls policy_urls policy_url_keys selected_geoip geo_in_use blk_in_use blk_names_live geo_available intercept_wanted blk_missing geo_urls_missing blk_url_stale blk_url_ok
cat > "$TEST_TMP/case.sh" <<'EOF'
. "$TEST_TMP/mock.sh"; . "$TEST_TMP/lib.sh"
b64d_init(){ :; }; b64d(){ tr ',' '\n'; }; setting_is_cut(){ return 1; }; pidof(){ :; }; zapret_active(){ return 1; }; fw_dns_redirect_active(){ return 1; }
yn(){ "$@" && echo yes || echo no; }; any_geo_routed(){ [ -n "$ROUTED" ]; }; ROUTED=""
fresh; set_ awg_geo_policies '1:VPN;3:Tab'; set_ awg_geo_v2fly youtube; set_ awg_geo_3_v2fly_ip us; set_ awg_blk_v2fly category-ads-all,youtube; set_ awg_blk_v2fly_ip TOR; set_ awg_blk_urls https://x.example/list; set_ awg_geo_custom_urls https://y.example/list
echo "policies [$(geo_ids)] sites [$(geo_union_geosite)] addresses [$(geo_union_geoip)] links [$(geo_union_urls | tr '\n' ' ')]"
url_key(){ echo key; }; echo "nothing on the drive for [$(blk_missing)]"; echo a.com > "$GEO_DIR/domains/v2fly_youtube.txt"; : > "$GEO_DIR/domains/v2fly_category-ads-all.txt"; echo 1.1.1.1 > "$GEO_DIR/geoip/v2fly_tor.cidr"; echo 1.1.1.1 > "$GEO_DIR/geoip/userurl_key.cidr"; echo "then [$(blk_missing)]"
dl_recently_failed(){ [ -n "$FAILED" ]; }; FAILED=""
echo "a copy of 1.5.32 on the block lists: missing $(yn geo_urls_missing)"; FAILED=1; echo "the download has just failed: $(yn geo_urls_missing)"; FAILED=""; : > "$GEO_DIR/domains/userurl_key.exc"; echo "ours: $(yn geo_urls_missing) [$(blk_missing)]"; touch -d '2020-01-01 00:00' "$GEO_DIR/domains/userurl_key.exc"; echo "written over by 1.5.32: $(yn geo_urls_missing) [$(blk_missing)]"
rm "$GEO_DIR/domains/userurl_key.exc"; grep -v awg_blk_ "$SETTINGS" > "$W/s"; cat "$W/s" > "$SETTINGS"; echo "a copy of 1.5.32 in a policy: $(yn geo_urls_missing)"
fresh; yn blk_in_use; set_ awg_blk_allow a.com; yn blk_in_use; set_ awg_blk_ips 1.2.3.4; yn blk_in_use; echo "a routing policy? $(yn geo_in_use)"; set_ awg_blk_off 1; echo "paused: $(yn blk_in_use)"
echo "lists there? $(yn geo_available)"; echo x > "$GEO_DIR/v2fly_all.yml"; yn geo_available
ROUTED=1; echo "DNS interception: a server's peer with a Geo policy that has no lists $(yn intercept_wanted)"; ROUTED=""
echo "addresses only $(yn intercept_wanted)"; echo '3 0 100 0 0 0 - ok' > "$BLK_STATE"; : > "$DNSMASQ_AWG_CONF"; echo "names $(yn intercept_wanted)"; set_ awg_no_dns_intercept 1; echo "compatibility mode $(yn intercept_wanted)"
EOF
run_case 'model'
assert_eq "$(cat "$TEST_TMP/result")" 'policies [1 3] sites [category-ads-all youtube ] addresses [tor us ] links [https://x.example/list https://y.example/list ]
nothing on the drive for [category-ads-all youtube geoip:tor https://x.example/list]
then [category-ads-all https://x.example/list]
a copy of 1.5.32 on the block lists: missing yes
the download has just failed: no
ours: no [category-ads-all]
written over by 1.5.32: yes [category-ads-all https://x.example/list]
a copy of 1.5.32 in a policy: no
no
no
yes
a routing policy? no
paused: no
lists there? no
yes
DNS interception: a server'"'"'s peer with a Geo policy that has no lists yes
addresses only no
names yes
compatibility mode no' 'the model'
echo 'PASS: callers — order of the steps, downloads, pause, DNS interception'
echo 'ALL PASS: tests/blocking.sh'
