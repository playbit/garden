"""Offline GGUF and tokenizer probes with a small, complete byte vocabulary."""
from pathlib import Path
import re
import shutil
from struct import pack
import subprocess
import sys
import tempfile


def model():
    # Match the byte-level alphabet in sys.llm.tok.load. Include a merge
    # and the control IDs used by sys.llm.chat, plus a single F32 tensor.
    def string(text):
        data = text.encode()
        return pack("<Q", len(data)) + data

    tokens = []
    next_code = 256
    for b in range(256):
        if 33 <= b <= 126 or 161 <= b <= 172 or b >= 174:
            tokens.append(chr(b))
        else:
            tokens.append(chr(next_code))
            next_code += 1
    tokens.append("he")
    tokens.extend(["<|im_start|>", "<|im_end|>", "<think>", "</think>", "<|endoftext|>"])
    types = [1] * 257 + [3] * 5
    keys = [
        ("qwen4exp.block_count", 4, pack("<I", 1)),
        ("qwen4exp.rope.freq_base", 6, pack("<f", 10000.0)),
        ("tokenizer.ggml.pre", 8, string("qwen4")),
        ("tokenizer.ggml.tokens", 9, pack("<IQ", 8, len(tokens)) + b"".join(map(string, tokens))),
        ("tokenizer.ggml.token_type", 9, pack("<IQ", 5, len(types)) + pack("<262i", *types)),
        ("tokenizer.ggml.merges", 9, pack("<IQ", 8, 1) + string("h e")),
        ("tokenizer.ggml.eos_token_id", 4, pack("<I", tokens.index("<|im_end|>"))),
    ]
    data = pack("<4sIQQ", b"GGUF", 3, 1, len(keys))
    for key, kind, payload in keys:
        data += string(key) + pack("<I", kind) + payload
    data += string("output.weight") + pack("<IQIQ", 1, 4, 0, 0)
    return data + bytes(-len(data) % 32 + 16)


def prepare(directory, out, listing=Path("_build/initramfs.list")):
    # Pin only the fixture model. Keep the original G programs and
    # tokenizer corpus. The test catalog is private to these boots.
    small = directory / "fixture.gguf"
    small.write_bytes(model())
    pin = subprocess.check_output([sys.executable, "tools/blobid.py", small], text=True).strip()
    tree = directory / "src"
    shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base"))
    llm = tree / "sys/llm.g"
    edited, count = re.subn(r'const MODEL str = blob "[^"]+"', f'const MODEL str = blob "{pin}"', llm.read_text())
    assert count == 1
    llm.write_text(edited)
    catalog = directory / "system-assets"
    subprocess.run([sys.executable, "tools/system-assets.py", catalog, "tools/system-ranges.txt",
                    small, "src/tests/llm_tok/corpus.txt"], check=True)
    manifest = directory / "initramfs.list"
    records = listing.read_text().splitlines(True)
    manifest.write_text("".join(line.replace("_build/system-assets", str(catalog))
                                for line in records if not line.startswith(("file /cc/", "file /cc-service "))))
    image = out / "model.cpio"
    with image.open("wb") as output:
        subprocess.run(["_build/linux/gen_init_cpio", manifest], stdout=output, check=True)
    return tree


MAINS = ("tests.llm_gguf.main", "tests.llm_tok.main")
ASK = "src.tests.llm_ask.main"
SERVICES = ("src.tests.llm_engine.main", "src.sys.llm.main")


def unavailable(directory, versions):
    # Neither service can start without the pinned model. The real Home
    # client must see no LLM channel on both the initial and recovery boots.
    for version in versions:
        for service in SERVICES:
            client = f"/garden/{directory}/{ASK}{version}.bin"
            words = ("console=hvc0 share=garden driver_async_probe=virtio-pci "
                     "home=0 gateway=1 gpu=2 fs=3 llm=4 first=5 -- "
                     f"{client} /garden/{directory}/src.sys.gateway.main{version}.bin "
                     "/garden/_build/apps/gpu.g.bin /garden/_build/apps/fs.g.bin "
                     f"/garden/{directory}/{service}{version}.bin /garden/_build/apps/init.bin")
            with tempfile.TemporaryDirectory(dir=directory) as tmp:
                disk = Path(tmp).resolve().relative_to(Path.cwd()) / "store"
                with disk.open("xb") as f:
                    f.truncate(2 << 30)
                log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
                                               words, "2048", "4", "gpu=1", "wgpu=null",
                                               f"agent={disk.parent}/guest.sock", f"share={Path.cwd()}",
                                               f"disk={disk}"],
                                              stderr=subprocess.STDOUT, text=True, timeout=60)
            assert ": fault:" not in log and "cc-service:" not in log and "bedrock: cell 4:" not in log, log
            assert log.count("init: cell 4 is not started: required resources unavailable") == 1, log
            assert log.count(f"bedrock: cell 0: {client},") == 2, log
            assert log.count("llm_ask: FAILED: no Channel to the llm cell: llm= on the line\n") == 2, log
            assert log.count("bedrock: cell 0: exit 1:") == 2 and "bedrock: cell 11: exit 1:" in log, log
            print("missing model", service, client, flush=True)


def run(name, binary, out):
    # Use a fresh store even if the developer has installed the large
    # model. Only the test image has the small model in its catalog.
    fixture = name.startswith("model.")
    image = out / "model.cpio" if fixture else Path("_build/initramfs.cpio")
    cmd = ("console=hvc0 share=garden driver_async_probe=virtio-pci first=1 -- /garden/"
           + str(binary) + " /garden/_build/apps/init.bin")
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        disk = Path(tmp) / "store"
        with disk.open("wb") as f:
            f.truncate(1 << 40)
        log = subprocess.check_output(["_build/vzrun", "_build/linux/Image", image, cmd, "2048", "4",
                                       f"share={Path.cwd()}", f"disk={disk}"],
                                      stderr=subprocess.STDOUT, text=True, timeout=90)
    assert ": fault:" not in log and "cc-service:" not in log, log
    if not fixture:
        assert "bedrock: cell 0:" not in log and "bedrock: cell 11: exit 1:" in log, log
        refused = "init: cell 0 is not started: required resources unavailable"
        assert log.count(refused) == 1, log
        return refused
    assert "bedrock: cell 11: exit 0:" in log, log
    match = re.search(r"^bedrock: cell 0: /garden/.* shared, started by cell 11\n", log, re.M)
    assert match, log
    text, exit_line, _ = log[match.end():].partition("bedrock: cell 0: exit 0:")
    assert exit_line, log
    if name.endswith("llm_gguf.main"):
        assert text.startswith("gguf: version 3, 7 keys, 1 tensors, alignment 32,"), text
        assert "lookup output.weight: F32 @4000 16\n" in text and "time: parse " in text
    else:
        assert text.startswith("vocab: 262 tokens, 1 merges, 5 control tokens,"), text
        assert text.count("time: chat ") == 4 and "time: load " in text
        assert "back invalid utf8:" in text and ": same\n" in text, text
    # Preserve byte counts, token counts, IDs, hashes and text. Ignore
    # only timings and measured throughput on the declared time lines.
    return "".join(re.sub(r"\d+(?= (?:ms|us|tokens a second)\b)", "<n>", line)
                   if line.startswith("time: ") else line for line in text.splitlines(True))
