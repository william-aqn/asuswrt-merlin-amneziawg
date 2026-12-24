# Scenarios of blocking-docker.sh, which reads this file: devices with a speed limit in the firmware (QoS ->
# Bandwidth Limiter, 1.5.35). Real iptables, real tc, real speeds; do not start it by itself:
#   sh tests/lab/blocking-docker.sh limiter_ip limiter_be limiter_default limiter_life limiter_race limiter_wan2 limiter_guests limiter_xray limiter_webrtc
# Where a request goes is asked of the server; how fast it goes is measured by the device, 2 seconds each.

# The firmware's part, line by line from qos.c: add_bandwidth_limiter_rules() loads the whole mangle table,
# start_bandwidth_limiter() writes /tmp/qos after that and runs it. $@ = <who>=<number>:<down kbit>:<up kbit>; who is
# an address, a MAC, a range, or the subnet of a guest network (with a slash). Without entries: the limiter is switched
# off, which empties the table and leaves the script where it is.
#   BE=1      the marks of the BE_4916 platform, shifted by five bits
#   PLAIN=1   filters without a mask, as before 3006.102.6 on that platform and in old versions on all of them
#   WAN2=1    the multi-WAN variant (DSL-AX82U): marks with a mask, and only its own rules are exchanged
restart_qos(){
    _lan=192.168.50.1/255.255.255.0; _m="--set-mark"; _mask=0x3f
    [ "${BE:-0}" = 0 ] || _mask=0x7e0
    if [ "${WAN2:-0}" = 0 ]; then iptables -t mangle -F; else
        _was=$(iptables -t mangle -S | sed -n 's/^-A \(P[A-Z]*ROUTING .*-j \(MARK .*\/0x3f\|RETURN\)\)$/-D \1/p')
        { echo '*mangle'; echo "$_was"; echo COMMIT; } > /tmp/mangle_del; iptables-restore --noflush /tmp/mangle_del
    fi
    [ $# -gt 0 ] || { sh /tmp/qos stop 2>/dev/null; return 0; }
    { echo '*mangle'; [ "${WAN2:-0}" = 1 ] || printf '%s\n' ':PREROUTING ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]'
      pair(){ printf '%s\n' "-A $1 -j MARK $_m $2" "-A $1 -j RETURN"; }
      [ "${WAN2:-0}" = 0 ] || pair(){ printf '%s\n' "-A $1 -j MARK $_m $2/$_mask" "-A $1 -j RETURN"; }
      pair "POSTROUTING -s 192.168.50.1 -d $_lan" 9; pair "PREROUTING -s $_lan -d 192.168.50.1" 9
      for _e in "$@"; do
          _w=${_e%%=*}; class "$_e"
          case $_w in
              */*) pair "PREROUTING -s $_w" $_c ;;
              *:*) pair "PREROUTING -m mac --mac-source $_w ! -d $_lan" $_c ;;
              *-*) pair "POSTROUTING ! -s $_lan -m iprange --dst-range $_w" $_c; pair "PREROUTING -m iprange --src-range $_w ! -d $_lan" $_c ;;
              *)   pair "POSTROUTING ! -s $_lan -d $_w" $_c; pair "PREROUTING -s $_w ! -d $_lan" $_c ;;
          esac
      done; echo COMMIT; } > /tmp/mangle_rules
    _to=""; [ "${WAN2:-0}" = 0 ] || _to=--noflush
    iptables-restore $_to /tmp/mangle_rules
    { printf '%s\n' '#!/bin/sh' 'SCH="fq_codel quantum 300 limit 1000 noecn"' 'WAN=wan' 'tc qdisc del dev $WAN root 2>/dev/null' 'tc qdisc del dev br0 root 2>/dev/null' \
          'TQAU="tc qdisc add dev $WAN"' 'TCAU="tc class add dev $WAN"' 'TFAU="tc filter add dev $WAN"' 'TQA="tc qdisc add dev br0"' 'TCA="tc class add dev br0"' 'TFA="tc filter add dev br0"' 'start()' '{'
      printf '\t%s\n' '$TQA root handle 1: htb' '$TCA parent 1: classid 1:1 htb rate 10240000kbit' '$TQAU root handle 2: htb' '$TCAU parent 2: classid 2:1 htb rate 10240000kbit'
      speed(){ printf '\t%s\n' "\$TCA$1 parent $2:1 classid $2:$3 htb rate $4 ceil $5kbit prio $3" "\$TQA$1 parent $2:$3 handle $3: \$SCH"; }
      by_mark(){ printf '\t%s\n' "\$TFA$1 parent $2: prio $3 protocol ip handle $3$([ "${PLAIN:-0}" = 1 ] || echo "/$_mask") fw flowid $2:$3"; }
      for _i in '' U; do speed "$_i" $((1 + ${#_i})) 9 10240000kbit 10240000; by_mark "$_i" $((1 + ${#_i})) 9; done
      for _e in "$@"; do
          _w=${_e%%=*}; class "$_e"
          case $_w in
              */*) speed U 2 $_c 1kbit $_up ;;
              *:*) speed '' 1 $_c ${_down}kbit $_down; _h=$(echo $_w | tr -d :)
                   printf '\t%s\n' "\$TFA parent 1: protocol ip prio $_c u32 match u16 0x0800 0xFFFF at -2 match u32 0x$(echo $_h | cut -c5-12) 0xFFFFFFFF at -12 match u16 0x$(echo $_h | cut -c1-4) 0xFFFF at -14 flowid 1:$_c"
                   speed U 2 $_c ${_up}kbit $_up ;;
              *)   speed '' 1 $_c ${_down}kbit $_down; by_mark '' 1 $_c; speed U 2 $_c ${_up}kbit $_up ;;
          esac
          by_mark U 2 $_c
      done
      printf '%s\n' '}' 'stop()' '{' '	tc qdisc del dev $WAN root 2>/dev/null' '	tc qdisc del dev br0 root 2>/dev/null' '}' '$1'; } > /tmp/qos
    sh /tmp/qos start 2>/dev/null
}
class(){ # <entry> -> _c its class, _down, _up
    _c=${1#*=}; _up=${_c##*:}; _c=${_c%:*}; _down=${_c#*:}; _c=${_c%:*}
    case "${1%%=*}${BE:-0}" in */*0) _c=$((_c + 9)) ;; */*1) _c=$((_c << 5)) ;; *0) _c=$((_c + 30)) ;; *) _c=$(((_c + 16) << 5)) ;; esac
}

limits(){ # what the page does with new entries: restart_qos;restart_firewall
    restart_qos "$@"; router do_firewall_restart fast >/dev/null 2>&1; settle; tunnel_routes
}
# "<way> <down>/<up>" for a listed address (9.0.0.9) and for another one (5.0.0.9), measured against the limits in kbit
speeds(){ # <device> <down> <up>
    for _a in 9.0.0.9 5.0.0.9; do
        printf '%s %s/%s; ' "$(go $1 tcp $_a)" "$(fast $1 down $_a $2)" "$(fast $1 up $_a $3)"
    done
}
fast(){ # <device> <down|up> <address> <limit>. A busy computer measures too little now and then: what is neither the limit nor "free" is measured again.
    for _n in 1 2 3; do _v=$(against "$(ip netns exec $1 $PY rate $2 $3)" $4); case $_v in *kbit) ;; *) break ;; esac; done; echo "$_v"
}
against(){ # <kbit/s> <limit>: the limit in Mbit when it is what holds (a quarter less at most, a tenth more), else the speed
    case "$1" in *[!0-9]*|'') echo "none($1)"; return ;; esac
    if [ $1 -gt 40000 ]; then echo free; elif [ $2 -gt 0 ] && [ $1 -le $(($2 * 11 / 10)) ] && [ $1 -ge $(($2 * 3 / 4)) ]; then echo $(($2 / 1000))M; else echo "$1kbit"; fi
}
all_speeds(){ # <device>:<down>:<up> ... at the same time, each has a class of its own; then a word on each
    for _d in "$@"; do ( IFS=:; set -- $_d; unset IFS; speeds $1 $2 $3 > /tmp/speed.$1 ) & _p="${_p:-} $!"; done; wait $_p; _p=""
}
s(){ cat /tmp/speed.$1; }
mac(){ ip -n $1 link show eth0 | awk '/ether/ { print $2 }'; }
LISTED='awg_geo_custom_ips 9.0.0.0/8
awg_watchdog_hosts 192.0.2.10'

# Devices with policies and limits by their address
limiter_ip(){
    settings <<X
$DEVICES
$LISTED
X
    restart_qos 192.168.50.10=0:8000:4000 192.168.50.11=1:12000:6000 192.168.50.12=2:16000:3000; apply
    all_speeds A:8000:4000 B:12000:6000 C:16000:3000 D:0:0
    is 'Geo: a listed address through the VPN, another one past it with both limits' "$(s A)" 'vpn 8M/free; isp 8M/4M; '
    is 'direct' "$(s B)" 'isp 12M/6M; isp 12M/6M; '
    is 'all traffic' "$(s C)" 'vpn 16M/free; vpn 16M/free; '
    is 'no limit' "$(s D)" 'isp free/free; isp free/free; '
}
limiter_be(){
    BE=1; limiter_ip
    # A guest network with a limit on the fifth to the eighth interface (one for each radio band): a pair for each with the
    # same match, the first one decides. The number of the eighth is 8 << 5 = 0x100, our own mark, and ebtables gives it to
    # the packets before iptables sees them (here: skbedit). They must not go into the tunnel for that.
    PLAIN=1; tc qdisc add dev vG clsact; tc filter add dev vG ingress matchall action skbedit mark 256
    settings <<X
awg_default_policy vpn_geo
$LISTED
X
    restart_qos 192.168.60.0/24=5:0:5000 192.168.60.0/24=6:0:5000 192.168.60.0/24=7:0:5000 192.168.60.0/24=8:0:5000; apply
    all_speeds G:0:5000 C:0:0
    is 'guests whose packets come with our mark' "$(s G) $(jumps)" 'vpn free/free; isp free/5M;  1'
    is '…and somebody without a limit' "$(s C)" 'vpn free/free; isp free/free; '
}

# The default policy is Geo; limits by MAC (A), by a range (C, D, one class), for a direct device (B), for a guest network (G)
limiter_default(){
    settings <<X
awg_default_policy vpn_geo
awg_clients 192.168.50.11,tv,direct,
$LISTED
X
    restart_qos $(mac A)=0:8000:4000 192.168.50.12-192.168.50.13=1:12000:6000 192.168.50.11=2:16000:3000 192.168.60.0/24=1:9999:5000; apply
    all_speeds A:8000:4000 B:16000:3000 C:12000:6000 G:0:5000
    is 'by MAC' "$(s A)" 'vpn 8M/free; isp 8M/4M; '
    is 'a direct device keeps both limits' "$(s B)" 'isp 16M/3M; isp 16M/3M; '
    is 'by a range' "$(s C)" 'vpn 12M/free; isp 12M/6M; '
    is 'a guest network (its download limit stands on its own interface)' "$(s G)" 'vpn free/free; isp free/5M; '
}

# The rest is about who puts what into the table, and when: no speeds.
limiter_home(){
    cp "$(readlink -f "$(which python3)")" /tmp/bin/amneziawg-go; /tmp/bin/amneziawg-go -c 'import time; time.sleep(600)' &
    settings <<X
$DEVICES
$LISTED
X
    apply; tick
}
tick(){ : > /www/user/awg_log.htm; router do_watchdog >/dev/null 2>&1; settle; }
said(){ journal | sed 's/^[-0-9]* [:0-9]* //; s/^\(.\{58\}\).*/\1/' | tr '\n' '|'; }
jumps(){ iptables -t mangle -S PREROUTING | grep -c '^-A PREROUTING .* -j AWG$'; }
theirs(){ iptables -t mangle -S PREROUTING | grep -v 'AWG'; }
# where A goes for a listed address and for another one, B and C for any; the devices whose limit we have to do with
now(){ echo "$(go A tcp 9.0.0.9) $(go A tcp 5.0.0.9) $(go B tcp 9.0.0.9) $(go C tcp 5.0.0.9), $(jumps)"; }

limiter_life(){
    limiter_home
    is 'no limiter' "$(now)" 'vpn isp isp vpn, 0'
    restart_qos 192.168.50.10=0:8000:4000 192.168.50.12=2:16000:3000
    is 'service restart_qos on its own: the table is loaded anew, nobody calls us' "$(now)" 'isp isp isp vpn, 0'
    r=$(theirs); tick; is '…one round of the watchdog, and nothing of the firmware is touched' "$(now) $([ "$r" = "$(theirs)" ] || echo changed)" 'vpn isp isp vpn, 2 '
    tick; is '…and the next one has nothing to do' "$(said)" ''
    limits 192.168.50.10=0:8000:2000 192.168.50.11=1:12000:6000; is 'other entries on the page' "$(now)" 'vpn isp isp vpn, 2'
    limits 192.168.50.10=0:8000:1000 192.168.50.11=1:12000:6000; is 'only another speed' "$(now)" 'vpn isp isp vpn, 2'
    r=$(iptables -t mangle -S); apply; is 'an Apply that changes nothing' "$([ "$r" = "$(iptables -t mangle -S)" ] && now)" 'vpn isp isp vpn, 2'
    j=$(iptables -t mangle -S PREROUTING | grep 'PREROUTING -s 192.168.50.10/32 .* -j AWG$'); iptables -t mangle -D ${j#-A }; iptables -t mangle -A ${j#-A }
    is 'the jump of a device has come to stand behind the limiter' "$(go A tcp 9.0.0.9)" isp
    tick; is '…put right without a rebuild' "$(now) $(said)" 'vpn isp isp vpn, 2 Speed limits of the firmware (QoS -> Bandwidth Limiter): 2|'
    limits; is 'switched off: nothing left over' "$(now)" 'vpn isp isp vpn, 0'
    limits 192.168.50.10=0:8000:4000; is 'on again' "$(now)" 'vpn isp isp vpn, 1'
    r=$(theirs); stop; is 'stopped: nothing of ours in the table, all of the firmware is there' "$(iptables -t mangle -S | grep -c AWG) $([ "$r" = "$(theirs)" ] && echo same) $(go A tcp 9.0.0.9)" '0 same isp'
    apply; is 'and started again' "$(now)" 'vpn isp isp vpn, 1'
    ip route add blackhole default table 300 metric 1000; ip link del awg0
    is 'the tunnel has died, and the kill-switch is on' "$(go A tcp 9.0.0.9 | cut -d' ' -f1) $(go A tcp 5.0.0.9)" 'none isp'
}

# Multi-WAN (DSL-AX82U): only the limiter's own rules are exchanged. Ours survive, its come behind them and overwrite the mark.
limiter_wan2(){
    limiter_home; WAN2=1
    restart_qos 192.168.50.10=0:8000:4000; is 'the rules come behind our jump' "$(iptables -t mangle -S PREROUTING | sed -n '2p') $(go A tcp 9.0.0.9)" '-A PREROUTING -j AWG isp'
    tick; is '…one round of the watchdog' "$(now)" 'vpn isp isp vpn, 1'
    speeds A 8000 4000 > /tmp/speed.A; is '…and the limits hold as they should' "$(s A)" 'vpn 8M/free; isp 8M/4M; '
    restart_qos 192.168.50.11=1:12000:6000; tick; is 'other entries' "$(now)" 'vpn isp isp vpn, 1'
    restart_qos; is 'switched off: our jump stays behind and does no harm' "$(now)" 'vpn isp isp vpn, 1'
    tick; is '…until the next round' "$(now)" 'vpn isp isp vpn, 0'
}

# A guest network that lives in the home network itself: the limiter's selector is then the whole home network.
limiter_guests(){
    limiter_home; limits 192.168.50.0/24=1:9999:5000
    is 'everybody goes where the policy says' "$(now)" 'vpn isp isp vpn, 1'
    all_speeds A:0:5000 C:0:5000
    is 'past the VPN the firmware holds everybody to the limit of the guests, in the VPN nobody is' "$(s A)" 'vpn free/free; isp free/5M; '
    is '…nor is "all traffic", whose packets come into the tunnel with the mark of the guests' "$(s C)" 'vpn free/free; vpn free/free; '
}

# Somebody else is at the table in the very moment in which our rules go in. The program is called by its full path.
limiter_race(){
    limiter_home; real=/usr/sbin/iptables-legacy-restore
    # The next call of iptables-restore that brings a jump of ours is the moment; $1 = what happens right before it.
    hit(){ rm -f /tmp/hit /usr/sbin/iptables-restore; printf '%s\n' '#!/bin/sh' 'cat > /tmp/in' "if grep -q -- '-j AWG\$' /tmp/in; then rm /usr/sbin/iptables-restore; ln -s $real /usr/sbin/iptables-restore; echo > /tmp/hit; $1; fi" "exec $real \"\$@\" < /tmp/in" > /usr/sbin/iptables-restore; chmod +x /usr/sbin/iptables-restore; }
    was_hit(){ [ -f /tmp/hit ] || echo 'NOT HIT, '; }
    A=192.168.50.10=0:8000:4000; C=192.168.50.12=2:16000:3000
    restart_qos $A $C; cp /tmp/mangle_rules /tmp/other_rules; restart_qos $A
    hit "$real /tmp/other_rules"; tick
    is 'the firmware loads the limiter anew: our rules do not go in, for their chain is gone' "$(was_hit)$(now)" 'isp isp isp vpn, 0'
    tick; is '…and the next round puts everything up' "$(now)" 'vpn isp isp vpn, 2'
    restart_qos $A; hit 'iptables -t mangle -I PREROUTING 1 -i lo -j ACCEPT'; apply      # (not a round of the watchdog: that looks twice)
    is 'somebody puts a rule on top, all places are one further down: put right at once' "$(was_hit)$(now) $(theirs | grep -c '^-A')" 'vpn isp isp vpn, 1 5'
    restart_qos $A; hit 'flock /run/xtables.lock sleep 2 >/dev/null 2>&1 & usleep 200000'; apply
    is 'somebody holds the lock for two seconds' "$(was_hit)$(now)" 'vpn isp isp vpn, 1'
    restart_qos $A; rm /usr/sbin/iptables-restore; printf '%s\n' '#!/bin/sh' 'echo try >> /tmp/tries; echo "Resource temporarily unavailable." >&2; exit 4' > /usr/sbin/iptables-restore; chmod +x /usr/sbin/iptables-restore; tick
    is 'the table cannot be changed at all: said once, and why' "$(now) $(journal | grep -c 'WARNING: devices with a speed limit.*(Resource temporarily unavailable')" 'isp isp isp vpn, 0 1'
    rm /usr/sbin/iptables-restore; ln -s $real /usr/sbin/iptables-restore
    tick; is '…the next round makes up for it' "$(now)" 'vpn isp isp vpn, 1'
}

# Next to a transparent proxy that takes everything, wired like XRAYUI: behind the limiter, so a device with a limit
# never comes to it, whatever we do. What is on the lists goes through the VPN, by our rules at the very top.
limiter_xray(){
    limiter_home
    cp "$(readlink -f "$(which python3)")" /tmp/bin/xray; /tmp/bin/xray /src/tests/lab/blocking-docker.py tproxy & usleep 400000
    ip rule add fwmark 0x10000/0x10000 lookup 77 prio 19; ip route add local default dev lo table 77
    proxy(){ iptables -t mangle -N XRAYUI; iptables -t mangle -A XRAYUI -d 192.168.0.0/16 -j RETURN; iptables -t mangle -A XRAYUI -m addrtype --dst-type LOCAL -j RETURN
        iptables -t mangle -A XRAYUI -p tcp -j TPROXY --on-port 12345 --tproxy-mark 0x10000/0x10000; iptables -t mangle -A PREROUTING -i br0 -j XRAYUI; }
    proxy; apply; is 'no limiter' "$(now)" 'vpn xray xray vpn, 0'
    restart_qos 192.168.50.10=0:8000:4000 192.168.50.11=1:12000:6000; proxy; tick
    is 'two devices with a limit' "$(now)" 'vpn isp isp vpn, 2'
    is 'one without: as before' "$(go D tcp 5.0.0.9)" xray
}

# The WebRTC protection lives in our chain too, so it had no hold on a device with a limit either (and the page said it was
# in effect). A question to a STUN server that is on no list, and other UDP to the same host.
limiter_webrtc(){
    ask(){ for h in A B; do echo "$(go $h stun 5.0.0.9 | cut -d' ' -f1) $(go $h udp 5.0.0.9)"; done | tr '\n' ' '; cut -d' ' -f1 /tmp/.awg_webrtc; }
    for m in vpn block; do
        settings <<X
$DEVICES
$LISTED
awg_webrtc $m
X
        restart_qos 192.168.50.10=0:8000:4000 192.168.50.11=1:12000:6000; apply
        case $m in vpn) r=vpn ;; *) r=none ;; esac
        is "awg_webrtc=$m" "$(ask)" "$r isp isp isp $m"
    done
}
