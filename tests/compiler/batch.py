"""The compiler image and tools/native-build.py. Run after gmake native-seed
and gmake TARGET=web native-seed.

Build Hello, Home and the compiler, rebuild the image's own cell with itself
and compare every byte. Then plant a fault, a hang and a hoard in the compiler
cell. Check that the first two cost one job each, and that the hoard, or a
fault in the cell that reads the source, fails the batch. No batch leaves a
stale result. A VM that is kept serves the next batch, unless it has another
compiler, is in use, had a job refused or lost its driver.
"""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

SEED = Path("_build/native/seed")
WEB = Path("_build/web/native")
HELLO, HOME, COMPILER = "tests.hello.main", "sys.home.main", "sys.compiler.guest.compile_job"
PLANT = '''  let input = map slice byte job.input
  for i in 0..job.length - 11 {
    if compiler.lex.same input[i..i + 11] "PLANT_FAULT" then assert false
    if compiler.lex.same input[i..i + 11] "PLANT_HANGS" then { loop { } }
    if compiler.lex.same input[i..i + 11] "PLANT_HOARD" then {
      var hoard = buffer int
      loop { push hoard 1 }
    }
  }
'''
READER = '''        var why = buffer byte
        if compiler.lex.same held.bytes[0..held.size] "cases.reader" then assert false
'''
CASES = '''fn good = print "good\\n"
fn last = print "last\\n"
fn fault = print "PLANT_FAULT\\n"
fn hang = print "PLANT_HANGS\\n"
fn reader = {}
fn hoard = print "PLANT_HOARD\\n"
fn wrong = { let _ = 1 + "a string" }
'''


def command(out, roots, *options, tree="src"):
    return [sys.executable, "tools/native-build.py", "--tree", tree, "--out", out, *options, *roots]


def build(out, roots, *options, status=0, **kwargs):
    run = subprocess.run(command(out, roots, *options, **kwargs), capture_output=True, text=True, timeout=300)
    assert run.returncode == status, (roots, run.returncode, run.stderr)
    return results(out)


def results(out):
    return {path.name: path.read_bytes() for path in out.iterdir()}


def image(path, first, line=()):
    """The compiler image with another /batch, or a program alone."""
    listing = (SEED / "image.list").read_text()
    assert f" {SEED}/batch.bin " in listing
    path.with_suffix(".list").write_text(listing.replace(f" {SEED}/batch.bin ", f" {first} "))
    with path.open("wb") as out:
        subprocess.run(["_build/linux/gen_init_cpio", "-t", "0", path.with_suffix(".list")], check=True, stdout=out)
    return path


def stale(out, roots):
    out.mkdir()
    for root in roots:
        for suffix in (".bin", ".err"):
            (out / (root + suffix)).write_text("stale")
    return out


def rebuild(tmp):
    """The image's cell compiles itself, and the result does so again."""
    first = build(tmp / "first", ["batch.main"], tree=SEED / "src")["batch.main.bin"]
    again = image(tmp / "again.cpio", tmp / "first/batch.main.bin")
    with ThreadPoolExecutor() as pool:
        second = pool.submit(build, tmp / "second", ["batch.main"], "--image", again, tree=SEED / "src")
        programs = pool.submit(build, tmp / "native", [HELLO, HOME, COMPILER], "--image", again)
        assert second.result() == {"batch.main.bin": first}
        return programs.result()


def planted(tmp):
    """A compiler image that faults, hangs or hoards memory on a marked program."""
    tree = tmp / "planted"
    shutil.copytree(SEED / "src", tree)
    text = (tree / "batch.g").read_text()
    for plant in (PLANT, READER):
        line = plant.splitlines(True)[0]
        assert text.count(line) == 1, line
        text = text.replace(line, plant)
    (tree / "batch.g").write_text(text)
    build(tmp / "plant", ["batch.main"], tree=tree)
    (tree / "cases.g").write_text(CASES)
    cpio = image(tmp / "plant.cpio", tmp / "plant/batch.main.bin")
    with ThreadPoolExecutor() as pool:
        for check in [*(pool.submit(f, tmp, tree, cpio) for f in (recovery, reader, shortage, kept, kept_ends, idle)),
                      *(pool.submit(killed, tmp, tree, cpio, victim) for victim in ("vm", "driver"))]:
            check.result()


def recovery(tmp, tree, cpio):
    control = build(tmp / "control", ["cases.good", "cases.last"], tree=tree)
    for jobs in ("1", "4"):
        roots = ["cases." + name for name in ("fault", "good", "missing", "wrong", "hang", "last")]
        out = build(stale(tmp / ("recovery" + jobs), roots), roots, "--image", cpio, "--jobs", jobs,
                    "--deadline", "5", status=1, tree=tree)
        assert {k: v for k, v in out.items() if k.endswith(".bin")} == control, out.keys()
        errors = {k: v.decode() for k, v in out.items() if k.endswith(".err")}
        assert len(errors) == 4, errors
        for name, text in (("fault", "the compiler cell faulted"), ("hang", "passed its deadline"),
                           ("missing", "no such definition"), ("wrong", "E008")):
            assert text in errors[f"cases.{name}.err"], (name, errors)


def reader(tmp, tree, cpio):
    """A fault of the cell that reads the source is no program's."""
    roots = ["cases.reader", "cases.good"]
    assert build(stale(tmp / "reader", roots), roots, "--image", cpio, status=2, tree=tree) == {}


def shortage(tmp, tree, cpio):
    """A compiler cell runs out of memory. That fails the batch and refuses
    no program. The cell fills one data stack, which holds 2 GiB, so any VM
    with less runs out, however little the compiler itself needs."""
    roots = ["cases.good", "cases.hoard"]
    out = stale(tmp / "shortage", roots)
    run = subprocess.run(command(out, roots, "--image", cpio, "--jobs", "1", "--memory", "1024", tree=tree),
                         capture_output=True, text=True, timeout=300)
    assert run.returncode == 2 and "native-build: a cell ran out of memory" in run.stderr, run
    kept = results(out)
    assert list(kept) == ["cases.good.bin"] and kept["cases.good.bin"] != b"stale", list(kept)


def killed(tmp, tree, cpio, victim):
    """The VM or the driver dies in the second job. The first keeps its
    whole result, and no VM outlives the driver."""
    roots = ["cases.good", "cases.hang", "cases.last"]
    out = stale(tmp / ("killed-" + victim), roots)
    with subprocess.Popen(command(out, roots, "--image", cpio, "--jobs", "1", "--deadline", "10", tree=tree),
                          stderr=subprocess.PIPE, text=True) as driver:
        deadline = time.monotonic() + 60
        good = out / "cases.good.bin"
        while not good.exists() or good.read_bytes() == b"stale":
            assert time.monotonic() < deadline and driver.poll() is None
            time.sleep(.05)
        children = subprocess.check_output(["pgrep", "-P", str(driver.pid), "vzrun"], text=True).split()
        assert len(children) == 1
        line = subprocess.check_output(["ps", "-ww", "-o", "command=", "-p", *children], text=True)
        disk = Path(re.search(r" disk=(/tmp/gbuild-\w+/store) ", line)[1])
        subprocess.run(["kill", "-9", *(children if victim == "vm" else [str(driver.pid)])], check=True)
        _, error = driver.communicate(timeout=60)
    if victim == "vm":
        assert driver.returncode == 2 and "native-build: " in error, error
    while subprocess.run(["kill", "-0", *children], capture_output=True).returncode == 0:
        assert time.monotonic() < deadline, "the VM outlived its driver"
        time.sleep(.1)
    if victim == "driver":
        shutil.rmtree(disk.parent)
    assert not disk.exists()
    assert list(results(out)) == ["cases.good.bin"], list(results(out))


def up(record):
    """The process and directory of the VM that a record names, or None."""
    home = record.read_text().split()[1]
    found = subprocess.run(["pgrep", "-f", f"peer={home}/peer "], capture_output=True, text=True).stdout.split()
    assert len(found) < 2, found
    return (found[0], Path(home)) if found else None


def gone(vm, files=False):
    """The VM ended, and left files only if nobody was there to remove them."""
    deadline = time.monotonic() + 30
    while subprocess.run(["kill", "-0", vm[0]], capture_output=True).returncode == 0:
        assert time.monotonic() < deadline, "the kept VM is still there"
        time.sleep(.05)
    assert vm[1].exists() == files, vm


def kept(tmp, tree, cpio):
    """One VM for many batches. Each is of its own tree and gives the bytes
    of a new VM. One with another compiler takes its place."""
    record, other = tmp / "kept.vm", tmp / "kept.src"
    options = ("--image", cpio, "--jobs", "2", "--keep", record)
    want = build(tmp / "kept-want", ["cases.good", "cases.last"], tree=tree)
    shutil.copytree(tree, other)
    text = (other / "cases.g").read_text()
    vms = set()
    for i in range(6):
        out = build(tmp / "kept", ["cases.good", "cases.last"], *options, tree=tree)
        assert out == want
        vms.add(up(record))
        (other / "cases.g").write_text(text.replace("good\\n", f"edit {i}\\n"))
        edited = build(tmp / "kept-edit", ["cases.good", "cases.last"], *options, tree=other)
        assert f"edit {i}".encode() in edited["cases.good.bin"] and edited["cases.last.bin"] == want["cases.last.bin"]
        vms.add(up(record))
    assert len(vms) == 1 and None not in vms, vms
    # The planted compiler faults on this program. Its VM must not serve a
    # build with the stock one, nor the other way around.
    (vm,) = vms
    stock = ("--jobs", "2", "--keep", record)
    assert list(build(tmp / "kept-stock", ["cases.fault"], *stock, tree=tree)) == ["cases.fault.bin"]
    gone(vm)
    vm = up(record)
    assert vm
    assert list(build(tmp / "kept-plant", ["cases.fault"], *options, status=1, tree=tree)) == ["cases.fault.err"]
    gone(vm)
    # One of another size is another VM as well.
    build(tmp / "kept", ["cases.good"], *options, tree=tree)
    vm = up(record)
    build(tmp / "kept", ["cases.good"], "--image", cpio, "--jobs", "1", "--keep", record, tree=tree)
    gone(vm)
    assert up(record)
    build(tmp / "kept", ["cases.missing"], "--image", cpio, "--jobs", "1", "--keep", record, status=1, tree=tree)
    assert up(record) is None


def kept_ends(tmp, tree, cpio):
    """What ends a VM that was to be kept: a batch with a job refused, one
    that ran out of memory, and a driver or a VM that is killed. The next build
    starts another. A VM in use serves nobody else."""
    record = tmp / "ends.vm"
    options = ("--image", cpio, "--jobs", "1", "--memory", "1024", "--deadline", "20", "--keep", record)
    good = lambda: build(tmp / "ends", ["cases.good"], *options, tree=tree) and up(record)
    vm = good()
    out = stale(tmp / "ends-hoard", ["cases.hoard"])
    run = subprocess.run(command(out, ["cases.hoard"], *options, tree=tree), capture_output=True, text=True, timeout=300)
    assert run.returncode == 2 and "native-build: a cell ran out of memory" in run.stderr and not results(out), run
    gone(vm)
    for victim, end in (("driver", "-KILL"), ("driver", "-TERM"), ("vm", "-KILL")):
        vm = good()
        assert vm
        roots = ["cases.last", "cases.hang", "cases.good"]
        out = stale(tmp / f"ends-{victim}{end}", roots)
        last = out / "cases.last.bin"
        with subprocess.Popen(command(out, roots, *options, tree=tree), stderr=subprocess.PIPE, text=True) as driver:
            deadline = time.monotonic() + 60
            while not last.exists() or last.read_bytes() == b"stale":
                assert time.monotonic() < deadline and driver.poll() is None
                time.sleep(.02)
            assert up(record) == vm
            # Somebody else gets a VM of their own meanwhile.
            build(tmp / f"ends-beside{end}", ["cases.good"], *options, tree=tree)
            assert driver.poll() is None and up(record) == vm
            subprocess.run(["kill", end, vm[0] if victim == "vm" else str(driver.pid)], check=True)
            _, error = driver.communicate(timeout=60)
        assert victim == "driver" or driver.returncode == 2 and "native-build: " in error, error
        gone(vm, files=end == "-KILL" and victim == "driver")
        assert list(results(out)) == ["cases.last.bin"], list(results(out))
    # One that is killed while nobody uses it costs the next build nothing.
    vm = good()
    subprocess.run(["kill", "-9", vm[0]], check=True)
    gone(vm, files=True)
    assert good() not in (None, vm) and not vm[1].exists()
    build(tmp / "ends", ["cases.missing"], *options, status=1, tree=tree)
    assert up(record) is None


def idle(tmp, tree, cpio):
    """A VM that hears nothing ends by itself, after a batch and before one."""
    source = tmp / "idle.src"
    shutil.copytree(tree, source)
    text = (source / "batch.g").read_text()
    assert text.count("IDLE Duration = 600sec") == 1
    (source / "batch.g").write_text(text.replace("IDLE Duration = 600sec", "IDLE Duration = 5sec"))
    build(tmp / "idle", ["batch.main"], tree=source)
    short, record = image(tmp / "idle.cpio", tmp / "idle/batch.main.bin"), tmp / "idle.vm"
    build(tmp / "idle", ["cases.good"], "--image", short, "--jobs", "1", "--keep", record, tree=tree)
    vm = up(record)
    spec = importlib.util.spec_from_file_location("driver", "tools/native-build.py")
    driver = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(driver)
    with (tmp / "silent").open("wb") as disk, tempfile.TemporaryDirectory(dir="/tmp", prefix="gbuild-") as home:
        disk.truncate(1 << 30)
        silent = subprocess.run([driver.SEED / "vzrun", driver.KERNEL, short, driver.LINE, "1024", "1", f"disk={disk.name}",
                                 f"peer={home}/peer", "timeout=90"], stdin=subprocess.DEVNULL, capture_output=True, text=True)
    assert "the host went away" in silent.stdout, silent
    if vm:
        gone(vm, files=True)
    home = Path(record.read_text().split()[1])
    assert "batch: done" in (home / "log").read_text()
    shutil.rmtree(home)


def failures(tmp):
    """What is no program's fault ends with 2, and keeps no earlier result."""
    roots = ["cases.good"]
    for i, (options, tree) in enumerate(((["--jobs", "0"], SEED / "src"), (["--deadline", str(1 << 40)], SEED / "src"),
                                         (["--inputs", str(tmp / "none")], SEED / "src"), ([], tmp / "none"))):
        assert build(stale(tmp / f"failure{i}", roots), roots, *options, status=2, tree=tree) == {}, options
    (tmp / "file").write_text("")
    run = subprocess.run(command(tmp / "file", roots), capture_output=True, text=True)
    assert run.returncode == 2 and "native-build: " in run.stderr, run


def stalls(tmp):
    """A VM that stalls before Bedrock is up is started again, twice at
    most. One that ends in another way is not. The first case takes 10 s:
    a kernel without its console stalls as in docs/vzrun.md 8, after the
    driver has connected. The others only end with vzrun's status."""
    stall = 'set -- "$1" "$2" console=ttyS0 "$4" "$5" "$6" "$7" "$8"'
    for name, end, times, starts in (("once", stall, 1, 2), ("always", "exit 3", 9, 3), ("other", "exit 1", 9, 1)):
        root = tmp / ("stalls-" + name)
        seed = root / "_build/native/seed"
        seed.mkdir(parents=True)
        (root / "tools").mkdir()
        shutil.copy("tools/native-build.py", root / "tools")
        (root / "_build/linux").symlink_to(Path("_build/linux").resolve())
        for path in SEED.resolve().iterdir():
            if path.name != "vzrun":
                (seed / path.name).symlink_to(path)
        vzrun = seed / "vzrun"
        vzrun.write_text(f"""#!/bin/sh
echo start >> {root.resolve()}/starts
[ $(wc -l < {root.resolve()}/starts) -gt {times} ] || {end}
exec {SEED.resolve()}/vzrun "$@"
""")
        vzrun.chmod(0o755)
        run = subprocess.run([sys.executable, root / "tools/native-build.py", "--tree", SEED / "src", "--out", root / "out",
                              "batch.main"], capture_output=True, text=True, timeout=300)
        assert len((root / "starts").read_text().split()) == starts, (name, run.stderr)
        assert run.returncode == (0 if name == "once" else 2), (name, run.stderr)
        assert list(results(root / "out")) == (["batch.main.bin"] if name == "once" else []), name


def broken(tmp):
    """A file that does not parse refuses the roots that consult it, each
    with the file's whole report. The others build."""
    tree = tmp / "broken"
    shutil.copytree(SEED / "src", tree)
    (tree / "cases.g").write_text(CASES)
    (tree / "torn.g").write_text(CASES + "".join(f"fn torn{i} = )\n" for i in range(50)))
    (tree / "uses.g").write_text("fn torn_first = torn.good ()\nfn well = cases.good ()\n")
    roots = ["torn.good", "cases.good", "uses.torn_first", "uses.well"]
    out = build(stale(tmp / "refused", roots), roots, status=1, tree=tree)
    assert sorted(out) == ["cases.good.bin", "torn.good.err", "uses.torn_first.err", "uses.well.bin"], sorted(out)
    assert out["torn.good.err"] == out["uses.torn_first.err"] and out["torn.good.err"].count(b"E001 torn.torn") == 50, out["torn.good.err"][:2000]


def room(tmp):
    """Each program reads files of its own. Together they have more tokens
    than a unit holds, and one alone has too."""
    tree = tmp / "room"
    shutil.copytree(SEED / "src", tree)
    (tree / "big").mkdir()
    body = "+".join("a" * 70)
    for i in range(24):
        (tree / f"big/f{i}.g").write_text(f"fn main = print {i} (f1 2)\n" + "".join(f"fn f{j} a int -> int = {body}\n" for j in range(2000)))
    (tree / "all.g").write_text("fn main = print " + " ".join(f"(big.f{i}.f1 2)" for i in range(24)) + "\n")
    roots = [f"big.f{i}.main" for i in range(12)] + ["all.main"] + [f"big.f{i}.main" for i in range(12, 24)]
    out = build(tmp / "roomy", roots, status=1, tree=tree)
    assert sorted(out) == sorted([root + ".bin" for root in roots if root != "all.main"] + ["all.main.err"]), sorted(out)
    assert b"tokens" in out["all.main.err"], out["all.main.err"]
    # No answer is another program's, before or after a fresh unit.
    assert len(set(out.values())) == len(out)
    for root in roots[0], roots[11], roots[13], roots[-1]:
        assert build(tmp / f"alone-{root}", [root], tree=tree)[root + ".bin"] == out[root + ".bin"], root


def guessed(tmp):
    """deep.value is far.deep.value. Before far is known it could be that of
    deep.g, which is too large to read."""
    tree = tmp / "guessed"
    shutil.copytree(SEED / "src", tree)
    (tree / "far").mkdir()
    (tree / "app.g").write_text("fn main = { use far.deep; print (deep.value ()) }\n")
    (tree / "far/deep.g").write_text("fn value -> int = 1\n")
    (tree / "other.g").write_text("fn main = print 2\n")
    (tree / "deep.g").write_text("fn value -> int = 1" + "+1" * 3300000 + "\n")
    out = build(tmp / "guess", ["deep.value", "app.main", "other.main"], status=1, tree=tree)
    assert sorted(out) == sorted(["deep.value.err", "app.main.bin", "other.main.bin"]), {k: v[:200] for k, v in out.items()}
    assert b"tokens" in out["deep.value.err"], out["deep.value.err"]


def main():
    assert (SEED / "seed.ok").exists() and Path("_build/native/guest/sdk").exists(), "run gmake native-seed"
    assert (WEB / "guest/sdk").exists(), "run gmake TARGET=web native-seed"
    with tempfile.TemporaryDirectory(prefix="batch-", dir="_build/native") as path, ThreadPoolExecutor() as pool:
        tmp = Path(path)
        one = pool.submit(build, tmp / "one", [HELLO, HOME, COMPILER], "--jobs", "1")
        many = pool.submit(build, tmp / "many", [COMPILER, HOME, HELLO], "--jobs", "8")
        web = pool.submit(build, tmp / "web", [HELLO, HOME], "--inputs", WEB)
        native = pool.submit(rebuild, tmp)
        checks = [pool.submit(f, tmp) for f in (planted, broken, room, guessed, failures, stalls)]
        programs = one.result()
        assert sorted(programs) == sorted(root + ".bin" for root in (HELLO, HOME, COMPILER))
        assert programs == many.result() == native.result()
        assert all(data != programs[name] for name, data in web.result().items()) and len(web.result()) == 2
        for check in checks:
            check.result()
        hello = image(tmp / "hello.cpio", tmp / f"one/{HELLO}.bin")
        disk = tmp / "store"
        with disk.open("wb") as f:
            f.truncate(1 << 30)
        run = subprocess.run([SEED / "vzrun", "_build/linux/Image", hello, "console=hvc0 -- /batch", "1024", "2",
                              f"disk={disk}", "timeout=60"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=90)
        assert "cell 0: exit 0:" in run.stdout and "hello" in run.stdout.lower(), run.stdout[-4000:]
    print("Hello, Home, the compiler and its own image: the same bytes at 1 and 8 jobs and after a native rebuild")
    print("a fault, a hang, a type error, a missing root, a broken tree, too little memory, a VM that stalls and a killed VM or driver: no stale result")
    print("a kept VM: the bytes of a new one, and another for another compiler, a second build at once, a refusal or a killed driver")


if __name__ == "__main__":
    main()
