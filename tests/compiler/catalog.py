"""Start program dependencies, typed peers and a filesystem client."""
from contextlib import ExitStack
from hashlib import sha256
import re
import runpy
import select
import subprocess
import sys
import tempfile
from itertools import product
from pathlib import Path

import dependencies
import desktop_case
import gateway_case
import hello
import models
import vault

ROOT = "tests.prog_spawn.main"
PEERS = ("src.tests.ask.main", "src.tests.answer.main")
PROMOTION = "src.tests.channel_promotion.main"
MAIL_GRANTS = "src.tests.mail_grants.main"
COUNTED = ("src.tests.compiler.counted.main", "src.tests.compiler.packets.main")
LINKS = ("src.tests.compiler.link_peer.main", "lang.build_link_arr")
MAILBOX = "lang.build_peer"
GRANTS = ("src.tests.compiler.grants.main", "src.tests.compiler.grant_reader.main")
WIDE = ("src.tests.compiler.boot_send.main", "src.tests.compiler.boot_recv.main")
SESSION = "src.tests.compiler.session.main"
FILESYSTEM = "src.sys.fs.main"
FILES = {
    "src.tests.fs_copy_cancel.main": ("fs: canceling 17 pending exports released destination reservations",),
    SESSION: ("session: missing",),
    "src.tests.fs_founder.main": ("founder: encrypted note saved",),
    "src.tests.fs_aliases.main": ("fs: alias chains, target writes, pinned views and physical deletes verified",
                                  "fs: scoped, dangling and looping aliases verified"),
    "src.tests.fs_copy.main": ("fs: deep and shallow copies, snapshot, grants, aliases and backlinks verified",),
    "src.tests.fs_scope.main": ("fs: scoped writers verified",),
    "src.tests.fs_namespace.main": (
        "fs: discarded ancestors, scoped path and ID, pinned sorted listing and path bounds verified",),
    "src.tests.fs_refs.main": ("fs: scoped backlink chains, detach and pinned names verified",),
}
DEPENDENCIES = {"src." + name for name in (ROOT, "tests.prog_writer.main", "tests.prog_reader.main")}
MESSAGES = "src.tests.compiler.messages.main"
SENDERS = ("lang.build_bytes", "lang.build_named", "lang.build_order")
COMPOSITOR = "src.sys.compositor.main"
DIRECT = ("gpu_show", "scene_modes.in_program", "scene_backdrop", "scene_fx", "scene_list", "scene_pixels",
          "scene_pixels.precision", "scene_release", "scene_scopes", "wgpu_bench", "wgpu_limits", "wgpu_test")
SCENES = ("scene_modes.central", "list_record", "not_home", "frame_tails", "motion_rest", "quiet_pair", "clicker",
          "surface_pointer", "bar_pointer", "image_churn", "readback", "gpu_ask", "scene_modes.worker",
          "gpu_share", "ui_assets", "ui_demo", "embed", "own_window", "late_input", *DIRECT)
OFFER = "lang.build_mailbox"
ENTRY = ("src.tests.entry.worker", "src.tests.entry_bytes.main",
         "src.tests.entry_note.main", "src.tests.entry_empty.main")
FUNDED = "src.tests.funded.main"
FIRST = "src.tests.compiler.device.main"
DEVICES = ("lang.build_display", "lang.build_input")
FRAMEBUFFER = "src.tests.framebuffer.main"
LOANS = "src.tests.display_lend.main"
CASES = DEPENDENCIES | {COMPOSITOR, FUNDED, FIRST, LOANS, FRAMEBUFFER, MAIL_GRANTS, *COUNTED, *LINKS, *DEVICES, *ENTRY, OFFER, MAILBOX, *FILES, *PEERS, *GRANTS, *WIDE, MESSAGES, *SENDERS}
CASES.update(f"src.tests.{name}.main" for name in SCENES)
OBJECTS = ("obj_fields", "obj_field_split", "obj_fields_wide", "obj_field_runs")
CASES.update(f"src.tests.{name}.main" for name in OBJECTS)
BURST = "src.tests.kvr_burst.main"
REPLICATOR = "src.sys.replicator.main"
CASES.update((BURST, REPLICATOR))
CASES.update(("src.tests.funded_counter.main", "src.tests.funded_parent.main"))
CASES.update(("src.tests.channel_boot.main", "src.tests.channel_home.main"))
CASES.update(("src.tests.entry.main", "src.tests.fs_training.main", "src.tests.fs_trainer.main"))
CASES.update(("src.tests.compiler.job.main", "src.tests.compiler.job.worker"))
CASES.update((FILESYSTEM, "src.tests.fs_moves.main", "src.tests.fs_cross.main"))
CASES.update(("src.tests.compiler.open_file.main", "src.sketch.window.main"))
MEASURED = ("co_cache", "co_share", "fs_resolver", "lend_bench", "map_tile", "record_append", "weight")
CASES.update(f"src.tests.{name}.main" for name in MEASURED)
CASES.add(PROMOTION)
HOME_PANEL = "src.tests.home_panel.main"
ORIGIN = Path("_build/noto/origin")
CASES.add(HOME_PANEL)
CASES.update(vault.CASES)
CASES.update((models.ASK, *models.SERVICES))
CASES.update(desktop_case.CASES)
CASES.update(gateway_case.CASES)
DIRECT_LINK = "src.tests.direct_link.main"
CASES.add(DIRECT_LINK)


def run(directory, control=False):
    versions = ("", ".control") if control else ("",)
    entries(directory, versions)
    funded(directory, versions)
    objects(directory, versions)
    devices(directory, versions)
    observations = measured(directory, versions)
    vault.run(directory, versions)
    models.unavailable(directory, versions)
    backpressure(directory, versions)
    observations[HOME_PANEL] = home_panel(directory, versions)
    observations[desktop_case.SKETCH] = desktop_case.run(directory, versions)
    gateway_case.run(directory, versions)
    framebuffer(directory, versions)
    offers(directory, versions)
    promotion(directory, versions)
    links(directory, versions)
    direct(directory, versions)
    services(directory, versions)
    observations.update(scenes(directory, versions))
    starts(directory, versions)
    return observations


def selection(caller, *workers, index=0):
    # Bind only the fixture builds from this compiler pairing.
    args = [sys.executable, "tools/selection.py", str(index), caller]
    for worker in workers:
        args.extend(["--fixture", worker])
    return subprocess.check_output(args, text=True).strip()


def starts(directory, versions):
    programs = dependencies.closure(ROOT)
    assert {"src." + p.name for p in programs} == DEPENDENCIES
    expected = [
        "start writer",
        "exit",
        "prog_spawn: committed 41",
        "prog_spawn: direction mismatch refused",
        "start receiver",
        "prog_reader: received 41",
        "exit",
        "missing needs shared",
        "prog_spawn: missing binding refused",
        "prog_spawn: unknown hash refused",
        "prog_spawn: boot type mismatch refused",
    ]
    # Cross the compiler boundary in both directions. The same code
    # and boot digests must work for every independently linked child.
    for root in versions:
        for children in versions:
            paths = []
            for i, program in enumerate(programs):
                variant = children if i else root
                path = directory / f"src.{program.name}{variant}.bin"
                dependencies.verify(program, path.read_bytes())
                paths.append(path)
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", selection(*paths), paths[0]],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log, log[-1600:]
            start = re.search(r"^bedrock: cell 0: /garden/.* shared\n", log, re.M)
            assert start, log[-1600:]
            text, sep, rest = log[start.end():].partition("bedrock: cell 0: ")
            assert sep and rest.startswith("exit 0:"), log[-1600:]
            lines = []
            active = None
            for line in text.splitlines():
                child = re.fullmatch(r"bedrock: cell (\d+): /garden/.*\.(writer|receiver), \d+ bytes at "
                                     r"0x[0-9a-f]+, \d+ shared, spawned by cell 0", line)
                end = re.fullmatch(r"bedrock: cell (\d+): exit 0: exits=\d+ wall=\d+ ms", line)
                if child:
                    assert active is None, text
                    active = child[1]
                    lines.append("start " + child[2])
                elif end:
                    assert active == end[1], text
                    active = None
                    lines.append("exit")
                else:
                    lines.append(line)
            assert lines == expected, (paths, lines)
            print("program dependencies and refusals", *paths, flush=True)


def measured(directory, versions, names=MEASURED):
    observations = {}
    for name in names:
        reference = None
        for variant in versions:
            binary = directory / f"src.tests.{name}.main{variant}.bin"
            log = subprocess.check_output(["./run.sh", "incognito=1", binary],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "bedrock: cell 0: exit 0:" in log, log[-2000:]
            lines = re.findall(r"^(?:co_cache:|co_share:|lend_bench:|map_tile:|record_append:|weight[: ]|metrics |points ).*$",
                               log, re.M)
            if name == "fs_resolver":
                lines = re.findall(r"^fs_resolver: .*", log, re.M)
                assert lines[-1] == "fs_resolver: passed", lines
                lines = [re.sub(r"last merge ns=\d+$", "last merge ns=t", line) for line in lines]
            elif name == "weight":
                assert lines[-1] == "weight: prepared all instances"
            elif name == "map_tile":
                assert len(lines) == 1 and re.fullmatch(r"map_tile: \d+ Hz, ticks byte \d+ typed \d+ private \d+", lines[0])
            else:
                assert lines[-1] == f"{name}: ok", lines
            if name == "co_share":
                # The request is sized from free quota after loading the binary.
                # Require one unchanged request across all three stack states.
                requests = re.findall(r"sibling obtained (\d+) bytes", log)
                assert len(requests) == 3 and len(set(requests)) == 1 and int(requests[0]) > 0
                lines = [line.replace(f"obtained {requests[0]} bytes", "obtained n bytes") for line in lines]
            # Keep labels, call counts, checksums and every glyph coordinate.
            readings = [re.sub(r"(ns|lend|move|copy|byte|typed|private) \d+", r"\1 t", line) for line in lines]
            if reference is None:
                reference = readings
            assert readings == reference, (binary, readings)
            print("program checks", binary, flush=True)
        observations[f"src.tests.{name}.main"] = reference
    return observations


def first_device(directory, versions):
    # The first cell gets the Instance and both Input directions.
    for variant in versions:
        binary = directory / f"{FIRST}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", "first=0", binary],
                                      text=True, stderr=subprocess.STDOUT, timeout=60)
        assert ": fault:" not in log and "bedrock: cell 11: exit 0:" in log, log[-1600:]
        assert log.splitlines().count("device: inspected cell and input rights") == 1, log[-1600:]
        print("device", binary, flush=True)


def devices(directory, versions):
    first_device(directory, versions)
    display_loans(directory, versions)

    script = directory / "button.input"
    script.write_text("300 move 100 80\n500 down left\n")
    for name in DEVICES:
        source = Path(__file__).resolve().parents[2] / "lang/test" / (name[5:] + ".g")
        expected = re.findall(r"^-- run: (.*)$", source.read_text(), re.M)
        for variant in versions:
            binary = directory / f"{name}{variant}.bin"
            options = [f"input={script}"] if name == "lang.build_input" else ["frames=1"]
            log = subprocess.check_output(["./run.sh", "incognito=1", "compositor=0", *options, binary],
                                          text=True, stderr=subprocess.STDOUT, timeout=60)
            assert ": fault:" not in log and "bedrock: cell 0: exit 0:" in log, log[-1600:]
            # The cell can print before init says what it is. Bedrock's line comes first.
            output = log.partition("bedrock: cell 0: /garden/")[2].partition("\n")[2].partition("bedrock: cell 0: exit 0:")[0]
            lines = [line for line in output.splitlines() if not line.startswith(("init:", "bedrock:"))]
            assert lines == expected, (binary, lines)
            if name == "lang.build_display":
                assert "frame 1: 1280x800 sha256 507b566c3625f3a7" in log, log[-1600:]
            print("device", binary, flush=True)


def display_loans(directory, versions):
    # The second borrower faults with the Display and scene still
    # mapped. The third must continue rendering the same scene.
    for variant in versions:
        binary = directory / f"{LOANS}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", "first=0", "frames=3", binary],
                                      text=True, stderr=subprocess.STDOUT, timeout=60)
        frames = re.findall(r"bedrock: frame (\d+): 1280x800 sha256 (\w+)", log)
        assert frames == [("1", "9e1c8afc8c832db4"), ("2", "3b721fd53be53934"),
                          ("3", "ee0d4d39c65c044f")], log[-1600:]
        assert log.count(": fault:") == 1 and "display_lend: deliberate fault" in log, log[-1600:]
        assert "display_lend: ok" in log and "bedrock: cell 11: exit 0:" in log, log[-1600:]
        print("display loans", binary, flush=True)


def framebuffer(directory, versions):
    # The picture is deterministic. Ignore host-dependent paint and
    # presentation times but verify every input and all 300 completions.
    for variant in versions:
        binary = directory / f"{FRAMEBUFFER}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", "compositor=0", "frames=3",
                                       "input=tests/framebuffer.input", binary],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert ": fault:" not in log and "bedrock: cell 0: exit 0:" in log, log[-1600:]
        frames = re.findall(r"^bedrock: frame (\d+): 1280x800 sha256 (\w+)$", log, re.M)
        assert frames == [("1", "95a47200f316b4c6"), ("2", "3cfa952359f47d64"), ("3", "a7c03a0e8a173e9f")], frames
        inputs = re.findall(r"^framebuffer: input: (.+), t \d+ ms$", log, re.M)
        assert inputs == [
            "move at 100,80", "move at 640,400",
            "button down 1 at 640,400", "button up 1 at 640,400", "wheel -120 at 640,400",
            "key down 30 at 640,400", "key up 30 at 640,400",
            "move at 1279,799", "button down 3 at 1279,799", "button up 3 at 1279,799",
        ], inputs
        assert "framebuffer: 300 frames shown" in log and "us over 299" in log, log[-1600:]
        assert log.count("us over 300") == 2, log[-1600:]
        print("framebuffer", binary, flush=True)


def offers(directory, versions):
    # A raw control message carries the peer's new duplex endpoint.
    observer = hello.BUILD / "offer.bin"
    for variant in versions:
        client = directory / f"{OFFER}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", client, observer],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert ": fault:" not in log and log.splitlines().count("offer: header and data") == 1, log[-1600:]
        assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
        print("mailbox offer", client, flush=True)

    grants(directory, versions)


def grants(directory, versions):
    for variant in versions:
        receiver = directory / f"{MAIL_GRANTS}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", receiver, "_build/tests/mail_grants.bin"],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert ": fault:" not in log and "deadlock" not in log, log[-1600:]
        assert log.splitlines().count("mail_grants: unrelated select ready, queued packets and attachments retained") == 1, log[-1600:]
        assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
        print("mailbox grants", receiver, flush=True)


def promotion(directory, versions):
    for variant in versions:
        receiver = directory / f"{PROMOTION}{variant}.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", receiver, "_build/tests/channel_promotion.bin"],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        assert ": fault:" not in log and "deadlock" not in log, log[-1600:]
        assert log.splitlines().count("channel transfer: accepted writer kept before parked offer") == 1, log[-1600:]
        assert log.splitlines().count("channel transfer peer: writer delivered 42") == 1, log[-1600:]
        assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]


def links(directory, versions):
    for left in versions:
        for right in versions:
            paths = [directory / f"{name}{variant}.bin" for name, variant in zip(LINKS, (left, right))]
            log = subprocess.check_output(["./run.sh", "incognito=1", *paths],
                                          text=True, stderr=subprocess.STDOUT, timeout=60)
            assert ": fault:" not in log and "bedrock: boot channel:" in log, log[-1600:]
            assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
            assert re.findall(r"^(?:-?[0-9]+|links: .*)$", log, re.M) == ["42", "links: ok"], log[-1600:]
            print("linked array", *paths, flush=True)


def services(directory, versions):
    # Every answer arrives on a fresh channel attached to its request.
    # The grant probe instead receives both ends in optional fields.
    # The symmetric Mailbox test splits one duplex cap per cell.
    for names in (PEERS, GRANTS, WIDE, COUNTED, (MAILBOX, MAILBOX), *((sender, MESSAGES) for sender in SENDERS)):
        expected = []
        if names[0] == MAILBOX:
            expected = ["ack 1", "ack 1"]
        elif names[0] == "lang.build_bytes":
            expected = ["42 true", "7 true", "250 200 1.0 -3"]
        elif names[0] == "lang.build_named":
            expected = ["4", "1 12", "7 true"]
        elif names[0] == "lang.build_order":
            src = (Path(__file__).resolve().parents[2] / "lang/test/build_order.g").read_text()
            expected = re.findall(r"^-- run: (.*)$", src, re.M)
            assert expected.pop() == "(a fault record)"
        else:
            for name in names:
                src = Path(__file__).resolve().parents[2].joinpath(*name.split(".")[:-1]).with_suffix(".g").read_text()
                expected.extend(re.findall(r"^-- run: (.*)$", src, re.M))
        for left in versions:
            for right in versions:
                paths = [directory / f"{name}{variant}.bin"
                         for name, variant in zip(names, (left, right))]
                log = subprocess.check_output(
                    ["./run.sh", "incognito=1", *paths],
                    text=True, stderr=subprocess.STDOUT, timeout=90)
                if names[1] == MESSAGES:
                    byte_output(log, expected, names[0] == "lang.build_order")
                    print("byte messages", *paths, flush=True)
                    continue
                assert ": fault:" not in log and "bedrock: boot channel:" in log, log[-1600:]
                assert all(f"bedrock: cell {i}: exit 0:" in log for i in range(2)), log[-1600:]
                lines = re.findall(r"^(?:(?:ask|answer|counted|grants|last grant): .*|ack .*|nack|closed)$", log, re.M)
                assert lines == expected, (paths, lines)
                print("typed boot peers", *paths, flush=True)

    files(directory, versions)


def files(directory, versions):
    # Keep the moved file for the second boot. Two mounts share the
    # RAM budget, as in tests/fs-local.py.
    for variant, server in product(versions, repeat=2):
        service = directory / f"{FILESYSTEM}{server}.bin"
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            disk = Path(tmp) / "moves.img"
            with disk.open("wb") as f:
                f.truncate(256 << 20)
            for name, grant, line in (
                ("fs_moves", "fsids=5000-5050", "fs: move rules, observed delete and pinned entries verified"),
                ("fs_cross", "", "fs: cross-filesystem refusal preserved both bindings"),
            ):
                client = directory / f"src.tests.{name}.main{variant}.bin"
                cmd = (f"console=hvc0 share=garden driver_async_probe=virtio-pci fs=0 fsclient=1 {grant} "
                       f"first=2 -- /garden/{service} /garden/{client} /garden/_build/apps/init.bin")
                log = subprocess.check_output(
                    ["_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio", cmd,
                     "2560", "4", f"share={Path.cwd()}", f"disk={disk}"],
                    text=True, stderr=subprocess.STDOUT, timeout=90)
                assert ": fault:" not in log and "bedrock: cell 1: exit 0:" in log, log[-1800:]
                assert re.findall(r"^fs: .*", log, re.M) == [line], log[-1800:]

    # Give each run an independent disposable volume and ID range.
    # The normal service validates the actual packed requests.
    for name, expected in FILES.items():
        for variant, server in product(versions, repeat=2):
            service = directory / f"{FILESYSTEM}{server}.bin"
            client = directory / f"{name}{variant}.bin"
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", "fs=0", "fsclient=1", "fsids=1000-1099", service, client],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "bedrock: cell 1: exit 0:" in log, log[-1800:]
            lines = tuple(re.findall(r"^(?:session|founder|fs): .*", log, re.M))
            assert lines == expected, (client, lines)
            print("filesystem", service, client, flush=True)


def byte_output(log, expected, fault):
    # The companion is silent and may exit either side of the last
    # write. The order test intentionally faults after the send.
    assert "bedrock: cell 1: exit 0:" in log, log[-1600:]
    assert log.count(": fault:") == int(fault), log[-1600:]
    stop = "fault: BRK instruction" if fault else "exit 0:"
    body, sep, _ = log.partition("bedrock: cell 0: " + stop)
    assert sep and "bedrock: boot channel:" in body, log[-1600:]
    output = body.split("bedrock: boot channel:", 1)[1].splitlines()[1:]
    lines = [line for line in output if not line.startswith("bedrock: ")]
    assert lines == expected, (expected, lines)


def objects(directory, versions):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import objfields
    # Alternate compilers through both interrupted and clean commits,
    # then repeat with the starting compiler reversed.
    for first in range(len(versions)):
        def image(name, step):
            variant = versions[(first + step) % len(versions)]
            return directory / f"src.tests.{name}.main{variant}.bin"
        objfields.check(image)


def backpressure(directory, versions):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import kvr
    for variant in versions:
        kvr.backpressure(gateway=directory / f"{vault.GATEWAY}{variant}.bin",
                         burst=directory / f"{BURST}{variant}.bin",
                         replicator=directory / f"{REPLICATOR}{variant}.bin",
                         isolated=True)


def funded(directory, versions):
    # Mirror the isolated first-cell run of tests/funded/run.sh. A
    # refusal keeps the grants usable. An admission transfers them.
    for variant in versions:
        def image(name):
            return directory / f"src.tests.{name}.main{variant}.bin"

        parent, counter = image("funded_parent"), image("funded_counter")
        log = subprocess.check_output(
            ["./run.sh", "incognito=1", "first=5", selection(parent, counter),
             parent, counter, image("entry_empty"),
             image("entry_note"), image("entry_bytes"), directory / f"{FUNDED}{variant}.bin"],
            text=True, stderr=subprocess.STDOUT, timeout=90)
        assert "Instance alone" in log and "funded starts passed" in log and ": fault:" not in log, log[-2000:]
        assert re.findall(r"^(\S+) visit (\d+) slot ", log, re.M) == [
            ("#system", "1"), ("#system.home", "1"), ("#system.home", "2"),
            ("other", "1"), ("#system", "2")], log[-2000:]


def entries(directory, versions):
    # A typed first argument can be the reader of a pre-filled FIFO.
    # The second worker drops its final reader before acknowledging.
    for source in versions:
        for target in versions:
            child = directory / f"src.tests.channel_home.main{target}.bin"
            caller = directory / f"src.tests.channel_boot.main{source}.bin"
            log = subprocess.check_output(["./run.sh", "incognito=1", selection(caller, child), caller],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "channel_boot: ok" in log, log[-1800:]
            assert re.findall(r"^bedrock: cell (\d+): exit (\d+):", log, re.M)[:3] == [
                ("1", "0"), ("1", "23"), ("0", "0")], log[-1800:]

            # Nested directions and slices, empty and oversized arguments,
            # including refusal paths that must retire the moved handles.
            programs = [directory / f"{name}{target}.bin" for name in ENTRY]
            entry = directory / f"src.tests.entry.main{source}.bin"
            log = subprocess.check_output(
                ["./run.sh", "incognito=1", selection(entry, *programs), entry],
                text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "entry: three workers and empty entry passed" in log, log[-1800:]
            assert "cell 0: exit 0:" in log, log[-1800:]

            # The compiler's job carries a Memory and a reply endpoint.
            child = directory / f"src.tests.compiler.job.worker{target}.bin"
            caller = directory / f"src.tests.compiler.job.main{source}.bin"
            log = subprocess.check_output(["./run.sh", "incognito=1", selection(caller, child), caller],
                                          text=True, stderr=subprocess.STDOUT, timeout=90)
            assert ": fault:" not in log and "job: memory and reply passed" in log, log[-1800:]
            assert "cell 0: exit 0:" in log and "cell 1: exit 0:" in log, log[-1800:]

            # Delegate two directory sessions to the trainer, then test
            # an exact file selection with the same typed Sketch opener twice.
            for caller, child, count, expected in (
                ("tests.fs_training", "tests.fs_trainer", 1, "fs: trainer saved model from read-only input"),
                ("tests.compiler.open_file", "sketch.window", 2, "open_file: stale selection refused, drawing opened"),
            ):
                program = directory / f"src.{child}.main{target}.bin"
                client = directory / f"src.{caller}.main{source}.bin"
                # Init still binds the Sketch worker's public blobs.
                choice = (f"prog0=/garden/{program}" if child == "sketch.window"
                          else selection(client, program, index=1))
                for server in versions:
                    service = directory / f"{FILESYSTEM}{server}.bin"
                    log = subprocess.check_output(
                        ["./run.sh", "incognito=1", "fs=0", "fsclient=1", "fsids=5200-5250",
                         choice, service, client],
                        text=True, stderr=subprocess.STDOUT, timeout=90)
                    assert ": fault:" not in log and expected in log, log[-1800:]
                    assert "cell 1: exit 0:" in log and log.count("cell 2: exit 0:") == count, log[-1800:]


def scenes(directory, versions, names=SCENES):
    digests = {}
    for name in names:
        source = Path("src/tests", *name.split(".")).with_suffix(".g")
        expected = re.findall(r"^-- run: (.*)$", source.read_text(), re.M)
        if name == "not_home":
            expected.append("not_home: unknown node kind refused")
        script = Path("tests", name + ".input")
        options = [f"input={script}"] if script.exists() else []
        reference = None
        if name == "scene_scopes":
            # The two diagnostics occur at the first overfull frame.
            expected[0:4] = expected[2:4] + expected[:2]
        if name == "wgpu_bench":
            # Three trials for each transfer direction.
            expected[2:4] = [line.removesuffix(" (three lines)") for line in expected[2:4] for _ in range(3)]
        for version in versions:
            client = directory / f"src.tests.{name}.main{version}.bin"
            print("scene", client, flush=True)
            gpu = directory / f"{desktop_case.GPU}{version}.bin"
            if name in DIRECT or name in ("readback", "scene_modes.worker"):
                args = ["gpu=0", gpu, client]
            elif name == "embed":
                args = ["compositor=0", "gpu=5", "home=1", *options, "frames=400",
                        "_build/apps/compositor.g.bin", client, "_build/tests/clicker.bin",
                        directory / f"src.tests.clicker.main{version}.bin",
                        directory / f"src.tests.not_home.main{version}.bin", gpu]
            elif name == "own_window":
                # It runs the compositor itself.
                args = ["compositor=0", "gpu=1", *options, client, gpu]
            else:
                host = directory / f"{COMPOSITOR}{version}.bin" if name == "gpu_ask" else "_build/apps/compositor.g.bin"
                args = ["compositor=0", "gpu=2", *options, host, client, gpu]
            if name in ("ui_assets", "ui_demo"):
                # Both programs stay on screen after drawing.
                result = subprocess.run(["./run.sh", "incognito=1", "timeout=10", *args],
                                        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
                log = result.stdout
                assert result.returncode == 3 and "guest is still running" in log, log[-1800:]
                assert ": fault:" not in log and f"{name}: on screen" in log, log[-1800:]
                if name == "ui_assets":
                    assert "ui_assets: clipped outline" in log, log[-1800:]
                else:
                    assert "ui_demo: 2000 elements, new:" in log and "ui_demo: frame " in log, log[-1800:]
                    for trial, count in (("the same", 0), ("one changed", 1)):
                        assert re.search(f"ui_demo: 2000 elements, {trial}, mean of 10: .* {count} records;", log), log[-1800:]
                continue
            # The host reports texture timings on stderr. A report can
            # arrive between two writes of the same guest console line.
            log = subprocess.check_output(["./run.sh", "incognito=1", *args],
                                          text=True, timeout=150)
            assert ": fault:" not in log and "bedrock: cell 1: exit 0:" in log, log[-1800:]
            if name == "embed":
                for line in expected:
                    if not line.startswith("clicker:") or "pointer messages" in line:
                        assert line in log, (line, log[-1800:])
                assert log.count("clicker: key 30 down for node 0") == 2
                continue
            prefixes = (name.split(".")[0] + ":",)
            if name == "scene_scopes":
                prefixes += ("scene:",)
            lines = [line for line in log.splitlines() if line.startswith(prefixes)]
            if name in ("wgpu_test", "scene_modes.in_program", "scene_modes.worker"):
                digest, = re.findall(r"(?:sha256|SHA-256) ([0-9a-f]{64})", "\n".join(lines))
                if reference is None:
                    reference = digest
                assert digest == reference
            if name == "clicker":
                assert lines.pop() == expected[-1] and len(lines) == 16, lines
                assert re.fullmatch(expected[0].replace("<ms>", r"\d+"), lines[0]), lines
                assert lines[10:12] == ["clicker: key 30 down for node 16", "clicker: key 30 up for node 16"], lines
                assert sum(line.startswith("clicker: pointer ") for line in lines) == 14, lines
                continue
            if name == "frame_tails":
                # The client checks ordered frame numbers and both ring
                # tails. At least one INFO must overtake its first frame.
                assert lines.pop() == "frame_tails: both presents and their shown tails passed"
                assert lines and any(line.endswith("received true") for line in lines), lines
                continue
            pattern = re.escape("\n".join(expected))
            for tag in ("n", "ms", "us", "ns", "MiB/s"):
                pattern = pattern.replace(f"<{tag}>", r"\d+")
            pattern = pattern.replace("<GiB/s>", r"\d+\.\d+").replace("<hex>", r"[a-f0-9]{64}")
            pattern = pattern.replace(re.escape("<Dawn's message>"), ".+")
            assert expected and re.fullmatch(pattern, "\n".join(lines)), (client, lines)
        if reference is not None:
            digests[f"src.tests.{name}.main"] = reference
    return digests


def direct(directory, versions):
    # The two-machine fixture starts with a one-byte role assignment.
    # Relay its actual peer streams locally, without an external link.
    start = runpy.run_path("tests/fs-peer.py")["start_peer"]
    for pair in zip(versions, reversed(versions)):
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp, ExitStack() as stack:
            peers = []
            for i, suffix in enumerate(pair):
                path = Path(tmp) / str(i)
                disk = path.with_suffix(".img")
                with disk.open("xb") as f:
                    f.truncate(256 << 20)
                binary = (directory / f"{DIRECT_LINK}{suffix}.bin").resolve().relative_to(Path.cwd())
                line = ("console=hvc0 share=garden driver_async_probe=virtio-pci peer=0 first=1 "
                        f"-- /garden/{binary} /garden/_build/apps/init.bin")
                vm, wire, log = start(stack, path, disk, line)
                wire.settimeout(20)
                assert wire.recv(1) == b"R", log.read_text()[-1600:]
                peers.append((vm, wire, log))
            left, right = (p[1] for p in peers)
            left.sendall(b"\x01")
            right.sendall(b"\x02")
            links = {left: right, right: left}
            while links:
                ready, _, _ = select.select(list(links), [], [], 25)
                assert ready, [p[2].read_text()[-900:] for p in peers]
                for wire in ready:
                    packet = wire.recv(65536)
                    if not packet:
                        links.clear()
                        break
                    links[wire].sendall(packet)
            for vm, _, log in peers:
                status = vm.wait(timeout=10)
                text = log.read_text()
                assert not status and ": fault:" not in text and "cell 0: exit 0:" in text, text[-1600:]
                assert "direct: idle" in text and "direct: ok" in text, text[-1600:]
            print("direct peers", pair, flush=True)


def prepare():
    # Check the optional system asset before starting hundreds of guest boots.
    font = ORIGIN.parent / "Noto-COLRv1.ttf"
    expected = "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c"
    if not font.is_file() or sha256(font.read_bytes()).hexdigest() != expected:
        raise SystemExit("Install the pinned emoji font as described in tests/noto/README.md")
    subprocess.run([*hello.MAKE, ORIGIN, hello.BUILD / "offer.bin", "_build/storeverify"], check=True)


def home_panel(directory, versions):
    reference = None
    for version in versions:
        binary = directory / f"{HOME_PANEL}{version}.bin"
        log = subprocess.check_output(
            ["./run.sh", "incognito=1", "fs=1", "fsclient=2", binary, ORIGIN / "fs.g.bin", ORIGIN / "done.bin"],
            stderr=subprocess.STDOUT, text=True, timeout=90)
        assert "bedrock: cell 0: exit 0:" in log and ": fault:" not in log, log[-1600:]
        lines = [line for line in log.splitlines() if line.startswith("home_panel:")]
        assert len(lines) == 24, lines
        assert lines[-6] == "home_panel: 2x cursor, map order, multiple rails and fullscreen return slots", lines
        assert lines[-5].startswith("home_panel: Share holds the selected hash"), lines
        assert lines[-4].startswith("home_panel: drawing review tracks identities"), lines
        assert lines[-3].startswith("home_panel: a pin matching Original"), lines
        assert lines[-2] == "home_panel: a trial and its private base are both visible", lines
        assert lines[-1] == "home_panel: a full store took one Stop", lines
        if reference is not None:
            assert lines == reference, lines
        reference = lines
        print("home_panel", binary, len(lines), "checks")
    return reference
