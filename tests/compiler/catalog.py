"""Exercise an ordinary root with its independently compiled dependencies."""
import re
import subprocess
from pathlib import Path

import dependencies

ROOT = "tests.prog_spawn.main"
PEERS = ("src.tests.ask.main", "src.tests.answer.main")
MAILBOX = "lang.build_peer"
CASES = {MAILBOX, *PEERS} | {"src." + name for name in (ROOT, "tests.prog_writer.main", "tests.prog_reader.main")}


def run(directory, control=False):
    programs = dependencies.closure(ROOT)
    assert {"src." + p.name for p in programs} == CASES - {MAILBOX, *PEERS}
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
    peers(directory, versions)
    mailbox(directory, versions)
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


def peers(directory, versions):
    # The boot Channel carries requests in one direction. Every
    # answer travels on a fresh channel attached to its request.
    expected = []
    for name in PEERS:
        src = Path(*name.split(".")[:-1]).with_suffix(".g").read_text()
        expected.extend(re.findall(r"^-- run: (.*)$", src, re.M))
    for sender in versions:
        for receiver in versions:
            paths = [directory / f"{name}{variant}.bin"
                     for name, variant in zip(PEERS, (sender, receiver))]
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", *paths],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "bedrock: boot channel:" in log, log[-1600:]
            assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
            lines = re.findall(r"^(?:ask|answer): .*$", log, re.M)
            assert lines == expected, (paths, lines)
            print("typed boot peers", *paths, flush=True)


def mailbox(directory, versions):
    # Each side splits its one Mailbox grant, sends Ack 1 and checks
    # the other side's enum. Both records must survive either ABI.
    for left in versions:
        for right in versions:
            paths = [directory / f"{MAILBOX}{variant}.bin" for variant in (left, right)]
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", *paths],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "bedrock: boot channel:" in log, log[-1600:]
            assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
            assert log.splitlines().count("ack 1") == 2, log[-1600:]
            print("duplex boot peers", *paths, flush=True)
