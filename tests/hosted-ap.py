#!/usr/bin/env python3
"""A signed-in Home runs a test on Playbit through a real access point.

Home, init's grants, the AP client, garden-ap and the hosting service are the
real ones (tests/firecracker/service.py, with local VMs). The account is a
fixture and so is the press (tests/fixtures/home_placed.g). The second run
loses the connection to the access point right after its launch.

GARDEN_AP_FIXTURE names garden-ap's test peer (ap/guest.md)."""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("adapter", ROOT / "tools/sharing/test-ap.py")
ap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ap)
BUILD = ap.BUILD
ACCOUNTS = {"alice": 0x10, "bob": 0x20}  # as in tests/firecracker/service.py


def garden(name, verb, *args):
    return subprocess.run([BUILD / "garden", verb, "-n", name, *args], cwd=ROOT, check=True, capture_output=True,
                          text=True, timeout=120).stdout


def source(name, tree):
    """Import the tree and put it on main, as an installed Garden has it."""
    garden(name, "boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    garden(name, "src", "import", str(tree))
    session, _, base = garden(name, "src", "sessions").split()[:3]
    garden(name, "src", "merge", "upstream", base)
    garden(name, "src", "abort", session)
    garden(name, "halt")


def click(name, label):
    """Press the first place where Home drew this label, its outline."""
    end = time.monotonic() + 20
    while not (hits := re.findall(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                                  + re.escape(label) + '"', garden(name, "tree"))):
        assert time.monotonic() < end, label
        time.sleep(.1)
    x, y, w, h = map(float, hits[0])
    garden(name, "input", f"move {round(x + w / 2)} {round(y + h / 2)}", "down left", "up left")
    time.sleep(.2)


def hello(name, private, args, profile):
    click(name, "Instances")
    click(name, "Playbit Workers")
    ap.wait_log(name, b"placed: a run: ran 3 code 0", seconds=60)
    ap.wait_log(name, b"placed: a run whose connection drops: launched", seconds=40)
    (private / "disconnect").touch()
    ap.wait_log(name, b"placed: a run whose connection drops: ran 3 code 0", seconds=60)
    ap.wait_log(name, b"placed: the service lists two workers", seconds=30)
    assert (private / "disconnected").exists(), "the connection never dropped"
    if args.shot:
        garden(name, "shot", "-f", str(args.shot))
    profile("bob")
    ap.wait_log(name, b"placed: another account sees none of it", seconds=40)
    routes = [row.split()[:2] for row in (private / "routes").read_text().splitlines()]
    assert sum(actor == "alice" for actor, _ in routes) >= 2, routes


def project(name):
    """Six programs of one version: a pass, wrong output, no stated output, a
    fault, more than a log keeps and more than a result keeps."""
    click(name, "Instances")
    click(name, "Playbit Workers")
    ap.wait_log(name, b"sending: compared", seconds=300)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    parser.add_argument("--service", type=Path, default=ROOT / "tests/firecracker/service.py")
    parser.add_argument("--socket", help="a service that runs already, as on another machine, in place of --service")
    parser.add_argument("--project", action="store_true", help="run a project's tests here and on workers in place of Hello")
    parser.add_argument("--shot", type=Path, help="keep a picture of Home at the end")
    args = parser.parse_args()
    os.umask(0o077)
    name = "ha" + secrets.token_hex(2)
    kept = BUILD / "hosted-ap-bin"
    kept.mkdir(exist_ok=True)
    live, relay, done = [], None, False
    with ap.guest_nics(name), tempfile.TemporaryDirectory(prefix="ha-") as folder:
        private = Path(folder)
        (private / "objects").mkdir()
        for actor, start in ACCOUNTS.items():
            (private / (actor + ".id")).write_text(bytes(range(start, start + 16)).hex())
            (private / (actor + ".seed")).write_text(secrets.token_hex(16))
        subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"), "req", "-x509", "-newkey", "ed25519", "-nodes", "-days", "1",
                        "-subj", "/CN=garden.test", "-addext", "subjectAltName=DNS:garden.test", "-keyout",
                        private / "tls.key", "-out", private / "tls.crt"], check=True, capture_output=True)
        tree = private / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        fixture = "home_sending" if args.project else "home_placed"
        for own in {fixture, "home_hosted"}:
            shutil.copy(ROOT / f"tests/fixtures/{own}.g", tree / "tests")
        subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", kept, "--inputs", BUILD / "native", "--tree",
                        tree, f"tests.{fixture}.{'placed' if args.project else 'main'}=home.bin"], cwd=ROOT, check=True)
        host = None
        if not args.socket:
            host = subprocess.Popen([sys.executable, "-B", args.service, "--serve"], stdout=subprocess.PIPE, text=True)
        try:
            path = args.socket or next(m[1] for line in host.stdout if (m := re.search(r"socket is (\S+)", line)))
            source(name, tree)
            os.environ["GARDEN_TEST_SERVICES"] = path
            relay, port = ap.start_relay(private, args.host, "0", blob_dir=private / "objects")

            def profile(actor):
                subprocess.run(["node", "host/macos/profile.mjs", BUILD / (name + ".sock"), args.host, port, "garden.test",
                                private / "tls.crt", private / "unlock", (private / (actor + ".id")).read_text(),
                                private / (actor + ".seed"), actor + "@example.invalid"], cwd=ROOT, check=True, timeout=30)

            ap.boot_guest(live, name, "offscreen=1", "service=0", "home=0", "gateway=1", "source=2", "gpu=3", "quic=4",
                          "gardenap=5", "apsetup=1", "vault=6", "mac=" + ap.guest_mac("author"),
                          (kept / "home.bin").relative_to(ROOT), *["_build/apps/" + app + ".bin" for app in (
                              "gateway.g", "source", "gpu.g", "quicprovider.g", "gardenap.g", "vault.g")])
            ap.wait_log(name, b"DHCP: eth0 address and route ready", seconds=60)
            profile("alice")
            project(name) if args.project else hello(name, private, args, profile)
            done = True
        finally:
            log = (BUILD / (name + ".console")).read_text(errors="replace").replace("\r", "")
            print("\n".join(line for line in log.splitlines() if re.search(r"placed:|sending: |fault:|assert|refused a request", line)))
            if not done:
                print(log[-2500:])
                if args.shot and live:
                    garden(name, "shot", "-f", str(args.shot))
            if relay:
                relay.terminate()
                relay.wait(timeout=10)
            ap.halt_guests(live)
            if host:
                host.terminate()
                host.wait(60)
        for left in BUILD.glob(name + ".*"):
            left.unlink()
        print("hosted-ap: ok")


if __name__ == "__main__":
    main()
