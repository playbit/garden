"""The benchmark's tasks: what an agent is told, and how its program is graded.

Each task is a whole Garden program, bench.<name>.main in src/bench/<name>.g.
Split: DEV tasks may be read in detail to learn what a primer lacks; TEST
tasks are only counted. A check tests what a program draws, prints and how
it ends, and that it uses the feature a task is about (spawn coro, spawn
cell); it does not test every clause of a spec, such as why a pipeline's
stages end.
"""
import re, time

WHITE = "3c003c003c003c00"

COMMON_UI = ("It is a client of the compositor (Garden's window system) and draws with the UI kit, "
             "std.ui. It keeps running until the instance ends. The window is 1280 by 800 units. "
             "Keys reach a window only after a press in it, so a test clicks the window before typing.")

TASKS = {}


def task(name, split, spec):
    def wrap(check):
        TASKS[name] = {"name": name, "split": split, "spec": spec.strip(), "check": check}
        return check
    return wrap


def code(source):
    """The source without its comments, for checks of what a program uses."""
    out = []
    for line in source.splitlines():
        instr, i = False, 0
        while i < len(line):
            ch = line[i]
            if instr and ch == "\\":
                i += 2
                continue
            if ch == '"':
                instr = not instr
            elif not instr and line.startswith("--", i):
                line = line[:i]
                break
            i += 1
        out.append(line)
    return "\n".join(out)


# A text node's line of the tree: its visible rectangle and its text. The
# head is matched word for word and the text is all that is after the
# line's first quote, so nothing a cell wrote in the text is read as the
# node's rectangle.
TEXTNODE = re.compile(r'^\s*cell/\d+/node/\d+ (?:text|glyph-run) at \S+(?: \S+)? visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+)[^"]*"(.*)"$')


def unquoted(s):
    """A node's text as its cell put it: the tree's escapes undone (docs/m6.md 6)."""
    letters = {"n": "\n", "t": "\t", "r": "\r"}
    return re.sub(r"\\(u\{([0-9a-f]+)\}|.)", lambda m: chr(int(m.group(2), 16)) if m.group(2) else letters.get(m.group(1), m.group(1)), s)


class Check:
    def __init__(self, run, source):
        self.run, self.notes, self.ok = run, [], True
        self.source = code(source)

    def need(self, cond, what):
        if not cond:
            self.ok = False
            self.notes.append("FAIL " + what)
        return cond

    def lines(self):
        return self.run.lines()

    def texts(self):
        out = []
        for n in self.run.tree():
            m = TEXTNODE.match(n)
            if m:
                out.append((unquoted(m.group(5)), *(float(m.group(i)) for i in range(1, 5))))
        return out

    def rects(self):
        out = []
        for n in self.run.tree():
            m = re.search(r' box at .* visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) color ([0-9a-f]{16})', n)
            if m:
                out.append((m.group(5), *(float(m.group(i)) for i in range(1, 5))))
        return out

    def has_text(self, s):
        return any(t[0] == s for t in self.texts())

    def wait_text(self, s, ms=3000):
        end = time.time() + ms / 1000
        while time.time() < end:
            if self.has_text(s):
                return True
            time.sleep(0.1)
        return False

    def text_matching(self, pattern):
        r = re.compile(pattern)
        return [t[0] for t in self.texts() if r.fullmatch(t[0])]

    def exited0(self, ms=3000):
        end = time.time() + ms / 1000
        while time.time() < end and self.run.status() == "running":
            time.sleep(0.1)
        return self.need(self.run.status() == "exit 0", f"the cell ends with exit 0 (it: {self.run.status()})")

    def line(self, s):
        return self.need(s in self.lines(), f"the console has the line {s!r}")

    def step(self, *words):
        self.run.step(list(words))


# ---- Console programs ----

@task("primes", "test", """
Write bench.primes, a program that prints the first 25 prime numbers on one
line as `primes: 2 3 5 ... 97` (single spaces between numbers), then a line
`sum: ` followed by their sum, and then ends its cell with exit status 0.
""")
def _(c):
    c.exited0()
    c.line("primes: 2 3 5 7 11 13 17 19 23 29 31 37 41 43 47 53 59 61 67 71 73 79 83 89 97")
    c.line("sum: 1060")


WORDS_TEXT = ("The garden grows where the gardener goes. A gardener who goes to the garden every day "
              "sees the garden grow, and the garden sees the gardener. Every seed in the garden waits "
              "for rain, and rain comes to every garden in time. Time grows the seed; the seed grows "
              "the garden; the garden feeds the gardener, who plants the seed again.")


@task("wordfreq", "dev", f"""
Write bench.wordfreq, a program that counts the words of this text, held in
the program as a constant:

    {WORDS_TEXT}

A word is a maximal run of ASCII letters. Words are compared without regard
to case and printed in lower case. Print the five most frequent words, most
frequent first, ties in alphabetical order, one per line as `word count`
(for example `the 13`). Then print a line `words: N distinct: M`, where N
counts all words and M the different ones, and end the cell with exit status 0.
""")
def _(c):
    c.exited0()
    for l in ["the 13", "garden 8", "gardener 4", "seed 4", "every 3", "words: 61 distinct: 24"]:
        c.line(l)
    ls = c.lines()
    if all(x in ls for x in ["the 13", "garden 8", "gardener 4", "seed 4", "every 3"]):
        order = [ls.index(x) for x in ["the 13", "garden 8", "gardener 4", "seed 4", "every 3"]]
        c.need(order == sorted(order), "the five lines are in order")


@task("tally", "test", """
Write bench.tally, a program that remembers its starts. Each time it starts,
it adds one to a count of its starts and appends the square of the new count
to a list, both kept in persistent roots and committed. Then it prints
`start N:` followed by every number of the list, each preceded by one space
(on its third start: `start 3: 1 4 9`), and ends the cell with exit status 0.
The test starts it three times on one instance.
""")
def _(c):
    c.exited0()
    c.step("restart")
    c.exited0()
    c.step("restart")
    c.exited0()
    c.line("start 1: 1")
    c.line("start 2: 1 4")
    c.line("start 3: 1 4 9")


@task("pipeline", "dev", """
Write bench.pipeline, three coroutines in one cell joined by channels. A
producer sends the numbers 1 to 100 in order on a channel. A filter receives
them and sends on only those divisible by 3 or by 5. A consumer receives
those and computes their count and their sum. Each stage runs as its own
coroutine, and each stage ends because its input channel closed, not because
it knows how many numbers come. The main function waits for the consumer's
result, prints `count C sum S` (C and S computed, not written in), and ends
the cell with exit status 0.
""")
def _(c):
    c.exited0()
    c.line("count 47 sum 2418")
    c.need(re.search(r"\bspawn\s+coro\b", c.source) is not None,
           "the source starts coroutines with spawn coro")
    c.need(re.search(r"\bchannel\b", c.source) is not None, "the source makes a channel")


@task("workers", "test", """
Write bench.workers, a program that starts four worker cells with spawn. Worker
i (0 to 3) computes the sum of the squares of the numbers i*250+1 through
(i+1)*250 and sends its index and that sum back to the main cell over a
channel. The main cell prints one line per worker, in index order whatever
order the answers come in, as `worker I: S`, then a line `total T` with the sum
of the four, and ends its cell with exit status 0.
""")
def _(c):
    c.exited0(5000)
    want = ["worker 0: 5239625", "worker 1: 36552125", "worker 2: 99114625",
            "worker 3: 192927125", "total 333833500"]
    for l in want:
        c.line(l)
    ls = c.lines()
    if all(x in ls for x in want):
        order = [ls.index(x) for x in want]
        c.need(order == sorted(order), "the lines are in index order, the total last")
    spawned = sum(1 for l in c.lines() if "spawned by cell" in l and " bytes at " in l)
    c.need(spawned >= 4, f"four cells were spawned (the console shows {spawned})")


# ---- Programs with a window ----

PALETTE = [("red", "3c00000000003c00"), ("orange", "3c00000034003c00"), ("yellow", "3c0000003c003c00"),
           ("green", "3c0000003c000000"), ("blue", "3c003c0000000000")]


@task("palette", "dev", f"""
Write bench.palette. {COMMON_UI}

The window's background is white, 0x3C003C003C003C00. From the top it shows
the text `Palette`, and under it a row of five swatches, left to right, each
a box of 60 by 60 units filled with one colour (std.scene's 64-bit colour
values): red 0x3C00000000003C00, orange 0x3C00000034003C00, yellow
0x3C0000003C003C00, green 0x3C0000003C000000, blue 0x3C003C0000000000. Under
each swatch is its colour's name, `red`, `orange`, `yellow`, `green` or
`blue`, placed within the swatch's width.
""")
def _(c):
    time.sleep(0.5)
    texts = {t[0]: t for t in c.texts()}
    rects = c.rects()
    c.need(any(r[0] == WHITE and r[3] >= 1200 and r[4] >= 750 for r in rects), "a white background fills the window")
    c.need("Palette" in texts, "the text Palette")
    sw = []
    for name, color in PALETTE:
        found = [r for r in rects if r[0] == color and r[3] == 60 and r[4] == 60]
        if c.need(len(found) == 1, f"one 60x60 {name} swatch"):
            sw.append((name, found[0]))
    if len(sw) == 5:
        xs = [r[1] for _, r in sw]
        c.need(xs == sorted(xs) and len(set(r[2] for _, r in sw)) == 1, "the swatches are a row, left to right")
        if "Palette" in texts:
            c.need(texts["Palette"][2] + texts["Palette"][4] <= sw[0][1][2], "Palette is above the swatches")
        for name, r in sw:
            t = texts.get(name)
            if c.need(t is not None, f"the text {name}"):
                cx = t[1] + t[3] // 2
                c.need(r[1] <= cx <= r[1] + 60 and t[2] >= r[2] + 60, f"{name} is under its swatch")
    c.need(c.run.status() == "running", "the program still runs")


@task("counter", "test", f"""
Write bench.counter. {COMMON_UI}

The window shows a text `count: N`, N starting at 0, and three buttons
labelled `-`, `+` and `reset`. A button is a box that can be pressed, with its
label as a text inside it. A click on `+` adds one to N, on `-` subtracts one
(N may go below zero), and on `reset` sets it to 0.
""")
def _(c):
    c.need(c.wait_text("count: 0"), "count: 0 at the start")
    for w in ["+", "+", "+", "-"]:
        c.step("clicktext", w)
    c.need(c.wait_text("count: 2", 1000), "count: 2 after + + + -")
    for w in ["-", "-", "-"]:
        c.step("clicktext", w)
    c.need(c.wait_text("count: -1", 1000), "count: -1 after three more -")
    c.step("clicktext", "reset")
    c.need(c.wait_text("count: 0", 1000), "count: 0 after reset")


@task("todo", "dev", f"""
Write bench.todo. {COMMON_UI}

The window has a one-line text field that shows the hint `new item` while it
is empty, and under it a list. Typing text into the field and pressing Enter
adds an item with that text to the end of the list and empties the field;
Enter on an empty field adds nothing. Each item is a row showing `[ ] text`,
or `[x] text` once it is done; a click on a row toggles it between the two.
Under the list a text says `N left`, the number of items not done.
""")
def _(c):
    c.need(c.wait_text("new item"), "the hint new item")
    c.need(c.has_text("0 left"), "0 left at the start")
    c.step("clicktext", "new item")
    c.step("type", "milk")
    c.step("key", "enter")
    c.step("type", "eggs")
    c.step("key", "enter")
    c.step("key", "enter")
    c.need(c.wait_text("[ ] eggs", 1500), "[ ] eggs after typing milk and eggs")
    c.need(c.has_text("[ ] milk"), "[ ] milk")
    c.need(c.has_text("2 left"), "2 left")
    c.need(c.has_text("new item"), "the field is empty again")
    c.need(len(c.text_matching(r"\[[ x]\] ?")) == 0, "Enter on an empty field added nothing")
    if c.has_text("[ ] eggs"):
        c.step("clicktext", "[ ] eggs")
        c.need(c.wait_text("[x] eggs", 1000), "[x] eggs after a click on it")
        c.need(c.has_text("1 left"), "1 left after that")
        c.step("clicktext", "[x] eggs")
        c.need(c.wait_text("[ ] eggs", 1000), "[ ] eggs after a second click")


GRID_WALLS = {(1, 1), (2, 1), (3, 1), (1, 3), (5, 0), (5, 1), (5, 2)}


@task("grid", "test", f"""
Write bench.grid. {COMMON_UI}

The window shows a board of 8 by 8 squares, each a box of 40 by 40 units,
in 8 rows of 8 with the same gap between neighbours. Column x and row y count
from 0 at the top left. A square is a wall (colour 0x3C00200020002000), the
player (0x3C0000003C000000) or empty (0x3C003B003B003B00). The walls are at
(1,1), (2,1), (3,1), (1,3), (5,0), (5,1) and (5,2). The player starts at (0,0).
The arrow keys move the player one square left, right, up or down; a move off
the board or into a wall does nothing. A text under the board says
`at X,Y moves N`, where N counts the moves that happened. A click does nothing.
""")
def _(c):
    def board():
        sq = [r for r in c.rects() if r[3] == 40 and r[4] == 40 and r[0] in
              ("3c00200020002000", "3c0000003c000000", "3c003b003b003b00")]
        xs, ys = sorted(set(r[1] for r in sq)), sorted(set(r[2] for r in sq))
        cells = {}
        for r in sq:
            cells[(xs.index(r[1]), ys.index(r[2]))] = r[0]
        return len(sq), len(xs), len(ys), cells

    time.sleep(0.4)
    n, nx, ny, cells = board()
    c.need(n == 64 and nx == 8 and ny == 8, f"64 squares of 40x40 in 8 columns and 8 rows (found {n}, {nx}x{ny})")
    if n == 64 and nx == 8 and ny == 8:
        sq = [r for r in c.rects() if r[3] == 40 and r[4] == 40 and r[0] in
              ("3c00200020002000", "3c0000003c000000", "3c003b003b003b00")]
        xs, ys = sorted(set(r[1] for r in sq)), sorted(set(r[2] for r in sq))
        gaps = {b - a for a, b in zip(xs, xs[1:])} | {b - a for a, b in zip(ys, ys[1:])}
        c.need(len(gaps) == 1, f"the same gap between neighbours (steps {sorted(gaps)})")
    if n == 64:
        c.need({k for k, v in cells.items() if v == "3c00200020002000"} == GRID_WALLS, "the walls are where told")
        c.need([k for k, v in cells.items() if v == "3c0000003c000000"] == [(0, 0)], "the player starts at 0,0")
    c.need(c.wait_text("at 0,0 moves 0"), "at 0,0 moves 0 at the start")
    sq = [r for r in c.rects() if r[3] == 40 and r[4] == 40]
    if sq:
        r = sq[len(sq) // 2]
        c.step("click", str(round(r[1] + 20)), str(round(r[2] + 20)))
    for k in ["up", "left", "right", "right", "right", "down", "right", "right", "down", "down",
              "down", "left", "left", "left", "up", "up"]:
        c.step("key", k)
    c.need(c.wait_text("at 2,2 moves 10", 1500), f"at 2,2 moves 10 after the keys (shown: {c.text_matching(r'at .*')})")
    n, nx, ny, cells = board()
    if n == 64:
        c.need([k for k, v in cells.items() if v == "3c0000003c000000"] == [(2, 2)], "the player square is at 2,2")


@task("notes", "dev", f"""
Write bench.notes. {COMMON_UI}

The window shows a text `N notes` at the top, a one-line text field with the
hint `note` while it is empty, a button labelled `clear`, and the notes, one
row each, shown as `- text`, oldest first. Typing text into the field and
pressing Enter adds a note with that text and empties the field. `clear`
removes every note. The notes outlive the program: they are kept in a
persistent root, committed on every change, and shown again when the program
starts the next time. The test starts it again on the same instance.
""")
def _(c):
    c.need(c.wait_text("0 notes"), "0 notes at the start")
    c.step("clicktext", "note")
    c.step("type", "alpha")
    c.step("key", "enter")
    c.step("type", "beta two")
    c.step("key", "enter")
    c.need(c.wait_text("2 notes", 1500), "2 notes after two")
    c.need(c.has_text("- alpha") and c.has_text("- beta two"), "the rows - alpha and - beta two")
    c.step("restart")
    c.need(c.wait_text("2 notes", 3000), "2 notes after a restart")
    c.need(c.has_text("- alpha") and c.has_text("- beta two"), "both rows after a restart")
    c.step("clicktext", "clear")
    c.need(c.wait_text("0 notes", 1500), "0 notes after clear")
    c.step("restart")
    c.need(c.wait_text("0 notes", 3000), "0 notes after clear and a restart")
    c.need(not c.has_text("- alpha"), "no row after clear and a restart")


@task("stopwatch", "test", f"""
Write bench.stopwatch. {COMMON_UI}

The window shows the elapsed time as a text `S.T s`, whole seconds and
tenths (`0.0 s`, `12.3 s`), and three buttons labelled `start`, `stop` and
`reset`. `start` starts the stopwatch or continues it, `stop` pauses it, and
`reset` stops it and sets it back to `0.0 s`. While it runs, the text is
updated at least ten times a second.
""")
def _(c):
    def value():
        v = c.text_matching(r"\d+\.\d s")
        return float(v[0][:-2]) if len(v) == 1 else None

    c.need(c.wait_text("0.0 s"), "0.0 s at the start")
    c.step("clicktext", "start")
    time.sleep(1.5)
    v1 = value()
    time.sleep(0.5)
    v2 = value()
    c.step("clicktext", "stop")
    time.sleep(0.2)
    v3 = value()
    time.sleep(0.7)
    v4 = value()
    c.need(v1 is not None and v2 is not None and v2 > v1, f"the time runs ({v1}, then {v2})")
    c.need(v3 is not None and 1.3 <= v3 <= 2.8, f"about two seconds when stopped ({v3})")
    c.need(v3 is not None and v3 == v4, f"stopped, it stays ({v3}, then {v4})")
    c.step("clicktext", "start")
    time.sleep(0.6)
    v5 = value()
    c.need(v5 is not None and v4 is not None and v4 + 0.3 <= v5 <= v4 + 1.2, f"start continues from there ({v4}, then {v5})")
    c.step("clicktext", "reset")
    time.sleep(0.5)
    c.need(c.has_text("0.0 s"), "0.0 s after reset, and it stays")


@task("primeworker", "dev", f"""
Write bench.primeworker. {COMMON_UI}

The window shows a one-line text field with the hint `limit` while it is
empty, and a text. Typing a number into the field and pressing Enter empties
the field and starts a new worker cell (spawn) that counts the primes below
that number and sends the count back to the window's cell. While it works the
text says `counting below N`; once the answer comes it says
`primes below N: K`. The window keeps handling input while a worker runs.
""")
def _(c):
    c.need(c.wait_text("limit"), "the hint limit")
    c.step("clicktext", "limit")
    c.step("type", "100000")
    c.step("key", "enter")
    c.need(c.wait_text("primes below 100000: 9592", 10000), "primes below 100000: 9592")
    c.need(c.has_text("limit"), "the field is empty again")
    c.step("type", "1000")
    c.step("key", "enter")
    c.need(c.wait_text("primes below 1000: 168", 10000), "primes below 1000: 168 next")
    spawned = sum(1 for l in c.lines() if "spawned by cell" in l and " bytes at " in l)
    c.need(spawned >= 2, f"a cell was spawned for each count (the console shows {spawned})")
    # A count that takes seconds, then typing while it runs: the field shows
    # what was typed only if the window's cell is not the one counting.
    c.step("type", "3000000000")
    c.step("key", "enter")
    c.need(c.wait_text("counting below 3000000000", 2000), "counting below 3000000000 while a worker counts")
    c.step("type", "12")
    c.need(c.wait_text("12", 1500), "the field takes typing while a worker counts")


@task("calc", "test", f"""
Write bench.calc. {COMMON_UI}

A calculator: a display text and buttons labelled `0` to `9`, `+`, `-`, `*`,
`/`, `=` and `C`. The display shows `> ` followed by what was typed since the
last `=` or `C` (`> 12+7`), or `> 0` when nothing was. `=` shows `> ` and the
result. It evaluates from left to right, ignoring the usual precedence
(`12+7*3=` gives 57), in integer arithmetic whose division truncates toward
zero; a division by zero shows `> error`. `C` clears to `> 0`. After a
result, a digit starts a new entry and an operator continues from the result.
""")
def _(c):
    def keys(s):
        for ch in s:
            c.step("clicktext", ch)

    c.need(c.wait_text("> 0"), "> 0 at the start")
    keys("12+7*3")
    c.need(c.wait_text("> 12+7*3", 1000), "> 12+7*3 while typing")
    keys("=")
    c.need(c.wait_text("> 57", 1000), "> 57 for 12+7*3")
    keys("+3=")
    c.need(c.wait_text("> 60", 1000), "> 60 continuing with +3")
    keys("5/0=")
    c.need(c.wait_text("> error", 1000), "> error for 5/0")
    keys("C")
    c.need(c.wait_text("> 0", 1000), "> 0 after C")
    keys("9-12=")
    c.need(c.wait_text("> -3", 1000), "> -3 for 9-12")
    keys("/2=")
    c.need(c.wait_text("> -1", 1000), "> -1 for -3/2")
