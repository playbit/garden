"""From a built checkout, stage everything under _build. Leave src alone."""
from collections import Counter
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
BASE = Path("_build/checked-scalars")
MODES = ("baseline", "whole", "local", "remote")


def code(name):
    return (HERE / (name + ".g")).read_text() + "\n"


def build(mode):
    work = BASE / mode
    tree = work / "src"
    shutil.copytree("src", tree, dirs_exist_ok=True)
    with (HERE / "check.patch").open() as patch:
        subprocess.run(["git", "apply", "--directory=" + str(work)], stdin=patch, check=True)
    shutil.copy(HERE / "reader.g", tree / "sys/compiler")
    shutil.copy(HERE / "scalar.g", tree / "sys/compiler")
    driver = code("driver")
    trial = code("trial")
    entries = ["trial.main", "driver.main"]
    if mode == "remote":
        entries.append("trial.serve")
        trial += code("remote") + code("service") + code("local").replace("fn perform", "fn measure")
        driver = driver.replace("clients stream (clone tx) count None start", """let requests, jobs = channel trial.Request
    let ready, started = channel int
    let server = try spawn prog trial.serve trial.Boot { jobs, ready, None }
    assert try recv started == cpuHz ()
    clients stream (clone tx) count (Some requests) start
    assert try await server == 0""")
    elif mode == "whole":
        trial += code("local").replace("reader.read", "reader.whole")
    else:
        trial += code(mode)
    (tree / "tests/driver.g").write_text(driver)
    (tree / "tests/trial.g").write_text(trial)
    for entry in entries:
        out = work / entry
        out.mkdir(exist_ok=True)
        root = "tests." + entry
        deps = subprocess.check_output(["_build/lang", "check", tree, root], text=True)
        (out / "closure").write_text(deps)
        names = [line.split()[1] for line in deps.splitlines() if line.startswith("fn sys.compiler.")]
        print(mode, entry, deps.splitlines()[0], len(names), Counter(n.split(".")[2] for n in names), flush=True)
        with (out / "app.c").open("w") as f:
            subprocess.run(["_build/lang", "build", tree, root], stdout=f, check=True)
        subprocess.run(["_build/lang", "check", tree, root, out / "app.deps"], check=True)
        subprocess.run(["_build/app-backend", "--direct", "_build/app.env", out / "app.c", out], check=True)
        print(mode, entry, (out / "app.bin").stat().st_size, "bytes", flush=True)


if __name__ == "__main__":
    import sys
    for mode in sys.argv[1:] or MODES:
        build(mode)
