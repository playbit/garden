#!/usr/bin/env python3
"""One end of a disposable Mac-to-Mac reachability test. Trusted cable only."""

import argparse
import ipaddress
import os
from pathlib import Path
import select
import socket
import subprocess
import time

PORT = Path('_build/garden.peer.sock')


def connect(args):
    # Darwin netinet/in.h IP_BOUND_IF. Keep fixture traffic on the named link.
    index = socket.if_nametoindex(args.interface)
    local, remote = args.local, args.remote
    if args.interface == 'lo0':
        if not (local.is_loopback and remote.is_loopback):
            raise ValueError('lo0 needs loopback addresses')
    elif not (local.is_link_local and remote.is_link_local and local != remote):
        raise ValueError('use distinct link-local IPv4 addresses on an isolated cable')
    address = (str(remote), args.port)
    sock = socket.socket()
    sock.settimeout(30)
    sock.setsockopt(socket.IPPROTO_IP, 25, index)
    if args.role == 'pong':
        with sock as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind((str(local), args.port))
            listener.listen(1)
            print('listening', listener.getsockname(), flush=True)
            sock, peer = listener.accept()
            if peer[0] != str(remote):
                sock.close()
                raise ValueError('unexpected peer')
    else:
        sock.bind((str(local), 0))
        sock.connect(address)
    sock.setsockopt(socket.IPPROTO_IP, 25, index)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    sock.settimeout(5)
    print(args.interface, sock.getsockname(), sock.getpeername(), flush=True)
    return sock


def sample(pid):
    # Darwin ps time is cumulative minutes:seconds.hundredths, RSS is KiB.
    rows = subprocess.check_output(
        ['ps', '-o', 'time=,rss=', '-p', f'{pid},{os.getpid()}'], text=True)
    if len(rows.splitlines()) != 2:
        raise RuntimeError('missing process sample')
    rss = cpu = 0
    for row in rows.splitlines():
        duration, size = row.split()
        minutes, seconds = duration.split(':')
        cpu += int(minutes) * 60 + float(seconds)
        rss += int(size)
    return cpu, rss


def run(vm, guest, wire, role):
    deadline = time.monotonic() + 60
    while True:
        if vm.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError('no peer port')
        try:
            guest.connect(str(PORT))
            break
        except (FileNotFoundError, ConnectionRefusedError):
            time.sleep(.02)
    guest.settimeout(15)
    if guest.recv(1) != b'R':
        raise RuntimeError('missing guest ready byte')
    time.sleep(1)
    before, rss = sample(vm.pid)
    time.sleep(8)
    after, rss_end = sample(vm.pid)
    print(f'before link 8s, runner + helper CPU {after - before:.2f}s, '
          f'RSS {rss}/{rss_end} KiB', flush=True)
    guest.sendall(bytes([1 if role == 'ping' else 2]))
    sent = received = 0
    report = b''
    start = end = None
    peers = {guest: wire, wire: guest}
    while True:
        now = time.monotonic()
        if now >= deadline:
            raise TimeoutError('fixture timed out')
        if start and now >= start:
            before, rss = sample(vm.pid)
            baseline = sent, received
            start, end = None, now + 8
        if end and now >= end:
            after, rss_end = sample(vm.pid)
            print(f'idle {8 + now - end:.3f}s, runner + helper CPU {after - before:.2f}s, '
                  f'RSS {rss}/{rss_end} KiB, sent {sent - baseline[0]}, '
                  f'received {received - baseline[1]} bytes', flush=True)
            end = None
        ready, _, _ = select.select([vm.stdout, *peers], [], [], (start or end or deadline) - now)
        for source in ready:
            if source is vm.stdout:
                data = os.read(vm.stdout.fileno(), 4096)
                if not data:
                    if (vm.wait(timeout=5) or b'direct: ok' not in report or start or end
                            or b'direct: idle' not in report or b'cell 0: exit 0:' not in report):
                        raise RuntimeError('incomplete guest test')
                    return
                print(data.decode(errors='replace'), end='', flush=True)
                waiting = b'direct: idle' not in report
                report += data
                if waiting and b'direct: idle' in report:
                    start = time.monotonic() + 1
            elif source in peers:
                data = source.recv(65536)
                if not data:
                    peers.clear()
                    continue
                peers[source].sendall(data)
                if source is guest:
                    sent += len(data)
                else:
                    received += len(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('role', choices=['ping', 'pong'])
    parser.add_argument('interface')
    parser.add_argument('local', type=ipaddress.IPv4Address)
    parser.add_argument('remote', type=ipaddress.IPv4Address)
    parser.add_argument('port', type=int)
    args = parser.parse_args()
    if PORT.exists():
        parser.error('use a private staging directory with no existing peer socket')
    with connect(args) as wire, socket.socket(socket.AF_UNIX) as guest:
        with subprocess.Popen(['./run.sh', 'incognito=1', 'timeout=60', 'peer=0',
                               '_build/tests/direct_link.g.bin'], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as vm:
            try:
                run(vm, guest, wire, args.role)
            finally:
                if vm.poll() is None:
                    vm.kill()
                    vm.wait()
                if PORT.is_socket():
                    PORT.unlink()


if __name__ == '__main__':
    main()
