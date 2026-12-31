#!/usr/bin/env python3
"""An ssh ProxyCommand that puts a host MS milliseconds further away.

  ssh -o "ProxyCommand=python3 tests/suite-delay.py %h %p MS" HOST
"""
import os, queue, socket, sys, threading, time
host, port, ms = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
s = socket.create_connection((host, port)); s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
def pump(read, write, end):
    q = queue.Queue(maxsize=4096)
    def out():
        while True:
            at, data = q.get()
            time.sleep(max(0, at - time.monotonic()))
            if not data: return end()
            write(data)
    t = threading.Thread(target=out, daemon=True); t.start()
    while True:
        data = read()
        q.put((time.monotonic() + ms / 2000, data))
        if not data: break
    t.join()
def put(data):
    while data: data = data[os.write(1, data):]
def shut():
    try: s.shutdown(socket.SHUT_WR)
    except OSError: pass
threading.Thread(target=pump, args=(lambda: os.read(0, 65536), s.sendall, shut), daemon=True).start()
pump(lambda: s.recv(65536), put, lambda: None)
