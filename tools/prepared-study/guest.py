"""Run one prepared selection scenario inside the copied foundation export."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

if sys.argv[1:] not in (["small"], ["desktop"]):
    raise SystemExit("Expected small or desktop")
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "foundation-study"))
from exercise import (activate, b, base58, blob_id, cold, console, disk, env, exercise,
                      garden, hex64, image, images, manage, records, save, sha, tree, work)


def observe(label, digest, code):
    start = time.monotonic()
    offset = console.stat().st_size
    out = garden("stage", digest, timeout=600)
    elapsed = time.monotonic() - start
    assert digest in out, out
    text = console.read_bytes()[offset:].decode(errors="replace")
    (work / (label + ".stage")).write_text(text)
    print(label, f"{elapsed:.3f}s", digest, code, text.count("prepared row "))
    assert "prepared row " + code in text
    return out


def small(tag, edition):
    source = sha(b / "apps/source.bin")
    font = base58(blob_id(Path("src/std/text/inter.ttf").read_bytes()))
    (tree / "system.g").write_text(f'const SERVICE str = "{source}"\nconst FONT str = blob "{font}"\n' + """
fn main ready wchan int = {
  let service = encode (binary SERVICE)
  assert service.len == 32 && FONT.len == 78776
  let a, b = channel int
  let c, d = channel int
  let _ = try spawn prog child.main a
  let _ = try spawn prog sibling.main c
  assert try recv b == 7
  assert try recv d == 8
  try send ready 1
}
""")
    (tree / "child.g").write_text("""fn main report wchan int = {
  let a, b = channel int
  let _ = try spawn prog worker.main a
  try send report (try recv b)
}
""")
    (tree / "sibling.g").write_text("fn main report wchan int = { try send report 8 }\n")
    (tree / "worker.g").write_text(Path("tests/fixtures/g4/child.g").read_text().replace("first", edition))
    garden("src", "import", tree)
    digest, code = re.findall(hex64, garden("src", "hash", "main", "system.main"))
    out = observe(tag + edition, digest, code)
    binary = re.search("G root code and binary: " + code + " (" + hex64 + ")", out)[1]
    binding = re.search("build (" + hex64 + ")", out)[1]
    records[tag, edition] = digest, code, binary, binding
    print("selection", tag, edition, binary, binding)


def churn(labels):
    needed = set()
    for label in labels:
        needed.update(re.findall("prepared row (" + hex64 + ")", (work / (label + ".stage")).read_text()))
    offset = console.stat().st_size
    print(garden("collect").strip())
    text = console.read_bytes()[offset:].decode(errors="replace")
    (work / "collect.gc").write_text(text)
    for op in ("changed", "evicted"):
        seen = set(re.findall("prepared " + op + " (" + hex64 + ")", text))
        print(op, len(seen), "required", len(needed), "missing", needed - seen)
        assert needed and needed <= seen
    garden("halt")


def desktop():
    image("C")
    manage()
    src = work / "desktop"
    shutil.copytree("src", src, ignore=shutil.ignore_patterns(".base"))
    worker = src / "sys/gpu.g"
    for edition in ("one", "two"):
        if edition == "two":
            worker.write_text(worker.read_text().replace("  var firstmsg = try recv boots", '  write "relay v2\\n"\n  var firstmsg = try recv boots'))
        garden("src", "import", src)
        digest, code = re.findall(hex64, garden("src", "hash", "main", "sys.garden.main"))
        observe(edition, digest, code)
        if edition == "one":
            original = digest
            garden("activate", digest)
            deadline = time.monotonic() + 60
            while "init: G root ready, current copied to good" not in console.read_text(errors="replace"):
                assert time.monotonic() < deadline, console.read_text(errors="replace")[-1600:]
                time.sleep(.1)
            assert "study running " + images["C"][1] in console.read_text()
            garden("halt")
            manage()
        else:
            assert original != digest
    churn(["one", "two"])
    for label, h in (("one", original), ("two", digest)):
        # A timeout stops a persistent desktop. Give each its own copy.
        copy = work / label
        copy.mkdir()
        subprocess.run(["cp", "-c", disk, copy / "disk"], check=True)
        result = subprocess.run([b / "vzrun", b / "linux/Image", images["C"][0],
            "console=hvc0 driver_async_probe=virtio-pci system=" + h, "1024", "1",
            "disk=" + str(copy / "disk"), "gpu=1", "agent=" + str(copy / "a.sock"),
            "vault=" + str(copy / "v.sock"), "peer=" + str(copy / "p.sock"), "timeout=15"],
            env=dict(env, GARDEN_BUILD_PORT="0"), text=True, capture_output=True, timeout=45)
        log = result.stdout + result.stderr
        save("C-cold-" + label, log)
        assert "cc-service:" not in log and "init: G root ready" in log, log[-2000:]
        assert re.findall("study running (" + hex64 + ")", log) == [images["C"][1]]
        assert "study root " + h in log and "home: on screen" in log
        assert ("relay v2" in log) == (label == "two")


def execute():
    source = b / "apps/source.bin"
    (work / "native").write_text(sha(source) + " " + str(source.stat().st_size))
    if sys.argv[1] == "desktop":
        desktop()
        return
    image("B")
    for edition in ("first", "second"):
        manage()
        small("B", edition)
        activate("B", edition)
    p = Path("bedrock/boot.c")
    text = p.read_text()
    assert "study foundation B" in text
    p.write_text(text.replace("study foundation B", "study foundation C"))
    with (work / "build-C.log").open("w") as f:
        subprocess.run(["gmake", "-j8", "build"], stdout=f, stderr=subprocess.STDOUT, check=True)
    image("C")
    assert images["B"][1] != images["C"][1] and images["B"][2] == images["C"][2]
    manage()
    small("C", "first")
    assert records["C", "first"][:3] == records["B", "first"][:3]
    activate("C", "first")
    manage()
    small("C", "discard")
    small("C", "second")
    for edition in ("first", "second"):
        left, right = records["B", edition], records["C", edition]
        assert left[:3] == right[:3] and left[3] != right[3]
    churn(["Bfirst", "Bsecond", "Cfirst", "Csecond"])
    cold("B", "second")
    cold("C", "first")
    cold("B", "first", "system=previous")
    cold("C", "first")
    cold("B", "second", "system=previous")


exercise(execute)
