"""G2 trial. After gmake, run python3 tests/buildport.py from the repository root."""

import socket
import subprocess
import sys
import tempfile
import time


SIZE = 200 * 1024


def receive(peer, count):
    data = bytearray()
    while len(data) < count:
        part = peer.recv(count - len(data))
        if not part:
            raise RuntimeError(f"peer closed after {len(data)} of {count} bytes")
        data.extend(part)
    return data


def exchange(peer):
    request = bytes(((i * 37) ^ (i >> 8) ^ (i >> 16)) & 255 for i in range(SIZE))
    reply = bytes(b ^ 0xa5 for b in request)
    if receive(peer, 1) != b"R":
        raise RuntimeError("expected ready byte")
    start = time.perf_counter_ns()
    peer.sendall(b"?")
    if receive(peer, SIZE) != request:
        raise RuntimeError("guest request differs")
    middle = time.perf_counter_ns()
    peer.sendall(reply)
    if receive(peer, 1) != b"K":
        raise RuntimeError("guest did not verify reply")
    end = time.perf_counter_ns()
    peer.sendall(b"!")  # The cell can now exit without racing the last timed read.
    return start, middle, end


def trial():
    # Keep the socket name short enough for sockaddr_un in a linked worktree.
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp, tempfile.TemporaryFile() as log:
        path = tmp + "/peer"
        cmd = ["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
               "console=hvc0 share=garden driver_async_probe=virtio-pci "
               "peer=0 first=1 -- /garden/_build/tests/buildport.bin /garden/_build/apps/init.bin",
               "2048", "4", "share=.", "disk=_build/store.img", "incognito=1", "peer=" + path]
        vm = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
                peer.settimeout(15)
                deadline = time.monotonic() + 15
                while True:
                    try:
                        peer.connect(path)
                        break
                    except (FileNotFoundError, ConnectionRefusedError):
                        if vm.poll() is not None or time.monotonic() >= deadline:
                            raise RuntimeError("peer socket did not open")
                        time.sleep(0.02)
                times = exchange(peer)
            status = vm.wait(timeout=15)
            log.seek(0)
            if status or b"buildport: verified" not in log.read():
                raise RuntimeError("guest did not finish the trial")
            return times
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            if sys.exc_info()[0] is not None:
                log.seek(0)
                sys.stderr.buffer.write(log.read())


if __name__ == "__main__":
    start, middle, end = trial()
    print(f"guest -> Mac  {SIZE} bytes  {(middle - start) / 1e6:.3f} ms")
    print(f"Mac -> guest  {SIZE} bytes  {(end - middle) / 1e6:.3f} ms")
    print(f"round trip    {2 * SIZE} bytes  {(end - start) / 1e6:.3f} ms")
