#!/usr/bin/env python3
"""Bind and round-trip a local WGSL shader through source, init and sys.fs."""
from pathlib import Path
import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FIXTURE = ROOT / "tests/fixtures/source-resource"


def exited_source(garden):
    garden("halt")
    garden("boot", "offscreen=1", "service=0", "buildport=0", "gateway=0", "source=1",
           "fs=2", "sourceassets=1", "_build/apps/gateway.bin", "_build/tests/wait.bin",
           "_build/apps/fs.g.bin")

    def wait_for(marker, count=1):
        until = time.monotonic() + 10
        while True:
            log = garden("console", "-l", "200")
            if log.count(marker) >= count:
                return
            if time.monotonic() >= until:
                raise AssertionError(log)
            time.sleep(.05)

    wait_for("sv: cell 1: exit 0:")
    garden("stop", "-w", "3", "2")
    wait_for("/apps/fs.g.bin,", 2)
    # A reply from init follows the filesystem replacement and its grant wiring.
    garden("roots")
    log = garden("console", "-l", "200")
    assert "source filesystem session" not in log, log


def namespace_limit(garden, temp, parent_commit, shader, palette_path):
    directory = Path(temp) / "namespaces"
    # Each of the 127 chains uses eight namespace slots. Five sibling G
    # files, the root and the reserved slot leave one raw-only directory.
    for i in range(127):
        top = "palette" if i == 0 else f"s{i}"
        file = directory / top / "a/b/c/d/e/f/g.g"
        file.parent.mkdir(parents=True)
        file.write_text("fn value -> int = 1\n")
    for i in range(1, 5):
        (directory / f"n{i}.g").write_text("fn value -> int = 1\n")
    (directory / "n0.g").write_text('resource A "shaders/day.wgsl"\n'
                                    'resource B "shaders/day.wgsl"\n'
                                    f'resource C "{palette_path}"\n')
    (directory / "shaders").mkdir()
    (directory / "shaders/day.wgsl").write_bytes(shader)
    (directory / palette_path).write_bytes(b"palette")
    (directory / ".base").write_text(parent_commit + "\n")
    garden("src", "import", directory)
    base = (directory / ".base").read_text().strip()
    refused = garden("src", "put", "mirror", "extra", stdin="fn value -> int = 1\n", success=False)
    assert "more than 1024 namespaces" in refused, refused
    exported = Path(temp) / "namespaces-export"
    garden("src", "export", "mirror", exported)
    assert not (exported / "extra.g").exists()
    assert (exported / "shaders/day.wgsl").read_bytes() == shader
    assert (exported / palette_path).read_bytes() == b"palette"
    assert (exported / ".base").read_text().strip() == base
    assert "nothing changed" in garden("src", "import", exported)


def canonical_frame_limit(garden, temp, parent_commit):
    directory = Path(temp) / "frame-limit"
    directory.mkdir()
    # The first payload would replace an existing file. The others are new.
    paths = ["album"] + [f"a{i}" for i in range(1, 8)]
    text = "".join(f'resource A{i} "{path}"\n' for i, path in enumerate(paths))
    (directory / "sized.g").write_text(text)
    for i, path in enumerate(paths):
        (directory / path).write_bytes(bytes([i]) * 524240)
    (directory / ".base").write_text(parent_commit + "\n")
    sessions = garden("src", "sessions")
    result = garden("src", "import", directory, success=False)
    assert "canonical resource mirror exceeds the 4194304-byte import limit" in result, result
    assert garden("src", "sessions") == sessions
    assert (directory / "sized.g").read_text() == text
    assert (directory / ".base").read_text().strip() == parent_commit
    # A declaration-only put reads the current guest file through sys.fs.
    garden("src", "put", "mirror", "gradient", stdin='resource COVER "album"\n')
    exported = Path(temp) / "frame-limit-export"
    garden("src", "export", "mirror", exported)
    assert (exported / "album").read_bytes() == b"cover"
    absent = garden("src", "put", "mirror", "gradient", stdin='resource LAST "a7"\n', success=False)
    assert "cannot bind asset under the working-tree grant" in absent, absent


def main():
    name = "asset" + uuid.uuid4().hex[:8]

    def garden(op, *args, success=True, stdin=None):
        result = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, text=True,
                                input=stdin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        assert (result.returncode == 0) == success, (op, args, result.stdout)
        return result.stdout

    def boot(*options):
        garden("boot", "offscreen=1", "service=0", "buildport=0", "gateway=0", "source=1",
               "fs=2", *options, "_build/apps/gateway.bin", "_build/apps/source.bin",
               "_build/apps/fs.g.bin")

    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        src = Path(temp) / "src"
        shutil.copytree(FIXTURE, src)
        shader = src / "shaders/day.wgsl"
        old = shader.read_bytes()
        # POSIX treats the slash before a combining mark as its own separator.
        asset_path = "palette/\u0301shader.G"
        extra = src / asset_path
        extra.parent.mkdir()
        extra.write_bytes(b"palette")
        declaration = ('\nresource PALETTE "' + asset_path + '"\n').encode()
        source = src / "gradient.g"
        (src / "album").write_bytes(b"cover")
        (src / "shader.G").write_bytes(b"raw shader")
        source.write_bytes(source.read_bytes() + declaration + b'\nresource COVER "album"\nresource RAW "shader.G"\n')
        saved = Path(temp) / "old"
        saved.mkdir()
        keep = saved / "untouched.txt"
        keep.write_bytes(b"local")
        try:
            boot("fsids=41000-41063", "sourceassets=1")
            code = Path(temp) / "code"
            code.mkdir()
            (code / "shader.g").write_text("fn main = { }\n")
            garden("src", "import", code)
            code_revision = (code / ".base").read_text().strip()
            # G source links round-trip to their original in-mirror files.
            # A source link outside the resource mirror is refused before commit.
            source = src / "gradient.g"
            actual = src / ".gradient-source"
            source.rename(actual)
            outside = Path(temp) / "outside"
            outside.write_bytes(actual.read_bytes())
            source.symlink_to(outside)
            assert "leaves the resource mirror" in garden("src", "import", src, success=False)
            assert not (src / ".base").exists()
            source.unlink()
            source.symlink_to(actual.name)
            garden("src", "import", src)
            assert source.is_symlink() and b" = v1 " in actual.read_bytes()
            first = (src / ".base").read_text().strip()
            # Adding an ordinary G definition cannot turn a retained file into
            # a directory in the same revision.
            before = garden("src", "diff", first, "mirror")
            refused = garden("src", "put", "mirror", "album.chapter", stdin="fn added -> int = 1\n", success=False)
            assert "mirror file album is also a directory" in refused, refused
            assert garden("src", "diff", first, "mirror") == before
            slots = subprocess.check_output([BUILD / "lang", "assets", src, "gradient.main"], text=True)
            assert slots == (FIXTURE / "slots.txt").read_text(), slots
            editable = actual.read_bytes()
            actual.write_bytes(editable + '\nresource HIDDEN "palette/.\u0301local"\n'.encode())
            assert "unsupported mirror asset path" in garden("src", "import", src, success=False)
            assert (src / ".base").read_text().strip() == first
            actual.write_bytes(editable)
            assert hashlib.sha256(old).hexdigest() in garden("src", "show", first, "gradient.GRADIENT")
            # Two distinct Garden names cannot share one case-insensitive Mac file.
            if (shader.parent / "DAY.wgsl").exists():
                source = src / "gradient.g"
                original_text = source.read_bytes()
                source.write_bytes(original_text + b'\nresource OTHER "shaders/DAY.wgsl"\n')
                assert "share a mirror path" in garden("src", "import", src, success=False)
                assert (src / ".base").read_text().strip() == first
                source.write_bytes(original_text)
            shader.write_bytes(old + b"// revised shader\n")
            garden("src", "import", src)
            second = (src / ".base").read_text().strip()
            assert second != first
            canonical_frame_limit(garden, temp, second)
            assert garden("src", "hash", first, "gradient.main") != garden("src", "hash", second, "gradient.main")
            garden("pause", "2")
            garden("src", "export", first, saved, success=False)
            assert not (saved / ".base").exists()
            assert hashlib.sha256(old).hexdigest() in garden("src", "show", first, "gradient.GRADIENT")
            garden("resume", "2")
            garden("src", "export", first, saved)
            assert (saved / "shaders/day.wgsl").read_bytes() == old
            garden("stop", "-w", "3", "2")
            assert hashlib.sha256(old).hexdigest() in garden("src", "show", first, "gradient.GRADIENT")
            garden("src", "export", first, saved)
            assert (saved / "shaders/day.wgsl").read_bytes() == old
            garden("halt")
            boot("sourceassets=1")
            garden("src", "export", first, saved)
            assert (saved / "shaders/day.wgsl").read_bytes() == old
            assert (saved / asset_path).read_bytes() == extra.read_bytes()
            # A source-only revision must preflight the old raw leaf before any
            # file is swept or .base is advanced.
            if (saved / "shader.g").exists():
                def contents():
                    return {p.relative_to(saved): p.read_bytes() for p in saved.rglob("*") if p.is_file()}
                before_export = contents()
                assert before_export[Path("shader.G")] == b"raw shader"
                refused = garden("src", "export", code_revision, saved, success=False)
                assert "different spelling" in refused and contents() == before_export
            # A raw .G file and an old .g can designate one APFS directory entry.
            # Preserve the original spelling on failure and the resource spelling on success.
            spelling = Path(temp) / "spelling"
            previous = spelling / (asset_path[:-1] + "g")
            previous.parent.mkdir(parents=True)
            previous.write_bytes(b"old source")
            uppercase = spelling / "shaders/DAY.WGSL"
            insensitive = (saved / "SHADERS/DAY.WGSL").exists()
            if insensitive:
                uppercase.parent.mkdir()
                uppercase.write_bytes(b"previous shader")
            (spelling / ".base").mkdir()
            garden("src", "export", first, spelling, success=False)
            assert [p.name for p in previous.parent.iterdir()] == [previous.name]
            assert previous.read_bytes() == b"old source"
            if insensitive:
                assert [p.name for p in uppercase.parent.iterdir()] == ["DAY.WGSL"]
                assert uppercase.read_bytes() == b"previous shader"
            (spelling / ".base").rmdir()
            garden("src", "export", first, spelling)
            assert [p.name for p in previous.parent.iterdir()] == [extra.name]
            assert (spelling / asset_path).read_bytes() == extra.read_bytes()
            assert [p.name for p in (spelling / "shaders").iterdir()] == ["day.wgsl"]
            assert (spelling / "shaders/day.wgsl").read_bytes() == old
            assert (spelling / ".base").read_text().strip() == first
            assert "nothing changed" in garden("src", "import", spelling)
            # A source file or namespace found only through case folding cannot
            # be reimported under the requested name. Preserve the local entry.
            if (spelling / "GRADIENT.g").exists():
                for leaf in ("gradient.G", "GRADIENT.g", "SHADERS"):
                    collision = Path(tempfile.mkdtemp(dir=temp, prefix="collision-"))
                    local = collision / leaf
                    if leaf == "SHADERS":
                        local.mkdir()
                    else:
                        local.write_bytes(b"person's file")
                    assert "different spelling" in garden("src", "export", first, collision, success=False)
                    assert [entry.name for entry in collision.iterdir()] == [leaf]
                    if local.is_dir():
                        assert not list(local.iterdir())
                    else:
                        assert local.read_bytes() == b"person's file"
            # A later resource error rolls back earlier G changes and keeps .base.
            blocked = Path(temp) / "blocked"
            (blocked / "shaders/day.wgsl").mkdir(parents=True)
            old_source = b"fn keep = 42\n"
            (blocked / "gradient.g").write_bytes(old_source)
            garden("src", "export", second, blocked, success=False)
            assert (blocked / "gradient.g").read_bytes() == old_source
            assert not (blocked / ".base").exists()
            assert not list(blocked.rglob(".garden-*"))
            # A refusal at the final .base update must also undo the stale-file sweep.
            (blocked / "shaders/day.wgsl").rmdir()
            (blocked / ".base").mkdir()
            obsolete = blocked / "obsolete.g"
            obsolete.write_bytes(old_source)
            garden("src", "export", second, blocked, success=False)
            assert obsolete.read_bytes() == (blocked / "gradient.g").read_bytes() == old_source
            assert not (blocked / "shaders/day.wgsl").exists()
            assert (blocked / ".base").is_dir() and not list(blocked.rglob(".garden-*"))
            os.chmod(saved / "shaders/day.wgsl", 0o600)
            garden("src", "export", second, saved)
            assert stat.S_IMODE((saved / "shaders/day.wgsl").stat().st_mode) == 0o600
            assert (saved / "shaders/day.wgsl").read_bytes() == shader.read_bytes()
            assert keep.read_bytes() == b"local"
            namespace_limit(garden, temp, second, shader.read_bytes(), asset_path)
            # A different live grant on the same mount does not inherit the pin.
            garden("halt")
            boot("sourceassets=41000")
            garden("src", "export", first, saved, success=False)
            assert (saved / "shaders/day.wgsl").read_bytes() == shader.read_bytes()
            # The same archive booted without a working-tree grant still exposes
            # public source identity. An asset export must acquire a private pin.
            garden("halt")
            boot()
            built = garden("build", "plain.main", first)
            assert "plain.g.bin" in built, built
            ran = garden("run", "-w", "5", "plain.main", first)
            assert f"(plain.main@{first}) exited with 0" in ran, ran
            # A hash is buildable only after its verified program has been installed.
            pin = garden("src", "hash", first, "plain.main").split()[0]
            assert "no verified installed program" in garden("build", pin, success=False)
            garden("src", "add", pin)
            assert "program.g.bin" in garden("build", pin)
            refused = garden("build", "gradient.main", first, success=False)
            assert "build needs loader support for read-only asset slots" in refused, refused
            assert hashlib.sha256(old).hexdigest() in garden("src", "show", first, "gradient.GRADIENT")
            garden("src", "export", first, saved, success=False)
            assert (saved / "shaders/day.wgsl").read_bytes() == shader.read_bytes()
            exited_source(garden)
            print("Garden resource: reachable shader, checked slots, pinned revisions, session renewal, remount, byte paths, rollback and grant refusal")
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
