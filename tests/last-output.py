"""Read the output of watched programs after other cells have taken their slots.

Run after gmake full: python3 tests/last-output.py. It boots a disposable
instance, uses its agent port as several clients at once and ends it.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import socket
import struct
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
SOCKET = ROOT / "_build/garden.sock"
CELLS, HALT, PUSH, START, LOG = 5, 8, 10, 11, 36  # cell/agent.h
CELL, DONE, BINARY, STARTED, LOG_DATA, COMPLETED = 102, 107, 110, 126, 127, 129
WATCH, INVALID, FAULTED = 64, -1, -2
KEPT = 32  # bedrock/cell.c, LOGS_KEPT


class Client:
    def __init__(self):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(60)
        self.socket.connect(os.path.relpath(SOCKET))
        self.stream = self.socket.makefile("rb")

    def close(self):
        self.stream.close()
        self.socket.close()

    def read(self):
        header = self.stream.read(8)
        assert len(header) == 8, "the port closed"
        kind, size = struct.unpack("<II", header)
        return kind, self.stream.read(size)

    def ask(self, kind, payload=b""):
        """The records of an answer and its DONE's result."""
        self.socket.sendall(struct.pack("<II", kind, len(payload)) + payload)
        records = []
        while (record := self.read())[0] != DONE:
            records.append(record)
        return records, struct.unpack("<IIq", record[1])[2]

    def push(self, path):
        data = (ROOT / path).read_bytes()
        records, result = self.ask(PUSH, struct.pack("<QQ", len(data), 0) + data)
        assert result >= 0 and records[-1][0] == BINARY, (path, result)
        return records[-1][1][:32]

    def start(self, program, label):
        """Its struct agent_target."""
        records, result = self.ask(START, struct.pack("<32sII232s", program, WATCH, 0, label.encode()))
        assert result >= 0 and records[-1][0] == STARTED, (label, result, records)
        return records[-1][1]

    def completed(self, target):
        kind, data = self.read()
        assert kind == COMPLETED and data[:16] == target, (kind, data, target)
        return struct.unpack_from("<q", data, 16)[0]

    def log(self, target):
        """The exit status and the text, or None once it is gone."""
        records, result = self.ask(LOG, target)
        if result == INVALID:
            return None
        data = b"".join(data for kind, data in records if kind == LOG_DATA)
        assert result == len(data), (result, len(data))
        status = struct.unpack_from("<Qq", data)[1]
        chunks = [struct.unpack_from("<QI256s", data, at) for at in range(16, len(data), 272)]
        return status, b"".join(text[:size] for _, size, text in chunks).decode()

    def cells(self):
        """Every slot's index, state and incarnation (struct sys_inspect_cell)."""
        records, count = self.ask(CELLS)
        assert count == len(records) and all(kind == CELL for kind, _ in records), count
        return [struct.unpack_from("<II24xQ", data) for _, data in records]

    def runs(self, target):
        index, _, incarnation = struct.unpack("<IIQ", target)
        return any(state and (i, k) == (index, incarnation) for i, state, k in self.cells())


def right(log, code, said):
    return log is not None and log[0] == code and said in log[1]


def together(programs, clients, each):
    """How many outputs were lost of clients * each programs that ran side by side."""
    def run(n):
        client, lost = Client(), 0
        for i in range(each):
            program, code, said = programs[(n + i) % len(programs)]
            target = client.start(program, f"client{n}")
            assert client.completed(target) == code
            log = client.log(target)
            assert log is None or right(log, code, said), (said, log)
            lost += log is None
        client.close()
        return lost
    with ThreadPoolExecutor(clients) as pool:
        return sum(pool.map(run, range(clients)))


def late(programs, clients):
    """Programs that all ended before others that were read at once took their slots."""
    waiting = []
    for n in range(clients):
        client = Client()
        program, code, said = programs[n % len(programs)]
        target = client.start(program, f"late{n}")
        waiting.append((client, target, code, said))
    for client, target, code, _ in waiting:
        assert client.completed(target) == code
    lost = together(programs, 4, 40)
    for client, target, code, said in waiting:
        lost += not right(client.log(target), code, said)
        client.close()
    return lost


def unread(programs, count):
    """Clients that never read, every other one gone before its program ended."""
    client = Client()
    before, targets = len(client.cells()), []
    for i in range(count):
        gone = Client()
        targets.append(gone.start(programs[i % len(programs)][0], "unread"))
        if i % 2:
            gone.completed(targets[-1])
        gone.close()
        while client.runs(targets[-1]):
            time.sleep(.01)
    kept = sum(client.log(target) is not None for target in targets)
    after = len(client.cells())
    client.close()
    return before, after, kept


def main():
    SOCKET.unlink(missing_ok=True)
    vm = subprocess.Popen(["./run.sh", "agent=1", "incognito=1", "gateway=0", "_build/apps/gateway.g.bin"],
                          cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        for line in vm.stdout:
            if SOCKET.exists():
                break
        # Drain the console for as long as the guest runs.
        ThreadPoolExecutor(1).submit(vm.stdout.read)
        client = Client()
        # ping leaves its slot and its child's. panic ends with a fault.
        programs = [(client.push("_build/tests/ping.g.bin"), 0, "ping: ok\n"),
                    (client.push("_build/tests/panic.g.bin"), FAULTED, "panic: the message\n")]
        total = 0
        for clients in (3, 8, 16):
            total += (lost := together(programs, clients, 40))
            print(f"{clients} clients: {lost} of {clients * 40} outputs lost")
        total += (lost := late(programs, 16))
        print(f"16 late readers beside 4 quick ones: {lost} of 176 outputs lost")
        before, after, kept = unread(programs, 100)
        print(f"100 never read: {before} slots before, {after} after, {kept} outputs still readable")
        assert total == 0, "outputs lost"
        assert after <= before + 4, "slots leaked"
        assert KEPT <= kept <= KEPT + after, "kept outputs"
        assert together(programs, 3, 40) == 0, "outputs lost after programs nobody read"
        client.ask(HALT)
        assert vm.wait(30) == 0
        print("last-output: ok")
    finally:
        if vm.poll() is None:
            vm.terminate()
            vm.wait()


if __name__ == "__main__":
    main()
