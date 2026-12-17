"""QEMU virt only. Each run requires an unused directory of test inputs."""

import os
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path as P

from prepare import M, restage
from vm import clone, disk, expect, records, vm, volume


def update(tag, name, old, new, size=3 * M):
    at = M if new[0] == "A" else 511 * M + size
    vol = volume(name, at / M, new + ".efi", size / M)
    clone(tag + ".raw", name + ".before")
    clone(tag + ".fd", name + ".nv")
    t = expect(name, tag, old, action="r")
    assert "COPIED AND VERIFIED" in t
    with open(tag + ".raw", "rb") as f, open(name + ".before", "rb") as g:
        for _ in range(at // M):
            assert f.read(M) == g.read(M)
        assert f.read(at % M) == g.read(at % M)
        assert f.read(size) == vol
        g.seek(size, 1)
        while data := f.read(M):
            assert data == g.read(M)
        assert not g.read(1)
    # Check address, content and flush order, even when a phase is split.
    phases = [(at, bytes(4096)), (at + 4096, vol[4096:]), (at, vol[:4096])]
    phase = written = 0
    for off, data in records(name):
        start, expected = phases[phase]
        if not data:
            assert written == len(expected)
            written = 0
            phase += 1
        else:
            assert (
                off == start + written
                and data == expected[written : written + len(data)]
            )
            written += len(data)
    assert phase == 3
    print(name, size + 4096, "bytes, three flushes, other bytes unchanged")


def round_trip():
    disk("round")
    expect("install", "round", "A", action="i")
    expect("start", "round", "A", 2)
    update("round", "putb", "A", "B2")
    expect("tryb", "round", "A", action="b")
    expect("trialb", "round", "B2", 3)
    expect("returna", "round", "A", 4)
    expect("retryb", "round", "A", action="b")
    expect("confirmb", "round", "B2", action="c")
    expect("defaultb", "round", "B2", 5)
    update("round", "puta", "B2", "A2")
    expect("trya", "round", "B2", action="a")
    expect("triala", "round", "A2", 6)
    expect("returnb", "round", "B2", 7)
    expect("retrya", "round", "B2", action="a")
    expect("confirma", "round", "A2", action="c")
    expect("defaulta", "round", "A2", 8)


def interrupted(case):
    # Synthesize stopped images at three cut points and after publication.
    name, phase, blank = case
    tag = name + str(phase) + ("empty" if blank else "keep")
    clone(name + ".before", tag + ".raw")
    if not blank:
        clone(name + ".nv", tag + ".fd")
    start = M if name == "puta" else 514 * M
    vol = P(name + ".fat").read_bytes()
    with open(tag + ".raw", "r+b") as f:
        f.seek(start)
        if phase == 3:
            f.write(vol)
        else:
            f.write(bytes(4096))
            if phase == 1:
                f.write(vol[4096 : len(vol) // 2])
            if phase == 2:
                f.write(vol[4096:])
        f.flush()
        os.fsync(f.fileno())
    if name == "puta":
        # Fresh variables after publication can run unarmed A2.
        expect(tag, tag, "A2" if phase == 3 else "B2", 6)
    else:
        expect(tag, tag, "A", 3)


def compact():
    n = 2112 * 1024
    disk("short", left="tinyA.efi", right="tinyB.efi", mb=n / M)
    expect("setupshort", "short", "A", action="i")
    expect("shorta", "short", "A", 2)
    update("short", "shortput", "A", "tinyB2", n)
    expect("shortarm", "short", "A", action="b")
    expect("shortb", "short", "B2", 3)
    expect("shortback", "short", "A", 4)
    disk("trust", "trust.efi", "tinyB.efi", mb=n / M, store="blank.img")
    expect("trusted", "trust", "A", action="x")


def outside():
    with open("other.raw", "rb") as f:
        prefix = f.read(4 * M)
        f.seek(514 * M)
        return sha256(prefix + f.read()).hexdigest()


def roots():
    disk("other")
    expect("setup", "other", "A", action="i")
    expect("arm", "other", "A", action="b")
    h = outside()
    expect("otherb", "other", "B", 2)
    third = restage()
    with open("selections", "a") as f:
        print(third, file=f)
    expect("othera", "other", "A", 3)
    expect("otherarm", "other", "A", action="b")
    expect("otherc", "other", "B", 4, revision="C")
    expect("otherback", "other", "A", 5)
    assert outside() == h
    print("unchanged", h)

    for tag, store in [("absent", "only-a.img"), ("missing", "blank.img")]:
        disk(tag, store=store)
        expect(tag + "init", tag, "A", action="i")
        expect(tag + "arm", tag, "A", action="b")
    expect("stale", "absent", "B", 2, revision="A")
    expect("abback", "absent", "A", 3)
    t = vm("unprepared", "missing", "g")
    assert (
        "PROBE B\n" in t and "bootstrap: G root ready" not in t and "no root now" in t
    )


def mixed():
    for tag in ("blind", "gated"):
        disk(tag, "A.efi", "B2.efi", store="blank.img")
        with open(tag + ".raw", "r+b") as f:
            f.seek(M)
            if tag == "blind":
                a = volume("fresh", 1, "A2.efi")
                f.write(a[: len(a) // 2])
            else:
                f.write(bytes(4096))
            f.flush()
            os.fsync(f.fileno())
    t = vm("blind", "blind", expect_timeout=True)
    uart = P("blind.uart").read_text(errors="replace")
    assert "PROBE " not in t
    outcomes = ["UEFI Interactive Shell", "Synchronous Exception"]
    observed = [s for s in outcomes if s in uart]
    assert observed, uart[-500:]
    print("Mixed file", observed)
    expect("gated", "gated", "B2", action="x")


if __name__ == "__main__":
    from shared import compare

    with open("blank.img", "xb") as f:
        f.truncate(510 * M)
    # Independent disks. Each sequence uses only its own copies of variable flash.
    with ThreadPoolExecutor(4) as pool:
        others = [pool.submit(fn) for fn in (compact, roots, mixed, compare)]
        round_trip()
        cases = [
            (name, phase, blank)
            for name in ("putb", "puta")
            for phase in range(4)
            for blank in (False, True)
            if blank or phase != 3
        ]
        list(pool.map(interrupted, cases))
        for result in others:
            result.result()
    print("All checks passed")
