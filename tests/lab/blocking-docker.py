#!/usr/bin/env python3
"""Helpers of blocking-docker.sh.

  serve               the Internet: answers on any address and says who asked
  try KIND IP PORT    one client's request -> isp | vpn | xray | none REASON fast|slow
  tproxy              a transparent proxy that takes everything, in place of Xray
"""
import socket
import struct
import sys
import threading
import time

IP_PKTINFO, IP_TRANSPARENT, IP_RECVORIGDSTADDR = 8, 19, 20
WHO = {"203.0.113.2": "isp", "10.8.0.2": "vpn"}


def each_connection(sock, answer):
    sock.listen(128)
    while True:
        c, peer = sock.accept()
        try:
            c.sendall(answer(c, peer))
        except OSError:
            pass
        c.close()


def serve():
    def tcp(port):
        s = socket.socket()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("0.0.0.0", port))
        each_connection(s, lambda c, peer: peer[0].encode())

    def udp(port):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_IP, IP_PKTINFO, 1)
        s.bind(("0.0.0.0", port))
        while True:
            _, anc, _, peer = s.recvmsg(2048, 256)
            to = next((d[8:12] for lvl, typ, d in anc if (lvl, typ) == (socket.SOL_IP, IP_PKTINFO)), b"\0" * 4)
            try:        # from the address that was asked
                s.sendmsg([peer[0].encode()], [(socket.SOL_IP, IP_PKTINFO, struct.pack("=I4s4s", 0, to, b"\0" * 4))], 0, peer)
            except OSError:
                pass

    for port in (80, 443):
        threading.Thread(target=tcp, args=(port,)).start()
    threading.Thread(target=udp, args=(443,)).start()


def attempt(kind, ip, port, wait=1.2):
    start = time.time()
    try:
        if kind == "tcp":
            s = socket.create_connection((ip, port), wait)
        else:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.settimeout(wait)
            s.connect((ip, port))
            s.send(b"x")
        s.settimeout(wait)
        who = s.recv(100).decode()
        print(WHO.get(who, who))
    except OSError as e:
        reason = "refused" if isinstance(e, ConnectionRefusedError) else "timeout" if isinstance(e, TimeoutError) else type(e).__name__
        print("none", reason, "fast" if time.time() - start < 0.4 else "slow")


def tproxy():
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.setsockopt(socket.SOL_IP, IP_TRANSPARENT, 1)
    s.bind(("0.0.0.0", 12345))
    each_connection(s, lambda c, peer: b"xray")


if __name__ == "__main__":
    if sys.argv[1] == "try":
        attempt(sys.argv[2], sys.argv[3], int(sys.argv[4]))
    else:
        {"serve": serve, "tproxy": tproxy}[sys.argv[1]]()
