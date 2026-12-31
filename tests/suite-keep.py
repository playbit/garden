#!/usr/bin/env python3
"""Keep the compiler's VM between builds, to measure what that gives.

  python3 tests/suite-keep.py image OUT.cpio
  python3 tests/suite-keep.py serve --image OUT.cpio --socket PATH --disk PATH [--memory MiB] [--cpus N]
  python3 tests/suite-keep.py build --socket PATH [--jobs N] -- ARGUMENTS OF tools/programs.py

The image is tools/compiler/batch.g with its one batch in a loop. `serve`
boots it once and passes one client after the other to it. `build` is
tools/programs.py, whose misses go to that VM. Each batch sends the whole tree,
as it does today. A client that leaves early ends the VM.
"""
import argparse
from pathlib import Path
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading

sys.path.insert(0, str(Path(__file__).parent))
import suite  # noqa: E402

ROOT, programs, native = suite.ROOT, suite.programs, suite.native
ENDED = struct.pack("<II", 2, 0) + b"S"  # batch.g's END, and its next greeting
ONCE = '''fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = Input { rx = rx }
  try send tx (copy "S")
'''
EACH = '''fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = Input { rx = rx }
  loop { serve stream (clone tx) }
}

fn serve stream ref Input, tx wchan arr byte = {
  try send tx (copy "S")
'''


def image(out):
    with tempfile.TemporaryDirectory(prefix="keep-") as tmp:
        tmp = Path(tmp)
        tree = programs.freeze(ROOT / "src", tmp / "source")
        text = (ROOT / "tools/compiler/batch.g").read_text()
        assert text.count(ONCE) == 1
        (tree / "batch.g").write_text(text.replace(ONCE, EACH))
        status = native.main(["--tree", str(tree), "--inputs", str(ROOT / "_build/native"), "--out", str(tmp), "--jobs", "1", "batch.main"])
        if status:
            raise SystemExit(status)
        listing = (native.SEED / "image.list").read_text().splitlines()
        rows = [f"file /batch {tmp}/batch.main.bin 0644 0 0" if row.startswith("file /batch ") else row for row in listing]
        assert rows != listing
        (tmp / "list").write_text("\n".join(rows) + "\n")
        out.write_bytes(subprocess.run([ROOT / "_build/linux/gen_init_cpio", "-t", "0", tmp / "list"], cwd=ROOT, capture_output=True, check=True).stdout)


def serve(args):
    with args.disk.open("wb") as f:
        f.truncate(native.STORE_BYTES)
    peer = f"{args.socket}.vm"
    vm = subprocess.Popen([native.SEED / "vzrun", native.KERNEL, args.image, native.LINE, str(args.memory), str(args.cpus),
                           f"disk={args.disk}", f"peer={peer}", "timeout=86400"], stdin=subprocess.DEVNULL)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        guest = native.connect(peer, vm)
        hello = native.receive(guest, 1)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as door:
            door.bind(str(args.socket))
            door.listen(8)
            print("keep: ready", flush=True)
            while True:
                client, _ = door.accept()
                client.sendall(hello)
                said = bytearray(1)

                def up():
                    while data := client.recv(1 << 20):
                        said[0] = data[-1]
                        guest.sendall(data)
                    if said != b"E":  # half a batch: the guest waits for the rest
                        guest.shutdown(socket.SHUT_RDWR)
                sender = threading.Thread(target=up)
                sender.start()
                # The guest greets the next client once it has read this one's E.
                tail = b""
                while not (said == b"E" and tail == ENDED):
                    data = guest.recv(1 << 20)
                    if not data:
                        raise SystemExit("keep: the VM or its client left in a batch")
                    tail = (tail + data)[-len(ENDED):]
                    if not (said == b"E" and tail == ENDED):
                        client.sendall(data)
                sender.join()
                client.close()
    finally:
        vm.kill()
        vm.wait()


def build(args):
    def compile_batch(arguments):
        arguments = [str(a) for a in arguments]
        arguments[arguments.index("--jobs") + 1] = str(args.jobs)
        return native.main(["--connect", str(args.socket), *arguments])
    programs.compile_batch = compile_batch
    sys.argv[1:] = args.words
    return programs.main()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    verbs = parser.add_subparsers(dest="verb", required=True)
    verbs.add_parser("image").add_argument("out", type=Path)
    kept = verbs.add_parser("serve")
    kept.add_argument("--image", type=Path, required=True)
    kept.add_argument("--socket", type=Path, required=True)
    kept.add_argument("--disk", type=Path, required=True)
    kept.add_argument("--memory", type=int, default=512)
    kept.add_argument("--cpus", type=int, default=1)
    one = verbs.add_parser("build")
    one.add_argument("--socket", type=Path, required=True)
    one.add_argument("--jobs", type=int, default=1)
    one.add_argument("words", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.verb == "build":
        args.words = args.words[args.words[:1] == ["--"]:]
        return build(args)
    return image(args.out) if args.verb == "image" else serve(args)


if __name__ == "__main__":
    sys.exit(main())
