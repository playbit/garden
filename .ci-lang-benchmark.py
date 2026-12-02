"""Run the CI host step on a clean checkout for every sample."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

repo = Path.cwd()
feature = subprocess.check_output(["git", "rev-parse", "HEAD^"], text=True).strip()
baseline = "21435328da23f6982cd6fe0344f7206145043622"
env = dict(os.environ, PATH="/opt/homebrew/opt/make/bin:/opt/homebrew/bin:" + os.environ["PATH"])
n = subprocess.check_output(["getconf", "_NPROCESSORS_ONLN"], text=True).strip()
print("Baseline", baseline, "batched", feature, "runner", env["RUNNER_NAME"], "cores", n, flush=True)
reference = None
for arm in ("ubsan", "batch", "batch", "ubsan", "batch", "ubsan", "ubsan", "batch"):
    with tempfile.TemporaryDirectory(dir=env["RUNNER_TEMP"]) as work:
        path = Path(work)
        def run(args, **kwargs):
            return subprocess.run(args, check=True, cwd=path, env=env, **kwargs)
        run(["git", "clone", "-q", "--local", "--no-checkout", str(repo), "."])
        run(["git", "checkout", "-q", "--detach", feature])
        if arm == "ubsan":
            run(["git", "restore", "--source="+baseline, "lang/test.sh"])
        run(["gmake", "_build/lang"])
        run(["./tools/format.sh", "--dry-run"])
        print("START", arm, "load", os.getloadavg(), flush=True)
        start = time.monotonic()
        command = ["gmake", "-j"+n, "test-host", "test-lang-docs"]
        lines = []
        with subprocess.Popen(command, cwd=path, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as p:
            for line in p.stdout:
                lines.append(line)
                if line.rstrip() == "test _build/lang":
                    fixture_start = time.monotonic()
                if line.rstrip() == "lang/test.sh: 924 passed":
                    fixture_elapsed = time.monotonic() - fixture_start
            code = p.wait()
        elapsed = time.monotonic() - start
        log = "".join(lines)
        if code:
            print(log, flush=True)
            raise SystemExit(code)
        libs = {tool:run(["otool", "-L", "_build/"+tool], capture_output=True, text=True).stdout for tool in ["lang", "graphtest", "numtest"]}
        assert ("libclang_rt.asan" in libs["lang"]) == (arm == "base")
        assert all("libclang_rt.asan" in libs[name] for name in ("graphtest", "numtest"))
        passes = sorted(re.findall(r"^lang/test.sh: (\d+) passed$", log, re.M))
        assert len(passes) == 2 and "test the graph's round trip of src" in log
        outputs = {}
        for d in ["lang-test", "lang-docs-test"]:
            directory = path / "_build" / d
            for f in [directory / "objects", *directory.glob("*.c")]:
                outputs[d+"/"+f.name] = hashlib.sha256(f.read_bytes()).hexdigest()
        elfs = sorted(str(f.relative_to(path)) for f in (path/"_build").rglob("*.elf"))
        stamps = sorted(f.name for f in (path/"_build").glob("*.ok"))
        signature = (passes, outputs, elfs, stamps)
        if reference is None:
            reference = signature
        assert signature == reference, "coverage or generated output changed"
        print("RESULT", arm, f"{elapsed:.3f}", "fixture_seconds", f"{fixture_elapsed:.3f}", "passes", passes, "fixture manifests+sources", len(outputs), "ELFs", len(elfs), "stamps", len(stamps), flush=True)
