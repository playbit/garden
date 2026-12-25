"""Checks shared by Mac packaging and tests of the installed compiler."""


def no_compiler(log):
    return "cc-service:" not in log and "native:" not in log


def app_jobs(log):
    assert "cc-service: build " not in log and "native: runtime" not in log, log[-2000:]
    return log.count("native: build ")


def check_program(native, control):
    # The two compilers emit different instructions. Compare the target,
    # embedded runtime, blob slots and complete sys_program (cell/sys.h).
    size = 140
    if min(len(native), len(control)) < 56 + size or control[-140:-132] != b"GRNPRG4\0":
        raise ValueError("missing program trailer")
    if native[20:56] != control[20:56]:
        raise ValueError("different target or runtime")
    if control[-156:-148] == b"GRNAS02\0":
        size += 16 + 32 * int.from_bytes(control[-148:-144], "little")
    elif native[-156:-148] == b"GRNAS02\0":
        raise ValueError("unexpected asset slots")
    if min(len(native), len(control)) < 56 + size or native[-size:] != control[-size:]:
        raise ValueError("different asset slots or program trailer")


if __name__ == "__main__":
    from pathlib import Path
    import sys

    native, control = sys.argv[1:]
    check_program(Path(native).read_bytes(), Path(control).read_bytes())
