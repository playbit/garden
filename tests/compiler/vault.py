"""Run real Vault grants with a disposable local unlock port. No AP or NIC."""
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import time

GATEWAY = "src.sys.gateway.main"
SERVICE = "src.sys.vault.main"
ENDING = "src.tests.vault_end.main"
CLIENT = "src.tests.vault_client."
SPOIL = "src.tests.spoil.main"
CASES = {GATEWAY, SERVICE, ENDING, SPOIL, *(CLIENT + name + ".main" for name in ("first", "other", "reader"))}


def run(directory, versions):
    # Cross the compiler boundary and then reverse it on the next boot.
    # The role data label and the client's ordinary persistent row survive.
    for variant, opposite in zip(versions, reversed(versions)):
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            def store(name):
                path = Path(tmp).resolve().relative_to(Path.cwd()) / name
                with path.open("xb") as f:
                    f.truncate(2 << 30)
                return path

            disk = store("store")
            boot(directory, disk, SERVICE, variant, opposite, True)
            boot(directory, disk, SERVICE, opposite, variant, False)
            # The external-stop fixture reaches sys.vault.kept by its
            # qualified name. It has its own disk, as in test-vault.py.
            boot(directory, store("ending"), ENDING, opposite, variant, True)
            # Only the local fixture gets the AP's grants. Give the invalid
            # identity its own disk, with neither network nor real credentials.
            boot(directory, store("spoil"), SPOIL, variant, opposite, True)


def boot(directory, disk, role, service, client, fresh):
    name = "vault" + secrets.token_hex(4)
    port = disk.parent / "unlock"
    endpoint = Path("_build", name + ".sock")
    console = directory / f"{role}{service}.{client}.{fresh}.log"
    image = directory / f"{SERVICE if role == SPOIL else role}{service}.bin"
    (disk.parent / "vault.bin").write_bytes(image.read_bytes())
    gateway = directory / f"{GATEWAY}{service}.bin"
    if role == SPOIL:
        words = ("console=hvc0 driver_async_probe=virtio-pci share=garden "
                 "gateway=0 source=1 quic=2 gardenap=3 apsetup=1 vault=4 dhcp=1 first=5 -- "
                 f"/garden/{gateway} /garden/_build/apps/source.bin /garden/_build/apps/quicprovider.g.bin "
                 f"/garden/{directory}/{SPOIL}{client}.bin /garden/{disk.parent}/vault.bin /garden/_build/apps/init.bin")
    else:
        reader = directory / f"{CLIENT}reader.main{service}.bin"
        words = ("console=hvc0 driver_async_probe=virtio-pci share=garden "
                 f"gateway=0 vault=1 first=2 prog0=/garden/{reader} -- "
                 f"/garden/{gateway} /garden/{disk.parent}/vault.bin /garden/_build/apps/init.bin")
    print("vault", role, image, client, flush=True)

    def cli(op, *args):
        return subprocess.check_output(["_build/garden", op, "-n", name, *args], timeout=30, text=True)

    def wait(marker):
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            log = console.read_text(errors="replace")
            if marker in log:
                return log
            if vm.poll() is not None or (": fault:" in log and "vault_end: ended" not in log):
                break
            time.sleep(.05)
        raise AssertionError((marker, log[-2000:]))

    with console.open("wb") as log:
        vm = subprocess.Popen(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", words,
                               "2048", "4", f"disk={disk}", f"share={Path.cwd()}", f"agent={endpoint}",
                               f"vault={port}"], stdout=log, stderr=subprocess.STDOUT)
        try:
            wait("is the vault: the unlock source")
            wait("is the gateway:")
            with socket.socket(socket.AF_UNIX) as sock:
                sock.settimeout(15)
                sock.connect(str(port))
                sock.sendall(b"\x00\x25\x01test" + bytes(range(32)))
                assert sock.recv(8, socket.MSG_WAITALL) == b"\x00\x06\x01\x00test"
                if role == SPOIL:
                    wait("spoil: the identity does not read")
                    wait("bedrock: cell 3: exit 0:")
                else:
                    other = directory / f"{CLIENT}other.main{client}.bin"
                    cli("load", other)
                    wait("vault fixture has no grant")
                    wait("vault fixture raw reader kept its channel")
                    path = directory / f"{CLIENT}first.main{client}.bin"
                    digest = re.search(r"\b[0-9a-f]{64}\b", cli("push", path))[0]
                    cli("start", digest, "vault-test", "vault")
                    text = wait("vault fixture build 1 reads owner 1")
                    assert ("vault fixture quotas passed" in text) == fresh, text[-1500:]
                    if role == ENDING:
                        sock.sendall(bytes([0, 5, 255, 0, 0, 0, 0]))
                        wait("vault_end: ended on its unlock source's word")
                        wait("was the vault: its items stay sealed until the next boot")
            cli("halt")
            assert vm.wait(timeout=15) == 0
            text = console.read_text(errors="replace")
            assert text.count(": fault:") == int(role == ENDING), text[-1600:]
            if role == ENDING:
                assert "bedrock: cell 1: fault: BRK instruction" in text, text[-1600:]
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            endpoint.unlink(missing_ok=True)
            port.unlink(missing_ok=True)
