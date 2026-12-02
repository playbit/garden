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
baseline = subprocess.check_output(["git", "rev-parse", "HEAD^^"], text=True).strip()
env = dict(os.environ, PATH="/opt/homebrew/opt/make/bin:/opt/homebrew/bin:" + os.environ["PATH"])
n = subprocess.check_output(["getconf", "_NPROCESSORS_ONLN"], text=True).strip()
print("Baseline", baseline, "batched", feature, "runner", env["RUNNER_NAME"], "cores", n, flush=True)
reference = None
for arm in ("base", "ubsan", "batch", "ubsan", "batch", "base", "batch", "base", "ubsan"):
    with tempfile.TemporaryDirectory(dir=env["RUNNER_TEMP"]) as work:
        path = Path(work)
        def run(args, **kwargs):
            return subprocess.run(args, check=True, cwd=path, env=env, **kwargs)
        run(["git", "clone", "-q", "--local", "--no-checkout", str(repo), "."])
        run(["git", "checkout", "-q", "--detach", feature if arm == "batch" else baseline])
        if arm == "ubsan":
            makefile = path / "Makefile"
            content = makefile.read_text()
            pos = content.index("_build/lang: $(LANG_SOURCES)")
            end = content.index("# Standalone compiler tests", pos)
            target = content[pos:end]
            assert target.count("$(HOST_FLAGS)") == 1
            makefile.write_text(content[:pos] + target.replace("$(HOST_FLAGS)", "$(HOST_FLAGS) -fno-sanitize=address") + content[end:])
        run(["gmake", "_build/lang"])
        run(["./tools/format.sh", "--dry-run"])
        print("START", arm, "load", os.getloadavg(), flush=True)
        start = time.monotonic()
        p = subprocess.run(["gmake", "-j"+n, "test-host", "test-lang-docs"], cwd=path, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        elapsed = time.monotonic() - start
        log = p.stdout.decode(errors="replace")
        if p.returncode:
            print(log, flush=True)
            raise SystemExit(p.returncode)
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
        print("RESULT", arm, f"{elapsed:.3f}", "passes", passes, "fixture manifests+sources", len(outputs), "ELFs", len(elfs), "stamps", len(stamps), flush=True)
