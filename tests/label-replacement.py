#!/usr/bin/env python3
"""Exercise the G3 MCP edit/start loop on a disposable Garden instance after gmake."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def main():
    name = "g3" + uuid.uuid4().hex[:8]
    label = "edited-clicker"
    namespace = "tests." + name
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        profile = Path(tmp)
        env = dict(os.environ, GARDEN_PROFILE=tmp)
        tree = profile / "src"
        # One real app, its protocol library, an unlisted function and a C leaf.
        for path in ("prelude.g", "std/scene.g", "std/start.g", "tests/clicker.g", "c/counter.binary.g"):
            (tree / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / "src" / path, tree / path)
        clicker = tree / "tests/clicker.g"
        clicker = clicker.rename(tree / "tests" / (name + ".g"))
        sdk_binary = BUILD / "at/main/tests" / (name + ".g.bin")
        linked = False
        app = clicker.read_text().replace("4000000000 +", "400000000000 +")
        app = app.replace('for c in "none" { push t c }', 'digits t (revision ())')
        clicker.write_text(app.replace("  let ring =", '  visits = visits + 1\n  commit visits\n'
                                      '  print "edition " (revision ()) " visit " visits "\\n"\n  visits = visits + 1000\n  let ring =')
                           + "\npersist visits int\nfn revision -> int = 0\n")
        (tree / "plain.g").write_text('fn main = print "unlisted works\\n"\n')
        link = BUILD / (name + ".store.img")
        with (profile / "disk.img").open("xb") as f:
            f.truncate(512 << 20)
        link.symlink_to(profile / "disk.img")
        console = BUILD / (name + ".console")

        def cli(op, *args):
            r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                               capture_output=True, text=True, timeout=240)
            assert r.returncode == 0, (op, r.stdout, r.stderr)
            return r.stdout

        mcp = subprocess.Popen([BUILD / "garden", "mcp"], cwd=ROOT, env=env, text=True,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        serial = 0

        def call(tool, args=None, instance=True, error=False):
            nonlocal serial
            serial += 1
            args = dict(args or {})
            if instance:
                args["instance"] = name
            q = {"jsonrpc": "2.0", "id": serial, "method": "tools/call",
                 "params": {"name": "garden_" + tool, "arguments": args}}
            mcp.stdin.write(json.dumps(q) + "\n")
            mcp.stdin.flush()
            for line in mcp.stdout:
                reply = json.loads(line)
                if reply.get("id") == serial:
                    result = reply["result"]
                    assert bool(result.get("isError")) == error, (tool, args, result)
                    return result.get("structuredContent", result)
            raise RuntimeError("garden mcp closed")

        def src(operation, *args, **kw):
            return call("src", dict(operation=operation, args=list(args), **kw))

        def entry():
            apps = call("apps", {"record": namespace + ".APP"})["apps"]
            assert len(apps) == 1 and apps[0]["record"] == namespace + ".APP", apps
            return apps[0]

        def start(digest, where=label, error=False, **kw):
            return call("start", dict(hash=digest, label=where, **kw), error=error)

        def live():
            return [c for c in call("cells")["cells"] if c["name"] == label
                    and c["state"] in ("waiting", "runnable", "paused")]

        def wait_log(marker):
            until = time.monotonic() + 5
            while marker not in console.read_text(errors="replace"):
                if time.monotonic() >= until:
                    raise AssertionError(f"missing guest output {marker!r}")
                time.sleep(0.01)

        def boot():
            return cli("boot", "offscreen=1", "service=0", "compositor=0", "gateway=1", "source=2", "gpu=3",
                       "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/gpu.g.bin")

        try:
            boot()
            t = time.monotonic()
            cli("src", "import", tree)
            print("import ms", round((time.monotonic() - t) * 1000, 2), flush=True)
            assert len(call("apps", instance=False)["apps"]) > 1
            # A host SDK pathname can hold a previous revision's executable.
            # Give this test a unique namespace and its own output file.
            local = Path(cli("src", "build", namespace + ".main").strip().splitlines()[-1])
            sdk_binary.parent.mkdir(parents=True, exist_ok=True)
            os.link(local, sdk_binary)
            linked = True
            declarations = call("apps")["apps"]
            assert len(declarations) == 1 and declarations[0]["record"] == namespace + ".APP"
            assert "hash" not in declarations[0] and "built" not in declarations[0]
            first = entry()
            assert first["built"] and first["binary"] == str(sdk_binary), first
            src("open", "main", "edit")
            run = start(first["hash"], client=True)
            assert "first_frame" in run and len(live()) == 1, run
            # Unavailable code, a non-executable and an image too large for
            # its requested share all leave the old writer in place.
            old = live()[0]
            text_hash = call("push", {"binary": "docs/source.md"})["hash"]
            large = call("push", {"binary": "_build/tests/swell.bin"})["hash"]
            for candidate, options in [("ed" * 32, {}), (text_hash, {}), (large, {"ram": 2})]:
                start(candidate, error=True, **options)
                assert live()[0]["incarnation"] == old["incarnation"]
                assert {"name": "app/" + label, "hash": first["hash"]} in call("binaries")["pins"]
            assert call("collect")["deleted"] == 2
            seen = {first["hash"]}
            elapsed = []
            for revision in range(1, 101):
                t = time.monotonic()
                src("put", "edit", namespace, text=f"fn revision -> int = {revision}\n")
                src("commit", "edit", f"Revision {revision}")
                app = entry()
                assert not app["built"] and not app["binary"], app
                digest = app["hash"]
                assert digest not in seen and app["record"] == first["record"]
                seen.add(digest)
                run = start(digest, client=True)
                assert "first_frame" in run, run
                elapsed.append((time.monotonic() - t) * 1000)
                picture = call("tree")["records"]
                assert any(f'cell/{run["cell"]}/node/' in row and f'"clicked: {revision}"' in row
                           for row in picture), (revision, picture)
                current = live()
                assert len(current) == 1 and current[0]["incarnation"] == run["incarnation"], current
                assert (current[0]["index"], current[0]["incarnation"]) != (old["index"], old["incarnation"])
                old = current[0]
                wait_log(f"edition {revision} visit {revision + 1}\n")
                if revision == 1 or revision % 10 == 0:
                    print("edit", revision, "loop ms", round(elapsed[-1], 2), "start us", run["us"], flush=True)
            # Editing only the app record leaves the executable identity alone.
            src("put", "edit", namespace, text='const APP App = App { name = "Clicker", about = "Edited text", main = prog main }\n')
            src("commit", "edit", "Describe the app")
            assert entry()["hash"] == digest and "Edited text" in entry()["description"]
            call("unpin", {"name": "app/" + label})
            # An unpinned live writer still owns its label. A full pin table
            # refuses its replacement before it loses its cell or state.
            for i in range(64):
                call("pin", {"name": f"reserved-{i}", "hash": digest})
            refusal = start(digest, client=True, error=True)
            assert "label pin" in refusal["content"][0]["text"]
            assert live()[0]["incarnation"] == old["incarnation"]
            for i in range(64):
                call("unpin", {"name": f"reserved-{i}"})
            hit = start(namespace + ".main", client=True)
            assert len(live()) == 1 and "first_frame" in hit
            wait_log("edition 100 visit 102\n")
            print("hit start us", hit["us"], "loop ms median/range", statistics.median(elapsed),
                  min(elapsed), max(elapsed), flush=True)
            call("stop", {"cell": hit["cell"], "incarnation": hit["incarnation"]})
            start("plain.main", "plain")
            wait_log("unlisted works\n")
            byte = call("push", {"binary": "_build/tests/counter.bin"})["hash"]
            start("c.counter", "counter")
            wait_log("counter: 1 at generation")
            assert "exited with 0" in cli("start", "-w", "5", "c.counter", "counter")
            warm = cli("start", "-w", "5", byte, "counter")
            assert "exited with 0" in warm and "counter: 3 at generation" in console.read_text(errors="replace"), warm
            print("warm byte start", warm.splitlines()[0], flush=True)
            collected = call("collect")
            assert collected["deleted"] == 100, collected
            listing = call("binaries")
            roots = {p["name"]: p["hash"] for p in listing["pins"]}
            assert roots == {"app/" + label: digest, "app/plain": src("hash", "main", "plain.main")["output"].split()[1],
                             "app/counter": byte}, roots
            assert {b["hash"] for b in listing["binaries"]} == set(roots.values()), listing
            print("collection", collected, "remaining", len(roots), flush=True)
            cli("halt")
            boot()
            assert {p["name"]: p["hash"] for p in call("binaries")["pins"]} == roots
            print("pins after reboot", roots, flush=True)

            # A full compositor must finish draining a retired tile and still
            # accept its successor. Each successful start drew this incarnation.
            for i in range(7):
                assert "first_frame" in start(digest, f"tile-{i}", client=True)
            for i in range(7):
                assert "first_frame" in start(digest, f"tile-{i}", client=True)
            assert "every tile has a client" not in console.read_text(errors="replace")
            print("replaced all seven occupied tiles", flush=True)

            waiting = call("push", {"binary": "_build/tests/wait.bin"})["hash"]

            def start_from_client(options):
                request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": {"name": "garden_start", "arguments":
                                      {"instance": name, **options}}}
                process = subprocess.run([BUILD / "garden", "mcp"], cwd=ROOT, env=env,
                                         input=json.dumps(request) + "\n", text=True,
                                         capture_output=True, timeout=30, check=True)
                reply = next(r for line in process.stdout.splitlines()
                             if (r := json.loads(line)).get("id") == 1)
                result = reply["result"]
                assert not result.get("isError"), result
                return result["structuredContent"]

            same = {"hash": waiting, "label": "same"}
            with ThreadPoolExecutor(3) as pool:
                targets = {(r["cell"], r["incarnation"]) for r in pool.map(start_from_client, [same] * 3)}
            assert len(targets) == 3, targets
            current = next(c for c in call("cells")["cells"] if c["name"] == "same" and c["state"] in ("runnable", "waiting"))
            winner = (current["index"], current["incarnation"])
            assert winner in targets, (winner, targets)
            for cell, incarnation in targets - {winner}:
                call("stop", {"cell": cell, "incarnation": incarnation}, error=True)
            stopped = call("stop", {"cell": winner[0]})
            assert stopped == {"cell": winner[0], "incarnation": winner[1],
                               "accepted": True, "observedGone": True}, stopped
            print("three concurrent starts returned distinct guarded targets", flush=True)

            tile = next(c for c in call("cells")["cells"] if c["name"] == "tile-0")
            call("stop", {"cell": tile["index"], "incarnation": tile["incarnation"]})

            # A silent client's exit can arrive during TREE, before the caller
            # begins waiting for EXITED. Another caller reuses the label.
            with ThreadPoolExecutor(1) as pool:
                original = pool.submit(start_from_client, {"label": "waited", "hash": waiting,
                                                           "client": True, "wait": 5})
                deadline = time.monotonic() + 5
                while not any(c["name"] == "waited" and c["state"] in ("runnable", "waiting")
                              for c in call("cells")["cells"]):
                    assert time.monotonic() < deadline
                successor = start("plain.main", "waited", wait=5)
                old = original.result()
            assert old["how"] == "stopped" and successor["code"] == 0, (old, successor)
            assert (old["cell"], old["incarnation"]) != (successor["cell"], successor["incarnation"])
            quiet = start("plain.main", "quiet", client=True, wait=5)
            assert quiet["code"] == 0 and "first_frame" not in quiet, quiet
            print("wait reported both the replaced silent client and the immediate exit", flush=True)

            # Only the waiting launcher can report how the child ended.
            with ThreadPoolExecutor(1) as pool:
                owner = pool.submit(start_from_client, dict(same, wait=5))
                deadline = time.monotonic() + 5
                while True:
                    child = next((c for c in call("cells")["cells"] if c["name"] == "same"
                                  and c["state"] in ("runnable", "waiting")), None)
                    if child:
                        break
                    assert time.monotonic() < deadline
                message = cli("stop", str(child["index"]))
                end = owner.result()
            assert (end["cell"], end["incarnation"]) == (child["index"], child["incarnation"]), end
            assert end["how"] == "stopped" and end["code"] == -1, end
            assert f'stop accepted for cell {end["cell"]}, incarnation {end["incarnation"]}' in message, message
            assert "is gone" in message and "stopped" not in message, message
            print("CLI saw disappearance and the waiting MCP client received its result", flush=True)

            # A moved ref can redirect the very same record to a different function.
            src("put", "edit", namespace, text="""
fn alternate launch std.start.Grants = { drop launch; exit 0 }
const APP App = App { main = prog alternate }
const ALSO App = App { main = prog alternate }
const EMPTY App = App { name = "Unfinished" }
""")
            src("commit", "edit", "Choose another program")
            assert len(call("apps")["apps"]) == 3
            assert namespace + ".EMPTY" in cli("src", "apps", "main")
            other = entry()
            assert other["source"] == namespace + ".alternate" and other["hash"] != digest
            assert cli("src", "apps", "main", namespace + ".ALSO").split()[1] == other["hash"]
            bad = call("apps", {"record": namespace + ".EMPTY"}, error=True)
            assert namespace + ".EMPTY" in bad["content"][0]["text"]
            assert start(other["hash"], "alternate", client=True, wait=5)["code"] == 0
            src("put", "edit", namespace, text="fn alternate launch std.start.Grants = { drop launch; exit true }")
            broken = src("apps", "edit", namespace + ".APP")
            assert broken["status"] == 1 and "output" not in broken and "E008" in broken["diagnostics"], broken
            print("selected and started a shared non-main target and diagnosed broken records", flush=True)
        finally:
            mcp.stdin.close()
            mcp.wait(timeout=15)
            subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                           capture_output=True, timeout=30)
            link.unlink(missing_ok=True)
            if linked:
                sdk_binary.unlink()


if __name__ == "__main__":
    main()
