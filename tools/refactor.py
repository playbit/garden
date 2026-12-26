"""M12–13 refactoring trial. Run from the root after gmake _build/lang _build/refactor."""
from collections import Counter, defaultdict
from dataclasses import dataclass, replace
from functools import cache
from hashlib import sha256
from itertools import count
from pathlib import Path
from statistics import median
from subprocess import run
from tempfile import TemporaryDirectory
from timeit import repeat
import json
import re


def digest(value):
    return sha256(json.dumps(value, sort_keys=True).encode()).digest()


# Separate revision identities even for two saves of exactly the same bytes.
serial = count()


@dataclass(frozen=True)
class Pin:
    rev: bytes
    files: tuple

    def args(self):
        return [self.rev.hex(), *(x for pair in self.files for x in pair), ""]


def pin(files):
    return Pin(digest((next(serial), files)), tuple(sorted(files.items())))


@cache
def planner(op, base, *args):
    cmd = ["_build/refactor", op, *base.args()]
    for arg in args:
        cmd.extend(arg.args() if isinstance(arg, Pin) else [arg])
    # Universal newline translation would make CRLF and LF replays compare equal.
    p = run(cmd, capture_output=True)
    if op == "merge" and p.returncode == 3:
        return p.stdout.decode()
    if op == "move" and p.returncode == 2:
        raise Review("move refused")
    if p.returncode:
        raise RuntimeError((cmd, p.stderr))
    fields = p.stdout.decode().split("\0")
    assert len(fields) % 2 and fields[-1] == ""
    pairs = list(zip(fields[::2], fields[1::2]))
    if op == "forms":
        return dict(pairs)
    files = dict((base if op == "move" else args[0]).files)
    for key, value in pairs:
        if key.startswith("-"):
            del files[key[1:]]
        else:
            assert key.startswith("+")
            files[key[1:]] = value
    return pin(files)


def forms(p):
    return planner("forms", p)


def edit(p, old, new):
    assert sum(text.count(old) for _, text in p.files) == 1
    return pin({path: text.replace(old, new) for path, text in p.files})


def expand(names, src, dst):
    return {n: dst + n[len(src):] for n in names if n == src or n.startswith(src + ".")}


@dataclass(frozen=True)
class Hint:
    before: bytes
    after: bytes
    src: str
    dst: str


@dataclass
class Side:
    tree: Pin
    ids: dict
    hints: tuple = ()


def save(p, parent=None, move=None):
    # A structural operation carries IDs. A file save knows surviving names
    # only. Passing through a deletion breaks continuity even at the same name.
    ids = {n: digest((p.rev.hex(), n))[:16] for n in forms(p)}
    if parent:
        renames = expand(parent.ids, *move) if move else {}
        for old, ident in parent.ids.items():
            new = renames.get(old, old)
            if new in ids:
                ids[new] = ident
    assert len(set(ids.values())) == len(ids)
    return Side(p, ids)


def structural(base, src, dst):
    tree = pin(dict(planner("move", base.tree, src, dst).files))
    side = save(tree, base, (src, dst))
    side.hints = (Hint(base.tree.rev, tree.rev, src, dst),)
    return side


class Review(Exception):
    pass


def infer(base, head):
    # Key the resolved rendering, masking only the declaration's own name.
    def index(before, after):
        by_body = defaultdict(list)
        for name in before.keys() - after.keys():
            key = re.sub(r"^fn \w+\b", "fn _", before[name])
            by_body[key].append(name)
        return by_body

    lost = index(forms(base.tree), forms(head.tree))
    new = index(forms(head.tree), forms(base.tree))
    moves = {}
    for key in lost.keys() & new.keys():
        if len(lost[key]) != 1 or len(new[key]) != 1:
            raise Review(f"ambiguous {sorted(lost[key])} -> {sorted(new[key])}")
        moves[lost[key][0]] = new[key][0]
    return moves


def evidence(base, head):
    if not head.hints:
        return {}
    if len(head.hints) != 1:
        raise Review("inconsistent records")
    h = head.hints[0]
    if (h.before, h.after) != (base.tree.rev, head.tree.rev):
        raise Review("stale record")
    before, after = forms(base.tree), forms(head.tree)
    moves = expand(before, h.src, h.dst)
    if not moves or any(n in after or dst not in after or dst in before for n, dst in moves.items()):
        raise Review("bad endpoints")
    if planner("move", base.tree, h.src, h.dst).files != head.tree.files:
        raise Review("replay mismatch")
    return moves


def stable(base, head):
    by_id = {ident: n for n, ident in head.ids.items()}
    moves = {}
    for n, ident in base.ids.items():
        if n in head.ids and head.ids[n] != ident:
            raise Review("recreated")
        if ident in by_id and by_id[ident] != n:
            moves[n] = by_id[ident]
    return moves


def operation(base, moves):
    # The trial admits one operation per side, including a whole namespace.
    if len(moves) == 1:
        return next(iter(moves.items()))
    a, b = next(iter(moves.items()))
    src, dst = a.rpartition(".")[0], b.rpartition(".")[0]
    if not src or not dst or expand(forms(base.tree), src, dst) != moves:
        raise Review("multiple operations")
    return src, dst


def guard(base, a, b):
    # Distinct additions could be competing moves, even without a content
    # match or shared caller. Surface the candidates without pairing them.
    before, ours, theirs = (forms(s.tree).keys() for s in (base, a, b))
    dropped = before - ours - theirs
    x, y = ours - before - theirs, theirs - before - ours
    if dropped and x and y:
        raise Review(f"check {sorted(dropped)} -> {sorted(x)} vs {sorted(y)}")


def compare(method, base, a, b, matches):
    if method == "names":
        return planner("merge", base.tree, a.tree, b.tree)
    for side in (a, b):
        matches.append({} if method == "guard" else method(base, side))
    left, right = matches
    if left and right and left != right:
        raise Review(f"different moves {left} vs {right}")
    guard(base, a, b)
    if not left and not right:
        return planner("merge", base.tree, a.tree, b.tree)
    op = operation(base, left or right)
    old = planner("move", base.tree, *op)
    heads = []
    for side, moved in zip((a, b), matches):
        tree = side.tree
        if not moved:
            if not all(n in forms(tree) and dst not in forms(tree)
                       for n, dst in (left or right).items()):
                raise Review("move against deletion or addition")
            tree = planner("move", tree, *op)
        heads.append(tree)
    return planner("merge", old, *heads)


@dataclass
class Race:
    label: str
    base: Side
    a: Side
    b: Side
    expected: Pin | None  # Compare all resolved forms, or require a decision.
    anna: tuple | dict = ()  # Ground truth for scoring only, independent of the sidecars.
    ben: tuple = ()


READ = "weather.read"
SENSOR = "weather.sensor.read"
DEVICE = "weather.device.read"
BODY = "fn read -> int = 10\n"


def weather():
    for caller in ("", "fn display -> int = read ()\n"):
        tag = "+caller" if caller else "-no-caller"
        base = save(pin({"weather.g": BODY + caller}))
        a = structural(base, READ, SENSOR)
        fix = save(edit(base.tree, "10", "11"), base)
        want = pin({"weather.g": caller.replace("read", SENSOR),
                    "weather/sensor.g": BODY.replace("10", "11")})
        yield Race("fix" + tag, base, a, fix, want, (READ, SENSOR))
        raw_a = save(pin(dict(a.tree.files)), base)
        for dest in (SENSOR, DEVICE):
            b = structural(base, READ, dest)
            same = dest == SENSOR
            yield Race(("same" if same else "split") + tag, base, a, b,
                       a.tree if same else None, (READ, SENSOR), (READ, dest))
            raw_b = save(pin(dict(b.tree.files)), base)
            yield Race(("text-same" if same else "text-split") + tag, base, raw_a, raw_b,
                       a.tree if same else None, (READ, SENSOR), (READ, dest))
        yield Race("text-fix" + tag, base, raw_a, fix, want, (READ, SENSOR))

    # The final iteration includes a caller.
    hint, = a.hints
    for label, records in [
        ("missing", ()),
        ("stale-base", (replace(hint, before=pin(dict(base.tree.files)).rev),)),
        ("stale-head", (replace(hint, after=pin(dict(a.tree.files)).rev),)),
        ("wrong-target", (replace(hint, dst=DEVICE),)),
        ("contradiction", (hint, replace(hint, dst=DEVICE))),
    ]:
        yield Race(label, base, replace(a, hints=records), fix, want, (READ, SENSOR))
    renamed = structural(base, READ, "weather.sample")
    yield Race("rename-fix", base, renamed, fix, edit(renamed.tree, "10", "11"),
               (READ, "weather.sample"))
    changed = save(edit(renamed.tree, "10", "12"), renamed)
    yield Race("rename-edit-vs-fix", base, changed, fix, None, (READ, "weather.sample"))
    yield Race("rename-edit-vs-rename", base, changed, renamed, changed.tree,
               (READ, "weather.sample"), (READ, "weather.sample"))

    # Same move followed by independent work, with and without the scale conflict.
    base = save(pin({"weather.g": BODY + "fn poll = 5\nfn scale = 1\n"}))
    a = structural(base, READ, SENSOR)
    b = structural(base, READ, SENSOR)
    a = save(edit(a.tree, "scale = 1", "scale = 2\nfn trend = sensor.read () * 2"), a)
    b = save(edit(b.tree, "poll = 5", "poll = 10"), b)
    yield Race("poll-trend", base, a, b, edit(a.tree, "poll = 5", "poll = 10"),
               (READ, SENSOR), (READ, SENSOR))
    yield Race("scale", base, a, save(edit(b.tree, "scale = 1", "scale = 3"), b),
               None, (READ, SENSOR), (READ, SENSOR))

    base = save(pin({"weather/pair.g": "fn dry -> int = 10\nfn wet -> int = 10\n"}))
    a = structural(base, "weather.pair", "weather.sensor")
    b = save(edit(base.tree, "dry -> int = 10", "dry -> int = 11"), base)
    yield Race("twins", base, a, b, pin({"weather/sensor.g": dict(b.tree.files)["weather/pair.g"]}),
               ("weather.pair", "weather.sensor"))

    base = save(pin({"weather.g": "fn offset -> int = 1\nfn read -> int = offset ()\n",
                     "weather/sensor.g": "fn offset -> int = 9\n"}))
    a = structural(base, READ, SENSOR)
    b = save(edit(base.tree, "offset ()", "offset () + 1"), base)
    yield Race("qualified", base, a, b, edit(a.tree, "weather.offset ()", "weather.offset () + 1"),
               (READ, SENSOR))
    raw = save(edit(a.tree, "weather.offset ()", "offset ()"), base)
    assert "@weather.sensor.offset" in forms(raw.tree)[SENSOR]
    raw.hints = (Hint(base.tree.rev, raw.tree.rev, READ, SENSOR),)
    yield Race("changed-binding", base, raw, b, None, (READ, SENSOR))
    base = save(pin({"x.g": "fn a -> int = 1\n"}))
    a = save(pin(dict(base.tree.files) | {"x/sub/m.g": "fn e -> int = a ()\n"}), base)
    b = save(pin(dict(base.tree.files) | {"x/sub.g": "fn a -> int = 2\n"}), base)
    yield Race("rebound", base, a, b, None)

    base = save(pin({"weather.g": BODY}))
    b = save(edit(base.tree, "10", "11"), base)
    deleted = save(pin({"weather.g": ""}), base)
    recreated = save(pin(dict(base.tree.files)), deleted)
    yield Race("recreate", base, recreated, b, None)
    yield Race("opaque-recreate", base, save(recreated.tree, base), b, None)
    # Same endpoints as a genuine move. The new definition is independent.
    fresh = save(pin({"weather.g": "", "weather/sensor.g": BODY}), deleted)
    yield Race("lookalike", base, fresh, b, None)
    forged = Hint(base.tree.rev, fresh.tree.rev, READ, SENSOR)
    yield Race("forged", base, replace(fresh, hints=(forged,)), b, None)
    a = structural(base, READ, SENSOR)
    b = structural(base, READ, DEVICE)
    decoy = save(pin({"weather.g": "", "weather/sensor.g": BODY.replace("10", "12"),
                      "weather/device.g": BODY}), a)
    yield Race("decoy", base, decoy, save(edit(base.tree, "10", "11"), base),
               None, (READ, SENSOR))
    yield Race("edited-split", base, save(edit(a.tree, "10", "12"), a),
               save(edit(b.tree, "10", "11"), b), None, (READ, SENSOR), (READ, DEVICE))
    a = save(pin({"weather.g": "fn trend = 1\n"}), base)
    b = save(pin({"weather.g": "fn poll = 2\n"}), base)
    yield Race("independent", base, a, b, pin({"weather.g": "fn trend = 1\nfn poll = 2\n"}))


def excerpt(commit, path, *ranges):
    text = run(["git", "show", f"{commit}:src/{path}"], check=True,
               capture_output=True).stdout.decode().splitlines(keepends=True)
    return "".join("".join(text[first-1:last]) for first, last in ranges)


def history():
    # Exact historical excerpts. Only Ben's concurrent changes are invented.
    scene = "f77ebd47729866e2347f4f3fc9735bc18493eb1e"
    old, new = "std/scene/host.g", "std/scene/store.g"
    base = save(pin({old: excerpt(scene + "^", old, (1156, 1156))}))
    after = excerpt(scene, new, (511, 511))
    assert after == dict(base.tree.files)[old]
    a = save(pin({new: after}), base)
    b = save(edit(base.tree, "* e", "* (1 - e)"), base)
    yield Race("#86", base, a, b, pin({new: dict(b.tree.files)[old]}),
               ("std.scene.host.between", "std.scene.store.between"))

    home = "b90b9b719f429eefd8c4a6499604c2dd11bbce9e"
    old, new = "sys/home/signin.g", "sys/home/sign_in.g"
    lines = ((30, 31), (327, 327))
    base = save(pin({old: excerpt(home + "^", old, *lines)}))
    after = pin({new: excerpt(home, new, *lines)})
    b = save(edit(base.tree, "Update Garden", "Update first"), base)
    a = structural(base, "sys.home.signin", "sys.home.sign_in")
    assert a.tree.files == after.files
    for label, side in [("#203-text", save(after, base)), ("#203-editor", a)]:
        yield Race(label, base, side, b, pin({new: dict(b.tree.files)[old]}),
                   ("sys.home.signin", "sys.home.sign_in"))

    move = "e2b1bb70b6f667bf5c85bd069297172b730c5875"
    old, new = "sys/home/look.g", "std/base58.g"
    base = save(pin({old: excerpt(move + "^", old, (215, 249))}))
    a = save(pin({new: excerpt(move, new, (1, 36))}), base)
    b = save(edit(base.tree, "while k >= 0", "while 0 <= k"), base)
    yield Race("#30", base, a, b, None, {
        "sys.home.look.base58": "std.base58.encode",
        "sys.home.look.ALPHABET": "std.base58.ALPHABET",
    })


def graph_control():
    for caller in ("", "fn display -> int = read ()\n"):
        for target in (None, SENSOR, DEVICE):
            with TemporaryDirectory() as tmp:
                def g(*args, text="", status=0):
                    result = run(["_build/lang", "graph", tmp + "/store", *args],
                                 input=text, text=True, capture_output=True)
                    assert result.returncode == status, (args, result)
                    return result.stdout

                g("open", "main", "seed")
                g("put", "seed", "weather", text=BODY + caller)
                g("commit", "seed", "base")
                for ref, dst in [("anna", SENSOR), ("ben", target)]:
                    g("merge", ref, "main")
                    g("open", ref, ref + "-edit")
                    if dst:
                        g("move", ref + "-edit", READ, dst)
                    else:
                        g("put", ref + "-edit", "weather", text=BODY.replace("10", "11"))
                    g("commit", ref + "-edit", ref)
                if not target or (target == DEVICE and caller):
                    g("merge", "anna", "ben", "review", status=3)
                    name = "weather.display" if target else READ
                    assert g("conflicts", "review").split()[1] == name
                else:
                    g("merge", "anna", "ben", "review")
                    g("check", "anna")
                    for name in {SENSOR, target}:
                        assert "10" in g("show", "anna", name)
    print("graph: 6 races verified")


def exact_replay():
    text = (BODY + "fn display -> int = read ()\n").replace("\n", "\r\n")
    base = save(pin({"weather.g": text}))
    moved = structural(base, READ, SENSOR)
    assert evidence(base, moved) == {READ: SENSOR}
    assert all("\r\n" in data for _, data in moved.tree.files)
    lf = pin({path: data.replace("\r\n", "\n") for path, data in moved.tree.files})
    h, = moved.hints
    try:
        evidence(base, replace(save(lf, base), hints=(replace(h, after=lf.rev),)))
    except Review as e:
        assert str(e) == "replay mismatch"
    else:
        raise AssertionError("accepted a move with different line endings")


def invariant():
    with TemporaryDirectory() as tmp:
        src = Path(tmp) / "src"
        src.mkdir()
        base = save(pin({"weather.g": BODY + "fn display -> int = read ()\n"
                         "fn main = { assert display () == 10 }\n"}))
        a = structural(base, READ, SENSOR)
        for path, text in a.tree.files:
            (src / path).parent.mkdir(exist_ok=True)
            (src / path).write_text(text)
        control = None
        h, = a.hints
        for i, data in enumerate([None, h, replace(h, dst=DEVICE), replace(h, after=bytes(32)), a.ids]):
            if data:
                (src / "evidence.txt").write_text(repr(data))

            def lang(*args):
                return run(["_build/lang", *args], check=True, capture_output=True).stdout

            graph = ("graph", tmp + f"/store{i}")
            lang(*graph, "open", "main", "s")
            root = lang(*graph, "import", "s", src)
            result = (lang("full", src, "weather.display"), root,
                      lang(*graph, "hash", "s", "weather.main"),
                      lang("hash", src, "weather.main"), lang("build", src, "weather.main"))
            if control is None:
                assert b"@weather.sensor.read" in result[0] and len(result[2].split()[1]) == 64
                control = result
            assert result == control
        print("same full form, root, source/code/text hashes and emitted C:", control[2].decode().strip())


METHODS = {"names": "names", "guard": "guard", "infer": infer, "hint": evidence, "ids": stable}


def score(cases):
    totals = {name: Counter() for name in METHODS}
    print("case |", " | ".join(METHODS), "  (* false move match)")
    for case in cases:
        truth = []
        for op in (case.anna, case.ben):
            if isinstance(op, tuple):
                op = expand(forms(case.base.tree), *op) if op else {}
            truth.append(op)
        print(case.label, end="")
        for name, method in METHODS.items():
            matches = []
            try:
                got = compare(method, case.base, case.a, case.b, matches)
            except Review as e:
                got = str(e)
            wrong = sum(want.get(n) != dest for side, want in zip(matches, truth)
                        for n, dest in side.items())
            if isinstance(got, str):
                outcome = "review"
                totals[name]["conflicts"] += got.startswith(("conflict ", "rebound "))
                totals[name]["avoidable"] += case.expected is not None
            elif case.expected and forms(got) == forms(case.expected):
                outcome = "auto"
            else:
                outcome = "silent"
            totals[name][outcome] += 1
            totals[name]["false"] += wrong
            detail = got if outcome == "review" else outcome
            print(" | " + detail + ("*" if wrong else ""), end="")
        print()
    print("method   auto review conflicts avoidable silent false")
    for name, values in totals.items():
        print(f"{name:7}", *(values[k] for k in "auto review conflicts avoidable silent false".split()))


def measure():
    # Warm matching on resolved pins. Build the inverse ID index on each lookup.
    for size in (16, 256, 1024):
        text = "".join(f"fn f{i} -> int = {i}\n" for i in range(size))
        base = save(pin({"weather.g": text}))
        a = structural(base, "weather.f0", "weather.sensor.f0")
        h, = a.hints
        record = h.before + h.after + h.src.encode() + b"\0" + h.dst.encode() + b"\0"
        ids = a.tree.rev + b"".join(n.encode() + b"\0" + i for n, i in a.ids.items())
        print(size, "definitions, bytes/changed revision: hint", len(record), "ids", len(ids))
        b = save(edit(base.tree, "f0 -> int = 0", "f0 -> int = 1"), base)
        for method in (guard, infer, evidence, stable):
            args = (base, a, b) if method == guard else (base, a)
            assert method(*args) == (None if method == guard else {h.src: h.dst})
            samples = repeat(lambda: method(*args), number=100, repeat=7)
            print(method.__name__, "us min/median/max", *(round(v * 1e4, 2) for v in
                                                         (min(samples), median(samples), max(samples))))
        # Include process launch, sanitizer and both readings in a separate timing.
        cold = repeat(lambda: planner.__wrapped__("move", base.tree, h.src, h.dst), number=1, repeat=7)
        print("fresh replay ms min/median/max", *(round(v * 1000, 2) for v in
                                                 (min(cold), median(cold), max(cold))))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O for the assertions")
    graph_control()
    exact_replay()
    invariant()
    score([*weather(), *history()])
    measure()
