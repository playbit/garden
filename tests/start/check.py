#!/usr/bin/env python3
"""Exercise a root CELL_SPAWN's grants through a test init, optionally on historical disks."""
import argparse
import hashlib
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
TEST = ROOT / "tests/start"


def command(directory, disk, words):
    return [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
               "console=hvc0 share=garden driver_async_probe=virtio-pci " + words,
               "2048", "4", f"share={directory}", f"disk={disk}"]


def boot(directory, disk, words, *markers, fault_slot=None, ports=(), end="bedrock: all cells exited"):
    result = subprocess.run([*command(directory, disk, words), *ports], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=55, check=True)
    log = result.stdout
    faults = re.findall(r"^bedrock: cell ([0-9]+): fault:", log, re.MULTILINE)
    expected_faults = [] if fault_slot is None else [str(fault_slot)]
    if any(s not in log for s in (*markers, end)) or faults != expected_faults or "FAILED" in log:
        raise RuntimeError(log)
    print(words, *markers, sep=" | ", flush=True)
    return log


def fresh(disk):
    with disk.open("xb") as f:
        f.truncate(256 << 20)


def disk_copy(source, target):
    subprocess.run(["cp", "-c", source, target], check=True)


def build(directory, name):
    out = directory / name
    out.mkdir()
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", TEST / (name + ".c"), out],
                   cwd=ROOT, check=True)
    shutil.copyfile(out / "app.bin", directory / (name + ".bin"))


def early_ends(directory):
    """A role that ends before init could send it anything ends as one that ends later."""
    def early(roles, *markers, **options):
        # role=program, =program without a role, or a role alone: a stand-in, which ends after
        # init's last message to it, or with ! a program that ends at once.
        words, binaries = [], []
        for k, item in enumerate(roles.split()):
            role, _, program = item.lstrip("!").partition("=")
            if role:
                words.append(f"{role}={k}")
            if not program:
                kind = "quitter" if item[0] == "!" else "standin"
                shutil.copyfile(directory / (kind + ".bin"), directory / f"{kind}-{role}.bin")
                program = f"/garden/{kind}-{role}.bin"
            binaries.append(program)
        disk = directory / "early.img"
        disk.unlink(missing_ok=True)
        fresh(disk)
        log = boot(directory, disk, " ".join([*words, f"first={len(binaries)} --", *binaries, "/garden/refused.bin"]),
                   *markers, **options)
        # Each such program once, and init with their code.
        assert log.count(": exit 1:") == roles.count("!") + 1, log

    gpu = ("gpu=1", "wgpu=null")
    # A filesystem ends with init.
    stopped = "bedrock: init ended: the run ends"
    early("!vault")
    early("!quic !quic_client")
    early("fs !fsclient gpu !llm", ports=gpu, end=stopped)
    early("gateway source quic vault !gardenap", ports=[f"agent={(directory / 'ap.sock').relative_to(ROOT)}"])
    early("home gateway source gpu fs !fsclient !vault !llm !quic !gardenap",
          "standin: Home's account, vault and llm Channels are closed", ports=gpu, end=stopped)
    # Init reads of the AP client's end while it looks up a missing blob, before it starts Home.
    early("=/garden/tests/llm_tok.g.bin compositor gateway source fs=/garden/apps/fs.g.bin !fsclient !vault quic !gardenap home",
          "cell 0 is not started: required resources unavailable",
          "standin: Home got the vault's Channel and no account", end=stopped)
    # And of the vault's end, before it reaches the vault's binary.
    early("fs=/garden/apps/fs.g.bin !fsclient =/garden/tests/llm_tok.g.bin !vault",
          "cell 2 is not started: required resources unavailable", end=stopped)


def run(directory, args):
    for name in ("init", "completion", "watched", "worker", "owned", "tree", "recovered", "orphan", "admission",
                 "quitter", "refused", "standin"):
        build(directory, name)
    for name in ("apps/init.bin", "tests/wait.bin", "tests/text.g.bin", "tests/spawn_count.g.bin",
                 "tests/spawnbinding.bin", "tests/snap_roots.g.bin", "tests/counter.g.bin", "tests/counter.bin",
                 "tests/owner.bin", "tests/llm_tok.g.bin", "apps/fs.g.bin"):
        (directory / name).parent.mkdir(exist_ok=True)
        shutil.copyfile(BUILD / name, directory / name)
    disk = directory / "test.img"
    fresh(disk)

    boot(directory, disk, "first=1 -- /garden/tests/wait.bin /garden/watched.bin", "completion: stalled reader passed")

    def self_edge(name):
        return "select0=p1:" + hashlib.sha256((directory / name).read_bytes()).hexdigest()

    def starter(binary, *markers, options="", drive=disk):
        return boot(directory, drive, f"{options} first=1 -- {binary} /garden/init.bin",
                    "bedrock: cell 11: exit 0:", *markers)

    starter("/garden/completion.bin", "successor collected first, failed wiring collected")
    starter("/garden/worker.bin", "four grants moved on retry", "full argument alongside sync",
            "a root ended at the drop of its Cell handle")
    starter("/garden/tests/text.g.bin", "asset table excluded from argument")
    for marker in ("birth and both retries passed", "both children reopened"):
        starter("/garden/owned.bin", marker, "wrong owners refused", options=self_edge("owned.bin"))
    # This fixture gives the same test key to a different owner.
    admission = directory / "admission.img"
    fresh(admission)
    starter("/garden/admission.bin", "cell 4 holds its store with WRITE",
            "both named spawns retried after writer exit, inherited heap alias refused",
            "queued writer excluded replacement until discard",
            "queued NEW store admitted until last close", options=self_edge("admission.bin"), drive=admission)
    boot(directory, admission, "first=1 -- /garden/tests/spawn_count.g.bin /garden/init.bin",
         "bedrock: cell 11: exit 0:", '"fred": Bedrock refused the spawn arguments or data spaces (SYS_E_INVALID)',
         fault_slot=0)
    starter("/garden/tests/spawnbinding.bin", "parent WRITE retained")
    starter("/garden/tests/snap_roots.g.bin", "first child sees 1, second child sees 2")

    boot(directory, disk, "first=2 -- /garden/tests/counter.g.bin /garden/tests/counter.bin /garden/init.bin",
         "cell 11 holds its store with WRITE", "capability with WRITE is held",
         "queued WRITE, unflagged start, READ clone and renamed retry passed")

    # The owner ends before init's first grant and is started again.
    log = boot(directory, disk, "compositor=0 first=1 -- /garden/quitter.bin /garden/refused.bin",
               "cell 0 closed its boot Channel before it took its grants",
               "quitter: the second start holds the Display and the Input")
    assert log.count("bedrock: cell 0: exit 1:") == 2, log

    early_ends(directory)

    # Boot names include their terminating NUL in SYS_BOOT_PATH_MAX (232).
    for length in (231, 232):
        path = "/garden/" + "a" * (length - len("/garden/.bin")) + ".bin"
        shutil.copyfile(BUILD / "tests/counter.bin", directory / Path(path).name)
        if length == 231:
            boot(directory, disk, "-- " + path, "counter: 1")
        else:
            result = subprocess.run(command(directory, disk, "-- " + path), cwd=ROOT,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=55)
            assert "a cell's name does not fit SYS_BOOT_PATH_MAX" in result.stdout, result.stdout
            assert not re.search(r"^counter:", result.stdout, re.MULTILINE), result.stdout

    pressure = directory / "pressure.img"
    fresh(pressure)
    for name in ("cut", "full", "drain"):
        shutil.copyfile(directory / "worker.bin", directory / f"{name}.bin")
    cut = command(directory, pressure, "first=1 -- /garden/cut.bin /garden/init.bin")
    output = directory / "cut.log"
    with output.open("wb") as log, subprocess.Popen(cut, cwd=ROOT, stdout=log, stderr=log) as vm:
        try:
            until = time.monotonic() + 30
            while "pending first open flushed" not in output.read_text(errors="replace"):
                if vm.poll() is not None or time.monotonic() >= until:
                    raise RuntimeError(output.read_text(errors="replace"))
                time.sleep(.02)
        finally:
            vm.kill()
    for _ in range(2):
        # One more than init's slot (SYS_BOOT_BINARIES_MAX): no slot is left to start in.
        starter("/garden/full.bin", "reopened 53 unused grants as NEW", options="cells=12", drive=pressure)
    starter("/garden/drain.bin", "recovered unused grants", drive=pressure)
    verified = subprocess.check_output([BUILD / "storeverify", pressure], text=True)
    assert ", 3 objects, 0 listed," in verified, verified
    print(verified.strip())

    backlog = directory / "backlog.img"
    subprocess.run([BUILD / "ostoretest", "--start-backlog", backlog], check=True)
    for name, words in [("bare", "-- /garden/recovered.bin"),
                        ("init", "first=1 -- /garden/recovered.bin /garden/apps/init.bin")]:
        clone = directory / ("backlog-" + name + ".img")
        disk_copy(backlog, clone)
        log = boot(directory, clone, words, "fresh zero block at the label id, old child gone")
        assert re.search(r"steps, [^\n]*: [1-9][0-9]* left on it", log), log
        subprocess.run([BUILD / "storeverify", clone], check=True)

    clone = directory / "orphan.img"
    disk_copy(backlog, clone)
    starter("/garden/orphan.bin", "replicator cannot reopen an abandoned NEW child", drive=clone)

    if args.table_disk:
        shutil.copyfile(directory / "tree.bin", directory / "app.bin")
        for name, words in [("bare", "-- /garden/app.bin"),
                            ("init", "first=1 -- /garden/app.bin /garden/apps/init.bin"),
                            ("alias", "first=1 -- /garden/tree.bin /garden/init.bin")]:
            clone = directory / (name + ".img")
            disk_copy(args.table_disk, clone)
            extra = ["tree: unrelated store refused"] if name == "alias" else []
            boot(directory, clone, words, "level 1 value 2", "level 2 value 2", *extra)
            roots = subprocess.check_output([BUILD / "storeverify", clone, "--root-ids"], text=True).splitlines()
            key = hashlib.sha256(b"garden table root\0/garden/app.bin").digest()[:16]
            for word in (b"branch", b"leaf"):
                key = hashlib.sha256(b"garden spawned table\0" + word + key).digest()[:16]
                assert "ownerless " + key.hex() in roots, roots

    if args.owner_disk:
        clone = directory / "owner.img"
        disk_copy(args.owner_disk, clone)
        saved = args.owner_ids.read_text().splitlines()
        markers = []
        for kind, line in zip(("heap", "store"), saved[:2]):
            _, label, _, record, _, _, digest = line.split()
            expected = hashlib.sha256(f"garden {kind}\0/garden/_build/tests/owner.bin".encode()).hexdigest()[:32]
            assert label == kind and record == expected
            markers.append("old owner: " + record + digest)
        assert len(markers) == 2
        starter("/garden/tests/owner.bin", *markers, "its byte as written", drive=clone)
        target = directory / "_build/tests/owner.bin"
        target.parent.mkdir(parents=True)
        shutil.copyfile(BUILD / "tests/owner.bin", target)
        boot(directory, clone, "snapshot=0 -- /garden/_build/tests/owner.bin", "blocks that hold pages verify", "owner: ok")
        subprocess.run([BUILD / "storeverify", clone], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--table-disk", type=Path, help="pre-owner disk from tree.c at /garden/app.bin")
    parser.add_argument("--owner-disk", type=Path, help="one pre-B1 owner.bin boot with snapshot=0")
    parser.add_argument("--owner-ids", type=Path, help="saved heap and store block-zero digests from that disk")
    args = parser.parse_args()
    if bool(args.owner_disk) != bool(args.owner_ids):
        parser.error("--owner-disk and --owner-ids go together")
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="start-") as tmp:
        run(Path(tmp), args)
