"""Compile ordinary checked G programs in an isolated compiler cell."""
import struct
import subprocess

import hello
import test
import suite

BUILD = test.BUILD


def programs(run):
    target = (BUILD / "target.bin").read_bytes()
    test.session(lambda peer: run(lambda data, error=None: test.request(peer, target, data, mode=9, error=error)))


def layouts(compile):
    path = BUILD / "layouts.in"
    subprocess.run([BUILD / "export", "--program", "tests/compiler/layouts.g", path], check=True)
    data = path.read_bytes()
    # Outer contains a forward reference to Inner. Corrupt one checked
    # size, alignment, field offset or type at a time, then retry unchanged.
    assert struct.unpack_from("<BBHIq", data, 8) == (51, 16, 1, 1, 24)
    for i, offset, value in ((0, 8, 23), (1, 2, 8), (2, 8, 1), (2, 1, 16), (2, 1, 255)):
        bad = bytearray(data)
        bad[8 + 16 * i + offset] = value
        compile(bad, "invalid layout")
    assert compile(data) == compile(data)


def greeting(compile):
    layouts(compile)
    path = BUILD / "hello.in"
    subprocess.run([BUILD / "export", "--program", "src", "tests.hello.main", path], check=True)
    data = path.read_bytes()
    obj = compile(data)
    assert obj == compile(data)
    (BUILD / "hello.o").write_bytes(obj)
    print("G Hello", len(data), "checked bytes", len(obj), "object bytes")


if __name__ == "__main__":
    subprocess.run(["gmake", BUILD / "export", BUILD / "target.bin"], check=True)
    programs(greeting)
    hello.main()
    programs(suite.run)
