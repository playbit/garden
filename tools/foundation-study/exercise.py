"""Run inside the disposable export. Only the two prototype images share a disk."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
from uuid import uuid4

if not __debug__ or Path(".git").exists() or not Path("../.foundation-study").is_file():
    raise SystemExit("Run tools/foundation-study/run.sh from the repository root")
sys.path.insert(0, "tools")
from blobid import base58, blob_id

b = Path("_build")
base = sys.argv[1] == "baseline"
work = Path.cwd().parent / sys.argv[1]
work.mkdir()
name = "sep" + uuid4().hex[:7]
env = dict(os.environ, GARDEN_PROFILE=str(work))
disk = work / "store"
with disk.open("xb") as f:
    f.truncate(512 << 20)
link = b / (name + ".store.img")
link.symlink_to(disk)
console = b / (name + ".console")
tree = work / "src"
shutil.copytree("tests/fixtures/g4", tree)
hex64 = r"[a-f0-9]{64}"
records = {}
images = {}
number = 0


def sha(p):
    return sha256(p.read_bytes()).hexdigest()


def garden(op, *args, ok=True, timeout=240):
    p = subprocess.run([b / "garden", op, "-n", name, *args], env=env, text=True,
                       capture_output=True, timeout=timeout)
    out = p.stdout + p.stderr
    if (p.returncode == 0) != ok:
        raise RuntimeError((op, out, console.read_text()[-2200:] if console.exists() else ""))
    return out


def manage():
    garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")


def image(tag):
    archive = work / (tag + ".cpio")
    manifest = work / (tag + ".list")
    lines = [row for row in (b / "loader.list").read_text().splitlines(True)
             if row.split()[1] in ("/dev", "/dev/console", "/proc", "/cell", "/init")]
    if not base:
        lines.extend(["dir /apps 0755 0 0\n", "file /apps/init.bin _build/apps/init.bin 0444 0 0\n",
                      "file /build-grants _build/build-grants 0400 0 0\n",
                      "file /compiler _build/native/guest/compiler.bin 0444 0 0\n"])
    manifest.write_text("".join(lines))
    with archive.open("xb") as f:
        subprocess.run([b / "linux/gen_init_cpio", manifest], stdout=f, check=True)
    digest = sha(b / "bedrock")
    home = subprocess.check_output([b / "lang", "graph", b / "roundtrip/a.store",
                                    "hash", "main", "sys.garden.main"], text=True).strip()
    images[tag] = archive, digest, home
    print(tag, archive.stat().st_size, digest, (b / "bedrock").stat().st_size,
          sha(b / "apps/init.bin"), (b / "apps/init.bin").stat().st_size, "desktop", home)


def stage(tag, edition, wrong=False):
    system = Path("tests/fixtures/g4/system.g").read_text()
    if not base:
        system = system.replace("  bedrock platform.BEDROCK\n", "")
    source = sha(b / "apps/source.bin")
    if wrong:
        source = "ff" * 32
    font = base58(blob_id(Path("src/std/text/inter.ttf").read_bytes()))
    system = f'const SERVICE str = "{source}"\nconst FONT str = blob "{font}"\n' + system.replace("  let report", f'''
  let service = encode (binary SERVICE)
  assert service.len == 32 && FONT.len == 78776
  let report''')
    if edition == "broken":
        system = system.replace("try send ready 1", "assert false\n  try send ready 1")
    (tree / "system.g").write_text(system)
    if base:
        shutil.copyfile("src/sys/platform.g", tree / "platform.g")
    (tree / "child.g").write_text(Path("tests/fixtures/g4/child.g").read_text().replace("first", edition))
    garden("src", "import", tree)
    digest, code = re.findall(hex64, garden("src", "hash", "main", "system.main"))
    if wrong:
        before = garden("roots")
        print("wrong Source", garden("stage", digest, ok=False).strip())
        assert garden("roots") == before
        return
    out = garden("stage", digest)
    assert f"trial: root {digest}" in out and images[tag][1] in out, out
    binary = re.search("G root code and binary: " + code + " (" + hex64 + ")", out)[1]
    binding = re.search("build (" + hex64 + ")", out)[1]
    print(tag, edition, digest, code, binary, binding)
    records[tag, edition] = digest, code, binary, binding


def save(label, log):
    global number
    number += 1
    (work / f"{number:02}-{label}.log").write_text(log)
    print(number, label, *[line for line in log.splitlines() if line.startswith("study ")][-10:], sep="\n")


def verify(tag, edition, log):
    digest, code, binary, binding = records[tag, edition]
    assert "G4 child: " + edition + " edition" in log and "init: G root ready" in log, log[-2500:]
    assert re.findall("study running (" + hex64 + ")", log) == [images[tag][1]], log[-2500:]
    assert digest in log and (base or binding in log), log[-2500:]


def activate(tag, edition):
    digest = records[tag, edition][0]
    assert f"committed {digest} to current" in garden("activate", digest)
    pid = b / (name + ".pid")
    until = time.monotonic() + 45
    while pid.exists():
        try:
            os.kill(int(pid.read_text()), 0)
        except (ProcessLookupError, FileNotFoundError):
            break
        assert time.monotonic() < until
        time.sleep(.05)
    log = console.read_text(errors="replace")
    save(tag + "-activate-" + edition, log)
    if edition != "broken":
        verify(tag, edition, log)
        assert "current copied to good" in log
    else:
        assert "G4 child: broken edition" in log and "G root ready" not in log
        assert "via 0 attempts 1" in log


def cold(tag, edition, command=""):
    line = "console=hvc0 driver_async_probe=virtio-pci " + command
    result = subprocess.run([b / "vzrun", b / "linux/Image", images[tag][0], line,
                             "256", "1", "disk=" + str(disk), "timeout=30"],
                            env=dict(env, GARDEN_BUILD_PORT="0"), text=True,
                            capture_output=True, timeout=60)
    log = result.stdout + result.stderr
    save(tag + "-cold-" + edition, log)
    assert "cc-service:" not in log
    if edition == "broken":
        assert "fault: BRK" in log
        assert "G4 child: broken edition" in log and "G root ready" not in log
    else:
        verify(tag, edition, log)
        assert "cell 11: exit 0:" in log
        assert ("current copied to good" in log) == (command == "system=previous")


def collect(tag):
    print(garden("collect").strip())
    listing = garden("binaries")
    entries = dict(re.findall("binary (" + hex64 + r"): (\d+) bytes", listing))
    print(tag, "cache", len(entries), sum(map(int, entries.values())))
    (work / (tag + ".cache")).write_text(listing)
    assert sha(b / "apps/source.bin") in entries
    return entries


def run():
    image("A")
    manage()
    stage("A", "first")
    activate("A", "first")
    cold("A", "first")
    manage()
    stage("A", "second")
    activate("A", "second")
    manage()
    stage("A", "pending")
    stage("A", "wrong", wrong=True)
    collect("A")
    garden("halt")
    cold("A", "second")
    cold("A", "first", "system=previous")
    cold("A", "pending", "system=" + records["A", "pending"][0])
    cold("A", "first")
    cold("A", "second", "system=previous")
    if base:
        return

    # A different linked executable, same kernel, SDK, runtime and first cell.
    p = Path("bedrock/boot.c")
    # B reads its own ELF in 32 KiB chunks. Keep the 64 MiB limit.
    text = p.read_text().replace("foundation A", "foundation B")
    text = text.replace("piece[65536]", "piece[32768]").replace("turn < 1024", "turn < 2048")
    p.write_text(text.replace("turn == 1024", "turn == 2048"))
    with (work / "build-B.log").open("w") as f:
        subprocess.run(["gmake", "-j8", "build"], stdout=f, stderr=subprocess.STDOUT, check=True)
    image("B")
    assert images["A"][1] != images["B"][1] and images["A"][2] == images["B"][2]
    manage()
    assert "current: empty" in garden("roots")
    # No selection in this foundation may borrow the previous owner's grants.
    assert "good: empty" in garden("roots")
    stage("B", "first")
    a, other = records["A", "first"], records["B", "first"]
    assert a[:3] == other[:3] and a[3] != other[3]
    activate("B", "first")
    cold("B", "first")
    cold("A", "second")
    manage()
    stage("B", "discard")
    stage("B", "broken")
    entries = collect("B")
    # binaries_request substitutes code hashes for active authenticated
    # builds. Verify exact bytes separately by actually launching offline.
    for key, (_, code, binary, _) in records.items():
        assert (code in entries or binary in entries) == (key[1] != "discard"), key
    activate("B", "broken")
    cold("A", "second")
    cold("B", "broken")
    assert "via 0 attempts 2" in (work / f"{number:02}-B-cold-broken.log").read_text()
    cold("B", "first")
    assert "via 1 attempts 2" in (work / f"{number:02}-B-cold-first.log").read_text()
    cold("A", "pending", "system=" + records["A", "pending"][0])
    cold("A", "first", "system=previous")
    cold("B", "first")
    cold("A", "second", "system=previous")


def exercise(scenario):
    try:
        scenario()
    finally:
        # The runner can leave both the pidfile and the socket after a fault.
        subprocess.run([b / "garden", "halt", "-n", name], env=env, capture_output=True, timeout=30)
        link.unlink()
    print("PASS")


if __name__ == "__main__":
    exercise(run)
