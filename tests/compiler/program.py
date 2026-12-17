"""Compile ordinary checked G programs in an isolated compiler cell."""
import subprocess

import hello
import test
import suite

BUILD = test.BUILD


def programs(run):
    target = (BUILD / "target.bin").read_bytes()
    test.session(lambda peer: run(lambda data: test.request(peer, target, data, mode=9)))


def greeting(compile):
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
