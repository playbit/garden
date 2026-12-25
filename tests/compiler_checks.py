"""Checks shared by tests of the installed development compiler."""


def no_compiler(log):
    return "cc-service:" not in log and "native:" not in log


def app_jobs(log):
    assert "cc-service: build " not in log and "native: runtime" not in log, log[-2000:]
    return log.count("native: build ")


def check_program(native, control):
    # The two compilers emit different instructions. Compare the target,
    # embedded runtime, blob slots and complete sys_program (cell/sys.h).
    assert native[20:56] == control[20:56]
    assert control[-140:-132] == b"GRNPRG4\0"
    assert (native[-156:-148] == b"GRNAS02\0") == (control[-156:-148] == b"GRNAS02\0")
    size = 140
    if control[-156:-148] == b"GRNAS02\0":
        size += 16 + 32 * int.from_bytes(control[-148:-144], "little")
    assert native[-size:] == control[-size:]
