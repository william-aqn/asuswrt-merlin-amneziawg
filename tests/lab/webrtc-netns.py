#!/usr/bin/env python3
"""Traffic for the WebRTC-protection lab (webrtc-netns.sh): which address does each packet come from?

  webrtc-netns.py server <ready file> <udp|tcp:address:port> ...
        Answers forever. A STUN Binding Request gets a Binding Response with the address it came
        from; any other datagram, and every TCP connection, gets that address back as text.
        Only SILENT stays unanswered.
  webrtc-netns.py client <scenario> ...
        Prints one "<name> <result>" line per check. A result is the name of the address the
        server saw (see NAMES), "none" for no answer.
  webrtc-netns.py flow <ready file> <go file>
        One long-lived flow across a change of the router's rules: opens it, waits for the go
        file, goes on using it.
"""
import os
import select
import socket
import struct
import sys
import time

COOKIE = 0x2112A442
SILENT = b"\x80no answer, please"
NAMES = {
    "203.0.113.2": "isp",         # the router's WAN address
    "198.51.100.7": "vpn",        # the VPN server's address
}
WAIT = 0.4


def name(ip):
    if ip is None:
        return "none"
    if ip.startswith(("192.168.50.", "2001:db8:50:", "2001:db8:8:")):
        return "own"              # the device's own address: routed, not translated
    return NAMES.get(ip, ip)


# --- STUN -----------------------------------------------------------------------------------------
SOFTWARE, USERNAME = 0x8022, 0x0006


def request(text=None, kind=SOFTWARE):
    """A Binding Request. text = its first attribute, by default a signature (b"" = an empty one)."""
    attrs = b""
    if text is not None:
        attrs = struct.pack("!HH", kind, len(text)) + text + b"\0" * (-len(text) % 4)
    return struct.pack("!HHI", 0x0001, len(attrs), COOKIE) + os.urandom(12) + attrs


def is_request(d):
    return len(d) >= 20 and d[:2] == b"\0\x01" and struct.unpack("!I", d[4:8])[0] == COOKIE


def response(d, ip):
    text = ip.encode()            # MAPPED-ADDRESS as text: the lab has no use for the XOR encoding
    attr = struct.pack("!HH", 0x0001, len(text)) + text
    return struct.pack("!HHI", 0x0101, len(attr), COOKIE) + d[8:20] + attr


def seen(d):
    if d is None:
        return None
    if d[:2] == b"\x01\x01":
        n = struct.unpack("!H", d[22:24])[0]
        return d[24:24 + n].decode()
    return d.decode()


# --- server ---------------------------------------------------------------------------------------
def family(ip):
    return socket.AF_INET6 if ":" in ip else socket.AF_INET


def server(ready, specs):
    socks = []
    for spec in specs:
        kind, rest = spec.split(":", 1)
        ip, port = rest.rsplit(":", 1)
        s = socket.socket(family(ip), socket.SOCK_DGRAM if kind == "udp" else socket.SOCK_STREAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((ip, int(port)))
        if kind == "tcp":
            s.listen(8)
        socks.append(s)
    open(ready, "w").close()
    while True:
        for s in select.select(socks, [], [])[0]:
            if s.type == socket.SOCK_STREAM:
                c, a = s.accept()
                c.sendall(a[0].encode())
                c.close()
            else:
                d, a = s.recvfrom(4096)
                if d != SILENT:
                    s.sendto(response(d, a[0]) if is_request(d) else a[0].encode(), a)


# --- client ---------------------------------------------------------------------------------------
def sock(src):
    s = socket.socket(family(src), socket.SOCK_DGRAM)
    s.bind((src, 0))
    return s


def ask(s, data, to, wait=WAIT):
    """Send, return the answer. One from another address is not an answer."""
    try:
        s.sendto(data, to)
    except OSError:
        return None
    end = time.time() + wait
    while time.time() < end:
        s.settimeout(max(0.01, end - time.time()))
        try:
            d, a = s.recvfrom(4096)
        except OSError:
            return None
        if a[:2] == to:
            return d
    return None


def stun(src, to, text=None, kind=SOFTWARE):
    return name(seen(ask(sock(src), request(text, kind), to)))


def call(src, to):
    """STUN opens the flow, media follow it."""
    s = sock(src)
    first = name(seen(ask(s, request(), to)))
    return uniq([first] + [name(seen(ask(s, channel_data(), to))) for i in range(3) if first != "none"])


def data(src, to, count=4):
    s = sock(src)
    return uniq([name(seen(ask(s, b"\x40data-%d" % i, to))) for i in range(count)])


def uniq(results):
    """"vpn" for all the same, "isp,none" otherwise."""
    return ",".join(sorted(set(results)))


def tcp(src, to):
    s = socket.socket(family(src), socket.SOCK_STREAM)
    s.settimeout(1.0)
    try:
        s.bind((src, 0))
        s.connect(to)
        return name(s.recv(100).decode())
    except OSError:
        return "none"
    finally:
        s.close()


def channel_data():
    """A TURN ChannelData frame: media relayed over the flow, no cookie at offset 4."""
    return struct.pack("!HH", 0x4000, 40) + os.urandom(40)


def warm_up():
    """Neighbour tables, conntrack, a busy machine: no verdicts before everybody has answered once."""
    waiting = [("192.168.50.10", ("192.0.2.20", 5000)), ("192.168.50.11", ("192.0.2.10", 5000)),
               ("192.168.50.10", ("192.0.2.80", 5000)), ("2001:db8:50::10", ("2001:db8:2::10", 443))]
    end = time.time() + 15
    while waiting and time.time() < end:
        waiting = [(src, to) for src, to in waiting if ask(sock(src), b"\x40warm-up", to) is None]
    if waiting:
        print("warm-up", "no-answer-from-%s" % ",".join(to[0] for _, to in waiting))


def scenario_main():
    me = "192.168.50.10"
    warm_up()
    for port in (3478, 19302, 443, 40000):
        print("stun-%d" % port, stun(me, ("192.0.2.10", port)))
    print("plain-udp", data(me, ("192.0.2.20", 443)))
    # A relayed call: STUN opens the flow, then ChannelData, with STUN again in between.
    s, to, r = sock(me), ("192.0.2.10", 3478), []
    first = name(seen(ask(s, request(), to)))
    if first != "none":
        for i in range(6):
            r.append(name(seen(ask(s, channel_data() if i % 3 else request(), to))))
    print("relayed-call", uniq([first] + r))
    # One socket, several remotes: a flow that did not open with STUN keeps its path even when
    # STUN is sent over it later, whatever the other flows of the same socket do.
    s, peer = sock(me), ("192.0.2.20", 5000)
    r = [name(seen(ask(s, b"\x80data-first", peer)))]
    other = name(seen(ask(s, request(), ("192.0.2.10", 3478))))
    r += [name(seen(ask(s, request(), peer))) for i in range(2)]
    r += [name(seen(ask(s, b"\x80data-again", peer))) for i in range(2)]
    print("flow-opened-by-data", uniq(r))
    print("other-flow-of-that-socket", other)
    # The same while nobody has answered yet: conntrack still calls such a flow NEW.
    s = sock(me)
    ask(s, SILENT, peer, 0.1)
    print("flow-opened-by-unanswered-data", uniq([name(seen(ask(s, request(), peer))) for i in range(3)]))
    print("listed-stun", stun(me, ("192.0.2.80", 3478)))
    print("listed-data", data(me, ("192.0.2.80", 5000)))
    print("excepted-stun", stun(me, ("192.0.2.90", 3478)))
    print("second-lan-stun", stun(me, ("192.168.60.10", 3478)))
    print("cgnat-stun", stun(me, ("100.64.0.9", 3478)))
    print("tailscale-stun", stun(me, ("192.0.2.10", 3478), b"tailnode"))
    print("syncthing-stun", stun(me, ("192.0.2.10", 3478), b""))
    print("other-software-stun", stun(me, ("192.0.2.10", 3478), b"tailgate"))
    # A check between two browsers begins with a user name, and the web page chooses it.
    print("tailnode-username-stun", stun(me, ("192.0.2.10", 3478), b"tailnode", USERNAME))
    print("tailnode-prefix-username-stun", stun(me, ("192.0.2.10", 3478), b"tailnode:c3D4", USERNAME))
    print("tcp-3478", tcp(me, ("192.0.2.10", 3478)))
    print("tcp-5349", tcp(me, ("192.0.2.10", 5349)))
    print("tcp-443", tcp(me, ("192.0.2.10", 443)))
    print("direct-device-stun", stun("192.168.50.11", ("192.0.2.10", 3478)))
    print("vpn-all-device-stun", stun("192.168.50.12", ("192.0.2.10", 3478)))
    print("unlisted-device-stun", stun("192.168.50.13", ("192.0.2.10", 3478)))
    me6 = "2001:db8:50::10"
    print("v6-stun", stun(me6, ("2001:db8:2::10", 3478)))
    print("v6-stun-443", stun(me6, ("2001:db8:2::10", 443)))
    print("v6-tcp-3478", tcp(me6, ("2001:db8:2::10", 3478)))
    print("v6-plain-udp", data(me6, ("2001:db8:2::10", 443)))
    print("v6-tcp-443", tcp(me6, ("2001:db8:2::10", 443)))
    print("v6-tailscale-stun", stun(me6, ("2001:db8:2::10", 3478), b"tailnode"))
    print("v6-syncthing-stun", stun(me6, ("2001:db8:2::10", 3478), b""))
    print("v6-tailnode-username-stun", stun(me6, ("2001:db8:2::10", 3478), b"tailnode", USERNAME))
    print("v6-second-lan-stun", stun(me6, ("2001:db8:60::10", 3478)))


def scenario_guest():
    """A device of another LAN segment. The tunnel's routing table knows no way back to it, so its
    call survives only while the ANSWERS are left unmarked (they match --ctrepldst as well)."""
    end = time.time() + 15
    while time.time() < end and ask(sock("192.168.60.10"), b"\x40warm-up", ("192.0.2.20", 5000)) is None:
        pass
    print("guest-network-call", call("192.168.60.10", ("192.0.2.10", 3478)))


def scenario_vpn_client():
    """A client of a VPN server on the router: it does not come in through a LAN bridge."""
    me, to = "2001:db8:8::10", ("2001:db8:2::10", 443)
    end = time.time() + 15
    while time.time() < end and ask(sock(me), b"\x40warm-up", to) is None:
        pass
    print("v6-vpn-client-stun", stun(me, to))
    print("v6-vpn-client-udp", data(me, to))


def scenario_one(what):
    """One check of the Geo device, for the part next to Xray."""
    print({"call": lambda: call("192.168.50.10", ("192.0.2.10", 3478)),
           "udp": lambda: data("192.168.50.10", ("192.0.2.20", 443), 1),
           "v6-stun": lambda: stun("2001:db8:50::10", ("2001:db8:2::10", 3478)),
           "v6-udp": lambda: data("2001:db8:50::10", ("2001:db8:2::10", 443), 1)}[what]())


def scenario_inbound():
    """What a client on the Internet gets from a STUN server in the LAN behind a port forward."""
    s = sock("203.0.113.1")
    r = [seen(ask(s, request(), ("203.0.113.2", 3479))) for i in range(3)]
    print("forwarded-stun-server", "answers" if all(r) else "silent")


def flow(ready, go):
    s, to = sock("192.168.50.10"), ("192.0.2.10", 3478)
    before = name(seen(ask(s, request(), to)))
    ask(s, channel_data(), to)
    open(ready, "w").close()
    for _ in range(200):
        if os.path.exists(go):
            break
        time.sleep(0.05)
    r = [name(seen(ask(s, request() if i % 3 == 2 else channel_data(), to))) for i in range(9)]
    print("%s -> %s (last three: %s)" % (before, uniq(r), uniq(r[-3:])))


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "server":
        server(sys.argv[2], sys.argv[3:])
    elif cmd == "client":
        {"main": scenario_main, "guest": scenario_guest, "inbound": scenario_inbound,
         "vpn-client": scenario_vpn_client, "one": scenario_one}[sys.argv[2]](*sys.argv[3:])
    elif cmd == "flow":
        flow(sys.argv[2], sys.argv[3])
