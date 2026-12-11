#!/usr/bin/env python3
"""A GGUF file's header as tests.llm_gguf prints it from the model's blob in
Garden (src/tests/llm_gguf.g, docs/running.md): the header's numbers, every
metadata key, every tensor, and the same lookups. The two outputs are the
same but for the lines that start with "time:".

    python3 tools/qwen4/gguf-dump.py <model>.gguf

The file is mapped read-only and never written.
"""
import mmap
import struct
import sys

UINT8, INT8, UINT16, INT16, UINT32, INT32, FLOAT32, BOOL, STRING, ARRAY, UINT64, INT64, FLOAT64 = range(13)
TYPENAMES = ["uint8", "int8", "uint16", "int16", "uint32", "int32", "float32", "bool",
             "string", "array", "uint64", "int64", "float64"]
SCALARSIZE = {UINT8: 1, INT8: 1, BOOL: 1, UINT16: 2, INT16: 2, UINT32: 4, INT32: 4,
              FLOAT32: 4, UINT64: 8, INT64: 8, FLOAT64: 8}
# GGML type: name, elements of a block, bytes of a block (ggml's type traits)
GGML = {0: ("F32", 1, 4), 1: ("F16", 1, 2), 30: ("BF16", 1, 2), 6: ("Q5_0", 32, 22),
        8: ("Q8_0", 32, 34), 20: ("IQ4_NL", 32, 18), 12: ("Q4_K", 256, 144),
        13: ("Q5_K", 256, 176), 14: ("Q6_K", 256, 210)}


def out(*parts):
    sys.stdout.buffer.write(b"".join(p if isinstance(p, bytes) else str(p).encode() for p in parts) + b"\n")


def gfloat(x):
    """A float as G's print writes it (src/prelude.g, printfloat)."""
    if x != x:
        return "nan"
    sign = ""
    if x < 0:
        sign, x = "-", -x
    if x < 9000000000000:
        scaled = int(x * 1000000)
        frac = "%06d" % (scaled % 1000000)
        frac = frac.rstrip("0") or "0"
        return "%s%d.%s" % (sign, scaled // 1000000, frac)
    if x < 9000000000000000000:
        return "%s%d" % (sign, int(x))
    return sign + "big"


def escape(b):
    """Printable ASCII as it is but the backslash, every other byte as \\xhh."""
    return b"".join(bytes([c]) if 32 <= c < 127 and c != 92 else b"\\x%02x" % c for c in b)


def main():
    f = open(sys.argv[1], "rb")
    m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    size = len(m)
    u32 = lambda p: struct.unpack_from("<I", m, p)[0]
    u64 = lambda p: struct.unpack_from("<Q", m, p)[0]
    assert u32(0) == 0x46554747 and u32(4) == 3
    version, ntensors, nkeys = u32(4), u64(8), u64(16)
    p = 24
    keys = []  # name, kind, elemkind, offset, count, value bytes
    alignment = 32
    for _ in range(nkeys):
        n = u64(p)
        name = bytes(m[p + 8:p + 8 + n])
        p += 8 + n
        kind = u32(p)
        p += 4
        if kind == ARRAY:
            elem, count = u32(p), u64(p + 4)
            p += 12
            keys.append((name, kind, elem, p, count, b""))
            if elem == STRING:
                for _ in range(count):
                    p += 8 + u64(p)
            else:
                p += count * SCALARSIZE[elem]
        elif kind == STRING:
            count = u64(p)
            keys.append((name, kind, 0, p + 8, count, b""))
            p += 8 + count
        else:
            n = SCALARSIZE[kind]
            keys.append((name, kind, 0, p, 0, bytes(m[p:p + n])))
            if name == b"general.alignment":
                alignment = u32(p)
            p += n
    tensors = []  # name, kind, ndims, dims, offset from the data
    for _ in range(ntensors):
        n = u64(p)
        name = bytes(m[p + 8:p + 8 + n])
        p += 8 + n
        nd = u32(p)
        dims = [u64(p + 4 + 8 * d) for d in range(nd)] + [1] * (4 - nd)
        p += 4 + 8 * nd
        tensors.append((name, u32(p), nd, dims, u64(p + 4)))
        p += 12
    data = (p + alignment - 1) // alignment * alignment
    out("gguf: version ", version, ", ", nkeys, " keys, ", ntensors, " tensors, alignment ", alignment,
        ", data at ", data, ", blob ", size, " bytes")
    for name, kind, elem, offset, count, value in keys:
        head = b"key " + name + b" "
        if kind == STRING:
            out(head, "string @", offset, " ", count, " ", escape(m[offset:offset + min(count, 80)]))
        elif kind == ARRAY:
            out(head, "array @", offset, " ", TYPENAMES[elem], " ", count)
        else:
            fmt = {UINT8: "<B", INT8: "<b", UINT16: "<H", INT16: "<h", UINT32: "<I", INT32: "<i",
                   FLOAT32: "<f", BOOL: "<B", UINT64: "<Q", INT64: "<q", FLOAT64: "<d"}[kind]
            v = struct.unpack(fmt, value)[0]
            if kind == FLOAT32:
                v = "%s 0x%08x" % (gfloat(v), struct.unpack("<I", value)[0])
            elif kind == FLOAT64:
                v = gfloat(v)
            elif kind == BOOL:
                v = "true" if v else "false"
            out(head, TYPENAMES[kind], " @", offset, " ", v)
    placed = {}
    for name, kind, nd, dims, offset in tensors:
        tname, elements, bytes_ = GGML[kind]
        assert dims[0] % elements == 0 and offset % alignment == 0
        n = dims[0] * dims[1] * dims[2] * dims[3]
        nbytes = n // elements * bytes_
        assert data + offset + nbytes <= size
        placed.setdefault(name, (tname, data + offset, nbytes))
        out(b"tensor " + name + b" ", tname, " ", nd, " ", dims[0], " ", dims[1], " ", dims[2], " ",
            dims[3], " @", data + offset, " ", nbytes)

    bykey = {k[0]: k for k in keys}
    out("lookup qwen4exp.block_count: ", struct.unpack("<I", bykey[b"qwen4exp.block_count"][5])[0])
    out("lookup qwen4exp.rope.freq_base: ", gfloat(struct.unpack("<f", bykey[b"qwen4exp.rope.freq_base"][5])[0]))
    pre = bykey[b"tokenizer.ggml.pre"]
    out(b"lookup tokenizer.ggml.pre: ", m[pre[3]:pre[3] + pre[4]])
    k = bykey.get(b"general.alignment")
    out("lookup general.alignment: ", "present" if k and k[1] == UINT32 else "none")
    k = bykey.get(b"tokenizer.ggml.eos_token_id")
    out("lookup tokenizer.ggml.eos_token_id as uint64: ", "present" if k and k[1] == UINT64 else "none")
    a = bykey[b"tokenizer.ggml.token_type"]
    first, last = struct.unpack_from("<i", m, a[3])[0], struct.unpack_from("<i", m, a[3] + 4 * (a[4] - 1))[0]
    out("lookup tokenizer.ggml.token_type: ", a[4], ", first ", first, ", last ", last)
    a = bykey[b"qwen4exp.ple.head_offsets"]
    out("lookup qwen4exp.ple.head_offsets: ", a[4], ", first ", u64(a[3]), ", last ", u64(a[3] + 8 * (a[4] - 1)))
    t = placed.get(b"output.weight")
    if t:
        out("lookup output.weight: ", t[0], " @", t[1], " ", t[2])
    out("lookup no.such.tensor: ", "present" if b"no.such.tensor" in placed else "none")
    for name in (b"tokenizer.ggml.tokens", b"tokenizer.ggml.merges"):
        a = bykey[name]
        p, total, first, last = a[3], 0, b"", b""
        for i in range(a[4]):
            n = u64(p)
            s = escape(m[p + 8:p + 8 + min(n, 80)])
            if i == 0:
                first = s
            if i == a[4] - 1:
                last = s
            total += n
            p += 8 + n
        out(b"lookup " + name + b": ", a[4], " strings of ", total, " bytes, first ", first, ", last ", last,
            ", end @", p)


if __name__ == "__main__":
    main()
