"""Freeze the development SDK's recorded inputs in a relocatable tool directory."""
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def output(*cmd, **options):
    return subprocess.check_output(cmd, text=True, **options).strip()


def read_recipe(record):
    recipe = {}
    for line in record.splitlines():
        if line and not line.startswith("#"):
            key, value = line.split("=", 1)
            recipe[key] = shlex.split(value)[0]
    return recipe


def tool_args(words):
    for i, word in enumerate(words):
        if i == 0 or word.startswith("--ld-path="):
            yield i, Path(word.split("=", 1)[-1])


TOOL_KEYS = ("APP_CC", "APP_LD", "APP_NM", "APP_OBJCOPY")


def tool_images(recipe):
    """Resolve the same executable and dylib closure for Make and the snapshot."""
    images = {}

    def visit(path, rel):
        path = path.resolve(strict=True)
        if rel in images:
            if images[rel][0] != path:
                raise ValueError(f"conflicting images at {rel}")
            return
        changes = []
        images[rel] = (path, changes)
        loads = output("otool", "-l", path)
        rpaths = re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset', loads)
        for line in output("otool", "-L", path).splitlines()[1:]:
            name = line.strip().split(" (compatibility")[0]
            if name.startswith(("/usr/lib/", "/System/Library/")):
                continue  # the sealed OS and its dyld shared cache
            candidates = ([name] if not name.startswith("@rpath/") else
                          [name.replace("@rpath", r, 1) for r in rpaths])
            dep = next(Path(s.replace("@loader_path", str(path.parent)))
                       for s in candidates if Path(s.replace("@loader_path", str(path.parent))).exists())
            if dep.resolve() == path:
                continue  # LC_ID_DYLIB
            target = Path("lib") / dep.name
            visit(dep, target)
            changes += ["-change", name, "@loader_path/" + os.path.relpath(target, rel.parent)]

    for key in TOOL_KEYS:
        for _, path in tool_args(recipe[key].split()):
            visit(path, Path("bin") / path.name)
    return images


def snapshot(dest, recipe, images):
    dependencies = set()
    cc = recipe["APP_CC"].split()
    compiler_env = {"PATH": "/usr/bin:/bin"}
    resource = Path(output(cc[0], "-print-resource-dir", env=compiler_env)).resolve()

    def copy(src, rel):
        dependencies.add(str(src))
        to = dest / rel
        to.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, to)
        return to

    link = recipe["APP_LD"].split()
    for obj in recipe["APP_OBJS"].split() + [link[link.index("-T") + 1]]:
        copy(obj, obj)
    # Use the compiler's dependency walk for both Garden and builtin headers.
    includes = re.findall(r'#include \\"([\w./]+)\\"', "".join(
        p.read_text() for p in Path("lang").glob("*.c")))
    deps = output(*cc, "-M", "-x", "c", "-", env=compiler_env, input="".join(
        f'#include "{h}"\n' for h in sorted(set(includes)))).replace("\\\n", " ").split()[1:]
    for h in set(deps):
        path = Path(h)
        if path.is_absolute():
            rel = Path("lib/clang") / resource.name / path.resolve().relative_to(resource)
        else:
            rel = path
        copy(path, rel)

    for rel, (path, changes) in images.items():
        to = copy(path, rel)
        to.chmod(0o755)
        if changes:
            subprocess.run(["install_name_tool", *changes, to], check=True)
            subprocess.run(["codesign", "-f", "-s", "-", to], check=True)

    for key in TOOL_KEYS:
        words = recipe[key].split()
        for i, path in tool_args(words):
            words[i] = ("--ld-path=" if i else "") + "./bin/" + path.name
        recipe[key] = " ".join(words)
    (dest / "app.env").write_text("".join(f"{k}='{recipe[k]}'\n" for k in
        ("APP_CC", "APP_LD", "APP_NM", "APP_OBJCOPY", "APP_OBJS", "APP_START")))

    return sorted(dependencies)


if __name__ == "__main__":
    record = Path("_build/app.env").read_text()
    recipe = read_recipe(record)
    images = tool_images(recipe)
    if sys.argv[1] == "--record":
        # Make follows symlinks for timestamps. An unchanged opt path can
        # select an already installed older executable or runtime library.
        sys.stdout.write(record)
        for rel, (path, _) in sorted(images.items()):
            st = path.stat()
            print(rel, path, st.st_dev, st.st_ino, st.st_size, st.st_ctime_ns)
        sys.exit(0)
    final = Path(sys.argv[1])
    with tempfile.TemporaryDirectory(dir=final.parent) as tmp:
        staging = Path(tmp) / "sdk"
        inputs = snapshot(staging, recipe, images)
        if final.exists():
            final.rename(Path(tmp) / "previous")
        staging.rename(final)
        # Empty rules let Make recover after a package manager removes a version.
        dep = Path(tmp) / "inputs.d"
        dep.write_text(f"{final}/app.env: " + " ".join(inputs) + "\n" +
                       "".join(f"{path}:\n" for path in inputs))
        dep.replace(final.parent / "build-sdk.d")
