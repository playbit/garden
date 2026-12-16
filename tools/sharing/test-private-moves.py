#!/usr/bin/env python3
"""Move a saved program across two power cuts on an account-founded private mount."""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


vault = module(Path(__file__).with_name("test-vault.py"))
blob = module(ROOT / "tests/blob-transfer.py")
pong, adapter = vault.pong, vault.adapter


def build(tree, program):
    out = tree.parent / program
    out.mkdir()
    source = out / "app.c"
    with source.open("wb") as output:
        subprocess.run([BUILD / "lang", "build", tree, program], stdout=output, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out],
                   cwd=ROOT, check=True)
    return (out / "app.bin").relative_to(ROOT)


def fixtures(tmp, original, other):
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree)
    client = (ROOT / "tests/fixtures/private_moves.g").read_text()
    (tree / "tests/private_moves.g").write_text(client.replace("ORIGINAL", original).replace("OTHER", other))
    # Cut the same replacement twice, using disjoint File ID intervals on each boot.
    archive = tree / "sys/fs/epoch_archive.g"
    text = archive.read_text()
    commit = "  let committed = if sync then cache.finish (key slot) else cache.publish (key slot)"
    assert text.count(commit) == 1
    archive.write_text(text.replace(commit, '''  if op == std.fs.MOVE && local.request.number == 6 && lastid == 1015 then {
    print "moves: before commit\\n"
    tests.blobs.stop ()
  }
''' + commit + '''
  if op == std.fs.MOVE && local.request.number == 6 && committed > 0 then {
    print "moves: durable before reply\\n"
    tests.blobs.stop ()
  }'''))
    return build(tree, "sys.fs.main"), build(tree, "tests.private_moves.main")


def exercise(tmp, private, host):
    blob.profiles(private)
    secret = private / "device.secret"
    secret.write_bytes(secrets.token_bytes(32))
    relay, port = adapter.start_relay(private, host, "0")
    vm = vault.Garden(private, host, port, "_build/apps/vault.g.bin")
    console = BUILD / (vm.name + ".console")

    def mount(service, *options, client=None):
        extra = ["fsclient=4"] if client else []
        pong.garden("boot", vm.name, "offscreen=1", "network=0", "service=0", "gateway=0",
                    "source=1", "fs=2", "vault=3", *extra, *options, "_build/apps/gateway.g.bin",
                    "_build/apps/source.bin", service, vm.vault, *([client] if client else []))
        vm.live = True
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (vm.name + ".vault"), secret],
                       cwd=ROOT, check=True, timeout=25)

    def wait(marker):
        adapter.wait_log(vm.name, marker, seconds=45)
        print(marker.decode(), flush=True)

    try:
        vm.boot()
        vm.profile("alice")
        vm.halt()
        relay.terminate()
        relay.wait(timeout=5)
        mount("_build/apps/fscreate.g.bin", "fsids=1000-1999")
        wait(b"fs: private filesystem ready")
        tree = tmp / "probe"
        tree.mkdir()
        source = tree / "probe.g"
        other = 'fn other = print "probe: replacement\\n"\n'
        source.write_text('fn original = {\n  print "probe: original\\n"\n  loop { }\n}\n' + other)
        pong.src(vm.name, "import", tree)
        pins = []
        for entry in ("probe.original", "probe.other"):
            root = pong.src(vm.name, "hash", "main", entry).split()[0]
            assert "installed" in pong.src(vm.name, "add", root)
            pins.append(root)
        source.write_text(other)
        pong.src(vm.name, "import", tree)
        vm.halt()

        cutting, client = fixtures(tmp, *pins)
        for first, marker in [(1000, b"moves: before commit"), (1016, b"moves: durable before reply")]:
            mount(cutting, f"fsids={first}-{first + 15}", client=client)
            wait(marker)
            assert b"moves: both entries intact" in console.read_bytes()
            vm.cut()

        service = "_build/apps/fs.g.bin"
        mount(service, "fsids=1032-1047", client=client)
        wait(b"moves: launch record deleted and path reused")
        log = console.read_text(errors="replace")
        assert "probe:" not in log
        requested, = re.findall(r"moves: run ([0-9a-f]{64})", log)
        assert requested == pins[0]
        # The test driver carries just the explicit G Run request to the checked starter.
        pong.garden("run", vm.name, requested)
        wait(b"probe: original")
        assert b"probe: replacement" not in console.read_bytes()
        cells = pong.garden("cells", vm.name).stdout
        game = re.search(rf"^cell (\d+): source-{requested},", cells, re.M)
        assert game, cells
        caps = pong.garden("caps", vm.name, game[1]).stdout
        assert re.findall(r"^slot \d+: (\w+)", caps, re.M) == ["Space", "Space"], caps
        vm.halt()
        mount(service, client=client)
        wait(b"moves: deleted reference stayed missing after path reuse")
        assert pong.src(vm.name, "status", requested).startswith("installed ")
        vm.halt()
    finally:
        if vm.live:
            pong.garden("halt", vm.name, check=False)
        if relay.poll() is None:
            relay.terminate()
            relay.wait(timeout=5)
        print("Guest console", console, flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="moves-") as tmp, tempfile.TemporaryDirectory() as private:
        exercise(Path(tmp), Path(private), args.host)
