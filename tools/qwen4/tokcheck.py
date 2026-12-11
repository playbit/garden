#!/usr/bin/env python3
"""The lines tests.llm_tok prints in Garden (src/tests/llm_tok.g), from q4's tokenizer (tok.c) on the
Mac: the vocabulary's numbers, its control tokens, some pieces, each corpus text's tokens with
control tokens off (q4 tok -nospecial) and on (q4 tok), the text put back together from the first's
pieces, and each conversation of the corpus as sys.llm.chat makes it tokens. The two outputs
are the same but for the lines that start with "time:".

    python3 tools/qwen4/tokcheck.py <model>.gguf src/tests/llm_tok/corpus.txt [q4]

A conversation is the run of records labeled "chatN <role>": its tokens are the template's control
tokens by id and q4 tok -nospecial of the text between them, as sys.llm.chat makes them. For
a conversation with no control token's name in its text, they must also be q4 tok of serve.py's
rendering of it, the template as llama-server applies it; this says so on stderr and fails if not.
The model is mapped read-only and never written; q4 tok reads it once a text.
"""
import importlib.util
import mmap
import os
import struct
import subprocess
import sys

STRING, ARRAY, UINT32, INT32 = 8, 9, 4, 5
SCALARSIZE = {0: 1, 1: 1, 7: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 10: 8, 11: 8, 12: 8}
NORMAL, CONTROL = 1, 3
HERE = os.path.dirname(os.path.abspath(__file__))


def out(*parts):
    sys.stdout.buffer.write(b"".join(p if isinstance(p, bytes) else str(p).encode() for p in parts) + b"\n")


def escape(b):
    """Printable ASCII as it is but the backslash, every other byte as \\xhh."""
    return b"".join(bytes([c]) if 32 <= c < 127 and c != 92 else b"\\x%02x" % c for c in b)


def idhash(ids):
    """FNV-1a of the ids' bytes, little-endian, as eight hexadecimal digits."""
    h = 2166136261
    for i in ids:
        for b in struct.pack("<I", i):
            h = ((h ^ b) * 16777619) & 0xffffffff
    return "%08x" % h


def vocabulary(path):
    """The tokens' texts, their types, the merges' count and the EOS token, from the GGUF's keys."""
    f = open(path, "rb")
    m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    u32 = lambda p: struct.unpack_from("<I", m, p)[0]
    u64 = lambda p: struct.unpack_from("<Q", m, p)[0]
    assert u32(0) == 0x46554747 and u32(4) == 3
    p, keys = 24, {}
    for _ in range(u64(16)):
        n = u64(p)
        name = bytes(m[p + 8:p + 8 + n])
        p += 8 + n
        kind = u32(p)
        p += 4
        if kind == ARRAY:
            elem, count = u32(p), u64(p + 4)
            p += 12
            keys[name] = (kind, elem, p, count)
            if elem == STRING:
                for _ in range(count):
                    p += 8 + u64(p)
            else:
                p += count * SCALARSIZE[elem]
        elif kind == STRING:
            keys[name] = (kind, 0, p + 8, u64(p))
            p += 8 + u64(p)
        else:
            keys[name] = (kind, 0, p, 0)
            p += SCALARSIZE[kind]
    _, _, p, n = keys[b"tokenizer.ggml.tokens"]
    tokens = []
    for _ in range(n):
        tokens.append(bytes(m[p + 8:p + 8 + u64(p)]))
        p += 8 + u64(p)
    _, _, p, _ = keys[b"tokenizer.ggml.token_type"]
    types = list(struct.unpack_from("<%di" % n, m, p))
    _, _, p, _ = keys[b"tokenizer.ggml.eos_token_id"]
    return tokens, types, keys[b"tokenizer.ggml.merges"][3], u32(p)


class Vocab:
    def __init__(self, path):
        self.tokens, self.types, self.nmerges, eos = vocabulary(path)
        keep = [b for b in range(256) if 33 <= b <= 126 or 161 <= b <= 172 or b >= 174]
        extra = [b for b in range(256) if b not in keep]
        self.cpbyte = {b: b for b in keep}
        self.cpbyte.update({256 + k: b for k, b in enumerate(extra)})
        self.byid = {}
        for i, t in enumerate(self.tokens):
            self.byid[t] = i  # a later token of the same text in place of an earlier one
        self.controls = sorted((i for i, t in enumerate(self.types) if t == CONTROL),
                               key=lambda i: (-len(self.tokens[i]), i))
        self.eogs = [eos]
        for text in (b"<|im_end|>", b"<|endoftext|>", b"<|fim_pad|>", b"<|repo_name|>", b"<|file_sep|>"):
            i = self.byid.get(text, -1)
            if i >= 0 and i != eos:
                self.eogs.append(i)

    def piece(self, i):
        """A token's bytes, as tok.c's tok_piece makes them: none for a token that is not normal."""
        if i < 0 or i >= len(self.tokens) or self.types[i] != NORMAL:
            return b""
        s, k, o = self.tokens[i], 0, bytearray()
        while k < len(s):
            c, n = utf8(s, k)
            o += bytes([self.cpbyte[c]]) if c in self.cpbyte else s[k:k + n]
            k += n
        return bytes(o)

    def special(self, name):
        for i in self.controls:
            if self.tokens[i] == name:
                return i
        return -1


def utf8(s, i):
    """The code point at byte i and its bytes, as tok.c's utf8_get reads it."""
    b = s[i]
    k = 1 if b < 0x80 else 0 if b & 0x40 == 0 else 2 if b & 0x20 == 0 else 3 if b & 0x10 == 0 else 4 if b & 0x08 == 0 else 0
    if k == 0 or i + k > len(s) or any(s[i + j] & 0xc0 != 0x80 for j in range(1, k)):
        return 0xfffd, 1
    c = b & (0x7f, 0x1f, 0x0f, 0x07)[k - 1]
    for j in range(1, k):
        c = c << 6 | s[i + j] & 0x3f
    return c, k


def q4tok(q4, model, text, special):
    r = subprocess.run([q4, "tok", model] + ([] if special else ["-nospecial"]), input=text,
                       stdout=subprocess.PIPE, check=True)
    line = r.stdout.decode().strip()
    return [int(x) for x in line[1:-1].split(",")] if line != "[]" else []


def records(corpus):
    """The corpus's records: label and text, each text up to the newline before the next record."""
    p, recs = 0, []
    while p < len(corpus):
        assert corpus[p:p + 5] == b"@@@@ "
        e = corpus.index(b"\n", p)
        q = corpus.find(b"\n@@@@ ", e + 1)
        q = len(corpus) if q < 0 else q
        recs.append((corpus[p + 5:e], corpus[e + 1:q]))
        p = q + 1
    return recs


def chat(q4, model, v, messages):
    """A conversation's tokens as sys.llm.chat makes them."""
    ids, run = [], [b""]

    def text(t):
        run[0] += t

    def control(name):
        if run[0]:
            ids.extend(q4tok(q4, model, run[0], False))
            run[0] = b""
        ids.append(v.special(name))

    control(b"<|im_start|>")
    text(b"system\nReasoning effort is set to off.")
    control(b"<|im_end|>")
    text(b"\n")
    for role, t in messages:
        control(b"<|im_start|>")
        if role == b"assistant":
            text(b"assistant\n")
            control(b"<think>")
            control(b"</think>")
            text(t.strip(b" \t\r\n"))
        else:
            text(role + b"\n" + t)
        control(b"<|im_end|>")
        text(b"\n")
    control(b"<|im_start|>")
    text(b"assistant\n")
    control(b"<think>")
    control(b"</think>")
    return ids


def rendered(messages):
    spec = importlib.util.spec_from_file_location("serve", os.path.join(HERE, "serve.py"))
    serve = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(serve)
    body = {"reasoning_effort": "off",
            "messages": [{"role": r.decode(), "content": t.decode("utf-8")} for r, t in messages]}
    return serve.render(body).encode()


def main():
    model, corpus = sys.argv[1], open(sys.argv[2], "rb").read()
    q4 = sys.argv[3] if len(sys.argv) > 3 else os.path.join(HERE, "q4")
    v = Vocab(model)
    out("vocab: ", len(v.tokens), " tokens, ", v.nmerges, " merges, ", len(v.controls), " control tokens, eog",
        "".join(" %d" % i for i in v.eogs))
    for i in v.controls:
        out("control ", i, " ", v.tokens[i])
    for name in (b"<|im_start|>", b"<|im_end|>", b"<think>", b"</think>", b"<|endoftext|>", b"<tts_text_bos>",
                 b"<|im_end", b"hello", b""):
        out(b"special " + name + b" ", v.special(name))
    for i in (0, 1, 2, 32, 127, 198, 220, 256, 271, 1000, 50000, 100000, 200000, 248043, 248044, 248045,
              248046, 248063, 248077, 248319, 248320, -1):
        out("piece ", i, " ", escape(v.piece(i)), " eog ", "true" if i in v.eogs else "false")
    recs = records(corpus)
    for label, text in recs:
        for special in (False, True):
            ids = q4tok(q4, model, text, special)
            out(b"encode " + label + (b" special: " if special else b" plain: "), len(text), " bytes, ", len(ids),
                " tokens, hash ", idhash(ids), ", first", "".join(" %d" % i for i in ids[:10]))
            if not special:
                back = b"".join(v.piece(i) for i in ids)
                k = next((k for k in range(min(len(back), len(text))) if back[k] != text[k]), min(len(back), len(text)))
                if back == text:
                    out(b"back " + label + b": same")
                else:
                    out(b"back " + label + b": ", len(back), " bytes, first difference at ", k)
    failed = False
    convs = []
    for label, text in recs:
        name, role = label.split(b" ", 1) if label.startswith(b"chat") and b" " in label else (b"", b"")
        if name and convs and convs[-1][0] == name and convs[-1][2]:
            convs[-1][1].append((role, text))
        else:
            convs.append((name, [(role, text)], bool(name)))
    for name, messages, isconv in convs:
        if not isconv:
            continue
        ids = chat(q4, model, v, messages)
        out(b"chat " + name + b": ", len(ids), " tokens, hash ", idhash(ids), ", first",
            "".join(" %d" % i for i in ids[:16]), ", last", "".join(" %d" % i for i in ids[-8:]))
        if not any(v.tokens[i] in t for _, t in messages for i in v.controls):
            whole = q4tok(q4, model, rendered(messages), True)
            sys.stderr.write("tokcheck: chat %s is %s q4 tok of serve.py's rendering\n" %
                             (name.decode(), "the same as" if whole == ids else "NOT the same as"))
            failed |= whole != ids
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
