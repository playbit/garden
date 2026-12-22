"""Run the web target under VZ with the browser test's Bedrock and grants."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import catalog
import models
import source


def prepare():
    subprocess.run([*source.MAKE, "-j8", "TARGET=web", "build", "_build/web/native/offer.bin",
                    "_build/web/app.env"], check=True)
    source.browser()


def run(directory, rows):
    web = source.BUILD / "web"
    # The CLI derives the share from Garden.app. Give it a private copy
    # with the web image, matching init, Source and companion cells. Keep
    # every candidate byte intact, including the runtime's ISA descriptor.
    with tempfile.TemporaryDirectory(dir=source.BUILD) as tmp:
        root = Path(tmp)
        build = root / "_build"
        dest = build / directory.parent.relative_to("_build")
        dest.mkdir(parents=True)
        shutil.copytree("tests", root / "tests", symlinks=True)
        shutil.copytree("lang/test", root / "lang/test", symlinks=True)
        shutil.copytree("src", root / "src", ignore=shutil.ignore_patterns(".base"))
        (root / "tools").mkdir()
        shutil.copy2("tools/selection.py", root / "tools")
        shutil.copy2("run.sh", root)
        shutil.copytree(source.BUILD / "Garden.app", build / "Garden.app", symlinks=True)
        for name in ("linux/Image", "vzrun", "garden"):
            (build / name).parent.mkdir(exist_ok=True)
            shutil.copy2(source.BUILD / name, build / name, follow_symlinks=False)
        with (build / "store.img").open("wb") as disk:
            disk.truncate((source.BUILD / "store.img").stat().st_size)
        shutil.copyfile(source.WEB / "browser.cpio", build / "initramfs.cpio")
        source.sign(build)
        shutil.copyfile(web / "programs.mk.list", build / "programs.mk.list")
        for sub in ("apps", "tests", "programs"):
            for path in (web / sub).rglob("*.bin"):
                to = build / path.relative_to(web)
                to.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, to)
        for name, binary in (("init", "init"), ("source", "frozen"), ("gateway.g", "gateway")):
            shutil.copyfile(source.WEB / (binary + ".bin"), build / "apps" / (name + ".bin"))
        if catalog.CASES <= rows.keys():
            for name in ("native/export", "storeverify"):
                shutil.copy2(source.BUILD / name, build / name)
            shutil.copyfile(web / "native/offer.bin", build / "native/offer.bin")
            subprocess.run([sys.executable, "tests/installed-blobs/build.py", "--record", web / "app.env",
                            root / catalog.ORIGIN, catalog.ORIGIN.parent / "Noto-COLRv1.ttf"], check=True)
        if any(name.startswith("model.") for name in rows):
            with tempfile.TemporaryDirectory(dir=build) as model:
                models.prepare(Path(model), dest, source.WEB / "browser.list")
        for name, row in rows.items():
            if row["status"] == "linked":
                (dest / (name + ".bin")).hardlink_to(directory / (name + ".bin"))
        report = dest / "results.json"
        report.write_text(json.dumps(rows))
        subprocess.run([sys.executable, "-Bu", "tests/compiler/web_corpus.py"], cwd=root, check=True)
        return json.loads(report.read_text())


if __name__ == "__main__":
    import corpus
    report = corpus.DIR / "results.json"
    rows = json.loads(report.read_text())
    corpus.exercise(rows)
    report.write_text(json.dumps(rows))
