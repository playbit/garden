"""Cross the C, checked-stream and source-built launchers with all three Source compilers on fresh stores."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import entry
import linker
import source
import test

sys.path.insert(0, str(source.ROOT / "tests"))
import prepare


def launcher(runtime, build, toolchain):
    # Build once before importing any of the unfamiliar editors.
    with tempfile.TemporaryDirectory(dir=source.BUILD) as name:
        profile = Path(name)
        tree = profile / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base"))
        with runtime["instance"](profile, build) as (_, console, garden):
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            garden("src", "import", tree)
            result = garden("src", "build", "tests.prepare.main")
            image = Path(result.splitlines()[-1]).read_bytes()
            control = prepare.LAUNCHER.read_bytes()
            assert image != control and image[-140:-132] == b"GRNPRG4\0"
            assert image[-140:] == control[-140:]
            job = f"native: build {image[-132:-100].hex()} {toolchain.hex()}"
            assert job.encode() in console.read_bytes()
            path = build / "launcher.bin"
            path.write_bytes(image)
            return path.relative_to(source.ROOT)


def typed():
    # programs.c supplies the same six prepared handles to each receiver.
    sys.path.insert(0, str(source.ROOT / "tests/start"))
    import programs
    sys.path.pop(0)

    with tempfile.TemporaryDirectory() as scratch:
        directory = Path(scratch)
        tree = programs.prepare(directory)
        profile = entry.inputs(test.BUILD)
        images = {}

        def compile_all(peer):
            for name in ("typed", "editor", "quiet", "data", "model"):
                request = entry.application(tree, name + ".main", profile)
                image = test.exchange(peer, request, linker.PROGRAM_MAX)
                control = (directory / (name + ".bin")).read_bytes()
                assert image[-140:] == control[-140:], name
                images[name] = {"C": control, "source": image}

        test.session(compile_all, parent="_build/tests/compiler/scan.g.bin", batch=True)
        for caller, workers in (("C", "C"), ("C", "source"), ("source", "C"), ("source", "source")):
            print("typed starts", caller, "to", workers, flush=True)
            for name, versions in images.items():
                (directory / (name + ".bin")).write_bytes(versions[caller if name == "typed" else workers])
            programs.run(directory, directory / f"{caller}-{workers}.img")


def main():
    subprocess.run([*source.MAKE, test.BUILD / "snapshot"], check=True)
    with source.fixture(target="guest-frozen") as (runtime, build):
        typed()
        toolchain = source.image(build, source.MAC, "normal")
        native = launcher(runtime, build, toolchain)
        direct = (build / "direct.bin").relative_to(source.ROOT)
        request = entry.application(Path("src"), "tests.prepare.main", entry.inputs(test.BUILD))
        test.session(lambda peer: direct.write_bytes(test.exchange(peer, request, linker.PROGRAM_MAX)),
                     parent="_build/tests/compiler/scan.g.bin")
        assert direct.read_bytes()[-140:] == native.read_bytes()[-140:]
        for editor in ("native", "C", "source"):
            if editor == "C":
                source.image(build, source.MAC, "llvm")
            guest = source.BUILD if editor == "source" else build
            for caller, path in (("C", prepare.LAUNCHER), ("native", native), ("source", direct)):
                print("prepare launcher", caller, "editor and worker", editor, flush=True)
                prepare.exercise(path, source_build=guest, native=(editor != "C"))


if __name__ == "__main__":
    main()
