#!/usr/bin/env python3
"""Carry Garden's signed invitation, receipt and device challenge between two operators."""
import argparse
import hashlib
import os
from pathlib import Path
import select
import socket
import time


# Per-epoch encrypted policy, addressed key and roster, plus the signed groups.
ROSTER_LIMIT = 16 + 16 * 3280 + 44 + 32
EPOCH_FRAME_LIMIT = 44 + 32 + 8 + 7053 + 1169 + ROSTER_LIMIT
DIRECTORY_FRAME_LIMIT = 44 + 32 + 16 * (48 + 2256 + 168)
INVENTORY_FRAME_LIMIT = 44 + 16 + 3309 + 4 + 64 * 36
KEY_PACKAGE_LIMIT = 1181 + 4 + INVENTORY_FRAME_LIMIT + 17 * (8 + DIRECTORY_FRAME_LIMIT + EPOCH_FRAME_LIMIT) + 64 * (4 + 71073)
# GRDNROT1 header, prior-key box with the close and addressed wraps, successor roster box.
ROTATION_LIMIT = 12 + (60 + 100 + 32 + 3280 + 48 + 2256 + 168 + 7053 + 15 * (32 + 1169)) + (16 + 16 * 3280 + 44 + 32)


ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def identifier(text, width):
    alphabet = ALPHABET
    if not width <= len(text) <= (width * 11 + 7) // 8 or any(c not in alphabet for c in text):
        raise ValueError(f"expected a {width}-byte base58 identifier")
    n = 0
    for c in text:
        n = n * 58 + alphabet.index(c)
    raw = bytes(len(text) - len(text.lstrip('1'))) + n.to_bytes((n.bit_length() + 7) // 8, 'big')
    if len(raw) != width or not any(raw):
        raise ValueError("invalid Garden identifier")
    return raw


def account(text):
    return identifier(text, 16)


def base58(raw):
    n = int.from_bytes(raw, 'big')
    digits = ''
    while n:
        n, digit = divmod(n, 58)
        digits = ALPHABET[digit] + digits
    return '1' * (len(raw) - len(raw.lstrip(bytes(1)))) + digits


def file(path, size):
    with Path(path).open('rb') as f:
        body = f.read(size + 1)
    if len(body) != size:
        raise ValueError(f"{path} must be exactly {size} bytes")
    return body


def exchange(path, body, size, timeout=60, limit=KEY_PACKAGE_LIMIT):
    if timeout <= 0:
        raise ValueError("timeout must be positive")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as port:
        port.settimeout(timeout)
        port.connect(path)
        tag = os.urandom(16)
        # An install can exceed the bridge buffers. The guest can refuse as
        # soon as it sees the account or packet and then stops reading.
        request = memoryview(b'GRDNCMD1' + tag + body)
        port.setblocking(False)
        deadline = time.monotonic() + timeout
        pending = bytearray()
        skipped = 0
        while tag not in pending:
            # A replacement bridge can still hold an earlier, partial reply.
            drop = max(0, len(pending) - len(tag) + 1)
            skipped += drop
            if skipped > KEY_PACKAGE_LIMIT + 65536:
                raise RuntimeError("filesystem reply tag missing")
            del pending[:drop]
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("filesystem invitation reply timed out")
            reading, writing, _ = select.select([port], [port] if request else [], [], remaining)
            if reading:
                chunk = port.recv(4096)
                if not chunk:
                    raise RuntimeError("filesystem closed the invitation exchange")
                pending.extend(chunk)
            if writing and tag not in pending:
                try:
                    sent = port.send(request[:65536])
                    request = request[sent:]
                except BrokenPipeError:
                    # A peer can close its read side after sending its refusal.
                    request = request[:0]
        del pending[:pending.index(tag) + len(tag)]

        def take(n):
            while len(pending) < n:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise RuntimeError("filesystem invitation reply timed out")
                port.settimeout(remaining)
                part = port.recv(4096)
                if not part:
                    raise RuntimeError("filesystem closed the invitation exchange")
                pending.extend(part)
            part = bytes(pending[:n])
            del pending[:n]
            return part

        def status():
            code = take(1)[0]
            if code == 1:
                raise RuntimeError("filesystem refused the invitation exchange")
            if code != 0:
                raise RuntimeError("invalid filesystem response")

        status()
        if size is not None:
            return take(size)
        size = int.from_bytes(take(4), 'little')
        if not 1 <= size <= limit:
            raise RuntimeError("invalid key package length")
        package = bytearray()
        while len(package) < size:
            if take(16) != tag:
                raise RuntimeError("unexpected filesystem delivery tag")
            status()
            n = int.from_bytes(take(2), 'little')
            if not 1 <= n <= min(3000, size - len(package)):
                raise RuntimeError("invalid delivery chunk length")
            package.extend(take(n))
        return package


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    steps = parser.add_subparsers(dest="step", required=True)
    for name, inputs in [('offer', ['recipient']), ('replace-offer', ['recipient', 'lost']), ('join', ['owner', 'packet', 'receipt']),
                         ('challenge', ['receipt', 'device']), ('answer', ['challenge']),
                         ('finish', ['answer']), ('publish', ['answer']), ('deliver', ['recipient']),
                         ('install', ['owner', 'packet', 'receipt', 'package']),
                         ('remove', ['recipient', 'previous']), ('notify', ['recipient', 'previous']), ('advance', ['owner', 'previous', 'notice'])]:
        command = steps.add_parser(name)
        command.add_argument('socket')
        if name == 'deliver':
            command.add_argument('--timeout', type=int, default=600, metavar='SECONDS',
                                 help='time allowed for encrypted uploads and package delivery (default 600)')
        for arg in inputs:
            command.add_argument(arg)
        if name not in ('finish', 'publish', 'install', 'advance'):
            command.add_argument('output', type=Path)
    device = steps.add_parser('device-id', help='identify the device in a saved enrollment')
    device.add_argument('packet')
    device.add_argument('enrollment')
    join = steps.add_parser('join-option')
    join.add_argument('owner')
    join.add_argument('packet')
    join.add_argument('--install', action='store_true', help='install addressed keys on the joined device')
    a = parser.parse_args()
    if a.step == 'device-id':
        packet = file(a.packet, 2256)
        entry = file(a.enrollment, 3280)
        if packet[:8] != b'GRDNINV1' or entry[:16] != packet[2112:2128]:
            raise ValueError("enrollment and invitation have different recipients")
        writer = hashlib.sha256(entry[16:1968]).digest()
        recipient = hashlib.sha256(entry[1968:3184]).digest()
        device = b'garden.fs.device.v1' + packet[8:24] + entry[:16] + writer + recipient
        print(base58(hashlib.sha256(device).digest()))
        return
    if a.step == 'join-option':
        packet = file(a.packet, 2256)
        if packet[24:40] != account(a.owner):
            raise ValueError("invitation belongs to a different owner")
        action = "install" if a.install else "join"
        print(f"fsconsent={action}.{a.owner}.{base58(hashlib.sha256(packet).digest())}")
        return
    if a.step == 'offer':
        body, size = account(a.recipient), 2256
    elif a.step == 'replace-offer':
        body, size = account(a.recipient) + identifier(a.lost, 32), 2256
    elif a.step == 'join':
        body, size = account(a.owner) + file(a.packet, 2256) + file(a.receipt, 168), 3280
    elif a.step == 'challenge':
        body, size = file(a.receipt, 168) + file(a.device, 3280), 1169
    elif a.step == 'answer':
        body, size = file(a.challenge, 1169), 3373
    elif a.step == 'deliver':
        body, size = account(a.recipient), None
    elif a.step in ('remove', 'notify'):
        action = b'GRDNREM1' if a.step == 'remove' else b'GRDNNOT1'
        body = account(a.recipient) + action + identifier(a.previous, 32)
        size = None
    elif a.step == 'advance':
        with Path(a.notice).open('rb') as source:
            notice = source.read(ROTATION_LIMIT + 1)
        if not 12 <= len(notice) <= ROTATION_LIMIT or notice[:8] not in (b'GRDNROT1', b'GRDNREP1'):
            raise ValueError("invalid encrypted removal notice size")
        body = account(a.owner) + b'GRDNADV1' + identifier(a.previous, 32)
        head = exchange(a.socket, body + len(notice).to_bytes(4, 'little') + notice, 32)
        print(f"Accepted successor policy {base58(head)}")
        return
    elif a.step == 'install':
        with Path(a.package).open('rb') as source:
            package = source.read(KEY_PACKAGE_LIMIT + 1)
        if not 1 <= len(package) <= KEY_PACKAGE_LIMIT:
            raise ValueError("invalid key package size")
        body = (account(a.owner) + file(a.packet, 2256) + file(a.receipt, 168)
                + len(package).to_bytes(4, 'little') + package)
        if exchange(a.socket, body, 8) != b'GRDNKEYS':
            raise RuntimeError("reader key installation failed")
        print("Installed addressed epoch wraps and the signed namespace history")
        return
    elif a.step == 'publish':
        head = exchange(a.socket, b'\x01' + file(a.answer, 3373), 32)
        print(f"Published membership policy {base58(head)}")
        return
    else:
        if exchange(a.socket, b'\x00' + file(a.answer, 3373), 8) != b'GRDNPRF1':
            raise RuntimeError("owner refused the device proof")
        print("Owner verified the invited device")
        return
    fd = os.open(a.output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, 'wb') as out:
            limit = ROTATION_LIMIT if a.step in ('remove', 'notify') else KEY_PACKAGE_LIMIT
            packet = exchange(a.socket, body, size, a.timeout if a.step == 'deliver' else 60, limit)
            out.write(packet)
    except BaseException:
        a.output.unlink(missing_ok=True)
        raise
    if a.step in ('offer', 'replace-offer'):
        print(f"Current owner policy {base58(packet[1992:2024])}")


if __name__ == '__main__':
    main()
