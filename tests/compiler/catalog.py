"""Exercise an ordinary root with its independently compiled dependencies."""
import re
import subprocess

import dependencies

ROOT = "tests.prog_spawn.main"
CASES = {"src." + name for name in (ROOT, "tests.prog_writer.main", "tests.prog_reader.main")}


def run(directory, control=False):
    programs = dependencies.closure(ROOT)
    assert {"src." + p.name for p in programs} == CASES
    expected = [
        "start writer",
        "exit",
        "prog_spawn: committed 41",
        "prog_spawn: direction mismatch refused",
        "start receiver",
        "prog_reader: received 41",
        "exit",
        "missing needs shared",
        "prog_spawn: missing binding refused",
        "prog_spawn: unknown hash refused",
        "prog_spawn: boot type mismatch refused",
    ]
    # Cross the compiler boundary in both directions. The same code
    # and boot digests must work for every independently linked child.
    versions = ("", ".control") if control else ("",)
    for root in versions:
        for children in versions:
            paths = []
            for i, program in enumerate(programs):
                variant = children if i else root
                path = directory / f"src.{program.name}{variant}.bin"
                dependencies.verify(program, path.read_bytes())
                paths.append(path)
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", *(f"prog={path}" for path in paths[1:]), paths[0]],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "cc-service:" not in log, log[-1600:]
            start = re.search(r"^bedrock: cell 0: /garden/.* shared\n", log, re.M)
            assert start, log[-1600:]
            text, sep, rest = log[start.end():].partition("bedrock: cell 0: ")
            assert sep and rest.startswith("exit 0:"), log[-1600:]
            lines = []
            active = None
            for line in text.splitlines():
                child = re.fullmatch(r"bedrock: cell (\d+): /garden/.*\.(writer|receiver), \d+ bytes at "
                                     r"0x[0-9a-f]+, \d+ shared, spawned by cell 0", line)
                end = re.fullmatch(r"bedrock: cell (\d+): exit 0: exits=\d+ wall=\d+ ms", line)
                if child:
                    assert active is None, text
                    active = child[1]
                    lines.append("start " + child[2])
                elif end:
                    assert active == end[1], text
                    active = None
                    lines.append("exit")
                else:
                    lines.append(line)
            assert lines == expected, (paths, lines)
            print("program dependencies and refusals", *paths, flush=True)
