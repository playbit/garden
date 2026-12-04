#!/usr/bin/env python3
"""Carry Garden's signed invitation, receipt and device challenge between two operators."""
import argparse
import hashlib
import os
from pathlib import Path
import socket


ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def account(text):
    alphabet = ALPHABET
    if not 16 <= len(text) <= 22 or any(c not in alphabet for c in text):
        raise ValueError("expected a 16-byte base58 account ID")
    n = 0
    for c in text:
        n = n * 58 + alphabet.index(c)
    raw = bytes(len(text) - len(text.lstrip('1'))) + n.to_bytes((n.bit_length() + 7) // 8, 'big')
    if len(raw) != 16 or not any(raw):
        raise ValueError("invalid Garden account ID")
    return raw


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


def exchange(path, body, size):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as port:
        port.settimeout(60)
        port.connect(path)
        port.sendall(body)
        status = port.recv(1)
        if status == bytes([1]):
            raise RuntimeError("filesystem refused the invitation exchange")
        if status != bytes([0]):
            raise RuntimeError("invalid or missing filesystem response")
        reply = bytearray()
        while len(reply) < size:
            chunk = port.recv(size - len(reply))
            if not chunk:
                raise RuntimeError("filesystem closed the invitation exchange")
            reply.extend(chunk)
        return reply


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    steps = parser.add_subparsers(dest="step", required=True)
    for name, inputs in [('offer', ['recipient']), ('join', ['owner', 'packet', 'receipt']),
                         ('challenge', ['receipt', 'device']), ('answer', ['challenge']),
                         ('finish', ['answer'])]:
        command = steps.add_parser(name)
        command.add_argument('socket')
        for arg in inputs:
            command.add_argument(arg)
        if name != 'finish':
            command.add_argument('output', type=Path)
    join = steps.add_parser('join-option')
    join.add_argument('owner')
    join.add_argument('packet')
    a = parser.parse_args()
    if a.step == 'join-option':
        packet = file(a.packet, 2256)
        if packet[24:40] != account(a.owner):
            raise ValueError("invitation belongs to a different owner")
        print(f"fsconsent=join.{a.owner}.{base58(hashlib.sha256(packet).digest())}")
        return
    if a.step == 'offer':
        body, size = account(a.recipient), 2256
    elif a.step == 'join':
        body, size = account(a.owner) + file(a.packet, 2256) + file(a.receipt, 168), 3280
    elif a.step == 'challenge':
        body, size = file(a.receipt, 168) + file(a.device, 3280), 1169
    elif a.step == 'answer':
        body, size = file(a.challenge, 1169), 3373
    else:
        if exchange(a.socket, file(a.answer, 3373), 8) != b'GRDNPRF1':
            raise RuntimeError("owner refused the device proof")
        print("Owner verified the invited device")
        return
    fd = os.open(a.output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, 'wb') as out:
            out.write(exchange(a.socket, body, size))
    except BaseException:
        a.output.unlink(missing_ok=True)
        raise


if __name__ == '__main__':
    main()
