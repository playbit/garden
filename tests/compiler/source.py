"""Exercise Source's production cache protocol on disposable stores.

Keep init, Bedrock and the runner's manifest checks. Boot the installed
G compiler and separately signed test images including the LLVM control.
"""
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import re
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile

import dependencies

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
MAC = BUILD / "native/guest"
WEB = BUILD / "web/native/guest"
# Each image is a Source and a compiler. "normal" and "small" have one Source,
# "frozen" and "incompatible" another, so only the compiler tells them apart.
VERSIONS = {
    "frozen": ("frozen", "native/guest/compiler.bin"),
    "normal": ("checked", "tests/compiler/guest.g.bin"),
    "small": ("checked", "native/guest/small.bin"),
    "incompatible": ("frozen", "tests/compiler/guest.g.bin"),
    "llvm": ("llvm", "native/guest/compiler.bin"),
    # Compilers for jobs.py.
    "stuck": ("frozen", "tests/compiler/stuck.g.bin"),
    "late_fault": ("frozen", "tests/compiler/late_fault.g.bin"),
}
MAKE = ["gmake", "-s", "-f", "Makefile"]
for script in ("hello", "linker", "source"):
    MAKE.extend(["-f", f"tests/compiler/{script}.mk"])


def digest(blob):
    return hashlib.sha256(blob).digest()


def toolchain(reader, compiler, identity):
    return digest(b"garden-g2-v2" + digest(reader) + digest(compiler) + identity)


def sdk_id(sdk, service):
    objects = [service, b"", (sdk / "sdk").read_bytes(), (sdk.parent / "target.bin").read_bytes(),
               (sdk.parent / "linker/runtime.bin").read_bytes()]
    return digest(b"garden-native-v1\0" + b"".join(map(digest, objects)))


def image(build, sdk, version, *, measured=False):
    """Repack the private image with the exact init, Source and compiler test binaries."""
    init = (BUILD / "apps/init.bin").read_bytes()
    reader, backend = VERSIONS[version]
    source = (sdk / (reader + ".bin")).read_bytes()
    compiler = (BUILD / backend).read_bytes()  # Runs here, whatever the target.
    installed = sdk == MAC and version == "frozen"
    if installed:
        assert source == (BUILD / "apps/source.bin").read_bytes()
    if version != "llvm":
        # The three incbins in sdk.S must be the inputs we are about to sign.
        support = (sdk / "sdk").read_bytes() + (sdk.parent / "linker/runtime.bin").read_bytes()
        assert support + (sdk.parent / "target.bin").read_bytes() in source
    (build / "apps/init.bin").write_bytes(init)
    (build / "apps/source.bin").write_bytes(source)
    (build / "compiler.bin").write_bytes(compiler)
    grants = (BUILD / "build-grants").read_bytes()
    assert len(grants) == 256
    assert digest(init) == grants[32:64]
    if measured:
        assert digest((BUILD / "bedrock").read_bytes()) == grants[:32]
        grants = digest((BUILD / "native/measure-bedrock").read_bytes()) + grants[32:]
    (build / "grants").write_bytes(grants[:64] + digest(source) + grants[96:224] + digest(compiler))
    listing = (BUILD / "initramfs.list").read_text()
    if version == "llvm":
        # Swap the complete worker manifest, including its SDK identity.
        native = (BUILD / "cc-files").read_text()
        assert listing.count(native) == 1
        listing = listing.replace(native, (BUILD / "llvm-files").read_text())
        identity = (BUILD / "llvm-files.digest").read_bytes()
    else:
        service, = re.findall(r"^file /cc-service (\S+) ", listing, re.M)
        identity = sdk_id(sdk, Path(service).read_bytes())
        if installed:
            assert not (BUILD / "cc-files.objects").read_bytes()
            assert "/cc/garden-llvm" not in listing
            assert digest(source) == grants[64:96] and digest(compiler) == grants[224:]
            assert identity == (BUILD / "cc-files.digest").read_bytes()
            if not measured:
                shutil.copyfile(BUILD / "initramfs.cpio", build / "initramfs.cpio")
                sign(build)
                return toolchain(source, compiler, identity)
        (build / "identity").write_bytes(identity)
    names = {"/build-grants": "grants", "/apps/init.bin": "apps/init.bin",
             "/apps/source.bin": "apps/source.bin", "/compiler": "compiler.bin"}
    if version != "llvm":
        names["/cc-sdk"] = "identity"
    lines = []
    for row in listing.splitlines():
        fields = row.split()
        name = fields[1]
        if measured and name == "/init":
            fields[2] = "_build/native/measure-bedrock"
        if name in names:
            fields[2] = str(build / names[name])
        lines.append(" ".join(fields))
    listing = build / "image.list"
    listing.write_text("\n".join(lines) + "\n")
    with (build / "initramfs.cpio").open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
    sign(build)
    return toolchain(source, compiler, identity)


def memory(log, child):
    """Read the compiler cell and supervisor RSS peaks at reap in KiB."""
    values = {}
    for key, label in (("rss", b"reaped"), ("supervisor", b"supervisor")):
        peaks = re.findall(label + rb" KiB (\d+)", log)
        assert len(peaks) == int(child), log[-1000:]
        if peaks:
            values[key] = int(peaks[0])
    return values


def sign(build):
    # Reuse the built runner and sign only its test copy. Both checks in
    # compilerboot.swift (runner kernel and initrd) therefore apply.
    b = build.relative_to(ROOT)
    c = b / "Garden.app/Contents/MacOS"
    subprocess.run(["gmake", "-s", "B=" + str(b), "-o", b / "initramfs.cpio",
                    "-W", b / "initramfs.cpio", "-o", c / "GardenVM", "-o", c / "garden",
                    b / "Garden.app.ok"], check=True)


def browser():
    """A minimal web image under _build/web/native, separate from garden.cpio."""
    subprocess.run([*MAKE, "TARGET=web", "-j8", "web-compiler", "guest-browser"], check=True)
    web = BUILD / "web"
    assert (WEB / "frozen.bin").read_bytes() == (web / "apps/source.bin").read_bytes()
    assert sdk_id(WEB, (WEB / "cc-service").read_bytes()) == (web / "cc-files.digest").read_bytes()
    files = {
        "/init": web / "bedrock", "/cell": web / "cell-launcher",
        "/system-assets": BUILD / "system-assets", "/cc-service": WEB / "cc-service",
        "/cc-sdk": web / "cc-files.digest", "/cc/objects": web / "cc-files.objects",
        "/cc/licenses/musl.txt": ROOT / "linux/compiler/musl-COPYRIGHT",
        "/build-grants": web / "build-grants", "/compiler": WEB / "compiler.bin",
        "/garden/_build/apps/init.bin": WEB / "init.bin",
        "/garden/_build/apps/gateway.g.bin": WEB / "gateway.bin",
        "/garden/_build/apps/source.bin": WEB / "frozen.bin",
    }
    lines = ["nod /dev/console 0600 0 0 c 5 1"]
    dirs = {"/dev", "/proc", "/cc/job"}
    for name in files:
        dirs.update(str(parent) for parent in Path(name).parents if str(parent) != "/")
    lines = [f"dir {d} 0755 0 0" for d in sorted(dirs)] + lines
    for name, path in files.items():
        mode = "0555" if name in ("/init", "/cell", "/cc-service") else "0400"
        lines.append(f"file {name} {path.relative_to(ROOT)} {mode} 0 0")
    listing = WEB / "browser.list"
    listing.write_text("\n".join(lines) + "\n")
    with (WEB / "browser.cpio").open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
    # All three programs are booted explicitly. None uses a blob slot.
    (WEB / "resource-programs").write_bytes(b"")


def identities(runtime, build, profile):
    """Same store and source across compiler, target, and runtime changes."""
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text(r'''fn main = {
  let t = monotime ()
  var b = buffer int
  push b 42
  print "native result " b[0] " " (monotime () >= t) "\n"
}
''')
    code = first = None
    large = {}
    tools = set()
    profiles = {}
    with runtime["instance"](profile, build) as (_, console, garden):
        # Change the application compiler, repeat the new selection and
        # roll back to the original compiler with the same store.
        for sdk, version in ((MAC, "normal"), (MAC, "frozen"), (MAC, "frozen"),
                             (MAC, "normal"), (MAC, "small"), (WEB, "normal")):
            toolchain = image(build, sdk, version)
            hit = toolchain in tools
            tools.add(toolchain)
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            if code is None:
                garden("src", "import", tree)
                garden("src", "open", "main", "trial")
                garden("src", "put", "trial", "sys.runtime", stdin=runtime["EDIT"])
            app = "probe.main"
            program = re.findall(runtime["HASH"], garden("src", "hash", "main", app))[1]
            code = code or program
            assert code == program

            def jobs():
                return re.findall(rb"native: build ([a-f0-9]{64}) ([a-f0-9]{64})", console.read_bytes())

            def job(action, tool, miss, key=code):
                before = jobs()
                answer = action()
                after = before + ([(key.encode(), tool.hex().encode())] if miss else [])
                if miss:
                    runtime["wait"](lambda: len(jobs()) > len(before), "the job on the console")
                assert jobs() == after, (jobs(), after)
                return answer

            def export(name):
                return Path(garden("src", "build", name).splitlines()[-1]).read_bytes()

            data = job(lambda: export(app), toolchain, not hit)
            assert job(lambda: export(app), toolchain, False) == data
            assert data[-140:-132] == b"GRNPRG4\0" and data[-132:-100].hex() == code
            assert data[20:24] == (sdk.parent / "target.bin").read_bytes()[:4]
            assert data[24:56] == digest((sdk.parent / "linker/runtime.bin").read_bytes())
            first = first or data
            assert (data == first) == (sdk == MAC)
            selected = set()
            for snapshot in ("main", "trial"):
                assert re.findall(runtime["HASH"], garden("src", "hash", snapshot, app))[1] == code
                r = garden("src", "runtime", snapshot)
                selected.add(r)
                if sdk == WEB:
                    # Init runs the Mac profile. Reject the cross-compiled
                    # runtime before handing out addresses or starting a job.
                    job(lambda: garden("start", app, "check", "runtime=" + r, ok=False),
                        toolchain, False)
                    continue
                linked = digest(b"garden-link-v1" + toolchain + bytes.fromhex(r))

                def run():
                    at = console.stat().st_size
                    result = garden("start", app, "check", "runtime=" + r, "at=" + snapshot)
                    runtime["wait"](lambda: b"native result 42 true" in console.read_bytes()[at:],
                                    "native probe")
                    return re.search("linked (" + runtime["HASH"] + ")", result)[1]

                binary = job(run, linked, not hit)
                assert job(run, linked, False) == binary
            assert len(selected) == 2 and profiles.setdefault(sdk, selected) == selected
            # Exercise both value boot and a one-way channel with a
            # bound namespace. Compare their exact program and boot keys
            # against an independent traversal of the checked source.
            for name, named, direction in (("tests.entry_bytes.main", 0, 1), ("tests.prog_writer.main", 1, 4),
                                           ("tests.fs_namespace.main", 1, 4)):
                root, = dependencies.closure(name, tree)
                key = re.findall(runtime["HASH"], garden("src", "hash", "main", name))[1]
                assert root.digest.hex() == key

                artifact = job(lambda: export(name), toolchain, not hit, key)
                assert job(lambda: export(name), toolchain, False, key) == artifact
                dependencies.verify(root, artifact)
                assert struct.unpack_from("<HH", artifact, -68) == (named, direction)
                flags, = struct.unpack_from("<I", artifact, 4)
                if name == "tests.fs_namespace.main":
                    assert flags == 1  # Private records require the default writer.
                elif named:
                    # Two namespaces, one entry. Read both and write
                    # only the default one. The binding name is shared.
                    offset = flags - 0x40000000
                    assert 64 <= offset <= len(artifact) - 140 - 81 and offset % 4 == 0
                    assert struct.unpack_from("<IIII", artifact, offset) == (2, 1, 3, 1)
                    assert artifact[offset + 16:offset + 81] == b"shared".ljust(65, b"\0")
                else:
                    assert flags == 0
            # Keep the whole graph resident while the child expands and
            # lowers the two largest programs. Reopen both after reboot.
            if version == "frozen":
                for name, path in (("sys.home.main", "apps/home.g.bin"),
                                   ("tests.compiler.scan.main", "tests/compiler/scan.g.bin")):
                    control = (BUILD / path).read_bytes()
                    key = control[-132:-100].hex()
                    artifact = job(lambda: export(name), toolchain, not hit, key)
                    assert artifact[-140:] == control[-140:], name
                    assert large.setdefault(name, artifact) == artifact, name
                    print(name, len(artifact), digest(artifact).hex(), flush=True)
            # One flat probe, two linked probes, three entry shapes and two large builds.
            frozen = console.read_bytes().count(b"native: checking frozen application")
            assert frozen == (8 if version == "frozen" and not hit else 0), frozen
            garden("halt")
            assert b"cc-service: build " not in console.read_bytes()
            print("program", code, "toolchain", toolchain.hex(), "runtime digests", sorted(selected),
                  "hit" if hit else "miss", flush=True)
    assert len(tools) == 4 and not profiles[MAC] & profiles[WEB]


def recovery(runtime, build, profile):
    """Exercise both toolchains against a single offline store and cache key."""
    edit = runtime["APP"].replace("garden runtime sentinel", "Garden runtime sentinel")
    app = "probe.main"
    with runtime["instance"](profile, build) as (_, console, garden):
        def boot(version, sdk=MAC):
            tool = image(build, sdk, version)
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            print(version, tool.hex(), flush=True)
            return tool

        def run(snapshot, visit, byte, tool, miss):
            code = re.findall(runtime["HASH"], garden("src", "hash", snapshot, app))[1]
            at = console.stat().st_size
            result = garden("start", app, "edit", selected, "at=" + snapshot)
            binary = re.search("linked (" + runtime["HASH"] + ")", result)[1]
            output = f"runtime visit {visit} byte {byte}"
            runtime["wait"](lambda: output.encode() in console.read_bytes()[at:], output)
            log = console.read_bytes()[at:]
            linked = digest(b"garden-link-v1" + tool + bytes.fromhex(page))
            jobs = re.findall(rb"native: build (\w+) (\w+)", log)
            expected = [(code.encode(), linked.hex().encode())]
            assert jobs == (expected if miss and tool != llvm else []), log[-1000:]
            assert log.count(b"cc-service: build ") == int(miss and tool == llvm), log[-1000:]
            print(output, binary, "miss" if miss else "hit", flush=True)
            return binary

        # Import with the previous LLVM reader. Upgrade to the installed
        # compiler, then test recovery with the same LLVM image and disk.
        llvm = boot("llvm")
        # Leave only the stored graph for editing and recovery.
        with tempfile.TemporaryDirectory(dir=profile) as tmp:
            tree = Path(tmp) / "src"
            shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
            (tree / "probe.g").write_text(runtime["APP"])
            garden("src", "import", tree)
        page = garden("src", "runtime")
        selected = "runtime=" + page
        original = run("main", 1, 103, llvm, True)
        garden("pin", "rollback", original)
        garden("halt")
        installed = boot("frozen")
        assert installed != llvm
        first = run("main", 2, 103, installed, True)
        assert first != original
        garden("src", "open", "main", "trial")
        garden("src", "put", "trial", "probe", stdin=edit)
        changed = garden("src", "hash", "trial", app)
        assert changed != garden("src", "hash", "main", app)
        second = run("trial", 3, 71, installed, True)
        assert second != first
        garden("halt")

        assert boot("frozen") == installed
        assert run("trial", 4, 71, installed, False) == second
        garden("halt")
        alternate = MAC.with_name("reordered")
        old, new = (MAC / "sdk").read_bytes(), (alternate / "sdk").read_bytes()
        assert old != new
        assert (MAC / "frozen.bin").read_bytes().replace(old, new) == (alternate / "frozen.bin").read_bytes()
        reordered = boot("frozen", alternate)
        assert reordered not in (installed, llvm)
        other = run("trial", 5, 71, reordered, True)
        assert other != second
        assert run("trial", 6, 71, reordered, False) == other
        garden("halt")
        # A broken upgrade. This compiler expects a checked stream where the
        # reader supplies a frozen source closure.
        broken = boot("incompatible")
        assert broken not in (installed, llvm, reordered)
        failure = garden("start", app, "edit", selected, "at=trial", ok=False)
        assert "bad checked input header" in failure, failure
        assert "pin app/edit: " + other in garden("binaries")
        runtime["wait"](lambda: b"native: build " in console.read_bytes(), "the refused job on the console")
        log = console.read_bytes()
        code = re.findall(runtime["HASH"], changed)[1]
        linked = digest(b"garden-link-v1" + broken + bytes.fromhex(page))
        assert re.findall(rb"native: build (\w+) (\w+)", log) == [(code.encode(), linked.hex().encode())]
        assert b"cc-service: build " not in log
        garden("halt")

        assert boot("llvm") == llvm
        assert garden("src", "hash", "trial", app) == changed
        rebuilt = run("trial", 7, 71, llvm, True)
        assert rebuilt != second
        assert run("trial", 8, 71, llvm, False) == rebuilt
        assert run("main", 9, 103, llvm, False) == original
        garden("collect")
        assert "pin app/edit: " + original in garden("binaries")
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "buildport=0",
               "_build/apps/gateway.g.bin")
        garden("start", original, "edit")
        runtime["wait"](lambda: b"runtime visit 10 byte 103" in console.read_bytes(), "offline rollback")
        assert b"cc-service:" not in console.read_bytes() and b"native: build " not in console.read_bytes()
        print("Recovered the edit, saved count and pinned original", flush=True)


def appliance(runtime, build, profile):
    """Stage with the G compiler, then boot with only the retained selection."""
    tree = profile / "src"
    tree.mkdir()
    shutil.copy("src/prelude.g", tree)
    shutil.copy("src/sys/platform.g", tree)
    shutil.copy("tests/fixtures/g4/system.g", tree)
    shutil.copy("tests/fixtures/bootstrap/offline/child.g", tree)
    shutil.copyfile(BUILD / "bedrock", build / "bedrock")
    tool = image(build, MAC, "frozen")
    with runtime["instance"](profile, build) as (_, console, garden):
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        root, code = re.findall(runtime["HASH"], garden("src", "hash", "main", "system.main"))
        child = re.findall(runtime["HASH"], garden("src", "hash", "main", "child.main"))[1]
        trial = garden("stage", root)
        assert f"trial: root {root}, attempts 0" in trial and code in trial, trial
        binary = re.search(f"G root code and binary: {code} (" + runtime["HASH"] + ")", trial)[1]
        garden("halt")
        log = console.read_text()
        assert sorted(re.findall(r"native: build (\w+) (\w+)", log)) == sorted(
            [(code, tool.hex()), (child, tool.hex())]), log[-1500:]
        assert "cc-service: build" not in log

        # Leave the staging image, CLI and source tree outside the share.
        # Neither a compiler service nor a fallback application is present.
        listing = profile / "appliance.list"
        keep = {"/init", "/cell", "/dev", "/dev/console", "/garden", "/proc"}
        lines = (BUILD / "initramfs.list").read_text().splitlines()
        listing.write_text("".join(row + "\n" for row in lines if row.split()[1] in keep))
        ramdisk = profile / "appliance.cpio"
        with ramdisk.open("wb") as out:
            subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
        share = profile / "empty"
        share.mkdir()
        for visit in (1, 2):
            result = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", ramdisk,
                                     "console=hvc0 share=garden driver_async_probe=virtio-pci system=" + root,
                                     "2048", "4", f"share={share}", f"disk={profile}/disk.img"],
                                    env=dict(os.environ, GARDEN_BUILD_PORT="0"),
                                    text=True, capture_output=True, timeout=60)
            log = result.stdout + result.stderr
            assert result.returncode == 0 and f"the root {root} in slot trial" in log, log
            assert f"G root code {code}, binary {binary}" in log, log
            assert re.findall(r"offline: visit (\d+)", log) == [str(visit)], log
            assert "init: G root ready" in log, log
            assert "cc-service:" not in log and "native: " not in log and ": fault:" not in log, log
            print("appliance", root, "visit", visit, flush=True)


def prepare(target, *more):
    """Build what the images below consist of besides gmake's own results."""
    subprocess.run([*MAKE, "_build/native/export", "guest-input", *more], check=True)
    subprocess.run([*MAKE, "TARGET=web", "guest-input"], check=True)
    subprocess.run([*MAKE, target], check=True)


@contextmanager
def fixture(*, measured=False, target="guest-compiler"):
    prepare(target, *(["_build/native/measure-bedrock"] if measured else []))
    sys.path.insert(0, str(ROOT / "tests"))
    runtime = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
    with private_build() as build:
        yield runtime, build


@contextmanager
def private_build():
    with tempfile.TemporaryDirectory(dir=BUILD) as private:
        build = Path(private) / "_build"
        (build / "apps").mkdir(parents=True)
        (build / "linux").mkdir()
        for name in ("linux/Image", "apps/gateway.g.bin"):
            shutil.copyfile(BUILD / name, build / name)
        shutil.copytree(BUILD / "Garden.app", build / "Garden.app", symlinks=True)
        yield build


def main():
    with fixture(target="guest-reordered") as (runtime, build):
        with tempfile.TemporaryDirectory() as tmp:
            dependencies.check(Path(tmp))
        # The disposable profile must be outside the runner's file share
        # for the same cache key to authenticate all six boots.
        with tempfile.TemporaryDirectory(dir=BUILD) as profile:
            identities(runtime, build, Path(profile))
        with tempfile.TemporaryDirectory(dir=BUILD) as profile:
            recovery(runtime, build, Path(profile))
        with tempfile.TemporaryDirectory(dir=BUILD) as profile:
            appliance(runtime, build, Path(profile))
        for version in ("llvm", "normal", "frozen"):
            image(build, MAC, version)
            with tempfile.TemporaryDirectory(dir=BUILD) as profile:
                runtime["exercise"](Path(profile), build, native=version != "llvm", checked=version == "normal")


if __name__ == "__main__":
    if sys.argv[1:] == ["browser"]:
        browser()
    elif len(sys.argv) == 1:
        main()
    else:
        sys.exit("usage: source.py [browser]")
