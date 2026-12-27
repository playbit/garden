#!/usr/bin/env python3
"""Anna starts a review on one Garden and Ben finishes it on another.

Each has a disk of their own. Home's stand-in mounts the project there and
links it over the port that init gives Home. The host carries the bytes
between the two ports, cuts the guests and compares what each disk shows.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import select
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FAULT = re.compile(r"assert failed|bedrock: cell \d+: fault:|init: FAILED|panic:|fspeer: refused\r?\n")
STEP = re.compile(r"fspeer: in step, (\d+) waiting, (\d+) refused\r?\n")


class Garden:
    def __init__(self, tmp, name):
        self.tmp, self.name, self.starts, self.vm, self.sock = tmp, name, 0, None, None
        self.disk = tmp / f"{name}.img"
        with self.disk.open("wb") as out:
            out.truncate(1 << 30)

    def boot(self, linked):
        # Virtualization.framework may still hold a disk just after its guest was cut.
        until = time.monotonic() + 10
        while not self.start(linked):
            assert time.monotonic() < until, self.text()
            time.sleep(.1)

    def start(self, linked):
        self.starts += 1
        path = self.tmp / f"{self.name}{self.starts}"
        self.log = path.with_suffix(".log")
        peer = "peer=0 " if linked else ""
        line = (f"console=hvc0 share=garden home=0 compositor=1 gateway=2 source=3 first=4 {peer}"
                "prog0=/garden/_build/tests/review_volume.g.bin prog1=/garden/_build/tests/review_wire.g.bin -- "
                f"/garden/_build/tests/review_{self.name}.g.bin /garden/_build/tests/review_display.g.bin "
                "/apps/gateway.g.bin /apps/source.bin /apps/init.bin")
        ports = [f"agent={path}.a"] + ([f"peer={path}.p"] if linked else [])
        with self.log.open("wb") as out:
            self.vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", line,
                                        "4096", "4", f"share={ROOT}", f"disk={self.disk}", *ports],
                                       cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
        until = time.monotonic() + 15
        while not self.text() and self.vm.poll() is None and time.monotonic() < until:
            time.sleep(.02)
        if "storage device attachment is invalid" in self.text():
            self.cut()
            return False
        while linked and self.sock is None:
            sock = socket.socket(socket.AF_UNIX)
            try:
                sock.connect(f"{path}.p")
                self.sock = sock
            except (FileNotFoundError, ConnectionRefusedError):
                sock.close()
                assert self.vm.poll() is None and time.monotonic() < until, self.text()[-4000:]
                time.sleep(.02)
        return True

    def text(self):
        return self.log.read_text(errors="replace")

    def cut(self):
        """Lose power. Nothing is told that it ends."""
        if self.vm is not None and self.vm.poll() is None:
            self.vm.kill()
            self.vm.wait()
        if self.sock is not None:
            self.sock.close()
        self.vm = self.sock = None


def until(gardens, ready, carry):
    """Wait for the logs. While bytes are carried, also for a second without any:
    a program can read a save before its disk has it, and a cut could take it back."""
    moved = time.monotonic()
    limit = time.monotonic() + 60
    while True:
        logs = [garden.text() for garden in gardens]
        for garden, log in zip(gardens, logs):
            if FAULT.search(log) or garden.vm.poll() is not None or time.monotonic() > limit:
                raise AssertionError("\n".join(f"=== {g.name}\n{text[-5000:]}" for g, text in zip(gardens, logs)))
        if ready(logs) and (not carry or time.monotonic() > moved + 1):
            return logs
        if not carry:
            time.sleep(.05)
            continue
        socks = [garden.sock for garden in gardens]
        for sock in select.select(socks, [], [], .02)[0]:
            socks[1 - socks.index(sock)].sendall(sock.recv(65536))
            moved = time.monotonic()


def said(log):
    return "".join(line + "\n" for line in log.replace("\r", "").split("\n") if line.startswith("review:"))


def alone(garden):
    """One boot without the other. It ends in a power cut like every other."""
    garden.boot(False)
    log = until([garden], lambda logs: "review: done" in logs[0], False)[0]
    garden.cut()
    return log


def together(gardens, apart):
    """Both do what they can apart. Then the host starts to carry bytes."""
    for garden in gardens:
        garden.boot(True)
    until(gardens, lambda logs: all(text in log for text, log in zip(apart, logs)), False)
    began = time.monotonic()
    logs = until(gardens, lambda logs: all("review: done" in log and STEP.search(log) for log in logs), True)
    for log in logs:
        assert set(STEP.findall(log)) == {("0", "0")}, log[-3000:]
    print(f"together for {time.monotonic() - began:.1f} s")
    for garden in gardens:
        garden.cut()
    return logs


def story(tmp):
    anna, ben = gardens = Garden(tmp, "anna"), Garden(tmp, "ben")
    try:
        # Anna seeds the project and plans the review. Ben starts empty.
        first = together(gardens, ("review: Anna planned it", "review: Ben starts with nothing"))
        # Then the two are apart. Anna moves Main while Ben answers.
        with ThreadPoolExecutor() as pool:
            work = [pool.submit(alone, garden) for garden in gardens]
            offline = [job.result() for job in work]
        # They meet. Ben is refused, compares again and publishes.
        last = together(gardens, ("review: Anna is back", "review: Ben is ready to publish"))
        with ThreadPoolExecutor() as pool:
            work = [pool.submit(alone, garden) for garden in gardens]
            cold = [job.result() for job in work]
    finally:
        for garden in gardens:
            garden.cut()
    for name, logs in zip(("Anna", "Ben"), zip(first, offline, last, cold)):
        print(f"{name}\n" + "".join("  " + line + "\n" for line in "".join(map(said, logs)).splitlines()), end="")
    ends = [re.search(r"review: this disk has (.*)", log)[1].strip() for log in last + cold]
    assert len(set(ends)) == 1 and len(ends[0]) == 3 * 64 + 2, ends
    for garden in gardens:
        subprocess.run([BUILD / "storeverify", garden.disk], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="rvg-") as directory:
        story(Path(directory))
