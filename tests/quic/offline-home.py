#!/usr/bin/env python3
"""Home draws without a NIC, and the Mac NAT boot defers address acquisition."""
import os
from pathlib import Path
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"


def boot(network):
    with tempfile.TemporaryDirectory(prefix="offline-home-", dir=BUILD) as tmp:
        work = Path(tmp)
        name = work.name
        sock = BUILD / (name + ".sock")
        binaries = [
            "apps/home.g.bin", "apps/gateway.g.bin", "apps/source.bin", "apps/gpu.g.bin",
            "apps/quicprovider.g.bin", "tests/wait.bin", "apps/init.bin",
        ]
        # Without a NIC, explicitly request the worker to exercise failed discovery.
        # With a NIC, let the production runner select the guest boot arguments.
        dhcp = "" if network else "dhcp=1 "
        line = (
            f"console=hvc0 share=garden driver_async_probe=virtio-pci {dhcp}"
            "home=0 gateway=1 source=2 gpu=3 quic=4 quic_client=5 first=6 -- "
            + " ".join("/garden/_build/" + p for p in binaries)
        )
        cmd = [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", line,
               "2048", "4", "share=" + str(ROOT), "disk=" + str(BUILD / "store.img"),
               "incognito=1", "gpu=1", "agent=" + str(sock)]

        if network:
            cmd.append("network=1")

        def garden(op, *args):
            return subprocess.check_output([BUILD / "garden", op, "-n", name, "-w", "15", *args],
                                           cwd=ROOT, text=True, timeout=25)

        log = work / "console"
        with log.open("wb") as console:
            vm = subprocess.Popen(cmd, cwd=ROOT, env=dict(os.environ, GARDEN_BUILD_PORT="0"),
                                  stdout=console, stderr=subprocess.STDOUT)
            try:
                deadline = time.monotonic() + 20
                while True:
                    transcript = log.read_text(errors="replace")
                    if network and "Sending DHCP requests" in transcript:
                        raise RuntimeError("Linux waited for DHCP before starting init")
                    if "home: on screen" in transcript and (
                        not network or "eth0 address and route ready" in transcript
                    ):
                        break
                    if vm.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("timed out waiting for Home or the requested NAT lease")
                    time.sleep(.05)
                garden("ping")
                # Capture through Home's compositor and GPU cell, even on a headless Mac.
                shot = work / "home.png"
                # Home is still writing its first pictures. The CLI waits half a
                # second for one, which a loaded Mac can exceed.
                for attempt in range(8):
                    try:
                        garden("shot", "-f", str(shot))
                        break
                    except subprocess.CalledProcessError:
                        if attempt == 7:
                            raise
                assert shot.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")
                garden("halt")
                assert vm.wait(timeout=15) == 0
                transcript = log.read_text(errors="replace")
                assert "is Home: the Display and the Input" in transcript
                assert "wait: waiting for an event" in transcript  # the QUIC client ran too
                if network:
                    assert transcript.index("Run /init") < transcript.index(
                        "eth0 address and route ready")
                else:
                    assert "eth0 address and route ready" not in transcript
            except Exception:
                print(log.read_text(errors="replace")[-3000:])
                raise
            finally:
                if vm.poll() is None:
                    vm.terminate()
                    vm.wait(timeout=15)
                sock.unlink(missing_ok=True)


if __name__ == "__main__":
    boot(network=False)
    print("Init, Home, a rendered frame and the QUIC client started without an address.")
    boot(network=True)
    print("The Mac NAT boot acquired its address after Linux started init.")
