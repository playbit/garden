"""Review concurrent versions of display.g with the real Source merge."""
from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path


def merge(base: bytes, left: bytes, right: bytes) -> bytes | None:
    with tempfile.TemporaryDirectory() as tmp:
        def graph(*args, body=None):
            return subprocess.run(
                ["_build/lang", "graph", Path(tmp) / "store", *args],
                input=body, stdout=subprocess.PIPE, check=True,
            ).stdout

        def save(ref, session, data):
            graph("open", ref, session)
            graph("replace-all", session, "display", body=data)
            graph("commit", session, session)

        save("main", "base", base)
        graph("merge", "other", "main")
        save("main", "ours", left)
        save("other", "theirs", right)
        try:
            graph("merge", "main", "other", "review")
        except subprocess.CalledProcessError as error:
            if error.returncode == 3 and graph("conflicts", "review").strip():
                return None
            raise
        out = Path(tmp) / "merged"
        graph("export", "main", out)
        return (out / "display.g").read_bytes()


if __name__ == "__main__":
    from inputs import cases
    from pack import body, check, splice

    for name, files, steps in cases():
        if name not in ("hot-64-256", "sparse-64-256", "sparse-64-4096"):
            continue
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "store"

            def graph(*args, data=None):
                subprocess.run(["_build/lang", "graph", path, *args], input=data,
                               stdout=subprocess.DEVNULL, check=True)

            graph("open", "main", "draft")
            parts = files[1]
            for step in [None, *steps]:
                if step:
                    parts = splice(parts, step[1])
                graph("replace-all", "draft", "trial", data=body(parts))
                graph("commit", "draft", "edit")
                if step is None:
                    initial = path.stat().st_blocks * 512
            graph("export", "main", Path(tmp) / "out")
            # Source renders these inline comments above the declaration.
            exported = (Path(tmp) / "out/trial.g").read_bytes()
            expected = []
            for part in parts:
                decl, comment = part.split(b" -- ")
                expected.append(b"-- " + comment + decl + b"\n")
            check(exported == b"\n".join(expected))
            print(name, initial, path.stat().st_blocks * 512, path.stat().st_size, flush=True)
