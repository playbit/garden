"""Exercise Source's production cache protocol in a disposable test image.

Keep init, Bedrock and the runner's manifest checks. The existing Linux
worker supplies its normal startup grant and receives no compiler input.
The test image omits LLVM and its SDK. Source starts a G compiler child for
each actual job. Only the private test bundle signs this image.
"""
from contextlib import contextmanager
import hashlib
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
MAKE = ["gmake", "-s", "-f", "Makefile"]
for script in ("hello", "linker", "source"):
    MAKE.extend(["-f", f"tests/compiler/{script}.mk"])


def sdk(directory):
    manifest = directory.parent / "linker"

    def read(name):
        return [Path(p).read_bytes() for p in (manifest / name).read_text().splitlines()]

    files = read("objects") + [b""] + read("support")
    (directory / "sdk").write_bytes(b"".join(struct.pack("<I", len(b)) + b for b in files))
    (directory / "sdk.S").write_text(f"""\
.section .rodata
.global sdk, sdk_end, page, page_end, target
sdk: .incbin "{directory}/sdk"
sdk_end:
page: .incbin "{manifest}/runtime.bin"
page_end:
target: .incbin "{directory.parent}/target.bin"
""")


def digest(blob):
    return hashlib.sha256(blob).digest()


def sdk_id(sdk, service, manifest):
    objects = [service, manifest, (sdk / "sdk").read_bytes(), (sdk.parent / "target.bin").read_bytes(),
               (sdk.parent / "linker/runtime.bin").read_bytes()]
    return digest(b"garden-native-test-v1\0" + b"".join(map(digest, objects)))


def image(build, sdk, version, *, measured=False):
    """Repack the private image with the exact init and Source test binaries."""
    init = (BUILD / "apps/init.bin").read_bytes()
    source = (sdk / (version + ".bin")).read_bytes()
    (build / "apps/init.bin").write_bytes(init)
    (build / "apps/source.bin").write_bytes(source)
    grants = (BUILD / "build-grants").read_bytes()
    assert len(grants) == 224
    assert digest(init) == grants[32:64]
    if measured:
        assert digest((BUILD / "bedrock").read_bytes()) == grants[:32]
        grants = digest((BUILD / "native/measure-bedrock").read_bytes()) + grants[32:]
    (build / "grants").write_bytes(grants[:64] + digest(source) + grants[96:])
    names = {"/build-grants": "grants", "/cc-sdk": "identity",
             "/apps/init.bin": "apps/init.bin", "/apps/source.bin": "apps/source.bin"}
    lines = []
    for row in (BUILD / "initramfs.list").read_text().splitlines():
        fields = row.split()
        name = fields[1]
        if name.startswith("/cc/") and name not in ("/cc/job", "/cc/objects"):
            continue
        if measured and name == "/init":
            fields[2] = "_build/native/measure-bedrock"
        if name == "/cc-service":
            service = Path(fields[2]).read_bytes()
        if name in names:
            fields[2] = str(build / names[name])
        lines.append(" ".join(fields))
    identity = sdk_id(sdk, service, (BUILD / "cc-files.objects").read_bytes())
    (build / "identity").write_bytes(identity)
    listing = build / "image.list"
    listing.write_text("\n".join(lines) + "\n")
    with (build / "initramfs.cpio").open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", listing], check=True, stdout=out)
    sign(build)
    return digest(b"garden-g2-v1" + digest(source) + identity)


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
    subprocess.run([*MAKE, "TARGET=web", "guest-input"], check=True)
    subprocess.run([*MAKE, "TARGET=web", "guest-browser"], check=True)
    web = BUILD / "web"
    (WEB / "objects").write_bytes(b"")
    (WEB / "identity").write_bytes(sdk_id(WEB, (WEB / "cc-service").read_bytes(), b""))
    # Only this test's bootstrap binaries differ. Reuse the checked role
    # identities. As in the Mac test, no G bootstrap binary is started.
    hashes = [digest(p.read_bytes()) for p in (web / "bedrock", WEB / "init.bin", WEB / "frozen.bin")]
    grants = (BUILD / "build-grants").read_bytes()
    assert len(grants) == 224
    (WEB / "grants").write_bytes(b"".join(hashes) + grants[96:])
    files = {
        "/init": web / "bedrock", "/cell": web / "cell-launcher",
        "/system-assets": BUILD / "system-assets", "/cc-service": WEB / "cc-service",
        "/cc-sdk": WEB / "identity", "/cc/objects": WEB / "objects",
        "/cc/licenses/musl.txt": ROOT / "linux/compiler/musl-COPYRIGHT",
        "/build-grants": WEB / "grants",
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
    """A bad compiler must leave the edit and the saved value recoverable."""
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text(runtime["APP"])
    edit = runtime["APP"].replace("garden runtime sentinel", "Garden runtime sentinel")
    app = "probe.main"
    with runtime["instance"](profile, build) as (_, console, garden):
        def boot(version):
            tool = image(build, MAC, version)
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            return tool

        def run(snapshot, output):
            at = console.stat().st_size
            garden("start", app, "edit", selected, "at=" + snapshot)
            runtime["wait"](lambda: output in console.read_bytes()[at:], output.decode())
            log = console.read_bytes()[at:]
            assert log.count(b"native: build ") == 1 and b"cc-service: build " not in log

        previous = boot("frozen")
        garden("src", "import", tree)
        selected = "runtime=" + garden("src", "runtime")
        run("main", b"runtime visit 1 byte 103")
        garden("src", "open", "main", "trial")
        garden("src", "put", "trial", "probe", stdin=edit)
        changed = garden("src", "hash", "trial", app)
        assert changed != garden("src", "hash", "main", app)
        garden("halt")

        candidate = boot("incompatible")
        assert candidate != previous
        failure = garden("start", app, "edit", selected, "at=trial", ok=False)
        assert "bad checked input header" in failure, failure
        assert console.read_bytes().count(b"native: build ") == 1
        assert b"cc-service: build " not in console.read_bytes()
        garden("halt")

        restored = boot("frozen")
        assert restored == previous
        assert garden("src", "hash", "trial", app) == changed
        run("trial", b"runtime visit 2 byte 71")
        print("Recovered the edited program and its saved count", flush=True)


@contextmanager
def fixture(*, measured=False, frozen=False):
    targets = ["_build/native/measure-bedrock"] if measured else []
    subprocess.run([*MAKE, "_build/native/export", "guest-input", *targets], check=True)
    subprocess.run([*MAKE, "TARGET=web", "guest-input"], check=True)
    subprocess.run([*MAKE, "guest-frozen" if frozen else "guest-compiler"], check=True)
    sys.path.insert(0, str(ROOT / "tests"))
    runtime = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
    with tempfile.TemporaryDirectory(dir=BUILD) as private:
        build = Path(private) / "_build"
        (build / "apps").mkdir(parents=True)
        (build / "linux").mkdir()
        for name in ("linux/Image", "apps/gateway.g.bin"):
            shutil.copyfile(BUILD / name, build / name)
        shutil.copytree(BUILD / "Garden.app", build / "Garden.app", symlinks=True)
        yield runtime, build


def main():
    with fixture(frozen=True) as (runtime, build):
        with tempfile.TemporaryDirectory() as tmp:
            dependencies.check(Path(tmp))
        # The disposable profile must be outside the runner's file share
        # for the same cache key to authenticate all six boots.
        with tempfile.TemporaryDirectory(dir=BUILD) as profile:
            identities(runtime, build, Path(profile))
        with tempfile.TemporaryDirectory(dir=BUILD) as profile:
            recovery(runtime, build, Path(profile))
        for version in ("normal", "frozen"):
            image(build, MAC, version)
            with tempfile.TemporaryDirectory(dir=BUILD) as profile:
                runtime["exercise"](Path(profile), build, native=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["sdk"]:
        sdk(Path(sys.argv[2]))
    elif sys.argv[1:] == ["browser"]:
        browser()
    else:
        main()
