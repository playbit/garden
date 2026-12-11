"""Pack the guest tools and their notices with stable names and metadata."""
from pathlib import Path
import sys
import tarfile
from tempfile import TemporaryDirectory

llvm_source, mac, worker, output = map(Path, sys.argv[1:])
files = {name: worker / name for name in ("garden-llvm", "garden-cc-service")}
files["cell.flags"] = mac / "cell.flags"
for notice in (mac / "licenses").glob("*.txt"):
    files["licenses/" + notice.name] = notice
for runtime in ("libcxx", "libcxxabi", "libunwind", "compiler-rt"):
    files[f"licenses/{runtime}.txt"] = llvm_source / runtime / "LICENSE.TXT"
files["licenses/musl.txt"] = Path("linux/compiler/musl-COPYRIGHT")

with TemporaryDirectory(dir=output.parent) as temp:
    archive = Path(temp) / output.name
    with tarfile.open(archive, "w:xz", format=tarfile.USTAR_FORMAT) as tar:
        for name, path in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.mode = 0o755 if name.startswith("garden-") else 0o644
            info.size = path.stat().st_size
            with path.open("rb") as source:
                tar.addfile(info, source)
    archive.replace(output)
