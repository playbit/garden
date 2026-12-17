"""Native compiler acceptance tests. Run from the repository root after gmake."""
import hashlib
import arm64
import effects
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time

BUILD = Path("_build/native")
STOCK = Path("src/sys/runtime.g").read_text()
COPY = next(line for line in STOCK.splitlines() if line.startswith("fn memcpy "))
EDITED = STOCK.replace(COPY, Path("src/tests/compiler/edited.g").read_text())


def export(path, source, *, error=None, control=False):
    tree = path / "src"
    (tree / "sys").mkdir(parents=True, exist_ok=True)
    (tree / "sys/runtime.g").write_text(source)
    cmd = [BUILD / "export", tree, path / "input"]
    if control:
        cmd.append(path / "control.c")
    run = subprocess.run(cmd, capture_output=True, text=True)
    data = (path / "input").read_bytes()
    if error:
        assert run.returncode == 1 and not data and error in run.stderr, (run, data[:24])
    else:
        assert run.returncode == 0 and data, run
    return data


def fixtures():
    bodies = {}
    for name, source in (("stock", STOCK), ("edited", EDITED)):
        path = BUILD / name
        data = export(path, source, control=True)
        assert data == export(path, source) == export(path, source)
        assert data == export(path, "fn unrelated -> int = 91\n\n" + source)
        bodies[name] = data
        subprocess.run(["gmake", path / "control.bin"], check=True)
        page = (path / "control.bin").read_bytes()
        print(name, len(data), "input bytes,", len(page), "control bytes", hashlib.sha256(page).hexdigest())
    assert bodies["stock"] != bodies["edited"]
    path = BUILD / "reject"
    export(path, STOCK.replace(COPY, "fn memcpy = { }"), error="signature")
    export(path, STOCK.replace(COPY, "global state byte\nfn memcpy dst view byte, src str = { state = 3 }"),
           error="stateless")
    export(path, STOCK.replace("for i in 0..x.len", "yield ()\n  for i in 0..x.len"), error="suspend")
    export(path, STOCK.replace("else 1", "else x.len * 2"), error="unsupported")
    return bodies


def receive(peer, n):
    data = bytearray()
    while len(data) < n:
        chunk = peer.recv(n - len(data))
        if not chunk:
            raise RuntimeError("short reply from compiler")
        data.extend(chunk)
    return bytes(data)


def request(peer, target, data, error=None, mode=0, level=0):
    payload = target + bytes([mode, level]) + data
    peer.sendall(struct.pack("<I", len(payload)) + payload)
    n, = struct.unpack("<I", receive(peer, 4))
    assert n <= 4096
    diagnostic = receive(peer, n).decode()
    if error:
        assert error in diagnostic, (error, diagnostic)
        return
    assert not diagnostic, diagnostic
    n, = struct.unpack("<I", receive(peer, 4))
    assert 0 < n <= 65536
    return receive(peer, n)


def check(peer, bodies):
    target = (BUILD / "target.bin").read_bytes()
    for data in bodies.values():
        digest = hashlib.sha256(data).digest()
        for _ in range(3):
            assert request(peer, target, data) == digest
        print("three fresh compiler cells agreed on", digest.hex())
    effects.check(BUILD, STOCK, COPY, export, lambda data, level, short:
                  request(peer, target, data, mode=6 if short else 5, level=level))
    for mode, data in enumerate(bodies.values(), 1):
        for level in range(4):
            assert request(peer, target, data, mode=mode, level=level) == hashlib.sha256(data).digest()
            print("evaluator", mode, "pass", level, "checked")
    shifted = export(BUILD / "shifted", STOCK.replace("src[i]", "src[i + 1]"))
    for level in range(4):
        assert request(peer, target, shifted, mode=3, level=level) == hashlib.sha256(shifted).digest()
    web = Path("_build/web/native/target.bin").read_bytes()
    assert target[:4] != web[:4]
    for name, data in bodies.items():
        for profile, desc in (("native", target), ("web", web)):
            for level in range(5):
                page = request(peer, desc, data, mode=4, level=level)
                assert page == request(peer, desc, data, mode=4, level=level)
                insns = arm64.decode(page, desc)
                if profile == "native":
                    (BUILD / name / f"pass{level}.bin").write_bytes(page)
                if name == "stock" and level >= 3:
                    assert all(i.split()[0] not in ("brk", "adds") for i in insns)
                    assert sum(i.startswith(("cbz", "b.")) for i in insns) >= 4
            (BUILD / name / (profile + ".bin")).write_bytes(page)
            print(name, profile, len(insns), "instructions", hashlib.sha256(page).hexdigest())
    data = bodies["stock"]
    request(peer, target[:8] + bytes(4) + target[12:], data, error="target", mode=4)
    request(peer, target, data[:-1], error="length")
    bad = bytearray(data)
    struct.pack_into("<I", bad, 8 + 16 + 4, 33)
    request(peer, target, bad, error="local id")
    bad = bytearray(data)
    bad[8 + 3 * 16] = 255
    request(peer, target, bad, error="operation")
    assert request(peer, target, data) == hashlib.sha256(data).digest()


def trial(bodies):
    # Only the parent test cell and init. No Source, build port or persistent disk.
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp, tempfile.TemporaryFile() as log:
        path = tmp + "/peer"
        cmd = ["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
               "console=hvc0 share=garden driver_async_probe=virtio-pci peer=0 first=1 "
               "-- /garden/_build/tests/compiler.g.bin /garden/_build/apps/init.bin",
               "2048", "4", f"share={Path.cwd()}", "disk=_build/store.img", "incognito=1", "peer=" + path]
        vm = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.settimeout(300)
                deadline = time.monotonic() + 15
                while True:
                    try:
                        peer.connect(path)
                        break
                    except (FileNotFoundError, ConnectionRefusedError):
                        if vm.poll() is not None or time.monotonic() >= deadline:
                            raise
                        time.sleep(.02)
                assert receive(peer, 1) == b"R"
                check(peer, bodies)
                peer.sendall(bytes(4))
            assert vm.wait(timeout=15) == 0
            log.seek(0)
            output = log.read()
            assert b"compiler: done" in output and b"cc-service:" not in output
            assert b": fault " not in output
            arm64.vectors(output)
            assert output.count(b"passed 77338 cases") == 24
            assert b"30000 comparisons passed" in output
            for line in output.splitlines():
                if line.startswith((b"entry ", b"corpus ", b"SSA seed ")):
                    print(line.decode())
        except BaseException:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            log.seek(0)
            print(log.read().decode(errors="replace"))
            raise


if __name__ == "__main__":
    subprocess.run(["gmake", BUILD / "export", BUILD / "target.bin"], check=True)
    subprocess.run(["gmake", "TARGET=web", "_build/web/native/target.bin"], check=True)
    trial(fixtures())
    print("native compiler inputs passed")
