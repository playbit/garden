"""Independent AArch64 checks for the G encoder. Use the build's LLVM tools."""
from pathlib import Path
import re
import struct
import subprocess
import tempfile

LLVM = Path("/opt/homebrew/opt/llvm/bin")
MC = [LLVM / "llvm-mc", "-triple=aarch64"]

# The G cell supplies words. Assemble the same cases independently, including
# the signed branch limits and the cycle x3 <- x4 <- x5 <- x3 plus a fanout.
ASSEMBLY = """
mov x30,x0
movz x0,#0
movz x30,#65535
movn x30,#0
movz x3,#65535
movk x3,#65535,lsl #16
movk x3,#65535,lsl #32
movk x3,#32767,lsl #48
movn x4,#65535
movk x4,#0,lsl #16
movk x4,#0,lsl #32
movk x4,#32768,lsl #48
movn x5,#0
movk x5,#65534,lsl #16
adds x0,x30,x0
ldrb w30,[x0,x30]
strb w0,[x30,x0]
cmp x30,x0
cset x30,eq
cset x30,ne
cset x30,lt
cset x30,le
cset x30,gt
cset x30,ge
cset x30,lo
cset x0,vs
b #-134217728
b #134217724
cbz x0,#-1048576
cbz x30,#1048572
uxtb w1,w1
brk #0
ret
add x30,x0,#0
adds x0,x30,#4095
add x30,x0,x30
ldrb w0,[x30,#4095]
strb w30,[x0]
cmp x30,#4095
b.eq #-1048576
b.le #1048572
adrp x0,#-4294967296
adrp x30,#4294963200
ldr x30,[sp,#32760]
str x0,[sp]
sxtw x30,w0
uxtb w0,w30
movn x16,#65535
movk x16,#0,lsl #16
movk x16,#0,lsl #32
movk x16,#32768,lsl #48
cmn x10,#1
ccmp x9,x16,#0,eq
sdiv x16,x9,x10
msub x8,x16,x10,x9
smulh x16,x9,x10
mul x9,x9,x10
cmp x16,x9,asr #63
umulh x16,x9,x10
mul x10,x9,x10
cmp x16,#0
sub x16,x9,x10
sxth x8,w16
cmp x8,x16
mov w16,w8
eor x17,x16,x8
orr x17,x17,x8,lsr #63
cmp x17,#0
mov x8,x16
lsl x10,x9,x10
uxtb w10,w10
fmov s0,w9
fmov s1,w10
fadd s0,s0,s1
fmov w8,s0
fmov d0,x9
fmov d1,x10
fsub d0,d0,d1
fmov x8,d0
fmov s0,w9
fmov s1,w10
fmul s0,s0,s1
fmov w8,s0
fmov d0,x9
fmov d1,x10
fdiv d0,d0,d1
fmov x8,d0
fmov s0,w9
fneg s0,s0
fmov w8,s0
fmov s0,w9
fmov s1,w10
fcmp s0,s1
fmov d0,x9
fmov d1,x10
fcmp d0,d1
scvtf s0,x9
fmov w8,s0
ucvtf d0,x9
fmov x8,d0
fmov d0,x9
fcvt s0,d0
fmov w8,s0
fmov s0,w9
fcvt d0,s0
frintz d0,d0
movz x16,#0x43e0,lsl #48
fmov d1,x16
fneg d2,d1
fcmp d0,d2
fccmp d0,d1,#0,ge
fcvtzs x8,d0
fmov d0,x9
frintz d0,d0
movz x16,#0x43f0,lsl #48
fmov d1,x16
fcmp d0,#0.0
fccmp d0,d1,#0,ge
fcvtzu x8,d0
movz x16,#4
subs x16,x10,x16
ccmp x9,x16,#2,hs
cset x8,ls
ldarb w8,[x9]
sxtb x8,w8
stlrh w10,[x9]
ldaddal w10,w8,[x9]
sxtw x8,w8
swpal x10,x8,[x9]
mov x16,x10
casalh w16,w11,[x9]
sxth x16,w16
cmp x16,x10
cset x8,eq
ldur x2,[x1]
stur x2,[x0]
ldur q0,[x1]
stur q0,[x0]
ldur q0,[x1]
ldur q1,[x1,#8]
stur q0,[x0]
stur q1,[x0,#8]
ldur q0,[x1]
ldur q1,[x1,#16]
ldur q2,[x1,#32]
ldur q3,[x1,#40]
stur q0,[x0]
stur q1,[x0,#16]
stur q2,[x0,#32]
stur q3,[x0,#40]
mov x6,x4
mov x16,x3
mov x3,x4
mov x4,x5
mov x5,x16
"""


def vectors(log):
    if isinstance(log, bytes):
        log = log.decode()
    actual = [int(word) for word in re.findall(r"arm64 word (\d+)", log)]
    with tempfile.TemporaryDirectory() as directory:
        obj = Path(directory) / "vectors.o"
        out = Path(directory) / "vectors.bin"
        subprocess.run([*MC, "-mattr=+lse", "-filetype=obj", "-o", obj], input=ASSEMBLY, text=True, check=True)
        subprocess.run([LLVM / "llvm-objcopy", "-O", "binary", "--only-section=.text", obj, out], check=True)
        expected = [n for n, in struct.iter_unpack("<I", out.read_bytes())]
    assert len(actual) == len(expected), (actual, expected)
    for line, a, b in zip(ASSEMBLY.strip().splitlines(), actual, expected):
        assert a == b, (line, hex(a), hex(b))


def decode(artifact, target, *, control=False):
    """Check every export and instruction, including unreachable words."""
    isa, base, page, header, tag = struct.unpack("<IIII18s", target)
    assert artifact[:22] == tag + struct.pack("<I", isa)
    code = artifact[header:]
    assert header == 67 and 0 < len(code) <= page and len(code) % 4 == 0
    offsets = []
    for i, name in enumerate((b"memcmp", b"memcpy", b"memset")):
        key, address = struct.unpack_from("<7sQ", artifact, 22 + 15 * i)
        offset = address - base
        assert key == name + b"\0" and 0 <= offset < len(code) and offset % 4 == 0
        offsets.append(offset)
    assert offsets[0] == 0 < offsets[1] < offsets[2]
    lines = [" ".join(f"0x{b:02x}" for b in code[i:i+4]) for i in range(0, len(code), 4)]
    result = subprocess.run([*MC, "-disassemble"], input="\n".join(lines) + "\n",
                            text=True, capture_output=True, check=True)
    assert not result.stderr, result.stderr
    insns = [" ".join(s.split()) for s in result.stdout.splitlines() if s.strip() and s.strip() != ".text"]
    assert len(insns) == len(lines)
    offsets.append(len(code))
    for lo, hi in zip(offsets, offsets[1:]):
        for pc in range(lo, hi, 4):
            ins = insns[pc // 4]
            op = ins.split()[0]
            allowed = ("mov", "movk", "movn", "movz", "uxtb", "ldrb", "strb", "adds", "add", "sub",
                       "cmp", "cset", "cbz", "b", "ret", "brk")
            cond = op in ("b.eq", "b.ne", "b.lo", "b.hs", "b.vs", "b.vc", "b.ge", "b.lt", "b.gt", "b.le")
            if control:
                allowed += ("ands", "and", "subs", "cneg", "sturb")
                cond |= op == "b.ls"
            assert op in allowed or cond, (pc, ins)
            for r in re.findall(r"\b([a-z]+\d+|sp|wsp|[xw]zr)\b", ins):
                if control and r in ("wzr", "xzr"):
                    continue
                assert re.fullmatch(r"[xw](?:[0-9]|1[0-6])", r), (pc, ins, r)
            if op in ("b", "cbz") or cond:
                target_pc = pc + int(ins.split("#")[-1], 0)
                assert target_pc % 4 == 0 and lo <= target_pc < hi, (pc, ins, target_pc)
            elif op in ("ret", "brk"):
                assert ins in ("ret", "brk #0") or control and ins in ("brk #1", "brk #0x1"), ins
        assert insns[hi // 4 - 1].split()[0] in ("ret", "brk", "b")
    return insns
