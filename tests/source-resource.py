#!/usr/bin/env python3
"""Bind and round-trip a local WGSL shader through source, init and sys.fs."""
from pathlib import Path
import hashlib
import os
import shutil
import socket
import struct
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
        # The canonical asset frames fit on their own. Eight binary-leaf
        # frames make the bound mirror exceed the limit after binding.
        (directory / path).write_bytes(bytes([i]) * 1048400)
        (directory / f"tool{i}.binary.g").write_text(f"{i:064x}\n")
    (directory / ".base").write_text(parent_commit + "\n")
    sessions = garden("src", "sessions")
    result = garden("src", "import", directory, success=False)
    assert "canonical resource mirror exceeds the 8388608-byte import limit" in result, result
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


def save_protocol(garden, boot, temp, instance):
    directory = Path(temp) / "editor"
    directory.mkdir()
    original = (FIXTURE / "shaders/day.wgsl").read_text()
    green = "@fragment fn fs(@builtin(position) p:vec4f)->@location(0) vec4f{return vec4f(0,fract(p.y/64),0,1);}\n"
    blue = original.replace("(r, g, b, 1.0)", "(b, r, g, 1.0)")
    text = ('resource DAY "day.wgsl"\nresource ALSO "day.wgsl"\nresource NIGHT "night.wgsl"\n'
            'fn main = { assert DAY.len > 0 }\n')
    (directory / "shader.g").write_text(text)
    for path in ("day.wgsl", "night.wgsl"):
        (directory / path).write_text(original)
    garden("src", "import", directory)

    def request(n):
        return struct.pack("<QQ", 17, n).hex()

    def src(op, *args, **kw):
        return garden("src", op, "mirror", *args, **kw)

    def bound(name, data):
        actual = src("show", "shader." + name)
        assert hashlib.sha256(data.encode()).hexdigest() in actual, actual

    def fs_client(marker):
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "buildport=0", "gateway=0", "fs=1",
               "fsclient=2", "fsids=52000-52100", "_build/apps/gateway.bin", "_build/apps/fs.g.bin",
               "_build/tests/fssavedreply.g.bin")
        until = time.monotonic() + 15
        while True:
            log = garden("console", "-l", "100")
            if marker in log and "sv: cell 2: exit 0:" in log:
                break
            assert time.monotonic() < until and "fault:" not in log, log
            time.sleep(.05)

    names = {"shader.DAY", "shader.ALSO"}

    def pin_boot(ids):
        garden("boot", "offscreen=1", "service=0", "buildport=0", "gateway=0", "source=1",
               "fs=2", "sourceassets=1", ids, "_build/apps/gateway.bin", "_build/apps/source.bin",
               "_build/tests/fspinhandoff.g.bin")

    # The following editor checks start at the original imported bindings.
    # Do the interrupted handoffs on a disposable clone of that store.
    garden("halt")
    disk = BUILD / (instance + ".store.img")
    original_disk = Path(temp) / "before-handoffs.img"
    disk.rename(original_disk)
    subprocess.run(["cp", "-c", original_disk, disk], check=True)
    pin_boot("fsids=53000-53099")
    assert "pending pin release" in src("save", request(190), *sorted(names),
                                        stdin=original, success=False)
    src("save-file", request(191), "shader.NIGHT", stdin=original)
    assert "pending pin release" in src("abandon", request(191), success=False)
    for owed in (True, False):
        garden("halt")
        pin_boot("fsids=53300-53399" if owed else "fsids=53100-53199")
        deadline = time.monotonic() + 50
        settled = "fs: recovered pin handoff 191" if owed else "fs: Source grant accessible"
        while True:
            start = time.monotonic()
            garden("src", "sessions")
            elapsed = time.monotonic() - start
            assert elapsed < 5, f"graph read waited {elapsed:.3f}s for pin recovery"
            log = garden("console", "-l", "200")
            if settled in log:
                break
            assert time.monotonic() < deadline, log
            time.sleep(.1)
        # Each request was driven by ordinary graph reads. Check the durable
        # editor entries under their original grant after both replies.
        limit = time.monotonic() + 5
        while src("saves").strip():
            assert time.monotonic() < limit, log
        log = garden("console", "-l", "200")
        assert log.count("fs: withheld completion after applying 190") == int(owed), log
        assert log.count("fs: withheld release before applying 191") == int(owed), log
        assert log.count("fs: withheld replacement grant reply") == int(owed), log
        assert log.count("fs: closed Source session during grant query") == 1, log
        assert "fs: Source grant waited on membership" in log, log
        # The completed edit selected two declarations of the same file.
        assert log.count("fs: recovered pin handoff 190") == (2 if owed else 0), log
        assert log.count("fs: recovered pin handoff 191") == int(owed), log
    garden("halt")
    original_disk.replace(disk)
    boot("sourceassets=1", "fsids=53200-53299")

    def binding(name):
        return src("binding", "shader." + name).split()

    day_ref = binding("DAY")[0]
    assert binding("NIGHT")[0] != day_ref
    assert set(src("users", "file", day_ref).split()) == names
    digest = hashlib.sha256(original.encode()).hexdigest()
    assert set(src("users", "digest", digest).split()) == names | {"shader.NIGHT"}
    # A fresh ID for an unchanged resource import is also a durable result.
    snapshot = Path(temp) / "unchanged"
    shutil.copytree(directory, snapshot)
    assert "nothing changed" in garden("src", "import", snapshot, request(95))
    unchanged = src("rebind", request(95))
    snapshot_base = (snapshot / ".base").read_bytes()
    src("put", "shader", stdin="fn extra -> int = 91\n")
    src("commit", "Add extra")
    src("delete", "shader.extra")
    assert "changed after import" in garden("src", "import", snapshot, request(95), success=False)
    assert "91" in garden("src", "show", "main", "shader.extra")
    assert (snapshot / ".base").read_bytes() == snapshot_base
    src("abort")
    garden("src", "open", "main", "mirror")
    src("delete", "shader.extra")
    src("commit", "Remove extra")
    # Use a fresh unchanged receipt at this base for the private proof check.
    src("export", snapshot)
    assert "nothing changed" in garden("src", "import", snapshot, request(124))
    committed_day = binding("DAY")
    src("save", request(120), *sorted(names), stdin=original)
    assert binding("DAY")[1] != committed_day[1]
    assert "changed after import" in garden("src", "import", snapshot, request(124), success=False)
    src("abort")
    garden("src", "open", "main", "mirror")
    assert binding("DAY") == committed_day
    code_only = Path(temp) / "reuse-id-without-resources"
    code_only.mkdir()
    (code_only / "shader.g").write_text("fn main = { }\n")
    assert "cannot be empty" in garden("src", "import", code_only, "", success=False)
    assert "different import" in garden("src", "import", code_only, request(95), success=False)
    bound("DAY", original)
    (directory / "day.wgsl").write_text(blue)
    garden("src", "import", directory, request(126))
    accepted = (directory / ".base").read_text().strip()
    assert accepted in garden("src", "import", directory, request(126))
    bound("DAY", blue)
    bound("ALSO", blue)
    bound("NIGHT", original)
    src("save", request(121), *sorted(names), stdin=blue)
    private_day = binding("DAY")
    assert "commit or abort" in garden("src", "import", snapshot, request(122), success=False)
    assert binding("DAY") == private_day
    garden("src", "open", "main", "anne")
    garden("src", "put", "anne", "shader", stdin="fn alongside -> int = 23\n")
    advanced = garden("src", "commit", "anne", "Unrelated edit")
    assert src("commit", "Checkpoint timestamp") == advanced
    assert "23" in src("show", "shader.alongside") and binding("DAY") == private_day
    assert src("rebind", request(95)) == unchanged
    # The source replay returns the old root. The CLI's subsequent conditional
    # commit detects that the working tree now selects the newer import.
    src("put", "shader", stdin="fn concurrent -> int = 17\n")
    assert "changed after import" in garden("src", "import", snapshot, request(95), success=False)
    assert "17" in src("show", "shader.concurrent")
    src("delete", "shader.concurrent")
    bound("DAY", blue)
    (directory / "day.wgsl").write_text(original)
    garden("src", "import", directory)
    first_hash = src("hash", "shader.main")
    src("save-intent", request(100), *sorted(names), stdin="// failed\n")
    src("save-intent", request(101), *sorted(names), stdin=green)
    fs_client("close reply discarded")
    garden("halt")
    boot()
    assert "working-tree grant" in src("rebind", request(101), success=False)
    garden("halt")
    boot("sourceassets=1")
    assert request(101) in src("saves")
    # The bound night file was renamed and its old name reused. Prepare
    # against its FileRef, then reboot before either close reaches fs.
    src("save-intent", request(128), "shader.NIGHT", stdin=original)
    src("save-intent", request(129), "shader.NIGHT", stdin="// stale\n")
    garden("halt")
    boot("sourceassets=1")
    assert "different save" in src("save-file", request(128), "shader.NIGHT", stdin="wrong", success=False)
    src("save-file", request(128), "shader.NIGHT", stdin=original)
    src("save-file", request(128), "shader.NIGHT", stdin=original)
    src("rebind", request(128))
    assert "close failed" in src("save-file", request(129), "shader.NIGHT", stdin="// stale\n", success=False)
    assert request(129) not in src("saves")
    bound("NIGHT", original)
    # An existing unretained file is visited before the reused day path
    # refuses this import. Preparing the first file must leave no pin.
    rejected = Path(temp) / "rejected"
    shutil.copytree(directory, rejected)
    (rejected / "aaa.wgsl").write_text("not retained")
    with (rejected / "shader.g").open("a") as f:
        f.write('\nresource AAA "aaa.wgsl"\n')
    # Record every space generation. A rejected proposal must leave no
    # unreachable source definitions or trees, even for distinct inputs.
    def generations():
        return [line.split(",")[:3] for line in garden("spaces").splitlines() if line.startswith("space ")]

    spaces = generations()
    for value in (13, 14):
        with (rejected / "shader.g").open("a") as f:
            f.write(f"fn candidate{value} -> int = {value}\n")
        assert "explicitly rebind" in garden("src", "import", rejected, request(97), success=False)
        assert generations() == spaces
    src("rebind", request(100), success=False)
    src("abandon", request(100))
    src("put", "shader", stdin="fn unrelated -> int = 42\n")
    src("commit", "Unrelated edit while the file receipt is pending")
    for name in ("DAY", "ALSO", "NIGHT"):
        bound(name, original)
    garden("src", "collect")
    # Deliver the real source request and discard its reply at the port.
    with socket.socket(socket.AF_UNIX) as port:
        port.connect(str(BUILD / (instance + ".sock")))
        q = struct.pack("<4I32s72s72s592s592s", 33, 0, 0, 0, b"", b"mirror", request(101).encode(), b"", b"")
        port.sendall(struct.pack("<II", 22, len(q)) + q)
        with port.makefile("rb") as replies:
            diagnostics = []
            while True:
                kind, size = struct.unpack("<II", replies.read(8))
                body = replies.read(size)
                if kind == 107:
                    assert struct.unpack_from("<q", body, 8)[0] == 0, diagnostics
                    break
                diagnostics.append(body)
        # The editor never receives the returned root or marks this request done.
    for name in ("DAY", "ALSO"):
        bound(name, green)
    bound("NIGHT", original)
    assert "42" in src("show", "shader.unrelated")
    assert src("hash", "shader.main") != first_hash
    assert binding("DAY")[0] == day_ref and binding("DAY")[2:] == [hashlib.sha256(green.encode()).hexdigest(), str(len(green))]
    exported = Path(temp) / "after-close"
    src("export", exported)
    assert (exported / "day.wgsl").read_bytes() == green.encode()
    historical_commit = src("commit", "Recover original FileRef")
    # Explicitly select the replacement File ID. Its users can now save C.
    for name in sorted(names):
        src("put", "shader", stdin=f'resource {name.split(".")[1]} "day.wgsl"\n')
    src("save", request(112), *sorted(names), stdin=green)
    replacement = binding("DAY")
    assert src("commit", "Select replacement") == historical_commit
    src("move", "shader.DAY", "shader.MOVED")
    src("abort")
    garden("src", "open", "main", "mirror")
    assert binding("DAY") == replacement
    assert replacement[0] != day_ref
    assert "invalid destination" in src("move", "shader.ALSO", ".MOVED", success=False)
    assert binding("ALSO") == replacement
    src("move", "shader", "editor.effects")
    assert src("binding", "editor.effects.DAY").split() == replacement
    assert set(src("users", "file", replacement[0]).split()) == {"editor.effects.DAY", "editor.effects.ALSO"}
    src("move", "editor.effects", "shader")
    src("move", "shader.DAY", "shader.MOVED")
    assert binding("MOVED") == replacement
    assert set(src("users", "file", replacement[0]).split()) == {"shader.MOVED", "shader.ALSO"}
    src("move", "shader.MOVED", "shader.DAY")
    src("save", request(105), *sorted(names), stdin=blue)
    c_hash = src("hash", "shader.main")
    c_root = src("rebind", request(105))
    assert src("rebind", request(101)) != c_root and src("hash", "shader.main") == c_hash
    for name in ("DAY", "ALSO"):
        bound(name, blue)
    # Save identical bytes with a new descriptor timestamp.
    before_timestamp = binding("DAY")
    assert src("save", request(106), *sorted(names), stdin=blue) == c_root
    assert src("hash", "shader.main") == c_hash
    after_timestamp = binding("DAY")
    assert after_timestamp[0] == before_timestamp[0] and after_timestamp[1] != before_timestamp[1]
    assert after_timestamp[2:] == before_timestamp[2:]
    for n, edit in [(107, "remove"), (108, "retarget")]:
        src("save-file", request(n), *sorted(names), stdin=f"// {edit}\n")
        if edit == "remove":
            src("delete", "shader.ALSO")
        else:
            src("put", "shader", stdin='resource ALSO "night.wgsl"\n')
        assert "selected declaration changed" in src("rebind", request(n), success=False)
        bound("DAY", blue)
        assert request(n) in src("saves")
        src("abandon", request(n))
        src("put", "shader", stdin='resource ALSO "day.wgsl"\n')
    src("save-file", request(111), "shader.NIGHT", stdin="// abandoned\n")
    src("abandon", request(111))
    bound("NIGHT", original)
    aliases = Path(temp) / "alias-import"
    aliases.mkdir()
    (aliases / "shader.g").write_text('resource LEFT "alias-one"\nresource RIGHT "alias-two"\n')
    for leaf in ("alias-one", "alias-two"):
        (aliases / leaf).write_text("shared bytes")
    garden("src", "import", aliases, request(118))
    assert binding("LEFT") == binding("RIGHT")
    bound("LEFT", "shared bytes")
    (aliases / "alias-two").write_text("different")
    assert "one FileRef with different bytes" in garden("src", "import", aliases, request(119), success=False)
    src("save", request(125), "shader.LEFT", stdin="shared bytes")
    garden("src", "open", "main", "changed")
    garden("src", "delete", "changed", "shader.LEFT")
    garden("src", "commit", "changed", "Remove edited resource")
    assert "privately edited declaration" in src("commit", "Checkpoint after removal", success=False)
    src("put", "shader", stdin="fn local -> int = 23\n")
    assert "privately edited declaration" in src("commit", "Checkpoint mixed edit", success=False)
    bound("LEFT", "shared bytes")
    fs_client("released request pins")
    print("Editor saves: lost replies, name reuse, unrelated edit, atomic selection, replay, grant and pin lifetime")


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
        shutil.copytree(ROOT / "src", src, ignore=shutil.ignore_patterns(".base"))
        shutil.copytree(FIXTURE, src, dirs_exist_ok=True)
        shader = src / "shaders/day.wgsl"
        old = shader.read_bytes()
        # POSIX treats the slash before a combining mark as its own separator.
        asset_path = "palette/\u0301shader.G"
        binary_asset = src / "font.binary"
        binary_asset.write_bytes(b"opaque resource")
        extra = src / asset_path
        extra.parent.mkdir()
        extra.write_bytes(b"palette")
        declaration = ('\nresource PALETTE "' + asset_path + '"\n').encode()
        source = src / "gradient.g"
        (src / "album").write_bytes(b"cover")
        (src / "shader.G").write_bytes(b"raw shader")
        source.write_bytes(source.read_bytes() + declaration + b'\nresource COVER "album"\nresource RAW "shader.G"\nresource FONT "font.binary"\n')
        saved = Path(temp) / "old"
        saved.mkdir()
        keep = saved / "untouched.binary"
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
            assert (saved / "font.binary").read_bytes() == binary_asset.read_bytes()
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
            assert "gradient.g.bin" in garden("build", "gradient.main", first)
            refused = garden("run", "gradient.main", first, success=False)
            assert "refused" in refused, refused
            assert hashlib.sha256(old).hexdigest() in garden("src", "show", first, "gradient.GRADIENT")
            garden("src", "export", first, saved, success=False)
            assert (saved / "shaders/day.wgsl").read_bytes() == shader.read_bytes()
            exited_source(garden)
            garden("halt")
            boot("sourceassets=1", "fsids=51000-51100")
            save_protocol(garden, boot, temp, name)
            print("Garden resource: reachable shader, checked slots, pinned revisions, session renewal, remount, byte paths, rollback and grant refusal")
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
