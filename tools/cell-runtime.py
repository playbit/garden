"""Bind the entry object and supervisor to one target's linked runtime."""
import hashlib
from pathlib import Path
import subprocess
import sys

nm, isa, elf, binary, *output = sys.argv[1:]
code = Path(binary).read_bytes()
symbols = subprocess.check_output([nm, "--defined-only", "--extern-only", elf], text=True)
exports = {}
for line in symbols.splitlines():
    address, kind, name = line.split()
    if kind != "T" or name in exports:
        sys.exit(f"{elf}: unexpected export {line}")
    exports[name] = int(address, 16)
if exports.keys() != {"memcpy", "memset", "memcmp"}:
    sys.exit(f"{elf}: wrong runtime exports {exports}")

# Hash the address contract as well as the bytes. The SDK already hashes
# start.o, including these absolute symbols and the binary header.
artifact = b"garden-runtime-v1\0" + int(isa, 0).to_bytes(4, "little")
link = output == ["--link"]
if not link:
    print("#ifdef __ASSEMBLER__")
for name, address in sorted(exports.items()):
    artifact += name.encode() + b"\0" + address.to_bytes(8, "little")
    if link:
        print(f"PROVIDE({name} = DEFINED(garden_{name}) ? garden_{name} : 0x{address:x});")
    else:
        print(f".global {name}\n.set {name}, 0x{address:x}")
artifact += code
if link:
    digest = hashlib.sha256(artifact).digest()
    for i in range(4):
        word = int.from_bytes(digest[8*i:8*i+8], "little")
        print(f"PROVIDE(garden_digest{i} = 0x{word:x});")
    sys.exit(0)
if output:
    Path(output[0]).write_bytes(artifact)
digest = ", ".join(map(str, hashlib.sha256(artifact).digest()))
print(f".byte {digest}")
print("#else")
print(f"const uint8_t vm_runtime_id[32] = {{ {digest} }};")
print("static const uint8_t runtime_code[] = {")
for i in range(0, len(code), 16):
    print("    " + ", ".join(map(str, code[i:i + 16])) + ",")
print("};")
print("#endif")
