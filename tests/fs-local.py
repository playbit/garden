#!/usr/bin/env python3
"""Run the local file protocol in Garden, stop its service, cut power, and fork its disk."""
from pathlib import Path
import hashlib
import mmap
import re
import struct
import shutil
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def reserve(ledger, *args):
    return subprocess.check_output(["python3", ROOT / "tools/fs-ids.py", args[0], ledger, *map(str, args[1:])],
                                   text=True).strip()


def boot(disk, grant, restart=False, program="fsclient", service="/apps/fs.g.bin", cut=None, timeout=90):
    with tempfile.NamedTemporaryFile(dir=BUILD, prefix="fst", suffix=".console") as console:
        name = Path(console.name).stem
        sock = BUILD / (name + ".sock")
        words = f"fs=0 fsclient=1 {grant} first={3 if restart else 2}"
        programs = f"{service} /tests/{program}.g.bin"
        if service.startswith("/garden/"):
            words += " share=garden"
        if restart:
            words += " gateway=2 cells=12"
            programs += " /apps/gateway.bin"
        # Both copies of the filesystem binary share the parent's RAM budget.
        nested_mount = program == "fscross" or service == "/tests/fscopymounts.g.bin"
        memory_mib = 2560 if nested_mount else 2048
        command = [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                   f"console=hvc0 driver_async_probe=virtio-pci {words} -- {programs} /apps/init.bin",
                   str(memory_mib), "4", f"disk={disk}"]
        if service.startswith("/garden/"):
            command.append(f"share={ROOT}")
        # A run with an agent socket takes its deadline from this harness.
        if restart or timeout > 120:
            command.append(f"agent={sock}")
        vm = subprocess.Popen(command, cwd=ROOT, stdout=console, stderr=subprocess.STDOUT)
        stopped = False
        released = False
        try:
            until = time.monotonic() + timeout
            recent = ""
            offset = 0
            while time.monotonic() < until:
                # The VM writes through a separate file description. Follow
                # new bytes so monitoring a long transfer stays linear.
                with open(console.name, "rb") as tail:
                    tail.seek(offset)
                    recent += tail.read().decode(errors="replace")
                    offset = tail.tell()
                log = recent
                recent = recent[-6000:]
                if restart and not stopped and "fs: waiting for service restart" in log:
                    # Gateway, fs, its client and init own four of twelve slots:
                    # cells=12 is init's slot, SYS_BOOT_BINARIES_MAX, and those below.
                    pushed = subprocess.check_output([BUILD / "garden", "push", "-n", name,
                                                      "_build/tests/wait.bin"], cwd=ROOT, text=True)
                    binary = re.search(r"\b[0-9a-f]{64}\b", pushed)[0]
                    for slot in range(3, 11):
                        started = subprocess.check_output([BUILD / "garden", "start", "-n", name,
                                                          binary, f"fs-wait-{slot}"], cwd=ROOT, text=True)
                        assert f"cell {slot} runs " in started, started
                    subprocess.run([BUILD / "garden", "stop", "-n", name, "-w", "3", "0"], cwd=ROOT, check=True)
                    stopped = True
                if stopped and not released and "waiting for a filesystem restart slot" in log:
                    subprocess.run([BUILD / "garden", "stop", "-n", name, "7"], cwd=ROOT, check=True)
                    released = True
                if (released and "power cut ready" in log) or (cut is not None and cut in log):
                    vm.kill()
                    assert vm.wait(10) == -signal.SIGKILL, log[-6000:]
                    return Path(console.name).read_text(errors="replace")
                if "assert failed" in log or re.search(r"sv: cell [01]: fault:", log):
                    raise RuntimeError(log[-6000:])
                if vm.poll() is not None:
                    if cut is not None or restart:
                        raise RuntimeError(f"guest exited before power cut {cut or 'power cut ready'}\n{log[-6000:]}")
                    log = Path(console.name).read_text(errors="replace")
                    if vm.returncode or "sv: cell 1: exit 0:" not in log:
                        raise RuntimeError(log[-6000:])
                    return log
                if "panic:" in log or "init: FAILED" in log:
                    raise RuntimeError(log[-6000:])
                time.sleep(.05)
            raise TimeoutError(log[-6000:])
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            sock.unlink(missing_ok=True)


def staged_roots(disk):
    """Boot the stored gateway root, then a stored root with an unassigned fs."""
    with tempfile.NamedTemporaryFile(dir=BUILD, prefix="fsroot", suffix=".console") as console:
        name = Path(console.name).stem
        sock = BUILD / (name + ".sock")
        root = None
        for phase in range(3):
            offset = console.tell()
            options = ("system=" + root + " fsids=4010-4020 fspayload=" + "0" * 64 if root else "gateway=0 first=1 -- /apps/gateway.bin /garden/_build/apps/init.bin")
            vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                   "console=hvc0 share=garden " + options,
                                   "2048", "4", f"share={ROOT}", f"disk={disk}", f"agent={sock}"],
                                  cwd=ROOT, stdout=console, stderr=subprocess.STDOUT)
            def cli(op, *args):
                return subprocess.check_output([BUILD / "garden", op, "-n", name, "-w", "12", *args],
                                               cwd=ROOT, text=True, stderr=subprocess.STDOUT, timeout=30)
            try:
                until = time.monotonic() + 12
                while not sock.exists() and vm.poll() is None and time.monotonic() < until:
                    time.sleep(.05)
                roots = cli("roots")
                if root:
                    assert root in roots and "(booted from it)" in roots, roots
                    phase_log = Path(console.name).read_bytes()[offset:]
                    assert b"the build port" in phase_log, phase_log[-4000:]
                if phase < 2:
                    roles = ["sv=_build/sv", "init=_build/apps/init.bin", "gateway=_build/apps/gateway.bin"]
                    if phase == 1:
                        roles.append("fs=_build/apps/fs.g.bin")
                    root = re.search(r"staged the root ([0-9a-f]{64})", cli("stage", *roles))[1]
                else:
                    assert "fs" in cli("cells"), roots
            except subprocess.CalledProcessError as error:
                raise RuntimeError(f"phase {phase}: {error.output}\n{Path(console.name).read_text(errors='replace')[-4000:]}") from error
            finally:
                vm.kill()
                vm.wait()
                sock.unlink(missing_ok=True)
    print("Garden fs: staged roots booted with and without fs")


def main():
    with tempfile.TemporaryDirectory(dir=BUILD) as path:
        tmp = Path(path)
        sparse = tmp / "concurrent-seal.img"
        with sparse.open("wb") as disk:
            disk.truncate(256 << 20)
        log = boot(sparse, "fsids=2-20", program="fsseal")
        digest = hashlib.sha256()
        zeros = bytes(1 << 20)
        for _ in range(1024):
            digest.update(zeros)
        digest.update(b"x")
        assert "fs: sparse close digest " + digest.hexdigest() in log, log[-5000:]
        assert "concurrent closes preserved file IDs and receipts" in log, log[-5000:]
        assert "observer ran during read and write opens" in log, log[-5000:]
        assert "sparse body refused at the map and read in ranges" in log, log[-5000:]
        assert "stale close and occupied exclusive close refused before hashing" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", sparse], check=True)
        a, b = tmp / "replica-a", tmp / "replica-b"
        reserve(a, "init", 1000, 1099)
        reserve(b, "init", 2000, 2099)
        disk, clone = tmp / "garden.img", tmp / "clone.img"
        with disk.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(disk, reserve(a, "take", 8), restart=True)
        for marker in ("pinned readers", "exclusive creation", "waiting for a filesystem restart slot", "replacement service reopened"):
            assert marker in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", disk], check=True)
        descriptor = re.search(r"fs: old descriptor ([0-9a-f]{64})", log)[1]
        only = boot(disk, "fspayload=" + descriptor, program="fspayload")
        assert "mapped old through init payload grant" in only, only[-6000:]
        damaged = tmp / "damaged.img"
        shutil.copyfile(disk, damaged)
        with damaged.open("r+b") as file, mmap.mmap(file.fileno(), 0) as pages:
            match = pages.find(b"GRDNFIL7" + struct.pack("<QQ", 17, 1))
            assert match >= 0
            pages[match] ^= 1
        error = boot(damaged, "")
        assert "damaged archive refused admission" in error, error[-5000:]
        shutil.copyfile(disk, clone)
        files = []
        revisions = []
        for image, allocator in [(disk, a), (clone, b), (disk, a), (clone, b)]:
            log = boot(image, reserve(allocator, "take", 1))
            assert "SYNC reopened, historical receipt and exhausted birth interval verified" in log, log[-5000:]
            match = re.search(r"offline File ID (\d+) original (\d+)", log)
            assert match and match[2] == "1000", log
            files.append(int(match[1]))
            stamp = re.search(r"branch revision (\d+) (\d+) (\d+)", log)
            assert stamp, log
            revisions.append(stamp.groups())
            subprocess.run([BUILD / "storeverify", image], check=True)
        for left, right in (revisions[:2], revisions[2:]):
            assert left[:2] != right[:2] and left[2] == right[2], revisions
        assert files == [1008, 2000, 1009, 2001], files
        full = tmp / "full.img"
        with full.open("wb") as file:
            file.truncate(256 << 20)
        pressure = boot(full, reserve(a, "take", 1), program="fsfull")
        revision = re.search(r"capacity refusal preserved revision (\d+)", pressure)
        assert revision, pressure[-6000:]
        again = boot(full, "", program="fsfull")
        assert "complete full-disk generation reopened " + revision[1] in again, again[-6000:]
        receipts = re.search(r"full archive receipts through request (\d+)", pressure)
        assert receipts and receipts[0] in again, again[-6000:]
        subprocess.run([BUILD / "storeverify", full], check=True)
        namespace = tmp / "namespace.img"
        with namespace.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(namespace, reserve(a, "take", 40), program="fsnamespace")
        assert "pinned sorted listing and path bounds verified" in log, log[-5000:]
        log = boot(namespace, reserve(a, "take", 1), program="fsnamespace")
        assert "exhausted range left no prefix" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", namespace], check=True)
        print("Garden fs: scoped paths, ID lookup and snapshot listing survived reboot")
        aliases = tmp / "aliases.img"
        with aliases.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(aliases, "fsids=8100-8199", program="fsaliases")
        for marker in ("alias chains, target writes, pinned views and physical deletes verified",
                       "scoped, dangling and looping aliases verified"):
            assert marker in log, log[-5000:]
        log = boot(aliases, "", program="fsaliases")
        assert "alias fields, old descriptors and metadata receipts reopened" in log, log[-5000:]
        log = boot(aliases, "fsids=8200-8299", program="fsaliasgrant")
        assert "writer rechecked the moved alias prefix target" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", aliases], check=True)
        print("Garden fs: physical alias edits and checked traversal survived reboot")
        for grant, marker in [
            ("fsids=8300-8300", "retained the root's initial revision"),
            ("", "competing edit invalidated the root writer"),
            ("", "initial and edited root receipts reopened"),
        ]:
            log = boot(aliases, grant, program="fsrootrevision")
            assert marker in log, log[-5000:]
        births = tmp / "birth-revisions.img"
        with births.open("wb") as file:
            file.truncate(256 << 20)
        tokens = []
        for grant in ("fsids=8400-8499", ""):
            log = boot(births, grant, program="fsbirthrevisions")
            selected = [line for line in log.splitlines() if line.startswith("fs: selected ")]
            assert len(selected) == 2, log[-5000:]
            tokens.append(selected)
        assert tokens[0] == tokens[1], tokens
        print("Garden fs: alias saves distinguished grouped births and copied siblings before and after remount")
        moves = tmp / "moves.img"
        with moves.open("wb") as file:
            file.truncate(256 << 20)
        for program, marker, grant in [
            ("fsmoves", "move rules, observed delete and pinned entries verified", "fsids=5000-5050"),
            ("fscross", "cross-filesystem refusal preserved both bindings", ""),
            ("fsscope", "scoped writers verified", "fsids=5100-5150"),
            ("fsscope", "leaf replacement and scoped close receipts reopened", ""),
        ]:
            log = boot(moves, grant, program=program)
            assert marker in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", moves], check=True)
        print("Garden fs: move, replacement, scope and observed delete verified")
        retained = tmp / "retained.img"
        with retained.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(retained, "fsids=8400-8415", program="fsretain")
        assert "retained revision survived a dangling grant and refused another grant" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", retained], check=True)
        backlinks = tmp / "backlinks.img"
        with backlinks.open("wb") as file:
            file.truncate(256 << 20)
        for grant, marker in [
            ("fsids=8000-8099", "scoped backlink chains, detach and pinned names verified"),
            ("", "incremental backlink maps rebuilt and verified after reboot"),
        ]:
            log = boot(backlinks, grant, program="fsrefs")
            assert marker in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", backlinks], check=True)
        print("Garden fs: scoped backlink queries and full index rebuild verified")
        for point in range(5):
            image = tmp / f"cut-{point}.img"
            with image.open("wb") as file:
                file.truncate(256 << 20)
            marker = f"fs: mutation power cut {point}"
            log = boot(image, f"fsids={6000 + point}-6099", program="fsatomic", cut=marker)
            assert marker in log, log[-5000:]
            log = boot(image, "", program="fsatomic")
            assert f"complete tree and receipts after cut {point}" in log, log[-5000:]
            subprocess.run([BUILD / "storeverify", image], check=True)
        print("Garden fs: full tree and grant receipts verified at five power cuts")
        legacy = tmp / "legacy.img"
        with legacy.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(legacy, "", program="fsupgrade", service="/tests/fslegacy.g.bin")
        assert "v7 replaced v1 after mixed v1-v6 replay" in log, log[-5000:]
        log = boot(legacy, "", program="fsupgrade")
        assert "v1-v6 receipts and v7 replacement reopened" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", legacy], check=True)
        print("Garden fs: mixed v1-v7 archive and grant-scoped receipts survived remount")
        prefix = tmp / "edit-prefix.img"
        with prefix.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(prefix, "fsids=7000-7001", program="fseditmount")
        assert "v4 fixture prefix committed" in log, log[-5000:]
        for variant in range(6):
            image = tmp / "edit-admission.img"
            shutil.copyfile(prefix, image)
            selector = 7100 + variant
            log = boot(image, f"fsids={selector}-{selector}", program="fseditmount",
                       service="/tests/fseditarchive.g.bin")
            marker = "valid v4 edit admitted" if variant == 0 else "invalid edit refused at admission"
            assert f"fs: {marker}" in log, log[-5000:]
        print("Garden fs: v4 replay admitted the control and refused five invalid edits")
        for variant in range(5):
            image = tmp / "metadata-admission.img"
            shutil.copyfile(prefix, image)
            selector = 7200 + variant
            log = boot(image, f"fsids={selector}-{selector}", program="fseditmount",
                       service="/tests/fsmetaarchive.g.bin")
            marker = "valid v5 type edit admitted" if variant == 0 else "invalid edit refused at admission"
            assert marker in log, log[-5000:]
            if variant:
                assert "rejected v5 record left the original generation intact" in log, log[-5000:]
            reopened = boot(image, "", program="fseditmount")
            assert marker in reopened, reopened[-5000:]
        print("Garden fs: v5 replay checked inherited fields, grant authority and the local blob limit")
        copied = tmp / "copy.img"
        with copied.open("wb") as file:
            file.truncate(256 << 20)
        for grant, marker in (
            ("fsids=9000-9199", "deep and shallow copies, snapshot, grants, aliases and backlinks verified"),
            ("fsids=9300-9300", "complete copied generation, receipts and capacity refusal verified"),
        ):
            log = boot(copied, grant, program="fscopy")
            assert marker in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", copied], check=True)
        across = tmp / "cross-copy.img"
        with across.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(across, "fsids=9400-9499", program="fscopycross", service="/tests/fscopymounts.g.bin")
        assert "independent mounts preserved immediate references, shared bytes and destination authority" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", across], check=True)
        for first in (9460, 9461):
            image = tmp / f"copy-capacity-{first}.img"
            with image.open("wb") as file:
                file.truncate(256 << 20)
            log = boot(image, f"fsids={first}-9499", program="fscopycapacity",
                       service="/tests/fscopymounts.g.bin")
            assert "full publication table refused before retaining" in log, log[-5000:]
        canceled = tmp / "copy-cancel.img"
        with canceled.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(canceled, "fsids=9450-9499", program="fscopycancel")
        assert "canceling 17 pending exports released destination reservations" in log, log[-5000:]
        for point in range(3):
            image = tmp / f"copy-cut-{point}.img"
            with image.open("wb") as file:
                file.truncate(256 << 20)
            marker = f"fs: mutation power cut {point}"
            log = boot(image, f"fsids={9500 + point}-9599", program="fscopycut", cut=marker)
            assert marker in log, log[-5000:]
            log = boot(image, "", program="fscopycut")
            assert f"copy tree, indexes and receipt after power cut {point}" in log, log[-5000:]
            subprocess.run([BUILD / "storeverify", image], check=True)
        for variant in range(5):
            image = tmp / f"copy-admission-{variant}.img"
            with image.open("wb") as file:
                file.truncate(256 << 20)
            program = "fscopyexport" if variant >= 3 else "fscopydormant"
            log = boot(image, f"fsids={9800 + variant}-9899", program=program,
                       service="/tests/fscopyarchive.g.bin")
            if variant == 0:
                assert "shallow copy activated its alias" in log, log[-5000:]
                again = boot(image, "", program="fscopydormant")
                assert "dormant alias edits reopened at their original IDs" in again, again[-5000:]
            elif variant >= 3:
                assert "source refused unverified blob at export" in log, log[-5000:]
            else:
                assert "malformed v6 copy group refused at admission" in log, log[-5000:]
        print("Garden fs: pinned subtree copy, cross-mount alias remap and three power cuts verified")
        branches = tmp / "branches.img"
        with branches.open("wb") as file:
            file.truncate(256 << 20)
        log = boot(branches, "fsids=10000-10099", program="fsbranches")
        assert "first offline branch published" in log, log[-5000:]
        for variant in range(5):
            malformed = tmp / "invalid-group.img"
            shutil.copyfile(branches, malformed)
            first = 10200 + variant
            log = boot(malformed, f"fsids={first}-{first}", program="fseditmount",
                       service="/tests/fsbranchinvalid.g.bin")
            assert "invalid edit refused at admission" in log, log[-5000:]
        log = boot(branches, "fsids=10100-10199", program="fsbranchright",
                   service="/tests/fsbranchmount.g.bin")
        assert "second offline branch published" in log, log[-5000:]
        reverse = tmp / "branches-reversed.img"
        shutil.copyfile(branches, reverse)
        selections = []
        for image, service in ((branches, "apps/fs"), (reverse, "tests/fsbranchmount")):
            log = boot(image, "", program="fsbranches", service=f"/{service}.g.bin")
            assert "backlinks and pinned heads verified" in log, log[-5000:]
            selections.append([line for line in log.splitlines() if line.startswith("fs: merged row ")])
            log = boot(image, "", program="fsbranches")
            assert "superseded heads stayed superseded after remount" in log, log[-5000:]
            subprocess.run([BUILD / "storeverify", image], check=True)
        assert selections[0] and selections[0] == selections[1], selections
        print("Garden fs: mounted both offline branch orders and reopened their joined body")
        volume = tmp / "history-limit.img"
        with volume.open("wb") as file:
            file.truncate(256 << 20)
        for grant, marker in (("fsids=2-2", "committed"), ("", "reopened")):
            log = boot(volume, grant, program="fsvolume")
            assert f"full edit history {marker}" in log, log[-5000:]
        subprocess.run([BUILD / "storeverify", volume], check=True)
        log = boot(volume, "", program="fsheadvolume")
        assert "full concurrent head history and late pinned inspection verified" in log, log[-5000:]
        print("Garden fs: 1024 sequential publications reopened and 1023 competing heads remained accessible")
        root_disk = tmp / "roots.img"
        with root_disk.open("wb") as file:
            file.truncate(256 << 20)
        staged_roots(root_disk)
        print("Garden fs: disk exhaustion preserved revision", revision[1])
        print(f"Garden fs: old/new pins, SYNC power cut, restart, replay, session isolation and disjoint File IDs {files}")


if __name__ == "__main__":
    main()
