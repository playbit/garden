"""Run from the Garden root after gmake build. Keep all outputs under _build."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from guest import build, observe, selection

here = Path(__file__).parent


def run(binary, marker):
    log = subprocess.check_output(["./run.sh", "incognito=1",
                                   *selection(binary).split(), binary], text=True)
    print(log)
    assert marker in log and ": fault:" not in log


def prepare(folder, mode):
    tree = folder / "src"
    shutil.copytree("src", tree)
    tests = tree / "tests"
    if mode != "text":
        for patch in ("clock", "appearance", "actions", "unit"):
            if mode == "fixed" and patch == "unit":
                continue
            subprocess.run(["patch", "-s", "-p1", "-i", (here / (patch + ".patch")).resolve()],
                           cwd=folder, check=True)
        src = tree / "sys/home"
        shutil.copy(here / "actions.g", src)
        shutil.copy(here / ("fixed.g" if mode == "fixed" else "checked.g"), src / "checked.g")
        for test in ("picker", "clock_test"):
            shutil.copy(here / (test + ".g"), tests)
    if mode == "g":
        checks = (here / "checks.g").read_text()
        for case in sorted((here / "cases").glob("*.g")):
            checks += f'\nconst {case.stem.upper()} str = {json.dumps(case.read_text())}\n'
        (tests / "checks.g").write_text(checks)
    observer = (here / "observe.g").read_text()
    if mode == "g":
        observer = observer.replace("const G bool = false", "const G bool = true")
    if mode == "text":
        observer = observer.replace("  var root = ", "  home_clock.formats ()\n  home_appearance.formats ()\n  var root = ")
    (tests / "observe.g").write_text(observer)
    return tree


def trial(folder, mode):
    print(mode, folder, flush=True)
    tree = prepare(folder, mode)
    if mode == "g":
        build(tree, "sys.home.checked.worker", folder / "worker")
        run(build(tree, "tests.checks.main", folder / "checks"), "checks: ok")
    if mode != "text":
        run(build(tree, "tests.clock_test.main", folder / "clock"), "clock control: ok")
        run(build(tree, "tests.picker.main", folder / "picker"), "picker: ok")
    if mode == "fixed":
        return
    observe(build(tree, "tests.observe.main", folder / "observe"))
    if mode == "text":
        (folder / "home").mkdir()
        for ext in ("bin", "deps"):
            shutil.copy(f"_build/programs/sys/home/drawings.g.{ext}", folder / f"home/app.{ext}")
    else:
        build(tree, "sys.home.drawings.main", folder / "home")
    subprocess.run([sys.executable, "-Bu", here / "ui.py", mode, folder], check=True)


if __name__ == "__main__":
    out = Path(tempfile.mkdtemp(dir="_build", prefix="home-study-")).resolve().relative_to(Path.cwd())
    for mode in ("fixed", "text", "g"):
        trial(out / mode, mode)
    subprocess.run([sys.executable, "-B", here / "palette-merge.py"], check=True)
