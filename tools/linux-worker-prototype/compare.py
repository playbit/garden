"""Build pinned Mac references, then compare fresh Linux outputs from a disposable VM."""
import argparse
import hashlib
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
RELEASE = BUILD / "release-sdk"
CASES = {"hello": "tests.hello.main", "home": "sys.home.main"}


def prepare(trial):
    sdk = trial / "sdk"
    sdk.mkdir()
    (sdk / "out").mkdir()
    objects = subprocess.check_output(
        ["gmake", "-s", "--eval=probe-objects: ; @echo $(CELL_OBJS)", "probe-objects"],
        text=True).split()
    subprocess.run(["gmake", "_build/lang", "_build/release-sdk/garden-llvm", "_build/release-sdk/cell/cell.ld",
                    *["_build/release-sdk/" + o for o in objects]], check=True)
    (sdk / "objects").write_text("".join(p + "\n" for p in objects))
    for name in [*objects, "cell/cell.ld"]:
        (sdk / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(RELEASE / name, sdk / name)
    pin = dict(line.split("=", 1) for line in (ROOT / "deps/llvm/package").read_text()
               .splitlines() if line.startswith(("url=", "sha256=")))
    package = BUILD / "deps" / ("llvm-" + pin["sha256"])
    driver = package / "bin/llvm"
    flags = (package / "cell.flags").read_text().split()
    resource, = (package / "lib/clang").iterdir()
    for name, program in CASES.items():
        src = name + ".c"
        with (sdk / src).open("wb") as f:
            subprocess.run(["tools/build-app.sh", "--emit", "_build/lang", "src", program],
                           stdout=f, check=True)
        depfile = subprocess.check_output(
            [driver, "clang", "--no-default-config", "-resource-dir", resource, *flags,
             "-M", sdk / src], env={}, text=True)
        for word in depfile.replace("\\\n", " ").split()[1:]:
            p = Path(word)
            if p.is_relative_to(sdk):
                continue
            dest = Path("lib/clang") / resource.name / p.relative_to(resource) if p.is_absolute() else p
            (sdk / dest).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(p, sdk / dest)
        obj = "out/" + name + ".o"
        binary = "out/" + name + ".bin"
        helper = RELEASE / "garden-llvm"
        subprocess.run([helper, "cc", "-c", src, "-o", obj], cwd=sdk, env={}, check=True)
        subprocess.run([helper, "link", *objects, obj, "-o", binary], cwd=sdk, env={}, check=True)


def run_guest(trial, worker, probe, runner):
    sdk = trial / "sdk"
    guest = Path(tempfile.mkdtemp(prefix="guest-", dir=trial))
    records = ["dir /export 0755 0 0", "dir /dev 0755 0 0", "nod /dev/console 0600 0 0 c 5 1",
               f"file /init {probe.resolve()} 0755 0 0",
               f"file /garden-llvm {worker.resolve()} 0755 0 0"]
    for p in sorted(sdk.rglob("*")):
        rel = p.relative_to(sdk)
        if p.is_dir():
            records.append(f"dir /{rel} 0755 0 0")
        elif rel.parts[0] != "out":
            records.append(f"file /{rel} {p} 0444 0 0")
    manifest = guest.parent / (guest.name + ".list")
    manifest.write_text("\n".join(records) + "\n")
    image = manifest.with_suffix(".cpio")
    with image.open("wb") as f:
        subprocess.run([BUILD / "linux/gen_init_cpio", manifest], stdout=f, check=True)
    with (guest / "console.log").open("wb") as f:
        result = subprocess.run([runner, BUILD / "linux/Image", image, "console=hvc0",
                        "2048", "4", "share=" + str(guest)], stdout=f,
                       stderr=subprocess.STDOUT, timeout=150)
    log = (guest / "console.log").read_text(errors="replace")
    print(log, end="")
    result.check_returncode()
    if "worker probe passed" not in log.splitlines():
        raise RuntimeError("guest build failed")
    for name in CASES:
        for suffix in (".o", ".bin"):
            file = name + suffix
            mac = (sdk / "out" / file).read_bytes()
            linux = (guest / file).read_bytes()
            if mac != linux:
                raise RuntimeError(f"{file} differs; outputs retained in {guest} and {sdk / 'out'}")
            print(f"{file} MATCH {len(linux)} bytes {hashlib.sha256(linux).hexdigest()}")
    print(f"Guest artifacts: {guest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path, help="unique directory for this SDK and run")
    parser.add_argument("--runner", type=Path, default=BUILD / "vzrun")
    parser.add_argument("--guest", nargs=2, metavar=("WORKER", "PROBE"), type=Path)
    args = parser.parse_args()
    trial = args.trial.resolve()
    os.chdir(ROOT)
    if args.guest:
        run_guest(trial, *args.guest, args.runner)
    else:
        trial.mkdir(parents=True, exist_ok=True)
        prepare(trial)
