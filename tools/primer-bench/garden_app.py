#!/usr/bin/env python3
"""Build a G program from a source tree and run it in a throwaway Garden.

run-app [--src DIR] [--noclient] [--quiet] PROGRAM [STEP ...]

PROGRAM is a namespace with a main function, e.g. bench.counter (".main" is
added). The program is built from DIR (default ./src), then started as a
client of the compositor on a fresh offscreen, incognito instance (1280x800)
that is halted at the end. Steps run in order:

  wait MS            sleep MS milliseconds
  click X Y          move the pointer to X,Y and press and release the left button
  clicktext TEXT     click the middle of the first text node of the app that
                     reads exactly TEXT (else the first that contains it)
  move X Y | down left | up left | wheel DX DY     raw pointer events
  key NAME           press and release a key: enter escape backspace tab space
                     up down left right home end delete, a letter or digit, or
                     a kernel KEY_* code number
  type TEXT          type TEXT (ASCII; capitals and symbols with shift); quote
                     a TEXT that holds a step word: type "write down notes"
  tree               print the app's scene nodes now
  console            print the app's console lines so far
  restart            stop the app's cell and start the same binary again; its
                     persistent roots are kept

A step and its arguments may also be one quoted argument: "click 100 80".

At the end it prints the app's scene nodes, its console lines and whether
its cell still runs or how it ended. The console lines are all but the
kernel's and those that begin with a system cell's name (compositor:,
gpu:, vzrun:, gateway:, init:, garden:) or bedrock: about another cell.
"""
import fcntl, os, re, shutil, signal, subprocess, sys, time

# Resolved, as garden resolves the repository it names instance files by.
REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
# The benchmark's state: slot locks, workspaces, the pristine src/, grading
# copies, binaries and results.
STATE = os.path.join(REPO, "_build", "primer-bench")
# Instances of this benchmark at once, each a VM of 2 GiB on a shared Mac.
SLOTS = int(os.environ.get("PB_SLOTS", "3"))
GARDEN = os.path.join(REPO, "_build/garden")
SYSTEM = ("compositor:", "gpu:", "vzrun:", "gateway:", "init:", "garden:")
KERNEL = re.compile(r"^\[\s*\d+\.\d+\]")
# A wait for a slot ends before an agent's shell timeout of 600 s would kill
# the caller.
SLOT_WAIT = 480

KEYS = {"escape": 1, "esc": 1, "backspace": 14, "tab": 15, "enter": 28, "return": 28,
        "space": 57, "up": 103, "left": 105, "right": 106, "down": 108,
        "home": 102, "end": 107, "delete": 111, "shift": 42}
ROWS = ["1234567890-=", "qwertyuiop[]", "asdfghjkl;'`", "zxcvbnm,./"]
ROWSTART = [2, 16, 30, 44]
SHIFTED = {'!': '1', '@': '2', '#': '3', '$': '4', '%': '5', '^': '6', '&': '7', '*': '8',
           '(': '9', ')': '0', '_': '-', '+': '=', '{': '[', '}': ']', ':': ';', '"': "'",
           '~': '`', '<': ',', '>': '.', '?': '/', '|': '\\'}
for row, start in zip(ROWS, ROWSTART):
    for i, c in enumerate(row):
        KEYS[c] = start + i
KEYS['\\'] = 43
KEYS[' '] = 57


class Failed(Exception):
    pass


class BootFailed(Failed):
    """The instance did not boot: no verdict on the program."""


def exit_on_signals():
    """A SIGTERM, SIGHUP or SIGINT, as when a shell's timeout kills the
    caller, exits through the finally blocks that halt the instance."""
    def leave(sig, frame):
        raise SystemExit(128 + sig)
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, leave)


def sh(args, timeout=60, check=True):
    p = subprocess.run(args, cwd=REPO, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=timeout)
    out = p.stdout.decode("utf-8", "replace").replace("\r", "")
    if check and p.returncode != 0:
        raise Failed(f"{' '.join(args[:3])}: status {p.returncode}\n{out}")
    return p.returncode, out


def build(src, program, outdir):
    """The binary's path, or raise Failed with the compiler's words."""
    src = os.path.abspath(src)
    os.makedirs(outdir, exist_ok=True)
    tmp = os.path.join(outdir, f"tmp.{os.getpid()}")
    os.makedirs(tmp, exist_ok=True)
    try:
        p = subprocess.run([os.path.join(REPO, "_build/lang"), "build", src, program + ".main"],
                           cwd=REPO, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=120)
        if p.returncode != 0:
            raise Failed("build failed:\n" + p.stderr.decode("utf-8", "replace") + p.stdout.decode("utf-8", "replace")[-2000:])
        with open(os.path.join(tmp, "app.g.c"), "wb") as f:
            f.write(p.stdout)
        code, out = sh([os.path.join(REPO, "_build/app-backend"), "--direct", "_build/app.env",
                        os.path.join(tmp, "app.g.c"), tmp], timeout=180, check=False)
        if code != 0:
            raise Failed("C compile or link failed (a compiler bug, or C the language let through):\n" + out[-3000:])
        binary = os.path.join(outdir, program.replace(".", "_") + ".g.bin")
        os.replace(os.path.join(tmp, "app.bin"), binary)
        return binary
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def reap(name):
    """End instance name if it still runs, and delete the files garden made
    for it in _build. A process is killed only when its command line names
    this instance's socket in this checkout, so a reused pid is left alone."""
    try:
        sh([GARDEN, "halt", "-n", name], timeout=30, check=False)
    except subprocess.TimeoutExpired:
        pass
    pids = set()
    try:
        pids.add(int(open(os.path.join(REPO, "_build", name + ".pid")).read().strip()))
    except (OSError, ValueError):
        pass
    # The VM process (GardenVM, which vzrun names) writes its pid file a
    # moment after it starts; before that it is found by its agent socket,
    # this checkout's, so a reused name of another checkout is left alone.
    agent = "agent=" + os.path.join(REPO, "_build", name + ".sock")
    found = subprocess.run(["pgrep", "-f", re.escape(agent)], stdout=subprocess.PIPE).stdout.decode().split()
    pids.update(int(p) for p in found if p.isdigit())
    for pid in pids:
        cmd = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], stdout=subprocess.PIPE).stdout.decode()
        if f" {agent} " in f" {cmd.strip()} ":
            for sig, wait in ((signal.SIGTERM, 5), (signal.SIGKILL, 2)):
                try:
                    os.kill(pid, sig)
                except ProcessLookupError:
                    break
                end = time.time() + wait
                while time.time() < end:
                    try:
                        os.kill(pid, 0)
                    except ProcessLookupError:
                        break
                    time.sleep(0.1)
    for suffix in ("console", "sock", "peer.sock", "vault", "agent.log", "store.img", "pid"):
        try:
            os.remove(os.path.join(REPO, "_build", f"{name}.{suffix}"))
        except FileNotFoundError:
            pass


def take_slot(name):
    """A VM slot: at most SLOTS instances of this benchmark at once. A slot is
    a file its holder keeps locked with flock, which the kernel lets go when
    the holder ends, however it ends. The file names the holder's instance
    until the holder has ended it, so a slot whose holder was killed is
    taken over after that instance is ended. Returns the slot's descriptor."""
    lockdir = os.path.join(STATE, "locks")
    os.makedirs(lockdir, exist_ok=True)
    deadline = time.time() + SLOT_WAIT
    while True:
        for k in range(SLOTS):
            fd = os.open(os.path.join(lockdir, f"slot{k}"), os.O_RDWR | os.O_CREAT, 0o644)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                os.close(fd)
                continue
            left = os.read(fd, 256).decode("utf-8", "replace").strip()
            if left:
                reap(left)
            os.ftruncate(fd, 0)
            os.pwrite(fd, name.encode(), 0)
            return fd
        if time.time() >= deadline:
            raise BootFailed(f"no VM slot free within {SLOT_WAIT} s: other runs hold all {SLOTS}; try again")
        time.sleep(0.25)


class Instance:
    def __init__(self):
        self.name = f"pb{os.getpid()}"
        self.slot = take_slot(self.name)
        self.consolepath = os.path.join(REPO, "_build", self.name + ".console")
        try:
            code, out = sh([GARDEN, "boot", "-n", self.name, "offscreen=1", "incognito=1",
                            "compositor=0", "gateway=1", "gpu=2", "_build/apps/compositor.g.bin",
                            "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin"], timeout=90, check=False)
            if code != 0:
                raise BootFailed("the instance did not boot (not your program's fault):\n" + out[-2000:])
        except BaseException:
            self.halt()
            raise
        self.cells = []
        self.mark = self.size()

    def size(self):
        try:
            return os.path.getsize(self.consolepath)
        except OSError:
            return 0

    def console(self):
        try:
            with open(self.consolepath, "rb") as f:
                f.seek(self.mark)
                return f.read().decode("utf-8", "replace").replace("\r", "")
        except OSError:
            return ""

    def load(self, binary, client=True):
        args = [GARDEN, "load", "-n", self.name, os.path.relpath(binary, REPO)]
        if client:
            args.append("client")
        code, out = sh(args, timeout=60, check=False)
        m = re.search(r"cell (\d+) runs", out)
        if not m:
            raise Failed("the load failed:\n" + out[-2000:])
        self.cells.append(int(m.group(1)))
        return out

    def stop(self):
        cell = self.cells[-1]
        sh([GARDEN, "stop", "-n", self.name, str(cell)], timeout=30, check=False)
        for _ in range(100):
            if re.search(rf"bedrock: cell {cell}: (exit|fault|stop|ended)", self.console()):
                break
            time.sleep(0.05)
        time.sleep(0.2)

    def tree(self):
        code, out = sh([GARDEN, "tree", "-n", self.name], timeout=30, check=False)
        cell = self.cells[-1] if self.cells else -1
        nodes = [l for l in out.splitlines() if l.lstrip().startswith(f"cell/{cell}/")]
        return nodes

    def input(self, *events):
        sh([GARDEN, "input", "-n", self.name, *events], timeout=30, check=False)

    def halt(self):
        try:
            reap(self.name)
        except BaseException:
            # Not known to be ended: the slot keeps naming it for its next holder.
            os.close(self.slot)
            raise
        self.release()

    def release(self):
        # The instance is ended: the slot names none, and closing unlocks it.
        os.ftruncate(self.slot, 0)
        os.close(self.slot)


def app_lines(text, cells):
    """The console lines of the app: its prints, and Bedrock's lines
    about its cells and cells it started."""
    keep = []
    ours = set(cells)
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        m = re.match(r"bedrock: cell (\d+): .*(?:started|spawned) by cell (\d+)", line)
        if m and int(m.group(2)) in ours:
            ours.add(int(m.group(1)))
        if line.startswith("bedrock:"):
            m = re.match(r"bedrock: cell (\d+)", line)
            if m and int(m.group(1)) in ours:
                keep.append(line)
            continue
        if line.startswith(SYSTEM) or KERNEL.match(line):
            continue
        keep.append(line)
    return keep


def status(text, cell):
    m = None
    starts = [x.end() for x in re.finditer(rf"bedrock: cell {cell}: \S+, \d+ bytes at [^\n]*started by", text)]
    if starts:
        text = text[starts[-1]:]
    for m in re.finditer(rf"bedrock: cell {cell}: (exit (-?\d+)|fault[^\n]*|stop[^\n]*)", text):
        pass
    if not m:
        return "running"
    return m.group(1)


def unquoted(s):
    """A node's text as its cell put it: the tree's escapes undone (docs/m6.md 6)."""
    letters = {"n": "\n", "t": "\t", "r": "\r"}
    return re.sub(r"\\(u\{([0-9a-f]+)\}|.)", lambda m: chr(int(m.group(2), 16)) if m.group(2) else letters.get(m.group(1), m.group(1)), s)


# A text node's line of the tree: its visible rectangle and its text. The
# head is matched word for word and the text is all that is after the
# line's first quote, so nothing a cell wrote in the text is read as the
# node's rectangle.
TEXTNODE = re.compile(r'^\s*cell/\d+/node/\d+ (?:text|glyph-run) at \S+(?: \S+)? visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+)[^"]*"(.*)"$')


def find_text(nodes, text):
    exact, part = None, None
    for n in nodes:
        m = TEXTNODE.match(n)
        if not m:
            continue
        s = unquoted(m.group(5))
        if s == text and exact is None:
            exact = m
        if text in s and part is None:
            part = m
    m = exact or part
    if not m:
        return None
    x, y, w, h = (float(m.group(i)) for i in range(1, 5))
    return round(x + w / 2), round(y + h / 2)


def click(inst, x, y):
    inst.input(f"move {x} {y}")
    time.sleep(0.05)
    inst.input("down left")
    time.sleep(0.05)
    inst.input("up left")
    time.sleep(0.12)


def press_key(inst, code, shift=False):
    if shift:
        inst.input("key 42 down")
    inst.input(f"key {code} down", f"key {code} up")
    if shift:
        inst.input("key 42 up")
    time.sleep(0.05)


def keycode(name):
    if name.isdigit() and len(name) > 1:
        return int(name), False
    low = name.lower()
    if low in KEYS:
        return KEYS[low], name != low and len(name) == 1
    raise Failed(f"key {name}: not a key name")


def type_text(inst, text):
    for c in text:
        if c in SHIFTED:
            press_key(inst, KEYS[SHIFTED[c]], True)
        elif c.isupper():
            press_key(inst, KEYS[c.lower()], True)
        elif c in KEYS:
            press_key(inst, KEYS[c])
        else:
            raise Failed(f"type: no key for {c!r}")


class Run:
    """A program on an instance; the grader's and the tool's interface."""

    def __init__(self, binary, client=True):
        self.binary, self.client = binary, client
        self.inst = Instance()
        try:
            self.inst.load(binary, client)
            time.sleep(0.6)
        except BaseException:
            self.inst.halt()
            raise

    def step(self, words):
        inst = self.inst
        op = words[0]
        if op == "wait":
            time.sleep(int(words[1]) / 1000)
        elif op == "click":
            click(inst, int(words[1]), int(words[2]))
        elif op == "clicktext":
            text = " ".join(words[1:])
            at = find_text(inst.tree(), text)
            if not at:
                raise Failed(f"clicktext: no text node of the app reads {text!r}")
            click(inst, *at)
        elif op in ("move", "down", "up", "wheel"):
            inst.input(" ".join(words))
            time.sleep(0.05)
        elif op == "key":
            code, shift = keycode(words[1])
            press_key(inst, code, shift)
        elif op == "type":
            type_text(inst, " ".join(words[1:]))
        elif op == "restart":
            inst.stop()
            inst.load(self.binary, self.client)
            time.sleep(0.6)
        else:
            raise Failed(f"{op}: not a step")

    def tree(self):
        return self.inst.tree()

    def lines(self):
        return app_lines(self.inst.console(), self.inst.cells)

    def status(self):
        return status(self.inst.console(), self.inst.cells[-1])

    def close(self):
        self.inst.halt()


OPS = {"wait": 1, "click": 2, "clicktext": -1, "move": 2, "down": 1, "up": 1, "wheel": 2,
       "key": 1, "type": -1, "tree": 0, "console": 0, "restart": 0}


def parse_steps(args):
    """The steps of run-app's arguments, or what is wrong with them. Every
    argument is split into words, a quoted one too ("click 100 80"), but for
    a text: the argument after type or clicktext, or the rest of an argument
    that begins with one of them ("type write down notes"), is its text as
    given, and unquoted words after it continue the text up to the next
    step word."""
    words = []  # (word, verbatim)
    for a in args:
        quoted = re.match(r"\s*(type|clicktext) (.*)$", a, re.S)
        if words and not words[-1][1] and words[-1][0] in ("type", "clicktext"):
            words.append((a, True))
        elif quoted:
            words.extend([(quoted.group(1), False), (quoted.group(2), True)])
        else:
            words.extend((w, False) for w in a.split())
    steps, i = [], 0
    while i < len(words):
        op, verbatim = words[i]
        if verbatim or op not in OPS:
            return f"{op}: not a step"
        n = OPS[op]
        if n < 0:
            if i + 1 >= len(words):
                return f"{op} needs a text"
            text, j = [words[i + 1][0]], i + 2
            while j < len(words) and not (words[j][0] in OPS and not words[j][1]):
                text.append(words[j][0])
                j += 1
            steps.append([op, " ".join(text)])
            i = j
            continue
        step = [w for w, _ in words[i:i + 1 + n]]
        if len(step) != 1 + n:
            return f"{op} needs {n} argument{'s' if n > 1 else ''}"
        if op == "wait" and not re.fullmatch(r"\d+", step[1]):
            return f"{' '.join(step)}: wait takes milliseconds"
        if op in ("click", "move", "wheel") and not all(re.fullmatch(r"-?\d+", w) for w in step[1:]):
            return f"{' '.join(step)}: {op} takes numbers"
        if op in ("down", "up") and step[1] not in ("left", "middle", "right"):
            return f"{' '.join(step)}: a button is left, middle or right"
        if op == "key":
            try:
                keycode(step[1])
            except Failed as e:
                return str(e)
        steps.append(step)
        i += 1 + n
    return steps


def main(argv):
    exit_on_signals()
    src, client, quiet = "src", True, False
    while argv and argv[0].startswith("--"):
        if argv[0] == "--src":
            src = argv[1]
            argv = argv[2:]
        elif argv[0] == "--noclient":
            client = False
            argv = argv[1:]
        elif argv[0] == "--quiet":
            quiet = True
            argv = argv[1:]
        else:
            print(__doc__)
            return 2
    if not argv:
        print(__doc__)
        return 2
    program = argv[0].removesuffix(".main")
    parsed = parse_steps(argv[1:])
    if isinstance(parsed, str):
        print(f"run-app: {parsed} (see run-app --help)")
        return 2
    outdir = os.path.join(STATE, "bin", os.path.basename(os.path.dirname(os.path.abspath(src))) or "x")
    try:
        binary = build(src, program, outdir)
    except Failed as e:
        print(e)
        return 1
    print(f"built {program}.main")
    try:
        run = Run(binary, client)
    except Failed as e:
        print(e)
        return 1
    try:
        for i, words in enumerate(parsed):
            if words[0] == "tree":
                print(f"== tree after {' '.join(parsed[i - 1]) if i else 'start'}")
                for n in run.tree():
                    print(n)
            elif words[0] == "console":
                print("== console so far")
                for l in run.lines():
                    print(l)
            else:
                run.step(words)
        time.sleep(0.3)
        if not quiet:
            print("== tree at the end")
            for n in run.tree():
                print(n)
        print("== console")
        for l in run.lines():
            print(l)
        print("== cell:", run.status())
    except Failed as e:
        print(e)
        print("== console")
        for l in run.lines():
            print(l)
        return 1
    finally:
        run.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
