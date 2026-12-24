#!/bin/sh
# Установщик install-online.sh, когда часть серверов недоступна: sh tests/install-online.sh
# BusyBox: TEST_SHELL='busybox ash' busybox ash tests/install-online.sh
# Выполняется весь установщик; curl и opkg подменены, а вместо /opt, /jffs и /tmp роутера —
# каталог теста: роутер и сеть не нужны, вне этого каталога ничего не пишется.
set -eu
TEST_TREE=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)      # not REPO: the installer has one of its own
SRC=${TEST_SOURCE:-"$TEST_TREE/install-online.sh"}
TEST_SHELL=${TEST_SHELL:-sh}
TEST_TMP=$(mktemp -d)
trap 'rm -rf "$TEST_TMP"' EXIT
trap 'exit 1' HUP INT TERM
export TEST_TMP TEST_TREE

fail(){ echo "FAIL: $*" >&2; exit 1; }
assert_eq(){ [ "$1" = "$2" ] || fail "$3: expected [$2], got [$1]"; }
assert_has(){ case "$1" in *"$2"*) ;; *) fail "$3: [$2] not found in: $1" ;; esac; }

ROOT="$TEST_TMP/router"; mkdir -p "$ROOT/opt/bin" "$ROOT/tmp"
# /tmp first: the test's own directory is usually in there.
sed "s#/tmp/#$ROOT/tmp/#g; s#/opt/#$ROOT/opt/#g; s#/jffs/#$ROOT/jffs/#g" "$SRC" > "$TEST_TMP/installer.sh"

# $UP = the hosts that answer; all the others time out. $PAGE = these answer with a page of their own
# ("blocked by your provider", status 200). What the CDN has at the latest tag is this very tree.
cat > "$ROOT/opt/bin/curl" <<'EOF'
#!/bin/sh
out=''; url=''; repo=william-aqn/asuswrt-merlin-amneziawg
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        -r|--connect-timeout|--max-time|--speed-limit|--speed-time) shift ;;
        -sfL) ;;
        -*) exit 2 ;;
        *) url=$1 ;;
    esac
    shift
done
host=${url#https://}; host=${host%%/*}; echo "$host" >> "$TEST_TMP/asked"
case " $PAGE " in *" $host "*) echo '<html><title>v0.0.0</title>"version" is not here</html>'; exit 0 ;; esac
case " $UP " in *" $host "*) ;; *) exit 28 ;; esac
case "$url" in
    https://api.github.com/repos/$repo/releases/latest) cat "$TEST_TMP/api.json" ;;
    https://data.jsdelivr.com/v1/packages/gh/$repo/resolved) echo '{"type":"gh","name":"x/y","version":"9.9.2","links":{}}' ;;
    https://cdn.jsdelivr.net/gh/$repo@latest/*)
        f="$TEST_TREE/${url#*@latest/}"; [ -f "$f" ] || exit 22      # all of it, like the real one: ranges are ignored
        cat "$f"
        # Has the reader taken all of it? Only one more line can tell: with SIGPIPE ignored, as on GitHub's
        # runners, the cat of Ubuntu 26.04 (uutils) says 0 although the reader has long gone.
        echo 2>/dev/null && echo "all of ${url##*/}" >> "$TEST_TMP/asked" ;;
    *.ipk)
        f=${url##*/}; v=${f#*_}; v=${v%-1_*}      # the address in the release, directly or through a mirror
        case "$url" in *"https://github.com/$repo/releases/download/v$v/$f") echo "package $f" > "$out" ;; *) exit 22 ;; esac ;;
    *) exit 22 ;;
esac
EOF
cat > "$ROOT/opt/bin/opkg" <<'EOF'
#!/bin/sh
case "$1 ${2:-}" in
    print-architecture*) printf 'arch all 1\narch aarch64 5\narch aarch64-3.10 10\n' ;;
    install*.ipk) cat "$2" >> "$TEST_TMP/installed"; rm -rf "$TEST_TMP/router/opt/amneziawg" ;;      # like the package's prerm
esac
EOF
chmod +x "$ROOT/opt/bin/curl" "$ROOT/opt/bin/opkg"
# These two must be found, not the machine's own: a real opkg would install the real package.
cp "$ROOT/opt/bin/opkg" "$ROOT/opt/bin/awg_test_stub"      # a name no machine has
PATH="$ROOT/opt/bin:$PATH" $TEST_SHELL -c awg_test_stub 2>/dev/null || fail "programs in $TEST_TMP cannot be started (noexec? a colon in TMPDIR?)"

# What GitHub's API answers: $1 = the version, $2 = the digest of its package.
api(){
    cat > "$TEST_TMP/api.json" <<EOF
{
  "tag_name": "v$1",
  "assets": [
    {
      "name": "amneziawg_$1-1_aarch64-3.10.ipk",
      "digest": "sha256:$2",
      "browser_download_url": "https://github.com/william-aqn/asuswrt-merlin-amneziawg/releases/download/v$1/amneziawg_$1-1_aarch64-3.10.ipk"
    }
  ]
}
EOF
}
SHA=$(echo 'package amneziawg_9.9.1-1_aarch64-3.10.ipk' | sha256sum | awk '{print $1}')
api 9.9.1 "$SHA"
VER=$(sed -n 's/^AWG_VERSION="\([0-9.]*\)"$/\1/p' "$TEST_TREE/addon/amneziawg.sh")
[ -n "$VER" ] || fail 'no version in addon/amneziawg.sh'

# $1 = who answers, $2 = who answers with a page of their own. Started as people do it, `curl ... | sh`:
# the shell reads the installer from its standard input.
run(){
    : > "$TEST_TMP/asked"; : > "$TEST_TMP/installed"; RC=0
    OUT=$(UP="$1" PAGE="${2:-}" $TEST_SHELL < "$TEST_TMP/installer.sh" 2>&1) || RC=$?
    ASKED=$(echo $(cat "$TEST_TMP/asked"))
}
# $1 = the version that must get installed, $2 = what is tested
installed(){
    assert_has "$OUT" "Latest version: $1" "$2"
    assert_eq "$(cat "$TEST_TMP/installed")" "package amneziawg_$1-1_aarch64-3.10.ipk" "$2, the package"
    assert_has "$OUT" "AmneziaWG $1 installed!" "$2"
    assert_eq "$RC" 0 "$2, exit code"
}

run 'api.github.com data.jsdelivr.com cdn.jsdelivr.net github.com'
installed 9.9.1 'everything answers: GitHub knows best'
assert_eq "$ASKED" 'api.github.com github.com' 'nobody else is asked'
assert_has "$OUT" 'Integrity: SHA256 verified' 'and the package is verified'
run 'data.jsdelivr.com cdn.jsdelivr.net github.com'
installed 9.9.2 'the GitHub API is blocked: jsDelivr data API'
assert_has "$OUT" 'SHA256 unavailable' 'no checksum without the GitHub API'
echo 'PASS: version from GitHub, then from the jsDelivr data API'

run 'cdn.jsdelivr.net github.com'
installed "$VER" 'only the CDN answers: the version is read off the script it serves'
run 'cdn.jsdelivr.net gh-proxy.com'
installed "$VER" 'the package itself comes from a mirror'
assert_eq "$ASKED" 'api.github.com data.jsdelivr.com cdn.jsdelivr.net github.com ghproxy.net gh-proxy.com' 'the order of asking, and the script is not read to its end'
run 'cdn.jsdelivr.net github.com' 'api.github.com data.jsdelivr.com'
installed "$VER" 'pages of a provider in place of the answers'
echo 'PASS: version from the CDN, the last resort'

run 'github.com'
assert_eq "$RC" 1 'nobody knows the version, exit code'
assert_has "$OUT" 'ERROR: Could not determine the latest version' 'nobody knows the version'
assert_eq "$(cat "$TEST_TMP/installed")" '' 'nothing is installed blindly'
run 'cdn.jsdelivr.net'
assert_eq "$RC" 1 'no package, exit code'
assert_has "$OUT" 'ERROR: Download failed' 'the version is known, the package is not to be had'
assert_eq "$(cat "$TEST_TMP/installed")" '' 'nothing is installed'
assert_eq "$(ls "$ROOT/tmp")" '' 'nothing is left in /tmp'
api 9.9.1 "0000${SHA#????}"; run 'api.github.com github.com'
assert_eq "$RC" 1 'another file than the one released, exit code'
assert_has "$OUT" 'SHA256 mismatch' 'another file than the one released'
assert_eq "$(cat "$TEST_TMP/installed")" '' 'it is not installed'
api 9.9.1-rc1 "$SHA"; run 'api.github.com github.com'
assert_eq "$RC" 1 'a version of another form, exit code'
assert_has "$OUT" 'Invalid version format: 9.9.1-rc1' 'a version of another form'
assert_eq "$(cat "$TEST_TMP/installed")" '' 'it is not installed either'
echo 'PASS: clear errors when it cannot be done'

# The package's prerm removes /opt/amneziawg; the lists must be there again afterwards.
GEO="$ROOT/opt/amneziawg/geo"; mkdir -p "$GEO" "$ROOT/jffs/addons"; echo 1.2.3.0/24 > "$GEO/list"
run 'cdn.jsdelivr.net github.com'
installed "$VER" 'an update with downloaded lists'
assert_eq "$(cat "$GEO/list" 2>/dev/null) $(ls "$ROOT/opt")" "1.2.3.0/24 $(printf 'amneziawg\nbin')" 'the lists are kept, no second copy is left'
echo 'awg_geo_wipe_update 1' > "$ROOT/jffs/addons/custom_settings.txt"
run 'cdn.jsdelivr.net github.com'
installed "$VER" 'the user wants them downloaded anew'
assert_eq "$(ls "$ROOT/opt")" bin 'then they are not kept'
echo 'PASS: geo lists across an update'
