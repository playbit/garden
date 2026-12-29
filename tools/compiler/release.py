"""Make this checkout's compiler the seed that later checkouts build from.

python3 tools/compiler/release.py

Build the compiler image and rebuild its compiler with itself until its bytes repeat. Write the image to
_build/deps, where the build looks for it, and its pin to tools/compiler/package.
Nothing is published. docs/source-build.md, "The retained seed", has the rest.
"""
from hashlib import sha256
from pathlib import Path
import re
import subprocess
import sys
import tempfile

SEED = Path("_build/native/seed")
PIN = Path("tools/compiler/package")
BUILDS = 3  # The first can still hold code the previous compiler chose.
ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def output(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout


def base58(data):
    """The name of a blob on blob.garden, from its raw SHA-256."""
    n, text = int.from_bytes(data, "big"), ""
    while n:
        n, digit = divmod(n, 58)
        text = ALPHABET[digit] + text
    return "1" * (len(data) - len(data.lstrip(b"\0"))) + text


def rebuild(tmp):
    """The image whose compiler reproduces itself, and that compiler."""
    listing, image, batch = (SEED / "image.list").read_text(), SEED / "image.cpio", SEED / "batch.bin"
    for i in range(BUILDS):
        subprocess.run([sys.executable, "tools/native-build.py", "--jobs", "1", "--image", image,
                        "--tree", SEED / "src", "--out", tmp / str(i), "batch.main"], check=True)
        built = tmp / str(i) / "batch.main.bin"
        if built.read_bytes() == batch.read_bytes():
            return image.read_bytes(), built.read_bytes()
        batch, image = built, tmp / f"{i}.cpio"
        (tmp / "list").write_text(listing.replace(f" {SEED}/batch.bin ", f" {batch} "))
        with image.open("wb") as out:
            subprocess.run(["_build/linux/gen_init_cpio", "-t", "0", tmp / "list"], check=True, stdout=out)
    sys.exit(f"release: the compiler still changes after {BUILDS} builds with itself")


def main():
    if output("git", "status", "--porcelain"):
        sys.exit("release: commit first. A seed names the revision it came from")
    subprocess.run(["gmake", "native-seed"], check=True)
    with tempfile.TemporaryDirectory(prefix="release-", dir="_build/native") as tmp:
        image, batch = rebuild(Path(tmp))
    digest = sha256(image)
    path = Path(f"_build/deps/compiler-{digest.hexdigest()}.cpio")
    path.write_bytes(image)
    makefile = Path("Makefile").read_text()
    clang = re.search(r"^LLVM_BIN := (.+)$", makefile, re.M)[1] + "/clang"
    # Bedrock and the launcher hold the name of the linker that made them.
    lld = " and ".join(sorted({name.decode() for name in re.findall(rb"\0Linker: ([^\0]+)", image)}))
    PIN.write_text(f"""\
# The compiler image that builds this checkout's compiler (docs/source-build.md,
# "The retained seed"). tools/compiler/release.py writes this file. The build
# reads url and sha256. The rest says how to make the same bytes again.
url=https://blob.garden/{base58(digest.digest())}
sha256={digest.hexdigest()}
revision={output("git", "rev-parse", "HEAD").strip()}
batch={sha256(batch).hexdigest()}
clang={output(clang, "--version").splitlines()[0]}
lld={lld}
""")
    print(f"{path}\n{PIN} names it. Build and test with it, then publish it.")


if __name__ == "__main__":
    main()
