"""Publish and read the Home fixtures through Garden's session clipboard."""
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time
import uuid


class Clipboard:
    def __init__(self, build, native):
        self.build = build
        self.native = native
        self.options = ["background=1"] if native else ["offscreen=1"]
        self.cli = build / "garden"
        self.helper = build / "test-clipboard-native"
        self.board = str(uuid.uuid4())
        self.workspace = None
        if native:
            os.environ["GARDEN_TEST_PASTEBOARD"] = self.board
            subprocess.run(["gmake", "_build/test-clipboard-native", "_build/ClipboardTest.app.ok"], check=True)
            self.cli = build / "ClipboardTest.app/Contents/MacOS/garden"
        else:
            # The data and generated binary belong to this synthetic run.
            self.workspace = tempfile.TemporaryDirectory(dir=build, prefix="home-clipboard-")
            self.work = Path(self.workspace.name)
            self.source = self.work / "src"
            (self.source / "tests").mkdir(parents=True)
            for name in ("std", "std.g", "sys.g", "prelude.g"):
                (self.source / name).symlink_to(build.parent / "src" / name)

    def close(self):
        if self.native:
            subprocess.run([self.helper, "release", self.board], check=True)
        else:
            self.workspace.cleanup()

    def garden(self, instance, op, *arguments):
        return subprocess.run([self.cli, op, "-n", instance, *arguments],
                              capture_output=True, text=True, check=True, timeout=45)

    def run_client(self, instance, program):
        # Use the same compiler, freestanding runtime and flags as every G cell.
        # Each producer exits after PUBLISH has completed. Its consumer reads the
        # actual eager bytes from the service in a different process.
        (self.source / "tests/cliptext.g").write_text(program)
        subprocess.run(["sh", "-ec", """
            . _build/app.env
            $APP_LANG build "$1/src" tests.cliptext.main > "$1/text.c"
            $APP_CC -c "$1/text.c" -o "$1/text.o"
            $APP_LD $APP_OBJS "$1/text.o" -o "$1/text.elf"
            $APP_OBJCOPY -O binary "$1/text.elf" "$1/text.bin"
        """, "build", self.work], check=True)
        binary = (self.work / "text.bin").relative_to(self.build.parent)
        self.garden(instance, "load", "-w", "4", binary, "clipboard")

    def paste(self, instance, text):
        if self.native:
            subprocess.run([self.helper, "write-text", self.board], input=text.encode(), check=True)
            pid = (self.build / (instance + ".pid")).read_text().strip()
            subprocess.run([self.helper, "paste", self.board, pid], check=True)
        else:
            # Use numeric bytes for synthetic credentials, Unicode and empty text.
            data = text.encode()
            assert len(data) <= 256
            adds = "\n".join(f"push value {b}" for b in data)
            self.run_client(instance, """fn main startup std.start.Grants = {
                var grants = startup
                var client = try std.clipboard.open (ref grants)
                var value = buffer 256 byte
            """ + adds + """
                assert std.clipboard.publishtext (ref client.clipboard) 1 value
                let packet = try recv client.clipboard.inbox
                assert packet[0] == std.clipboard.DONE && packet[std.clipboard.HEADER] == std.clipboard.OK
            }""")
            self.garden(instance, "input", "key 125 down", "key 47 down", "key 47 up", "key 125 up")

    def read_hash(self, instance):
        if self.native:
            return subprocess.check_output([self.helper, "read-text", self.board], text=True)
        marker = "clipboard-hash-" + secrets.token_hex(4) + " "
        self.run_client(instance, """fn main startup std.start.Grants = {
            var grants = startup
            var client = try std.clipboard.open (ref grants)
            assert std.clipboard.paste (ref client.clipboard) 1 0
            var id = u64 0
            loop {
                let packet = try recv client.clipboard.inbox
                let h = std.clipboard.header packet
                if h.op == std.clipboard.PUBLISH then { id = h.offer; break }
            }
            assert std.clipboard.emit (ref client.clipboard) std.clipboard.Head { op = std.clipboard.READ, offer = id, request = 2 } ""
            var value = buffer 64 byte
            loop {
                let packet = try recv client.clipboard.inbox
                let h = std.clipboard.header packet
                if h.op == std.clipboard.END_DATA then break
                assert h.op == std.clipboard.DATA
                for b in packet[std.clipboard.HEADER..packet.len] { push value b }
            }
            assert value.len >= 32
            print \"""" + marker + """\" value "\\n"
        }""")
        # The VM can report the reader's exit before its console drains.
        console = self.build / (instance + ".console")
        end = time.monotonic() + 4
        while time.monotonic() < end:
            value, newline, _ = console.read_text().partition(marker)[2].partition("\n")
            if newline:
                return value
            time.sleep(.03)
        raise RuntimeError(f"{instance}: clipboard reader did not print the hash")
