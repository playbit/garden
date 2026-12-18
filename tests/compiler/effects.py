"""N4. Compare the first fault and preceding effects with the current G emitter."""
import struct
import subprocess

# The exported runtime lends both inputs the same count. Use a distinct
# loop limit to check that the optimizer never infers equality from a loop.
# C sites count statements and checked-input sites count lines.
CASES = (
    ("short", "for i in 0..dst.len { dst[i] = src[i] }",
     b"memcpy:1 index out of bounds\n", 2, b"ab\0"),
    ("unequal", "for i in 0..5 { dst[i] = src[i] }",
     b"memcpy:1 index out of bounds\n", 2, b"abc"),
    ("shift", "for i in 0..dst.len { dst[i] = src[i + 1] }",
     b"memcpy:1 index out of bounds\n", 2, b"bc\0"),
    ("store", """let k = 0
  dst[k] = src[1]
  dst[1] = dst[k]
  dst[k] = src[2]
  dst[2] = dst[k]""", b"", 0, b"cbc"),
    ("discard", """dst[0] = src[2]
  let _ = src.len + 9223372036854775807
  dst[1] = src[0]""", b"memcpy:2 overflow\n", 3, b"c\0\0"),
)

# Preserve the generated C body and its argument conversions. Observe
# storage before terminating on G_FAIL. No candidate code runs on the host.
PRELUDE = """
#include <stdio.h>
#include <stdlib.h>
#include "cell/cell.h"
static unsigned char dst[3];
static _Noreturn void observe(const char* error) {
    fputs(error, stdout);
    exit(fwrite(dst, 1, sizeof dst, stdout) == sizeof dst ? 0 : 1);
}
#define G_FAIL(msg) observe(msg)
"""
MAIN = """
int main(void) {
    if (rt_copy(dst, "abc", sizeof dst) != dst)
        return 1;
    observe("");
}
"""


def control(path, short):
    source = (path / "control.c").read_text()
    # Drop ELF-only sections, the runtime descriptor and startup assembly.
    prefix = source.index("struct __attribute__((may_alias)) g_slice")
    prototypes = source.index("__asm__(")
    wrapper = source.index("int _start(")
    descriptor = source.index("struct __attribute__((packed)) export")
    functions = source.index("static int64_t f_memcmp", descriptor)
    end = source.index("#pragma clang attribute pop")
    code = (PRELUDE + source[prefix:prototypes] + source[wrapper:descriptor]
            + source[functions:end] + MAIN)
    if short:
        # Invoke the same G body with a source one byte shorter.
        assert "g_slice_lend(src,n)" in code
        code = code.replace("g_slice_lend(src,n)", "g_slice_lend(src,n-1)")
    (path / "effects.c").write_text(code)
    subprocess.run(["gmake", "-f", "Makefile", "-f", "tests/compiler/effects.mk", path / "effects"], check=True)
    return subprocess.check_output([path / "effects"])


def check(build, stock, copy, export, evaluate):
    for name, body, error, site, expected in CASES:
        path = build / ("effects-" + name)
        program = "fn memcpy dst view byte, src str = {\n  " + body + "\n}"
        data = export(path, stock.replace(copy, program), control=True)
        observed = control(path, name == "short")
        assert observed == error + expected, (name, observed)
        for level in range(4):
            got = evaluate(data, level, name == "short")
            assert got == struct.pack("<I", site) + observed[-3:], (name, level, got)
        print(name, "G control and four SSA prefixes agreed at site", site, "bytes", expected.hex())
