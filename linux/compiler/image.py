"""Write the read-only guest SDK manifest and its content identity."""
import hashlib
from pathlib import Path
import re
import subprocess
import sys

listing, worker, sdk = map(Path, sys.argv[1:4])
split = sys.argv.index("--", 4)
objects, compiler = sys.argv[4:split], sys.argv[split+1:]
# Ask the pinned compiler for the transitive includes emitted by G.
includes = sorted(set(re.findall(r'#include \\"([\w./]+)\\"', "".join(
    p.read_text() for p in Path("lang").glob("*.c")))))
deps = subprocess.check_output([*compiler, "-M", "-x", "c", "-"],
    input="".join(f'#include "{h}"\n' for h in includes), text=True,
    env={"PATH": "/usr/bin:/bin"}).replace("\\\n", " ").split()[1:]
files = {"/cc-service": worker / "garden-cc-service",
         "/cc/garden-llvm": worker / "garden-llvm"}
for path in map(Path, deps):
    rel = path.relative_to(sdk) if path.is_relative_to(sdk) else path
    if rel.is_absolute() or ".." in rel.parts:
        raise ValueError(f"non-SDK header {path}")
    files["/cc/" + str(rel)] = path
order = listing.with_suffix(".objects")
order.write_text("".join(f"{o}\n" for o in objects))
files["/cc/objects"] = order
for path in objects:
    files["/cc/" + path] = listing.parent / "guest-start.o" if path.endswith("/cell/start.o") else sdk / path
files["/cc/cell/cell.ld"] = listing.parent / "guest.ld"
identity = hashlib.sha256(b"garden-linux-worker-v1\0")
dirs = {Path("/cc/job")}
for name in files:
    dirs.update(Path(name).parents)
dirs.discard(Path("/"))
lines = [f"dir {d} 0555 0 0" for d in sorted(dirs)]
for name, path in sorted(files.items()):
    label = name.encode()
    identity.update(len(label).to_bytes(4, "little") + label)
    identity.update(hashlib.sha256(path.read_bytes()).digest())
    mode = "0555" if name in ("/cc-service", "/cc/garden-llvm") else "0444"
    lines.append(f"file {name} {path} {mode} 0 0")
digest = listing.with_suffix(".digest")
digest.write_bytes(identity.digest())
lines.append(f"file /cc-sdk {digest} 0400 0 0")
listing.with_suffix(".d").write_text(
    f"{listing}: " + " ".join(deps) + "\n" + "".join(f"{dep}:\n" for dep in deps))
listing.write_text("\n".join(lines) + "\n")
