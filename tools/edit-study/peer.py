"""One connected local process pair. Each has an independent journal and view."""
from hashlib import sha256
import math
import os
from pathlib import Path
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import perf_counter_ns as now

from bench import MODES
from pack import View, body, check, frames


def receive(fd, path):
    view = View({1})
    with socket.socket(fileno=fd) as conn, conn.makefile("rb") as stream, path.open("xb") as f:
        conn.sendall(b"R")
        for _ in range(64):
            conn.sendall(stream.read(1))
        for frame in frames(stream):
            view.apply(frame)
            f.write(frame)
            f.flush()
            conn.sendall(sha256(body(view.value(1))).digest())
            os.fsync(f.fileno())
            conn.sendall(b"D")


def timed(sock, stream, source, dest):
    sample = [[] for _ in range(5)]
    view = View({1})
    check(stream.read(1) == b"R")
    for _ in range(64):
        start = now()
        sock.sendall(b"E")
        check(stream.read(1) == b"E")
        sample[0].append(now() - start)
    sent = 0
    with source.open("rb") as records, dest.open("xb") as f:
        for i, frame in enumerate(frames(records)):
            start = now()
            view.apply(frame)
            f.write(frame)
            f.flush()
            submit = now()
            os.fsync(f.fileno())
            sync = now()
            sock.sendall(frame)
            digest = stream.read(32)
            read = now()
            check(stream.read(1) == b"D")
            done = now()
            check(digest == sha256(body(view.value(1))).digest())
            if i:  # exclude seed
                sent += len(frame)
                for samples, event in zip(sample[1:], [submit, sync, read, done]):
                    samples.append(event - start)
    sock.shutdown(socket.SHUT_WR)
    check(stream.read() == b"")
    return sample, sent


def run(root, tmp):
    print("load", os.getloadavg(), "RTT, staged, local fsync, read ACK, fsync ACK (us)")
    for case in ("clock", "sparse-64-4096"):
        for mode in MODES:
            source = root / f"{case}-{mode}.log"
            local, remote = tmp / "a", tmp / "b"
            a, b = socket.socketpair()
            with a, b, a.makefile("rb") as stream:
                fd = b.fileno()
                proc = subprocess.Popen([sys.executable, __file__, "receive", str(fd), remote],
                                        pass_fds=(fd,))
                b.close()
                sample, sent = timed(a, stream, source, local)
            check(proc.wait() == 0 and source.read_bytes() == local.read_bytes() == remote.read_bytes())
            local.unlink()
            remote.unlink()
            print(case, mode, sent, "return", 33 * len(sample[1]), end=" ")
            for times in sample:
                check(len(times) == 64)
                times.sort()
                print("/".join(str(round(times[math.ceil(p * len(times))-1]/1000))
                               for p in (.50, .95, .99)), end=" ")
            print()
    print("load", os.getloadavg())


if __name__ == "__main__":
    if sys.argv[1] == "receive":
        receive(int(sys.argv[2]), Path(sys.argv[3]))
    else:
        with TemporaryDirectory() as tmp:
            run(Path(sys.argv[1]), Path(tmp))
