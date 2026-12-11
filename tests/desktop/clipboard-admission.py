#!/usr/bin/env python3
"""Fill the session's ordinary ports, reject one start and reuse a retired port."""
import re
import subprocess
import uuid

from recovery import BUILD, ROOT, cell_records, wait


def exercise(name):
    def cli(op, *args, check=True):
        return subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                              timeout=60, check=check, capture_output=True, text=True)

    console = BUILD / (name + ".console")

    def marker(message, total=1):
        wait(lambda: console.read_text(errors="replace").count(message) == total, message)

    cli("boot", "offscreen=1", "incognito=1", "service=0", "gateway=0", "clipboard=1", "compositor=2",
        "_build/apps/gateway.g.bin", "_build/apps/clipboard.g.bin", "_build/tests/displayclip.bin")
    try:
        pushed = cli("push", "_build/tests/clipboard_admission.g.bin").stdout
        binary = re.search(r"garden: (\w+),", pushed).group(1)
        provider_push = cli("push", "_build/tests/clipboard_provider.g.bin").stdout
        provider = re.search(r"garden: (\w+),", provider_push).group(1)
        for i in range(12):
            cli("start", binary, f"port-{i}", "clipboard")
            marker("clipboard admission: connected", i + 1)
        cli("start", provider, "provider", "clipboard")
        marker("clipboard-provider: ready")
        cli("pause", str(cell_records(name)["provider"][0]))
        cli("start", binary, "reader", "clipboard")
        marker("clipboard admission: eight reads pending")
        cli("pause", str(cell_records(name)["reader"][0]))
        before = cell_records(name)
        service = next(k for k in before if k.endswith("/apps/clipboard.g.bin"))
        for _ in range(3):
            refused = cli("start", binary, "no-port", "clipboard", check=False)
            assert refused.returncode and "refused (-5)" in refused.stderr, refused
        assert cell_records(name) == before
        cli("load", "_build/tests/hello.bin", "client")
        marker("displayclip: full session refused without handles")
        cli("stop", "-w", "5", str(before["provider"][0]))
        def start_replacement():
            attempt = cli("start", provider, "new-port", "clipboard", check=False)
            if attempt.returncode:
                assert "refused (-5)" in attempt.stderr, attempt
                return False
            return True

        wait(start_replacement, "the disconnected reader to return a port to init")
        marker("clipboard-provider: ready", 2)
        after = cell_records(name)
        assert after[service] == before[service] and "no-port" not in after
        assert "provider" not in after and "new-port" in after
        cli("resume", str(before["reader"][0]))
        marker("clipboard admission: reader received eight provider losses")
        print("All 14 ports were occupied. Init admitted the replacement provider while the old reader was paused, and the reader later received all eight GONE replies.")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, timeout=65)
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    exercise("ports" + uuid.uuid4().hex[:7])
