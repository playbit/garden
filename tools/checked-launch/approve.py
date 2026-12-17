"""Model one owner's out-of-band approval, solely for our known local test build."""

import hashlib
import re
from pathlib import Path

domain = b"garden-study-aarch64-default-leaf-v1"
donor = Path("../evidence/p1")


def result(text, binary):
    # Only use the instrumented donor of this run. Logs from a third party
    # cannot authenticate its build. A verifier for that is outside this study.
    builds = re.findall(r"TRACE build T=(\w+) A=(\w+) platform=(\w+) bytes=(\d+) edges=(\d+)", text)
    [(toolchain, boot, platform, size, edges)] = builds
    if edges != "0" or "TRACE edge " in text or platform != "0" * 64:
        raise ValueError("requires a complete dependency or foundation selection")
    [(h, d, p, b)] = re.findall(r"TRACE result H=(\w+) D=(\w+) P=(\w+) B=(\w+)", text)
    if int(size) != len(binary) or hashlib.sha256(binary).hexdigest() != b:
        raise ValueError("wrong bytes")
    # cell/sys.h, struct sys_program. Runtime requirements are part of B.
    if binary[-140:-68] != b"GRNPRG4\0" + bytes.fromhex(p + boot):
        raise ValueError("wrong program or argument")
    fields = [bytes.fromhex(x) for x in (h, d, p, boot, toolchain, b)]
    if any(len(x) != 32 for x in fields):
        raise ValueError("malformed evidence")
    return fields


def identity(fields):
    return hashlib.sha256(domain + b"".join(fields)).digest()


def constant(name, digest):
    values = ", ".join(f"0x{x:02x}" for x in digest)
    return f"static const uint8_t {name}[32] = {{ {values} }};\n"


try:
    result((donor / "cold.log").read_text(), (donor / "opener.bin").read_bytes())
except ValueError as error:
    if not str(error).startswith("requires a complete"):
        raise
    print("Sketch refused without worker result")
else:
    raise AssertionError("accepted a non-leaf")

[probe] = donor.glob("Original*.log")
fields = result(probe.read_text(), (donor / "leaf.bin").read_bytes())
approved = identity(fields)
print("approved", approved.hex(), "B", fields[-1].hex())
print("runtime", (donor / "leaf.bin").read_bytes()[24:56].hex())
# Separate trusted fixture decision and untrusted byte locator. In the
# experiment there is only one requested result on the receiving instance.
Path("_build/prep/decision.h").write_text(
    "static const int exact_only = 1;\n" + constant("approved", approved) + constant("offered", fields[-1])
)
