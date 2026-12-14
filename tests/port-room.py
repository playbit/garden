"""Run the gateway writer against a raw peer with no reader until the ring fills."""
import re
import socket
import struct
import subprocess
import threading

from portbench import read_all


def main():
    vm = subprocess.Popen(["./run.sh", "incognito=1", "peer=0", "_build/tests/port_room.g.bin"],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    timeout = threading.Timer(30, vm.kill)
    timeout.start()
    try:
        for line in vm.stdout:
            print(line.decode(errors="replace"), end="")
            stalled = re.search(
                rb"port_room: stalled after (\d+) pieces and (\d+) bytes, reply (\d+)", line)
            if stalled:
                break
        else:
            raise AssertionError("writer never reached a full ring")
        payload = (bytes(range(251)) * (1 + (1 << 20) // 251))[:1 << 20]
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(10)
            s.connect("_build/garden.peer.sock")
            for _ in range(int(stalled[1])):
                assert read_all(s, 4000) == payload[:4000]
            assert read_all(s, int(stalled[2])) == bytes(int(stalled[2]))
            assert read_all(s, 3) == b"\0\0\1"
            for i in range(8):
                assert read_all(s, 8) == struct.pack("<II", i, len(payload))
                assert read_all(s, len(payload)) == payload
            # Cross a burst larger than the input queues with a full turn
            # of CHANGED hints, ROOT and a maximum-sized LEAVES frame.
            s.sendall(payload * 4)
            reply = int(stalled[3])
            assert read_all(s, reply) == (payload * 2)[:reply]
            s.sendall(b"\1")  # The guest can now exit without losing queued output.
            output = vm.stdout.read()
            print(output.decode(errors="replace"), end="")
            assert b"port_room: ok" in output
    finally:
        timeout.cancel()
        if vm.poll() is None:
            vm.kill()
        vm.wait()


if __name__ == "__main__":
    main()
