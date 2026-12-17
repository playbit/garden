"""Boot offline desktop samples. Run from the repository root after study.mk."""
from hashlib import sha256
from pathlib import Path
import os
import subprocess as sp
import sys
import time
import uuid

B = Path("_build")
P = B / "pages"
roles = "compositor gateway source home gpu clipboard fs vault replicator quic gardenap".split()
files = {r: "apps/" + {"source": "source", "quic": "quicprovider.g"}.get(r, r + ".g") for r in roles}
files.update(init="apps/init", sketch="programs/sketch.g", atlas="tests/color_atlas.g",
             demo="tests/ui_demo.g", gallery="programs/sys/ui_gallery.g",
             green="pages/green", square="pages/square")
clients = dict(draw=["sketch", "sketch"], mixed=["sketch", "atlas", "demo", "gallery"],
               edit=["sketch", "green", "square"], retire=["sketch", "sketch"])


def binary(name):
    return B / (files[name] + ".bin")


def boot(mode, sample):
    case = mode.removeprefix("tables-")

    def image(k):
        if case != mode:
            return P / (k + "-tables.bin")
        return binary(k)

    name = "p" + uuid.uuid4().hex[:8]
    socket = (B / name).absolute()
    line = ["console=hvc0", "share=garden", "driver_async_probe=virtio-pci", "first=11"]
    line += [f"{role}={i}" for i, role in enumerate(roles)]
    line += ["--"] + ["/garden/" + str(image(r)) for r in roles + ["init"]]
    args = [B / "vzrun", B / "linux/Image", P / "image.cpio", " ".join(line), "2048", "4",
            "share=" + os.getcwd(), "disk=_build/store.img", "incognito=1", "gpu=1", "network=1",
            f"peer={socket}.peer.sock", f"vault={socket}.vault", f"agent={socket}.sock", "timeout=60"]

    def cli(op, *args):
        return sp.check_output([B / "garden", op, "-n", name, *args], text=True, timeout=25)

    path = P / f"{mode}-{sample}.log"
    print(path, flush=True)
    with path.open("w") as out, path.with_suffix(".runner").open("w") as err:
        vm = sp.Popen(args, stdout=out, stderr=err)
        try:
            for _ in range(150):
                if vm.poll() is not None:
                    raise RuntimeError(path.read_text()[-1200:])
                if Path(f"{socket}.sock").exists():
                    break
                time.sleep(.1)
            else:
                raise TimeoutError(path)
            cli("cells")
            for i, app in enumerate(clients[case]):
                if app not in clients[case][:i]:
                    cli("push", image(app))
                digest = sha256(image(app).read_bytes()).hexdigest()
                response = cli("start", digest, "study" + str(i), "client")
                print(response.strip(), flush=True)
                assert "no frame" not in response
            time.sleep(1)
            if mode == "retire":
                slot = next(s.split()[1].rstrip(":") for s in cli("cells").splitlines() if "study1" in s)
                cli("stop", "-w", "5", slot)
                time.sleep(.3)
            path.with_suffix(".cells").write_text(cli("cells"))
            path.with_suffix(".tree").write_text(cli("tree"))
            cli("halt")
            assert vm.wait(15) == 0
            assert "bedrock: halt" in path.read_text()
        finally:
            if vm.poll() is None:
                vm.terminate()
                vm.wait(10)
            for suffix in (".sock", ".peer.sock", ".vault"):
                endpoint = Path(str(socket) + suffix)
                if endpoint.is_socket():
                    endpoint.unlink()


if __name__ == "__main__":
    for mode in sys.argv[1:] or [*clients, "tables-mixed", "tables-edit"]:
        for sample in range(3):
            boot(mode, sample)
