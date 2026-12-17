"""From the original checkout, boot a copy of the metered v3 control and a fresh v2."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from hashlib import sha256
from uuid import uuid4

b = Path("_build")
root = Path(sys.argv[1]).resolve()
tmp = root / ("legacy-" + uuid4().hex[:7])
tmp.mkdir()
disk = tmp / "copy"
shutil.copyfile(root / "baseline/store", disk)
name = "leg" + uuid4().hex[:7]
env = dict(os.environ, GARDEN_PROFILE=str(tmp), GARDEN_BUILD_PORT="0")
link = b / (name + ".store.img")
link.symlink_to(disk)


def garden(op, *args):
    return subprocess.check_output([b / "garden", op, "-n", name, *args], env=env,
                                   text=True, timeout=90)


def run(archive, label, line=""):
    p = subprocess.run([b / "vzrun", b / "linux/Image", archive,
                        "console=hvc0 driver_async_probe=virtio-pci " + line,
                        "1024", "1", "disk=" + str(disk), "timeout=30"],
                       capture_output=True, text=True, env=env, timeout=60)
    log = p.stdout + p.stderr
    (tmp / label).write_text(log)
    return log


try:
    # Different loader from the metered control. Observe the replacement.
    with (tmp / "tiny").open("xb") as f:
        subprocess.run([b / "linux/gen_init_cpio", root / "baseline/A.list"], stdout=f, check=True)
    log = run(tmp / "tiny", "v3")
    hashes = re.findall(r"this is Bedrock ([a-f0-9]{64})", log)
    assert len(hashes) == 2 and hashes[0] != hashes[1], log
    assert "study running " + hashes[1] in log and "init: G root ready" in log
    print("v3 loader and actual", *hashes)
    opts = ["offscreen=1", "service=0", "network=0", "buildport=0"]
    garden("boot", *opts, "gateway=0", "_build/apps/gateway.g.bin")
    staged = garden("stage", "bedrock=_build/bedrock", "init=_build/apps/init.bin",
                    "gateway=_build/apps/gateway.g.bin")
    v2 = re.search(r"trial: root ([a-f0-9]{64})", staged)[1]
    garden("halt")
    garden("boot", *opts, "system=" + v2)
    assert v2 in garden("roots")
    garden("halt")
    print("v2 explicit boot", v2)
    log = run(root / "baseline/A.cpio", "return", "system=previous")
    assert "G4 child: first edition" in log and "current copied to good" in log
    before = sha256(disk.read_bytes()).digest()
    log = run(root / "prototype/A.cpio", "guard")
    assert "study refuses production boot Space" in log and "G root ready" not in log
    # The offline owner must be verified even without a compiler device.
    manifest = (root / "prototype/B.list").read_text()
    (tmp / "wrong.list").write_text(manifest.replace("_build/apps/init.bin", "_build/tests/hello.bin"))
    with (tmp / "wrong.cpio").open("xb") as f:
        subprocess.run([b / "linux/gen_init_cpio", tmp / "wrong.list"], cwd=root / "garden",
                       stdout=f, check=True)
    log = run(tmp / "wrong.cpio", "wrong-init")
    assert "installed init differs from manifest" in log and "hello from cell" not in log, log
    assert before == sha256(disk.read_bytes()).digest()
    print("v3 return, prototype refusal, identical disk")
finally:
    # The runner can leave both the pidfile and the socket after a fault.
    subprocess.run([b / "garden", "halt", "-n", name], env=env, capture_output=True, timeout=30)
    link.unlink()
