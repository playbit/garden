"""A development start drops roots of another form (docs/lang.md 3, "A type
that changed"). Run the same boots with programs from the G compiler and
from the C path, and compare what they print and the objects they keep."""
from concurrent.futures import ThreadPoolExecutor
from itertools import product
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import entry
import hello
import linker
import source
import suite
import test

DIR = suite.OUT / "discard"  # hello.mk builds controls under suite

# Both programs name each root alike, so they share its entry. Every root
# but keep, first, aged and gone has a type the other cannot read. tests/rootseed.c
# puts the last three into forms neither compiler writes.
OLD = """
type Person = rec name buffer 32 byte, age int
type Text = rec title str, n int
persist keep int
persist person Person
persist mode int
persist grown buffer int
persist fixed int
persist list buffer int
persist text Text
persist first int
persist aged buffer int
persist gone buffer int

fn main = {
  if keep == 0 then {
    keep = 1
    for c in "Ann" { push person.name c }
    person.age = 30
    mode = 9
    push grown 4
    fixed = 5
    for i in 0..1000 { push list i }
    text = Text { "a title", 7 }
    first = 8
    push aged 9
    push gone 10
    commit keep person mode grown fixed list text first aged gone
  }
  print "old: " keep " " person.name[0..person.name.len] " " person.age " " mode " " grown.len " " fixed " " list.len " " text.title " " text.n " " first " " aged.len " " gone.len "\\n"
}
"""
NEW = """
type Person = rec name buffer 32 byte, born int
type Mode = enum#u32 Off#0 | On#1
type Grown = rec n int
type Text = rec label str, n int
persist keep int
persist person Person
persist mode Mode
persist grown Grown
persist fixed buffer int
persist list buffer float
persist text Text
persist first int
persist aged buffer int
persist gone buffer int

fn show = {
  let on = match mode { On => 1; Off => 0 }
  print "new: " keep " " person.name[0..person.name.len] " " person.born " " on " " grown.n " " fixed.len " " list.len " " text.label " " text.n " " first " " aged.len " " gone.len "\\n"
}

-- Fill every dropped root, and commit only one that was read.
fn peek = {
  show ()
  keep = keep + 1
  person.born = 1
  push fixed 1
  for i in 0..400000 { push list (float i) }
  text = Text { "unsaved", 1 }
  commit keep
}

fn main = {
  show ()
  if person.born == 0 then {
    person.born = 1996
    mode = On
    grown.n = 6
    push fixed 7
    push list 1.5
    text = Text { "a label", 8 }
    first = 9
    push aged 10
    push gone 11
    commit keep person mode grown fixed list text first aged gone
  }
}
"""
OWNED = """
type Child = rec number int
type Doc = rec cover obj Child, FIELD int
persist doc Doc
fn main = {
  if doc.FIELD == 0 then {
    newobj doc.cover Child { 11 }
    doc.FIELD = 1
    commit doc
  }
  print "owned\\n"
}
"""
HURT = """
persist hurt TYPE
fn main = {
  hurt = VALUE
  commit hurt
  print "hurt\\n"
}
"""
SOURCES = {"old": OLD, "new": NEW,
           "owned_old": OWNED.replace("FIELD", "age"), "owned_new": OWNED.replace("FIELD", "born"),
           "hurt_old": HURT.replace("TYPE", "int").replace("VALUE", "7"),
           "hurt_new": HURT.replace("TYPE", "float").replace("VALUE", "7.0")}
PROGRAMS = ("old.main", "new.main", "new.peek", "owned_old.main", "owned_new.main", "hurt_old.main", "hurt_new.main")

DROPPED = [
    ("person", "Person", "person has age in its entry where the program has born"),
    ("mode", "Mode", "mode holds 9, not a declared enum#u32 tag"),
    ("grown", "Grown", "its entry names an object, and the root is fixed-size"),
    ("fixed", "buffer int", "its entry names no object"),
    ("list", "buffer float", "list[] is int in its object and float in the program"),
    ("text", "Text", "text has title in its entry where the program has label"),
]
SEEDED = [
    ("first", "int", "its entry is of version 1, which this program does not read"),
    ("aged", "buffer int", "its object is of version 1, which this program does not read"),
    ("gone", "buffer int", "its object is not on this machine"),
]
WARNING = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ: (\S+): warning: dropping incompatible data of type "
                     r"(.+) for persist (\S+) \(dev mode\): (.+)\n")


def build():
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "export"], check=True)
    shutil.rmtree(DIR, ignore_errors=True)
    tree = DIR / "src"
    tree.mkdir(parents=True)
    shutil.copyfile("src/prelude.g", tree / "prelude.g")
    for name, text in SOURCES.items():
        (tree / (name + ".g")).write_text(text)
    profile = entry.inputs(test.BUILD)
    target, sdk, page = profile

    def native(peer):
        for name in PROGRAMS:
            binary = test.exchange(peer, entry.application(tree, name, profile), linker.PROGRAM_MAX)
            (DIR / (name + ".native.bin")).write_bytes(binary)

    # The checked stream must carry the same text for the warning.
    def checked(peer):
        for name in PROGRAMS:
            stream = DIR / (name + ".in")
            subprocess.run([test.BUILD / "export", "--program", tree, name, stream], check=True)
            image = linker.link(peer, target, stream.read_bytes(), sdk, page, writer=True)
            (DIR / (name + ".checked.bin")).write_bytes(image)

    def control(name):
        obj = DIR / (name + ".control.o")
        with obj.with_suffix(".c").open("wb") as out:
            subprocess.run(["_build/lang", "build", tree, name], stdout=out, check=True)
        elf = hello.link(obj, control=True)
        subprocess.run([hello.LLVM / "llvm-objcopy", "-O", "binary", elf, elf.with_suffix(".bin")], check=True)

    with ThreadPoolExecutor(max_workers=4) as pool:
        sessions = [pool.submit(test.session, native, parent="_build/tests/compiler/scan.g.bin"),
                    pool.submit(test.session, checked)]
        list(pool.map(control, PROGRAMS))
        for job in sessions:
            job.result()
    # The two inputs number the type descriptors differently, so compare
    # the text and the size of an image, and not every byte.
    for name in PROGRAMS:
        images = [(DIR / f"{name}.{kind}.bin").read_bytes() for kind in ("native", "checked")]
        text, stream = (sorted(re.findall(rb"[ -~]{3,}\0", image)) for image in images)
        assert text == stream and len(images[0]) == len(images[1]), (name, set(text) ^ set(stream))


def boot(app, disk, binary, discard, fault):
    app.write_bytes(Path(binary).read_bytes())
    cmd = ("console=hvc0 share=garden driver_async_probe=virtio-pci cellshare=2 "
           + ("discard=0 " if discard else "") + "-- /garden/" + str(app))
    log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", cmd, "2048", "4",
                                   f"share={Path.cwd()}", f"disk={disk}"],
                                  stderr=subprocess.STDOUT, text=True, timeout=90).replace("\r\n", "\n")
    assert log.count(": fault:") == int(fault), log
    text = re.search(r"^bedrock: cell 0: /garden/.*\n((?s:.*?))bedrock: cell 0: (?:exit 0:|fault: BRK)", log, re.M)
    assert text, log
    return text[1]


def series(kinds, name, steps):
    """Build the old programs with one compiler and the new ones with the other or
    the same. Run steps of (program, discard, expected warnings, expected text, fault) on
    one disk. Return the number of live objects after the last."""
    with tempfile.TemporaryDirectory(dir=DIR) as tmp:
        disk = Path(tmp) / "store"
        app = Path(tmp).resolve().relative_to(Path.cwd()) / "app.bin"
        with disk.open("wb") as f:
            f.truncate(1 << 40)
        for i, (program, discard, dropped, expected, fault) in enumerate(steps):
            kind = kinds[program.split(".")[0].endswith("new")]
            binary = "_build/tests/rootseed.bin" if program == "seed" else DIR / f"{program}.{kind}.bin"
            text = boot(app, disk, binary, discard, fault)
            where = (kind, name, i, program, text)
            space = program.split(".")[0]
            seen = []
            for place, ty, root, reason in WARNING.findall(text):
                if kind == "native":
                    assert place == f"{space}.{root}", where
                else:
                    assert re.fullmatch(r"\S*" + space + r"\.g:\d+", place), where
                seen.append((root, ty, reason))
            assert sorted(seen) == sorted(dropped), (where, sorted(seen), sorted(dropped))
            assert WARNING.sub("", text) == expected, where
        ids = subprocess.check_output(["_build/storeverify", disk, "--cell-ids"], text=True, stderr=subprocess.STDOUT)
        return len(re.findall(r"^cell object ", ids, re.M))


FILLED = "old: 1 Ann 30 9 1 5 1000 a title 7 8 1 1\n"
SERIES = {
    # An ordinary start refuses. A dropped root stays as it was on disk
    # until its own commit, whatever else commits.
    "roots": [
        ("old.main", False, [], FILLED, False),
        ("new.main", False, [], "persist person: " + DROPPED[0][2] + "\n", True),
        ("new.peek", True, DROPPED, "new: 1  0 0 0 0 0  0 8 1 1\n", False),
        ("old.main", False, [], FILLED.replace("old: 1", "old: 2"), False),
        ("seed", False, [], "", False),
        ("new.main", True, DROPPED + SEEDED, "new: 2  0 0 0 0 0  0 0 0 0\n", False),
        ("new.main", False, [], "new: 2  1996 1 6 1 1 a label 8 9 1 1\n", False),
        ("new.main", True, [], "new: 2  1996 1 6 1 1 a label 8 9 1 1\n", False),
    ],
    "owned": [
        ("owned_old.main", False, [], "owned\n", False),
        ("owned_new.main", True, [], "persist doc: cannot discard a document with owned fields\n", True),
        ("owned_old.main", True, [], "owned\n", False),
    ],
    "damage": [
        ("hurt_old.main", False, [], "hurt\n", False),
        ("seed", False, [], "", False),
        ("hurt_new.main", True, [], "persist hurt: its entry's schema hash is not its schema's\n", True),
    ],
}

# A commit retires the object it replaces. The seeded id of gone leaves its
# first object without a name, beside the four that the new program holds.
LEFT = {"roots": 5, "owned": 1, "damage": 0}


def main():
    subprocess.run(["gmake", "-s", "_build/storeverify"], check=True)
    build()
    with ThreadPoolExecutor(max_workers=3) as pool:
        jobs = {(name, kinds): pool.submit(series, kinds, name, steps)
                for name, steps in SERIES.items() for kinds in product(("native", "control"), repeat=2)}
        objects = {key: job.result() for key, job in jobs.items()}
    for name, steps in SERIES.items():
        left = {n for (series_name, _), n in objects.items() if series_name == name}
        assert left == {LEFT[name]}, objects
        print(name, len(steps), "boots in 4 pairs of compilers,", LEFT[name], "objects left")


if __name__ == "__main__":
    main()
