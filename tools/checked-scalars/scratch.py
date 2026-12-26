"""Keep the probing executable separate from size, timing and residency runs."""
from pathlib import Path
import re
import shutil
import subprocess

from build import BASE, HERE


def build(mode):
    entry = "trial.serve" if mode == "remote" else "trial.main"
    normal = BASE / mode / entry
    out = normal / "scratch"
    out.mkdir(exist_ok=True)
    shutil.copy(normal / "app.deps", out)
    text = (normal / "app.c").read_text()
    text, count = re.subn(r"(?m)^\s*int64_t t\d+ = f_(?:read|whole)\(t\d+, t\d+\);$",
                          r"\n begin_read();\g<0>\n end_read();", text)
    assert count == 1
    (out / "app.c").write_text((HERE / "scratch.c").read_text() + "\n" + text)
    env = Path("_build/app.env").read_text()
    assert "-Wl,--gc-sections" in env
    (out / "app.env").write_text(env.replace("-Wl,--gc-sections",
                                             "-Wl,--gc-sections,--wrap=cell_stack_fault,--wrap=hcall"))
    subprocess.run(["_build/app-backend", "--direct", out / "app.env", out / "app.c", out], check=True)


if __name__ == "__main__":
    import sys
    for mode in sys.argv[1:] or ("local", "remote", "whole"):
        build(mode)
