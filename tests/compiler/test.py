"""Native compiler acceptance tests. Run from the repository root after gmake full."""
import hashlib
import re
import app
import arm64
import effects
import hello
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


class Peer(socket.socket):
    diagnostics = None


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
    limit = 9 << 20 if mode in (7, 9, 13) else 4 << 20 if mode >= 10 else 65536
    return exchange(peer, payload, limit, error)


def exchange(peer, payload, limit, error=None, *, diagnostic_limit=4096):
    peer.sendall(struct.pack("<I", len(payload)) + payload)
    n, = struct.unpack("<I", receive(peer, 4))
    assert n <= diagnostic_limit
    diagnostic = receive(peer, n)
    if diagnostic and peer.diagnostics is not None:
        peer.diagnostics.append(diagnostic)
    if isinstance(error, str):
        diagnostic = diagnostic.decode()
    if error:
        assert error in diagnostic, (error, diagnostic)
        return diagnostic
    assert not diagnostic, diagnostic
    n, = struct.unpack("<I", receive(peer, 4))
    assert 0 < n <= limit
    return receive(peer, n)


def scalar():
    deps = subprocess.check_output(["_build/lang", "check", "src", "tests.compiler.ssa.main"])
    assert b"sys.compiler.ssa.eval " in deps and b"arm64" not in deps
    log = subprocess.check_output(["./run.sh", "incognito=1", "_build/tests/compiler/ssa.g.bin"],
                                  stderr=subprocess.STDOUT, timeout=120)
    assert b"30000 comparisons passed" in log and b"bedrock: cell 0: exit 0:" in log, log[-3000:]
    print(next(line.decode() for line in log.splitlines() if b"30000 comparisons" in line))


def application(peer):
    target = (BUILD / "target.bin").read_bytes()
    web = Path("_build/web/native/target.bin").read_bytes()
    data = app.fixtures()
    dump = request(peer, target, data, mode=8)
    nb, nv = struct.unpack_from("<qq", dump)
    assert nb > 1 and nv > 0 and len(dump) == 16 + 80 * nb + 72 * nv
    assert dump == request(peer, web, data, mode=8) and target[:4] != web[:4]
    print("scalar SSA identical for both profiles", nb, "blocks", nv, "values")
    for pos, (op, _, _, _, _) in enumerate(struct.iter_unpack("<HHHHq", data[8:])):
        if op == 26:
            for field, value in ((4, 70), (8, 0)):
                bad = bytearray(data)
                bad[8 + pos * 16 + field] = value
                request(peer, target, bad, "bad checked operation", mode=7)
            break
    else:
        raise AssertionError("missing mixed call")
    obj = request(peer, target, data, mode=7)
    assert obj == request(peer, target, data, mode=7)
    (BUILD / "app.o").write_bytes(obj)
    print(len(obj), "object bytes", hashlib.sha256(obj).hexdigest())


def loops(peer, target):
    # Inspect only the application's object, before linking any runtime.
    data = BUILD / "loops.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/loops.g", data], check=True)
    obj = BUILD / "loops.o"
    obj.write_bytes(request(peer, target, data.read_bytes(), mode=9))
    text = app.llvm("objdump", "-d", "--no-show-raw-insn", obj)
    fills = 0
    rotated = False
    for body in text.split(">:\n")[1:]:
        ops = re.findall(r"^\s*[0-9a-f]+:\s+(\S+)", body, re.M)
        if "strb " * 8 in " ".join(ops):
            fills += 1
        if "ldrb" in ops:
            branches = re.findall(r"^\s*([0-9a-f]+):\s+b\.lt\s+0x([0-9a-f]+)", body, re.M)
            rotated |= any(int(to, 16) < int(pc, 16) for pc, to in branches)
    assert fills == 2 and rotated, text


def check(peer, bodies):
    application(peer)
    target = (BUILD / "target.bin").read_bytes()
    loops(peer, target)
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
                    if level == 4:
                        assert sum(i.startswith("b.lt #-") for i in insns) >= 3
                        assert "strb " * 8 in " ".join(i.split()[0] for i in insns)
            (BUILD / name / (profile + ".bin")).write_bytes(page)
            print(name, profile, len(insns), "instructions", hashlib.sha256(page).hexdigest())
    data = bodies["stock"]
    request(peer, target[:8] + bytes(4) + target[12:], data, error="target", mode=4)
    request(peer, target, data[:-1], error="length")
    bad = bytearray(data)
    struct.pack_into("<H", bad, 8 + 16 + 4, 1025)
    request(peer, target, bad, error="local id")
    bad = bytearray(data)
    bad[8 + 3 * 16] = 255
    request(peer, target, bad, error="operation")
    assert request(peer, target, data) == hashlib.sha256(data).digest()


def session(action, *, batch=False, parent="_build/tests/compiler.g.bin", selection="",
            image="_build/initramfs.cpio", memory_mib=2048, diagnostics=None):
    # Only the parent test cell and init. No Source, build port or persistent disk.
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp, tempfile.TemporaryFile() as log:
        path = tmp + "/peer"
        cmd = ["_build/vzrun", "_build/linux/Image", image,
               "console=hvc0 share=garden driver_async_probe=virtio-pci peer=0 first=1 "
               f"{selection} -- /garden/{parent} /garden/_build/apps/init.bin",
               str(memory_mib), "4", f"share={Path.cwd()}", "disk=_build/store.img", "incognito=1", "peer=" + path]
        # The full corpus shares one compiler across hundreds of
        # independent VM boots. Keep the per-request timeout below.
        if batch:
            cmd.append("timeout=7200")
        vm = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
        try:
            with Peer(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.diagnostics = diagnostics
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
                action(peer)
                peer.sendall(bytes(4))
            assert vm.wait(timeout=15) == 0
            log.seek(0)
            output = log.read()
            assert b"compiler: done" in output and b"cc-service:" not in output
            assert b": fault:" not in output
            assert b"store: 0 commits: 0 blocks written" in output
            return output
        except BaseException:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            log.seek(0)
            print(log.read().decode(errors="replace"))
            raise


def trial(bodies):
    output = session(lambda peer: check(peer, bodies))
    arm64.vectors(output)
    assert output.count(b"passed 77338 cases") == 24
    allocations = re.findall(rb"app spill slots (\d+) saved mask (\d+)", output)
    assert len(allocations) == 2 and allocations[0] == allocations[1]
    assert all(int(n) > 0 for n in allocations[0]), allocations
    for line in output.splitlines():
        if line.startswith((b"entry ", b"corpus ", b"app spill slots ")):
            print(line.decode())


if __name__ == "__main__":
    subprocess.run(["gmake", BUILD / "export", BUILD / "target.bin"], check=True)
    subprocess.run(["gmake", "TARGET=web", "_build/web/native/target.bin"], check=True)
    scalar()
    trial(fixtures())
    hello.run(hello.link(BUILD / "loops.o"))
    app.main()
    print("native compiler inputs passed")
