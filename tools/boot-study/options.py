import struct
import subprocess as sp
import uuid
from pathlib import Path as P


# Hard drive media device path, GPT unique partition GUIDs for this disposable disk.
def guid(i):
    return uuid.UUID(int=0x123456787654498AB012443311000000 + i)


def option(i, mb, label, path):
    def cs(s):
        return (s + "\0").encode("utf-16-le")

    name = cs("\\" + path)
    lba = (1 if i == 1 else 511 + mb) * 2048
    hd = struct.pack(
        "<BBHIQQ16sBB", 4, 1, 42, i, int(lba), int(mb * 2048), guid(i).bytes_le, 2, 2
    )
    path = (
        hd + struct.pack("<BBH", 4, 4, 4 + len(name)) + name + bytes.fromhex("7fff0400")
    )
    return struct.pack("<IH", 1, len(path)) + cs("Garden " + label) + path


def generate(mb=3, prefix=""):
    with open("options.h", "w") as f:
        for label, i in [("A", 1), ("B", 3)]:
            value = struct.pack("<I", 7) + option(
                i, mb, label, r"EFI\BOOT\BOOTAA64.EFI"
            )
            print(
                "static const byte opt"
                + label
                + "[]={"
                + ",".join(map(str, value))
                + "};",
                file=f,
            )
    for label in ["A", "B", "B2"] if prefix else ["A", "B", "A2", "B2"]:
        policy = "-DPOLICY=" + ('"slot=2",' if label[0] == "B" else "")
        sp.run(
            [
                "clang",
                "-target",
                "aarch64-linux-gnu",
                "-fuse-ld=lld",
                "-static",
                "-nostdlib",
                "-ffreestanding",
                "-Oz",
                "-Wall",
                "-Werror",
                "-Wl,-z,max-page-size=4096",
                "-Wl,-s",
            ]
            + [
                '-DID="' + label + '"',
                "-DENTRY=0x1" + label[0],
                policy,
                "-DSIZE=" + str(int(mb * 1048576)) + "UL",
                "probe.c",
                "-o",
                "probe" + label,
            ],
            check=True,
        )
        listing = f"""dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
file /cell ../cell-launcher 0755 0 0
file /bedrock ../bedrock 0755 0 0
dir /vars 0700 0 0
file /init probe{label} 0700 0 0
"""

        def archive(name, text):
            P("test.list").write_text(text)
            with open(name + ".cpio", "xb") as out:
                sp.run(["../linux/gen_init_cpio", "test.list"], stdout=out, check=True)

        archive(prefix + label, listing)
        if prefix and label == "A":
            archive(
                "trust", listing + "file /bootstrap ../apps/bootstrap.g.bin 0500 0 0\n"
            )


if __name__ == "__main__":
    generate()
    generate(2112 / 1024, "tiny")
