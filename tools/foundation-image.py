"""Pack a headless recovery loader with optional installation and update inputs."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def pack(loader, initial, candidate):
    rows = []

    def include(name, path):
        if not path.is_file() or not 0 < path.stat().st_size < 64 << 20:
            raise SystemExit(f"Expected a nonempty boot file smaller than 64 MiB: {path}")
        if any(c.isspace() for c in str(path)) or "$" in str(path):
            raise SystemExit(f"Unsupported initramfs path: {path}")
        rows.append(f"file /{name} {path} 0700 0 0")

    include("init", loader)
    for prefix in ("", "/run"):
        if prefix:
            rows.append(f"dir {prefix} 0700 0 0")
        for directory in ("dev", "proc", "sd"):
            rows.append(f"dir {prefix}/{directory} 0755 0 0")
        rows.append(f"nod {prefix}/dev/console 0600 0 0 c 5 1")
    for slot, bundle in (("a", initial), ("b", candidate)):
        if bundle:
            rows.append(f"dir /{slot} 0700 0 0")
            for member, path in zip(("bedrock", "cell", "owner", "seed", "system-assets"), bundle):
                include(f"{slot}/{member}", path)
    return "\n".join(rows) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("--loader", type=Path, default=Path("_build/bedrock"))
    for arg in ("--install", "--candidate"):
        parser.add_argument(arg, type=Path, nargs=5,
                            metavar=("BEDROCK", "LAUNCHER", "OWNER", "COMPILER", "ASSETS"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=args.image.parent) as tmp:
        listing = Path(tmp) / "files"
        listing.write_text(pack(args.loader, args.install, args.candidate))
        output = Path(tmp) / "image"
        with output.open("xb") as out:
            subprocess.run(["_build/linux/gen_init_cpio", listing], stdout=out, check=True)
        output.replace(args.image)
