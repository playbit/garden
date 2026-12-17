import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

d = Path("_build/prep")
for mode in sys.argv[1:]:
    with tempfile.TemporaryDirectory(dir=d) as tmp:
        tree = Path(tmp) / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))

        def edit(file, *changes, tree=tree):
            p = tree / file
            s = p.read_text()
            for a, b in changes:
                assert s.count(a) == 1, (a, s.count(a))
                s = s.replace(a, b)
            p.write_text(s)

        edit(
            "sys/home/files.g",
            (
                "fn ask pane ref Browser, action Action = {",
                "global began MonoTime\n\nfn ask pane ref Browser, action Action = {\n  began = monotime ()",
            ),
        )
        if "after" in mode:
            edit(
                "sys/home/real.g",
                (
                    'gateway.SourceOnDemand 0 "" where "" "" ""',
                    'gateway.SourceOnDemand 0 "" where name other ""',
                ),
                (
                    'gateway.SourceHash gateway.SOURCE_BUILD_PINNED "" where name "" ""',
                    'gateway.SourceBuild gateway.SOURCE_BUILD_PINNED "" where name other ""',
                ),
            )
            edit(
                "sys/home/files.g",
                (
                    'real.queue real.AskOnDemand (-1) "" (fs.shared.hex hash) ""',
                    'real.queue real.AskOnDemand (-1) "std.open_file.OpenFile" (fs.shared.hex hash) (fs.shared.hex (sourceof std.open_file.OpenFile))',
                ),
                (
                    'real.queue real.AskOpener 0 "std.open_file.OpenFile" (fs.shared.hex hash) ""',
                    'real.queue real.AskOpener 0 "std.open_file.OpenFile" (fs.shared.hex hash) (fs.shared.hex (sourceof std.open_file.OpenFile))',
                ),
            )
        edit(
            "sys/home/drawings.g",
            (
                "  let binding = if let b = resolve selected.entry",
                "  let start = monotime ()\n  let binding = if let b = resolve selected.entry",
            ),
            ("  let opener = try decode", "  let checkedat = monotime ()\n  let opener = try decode"),
            (
                "  if let child = spawn prog opener args then {",
                "  let granted = monotime ()\n  if let child = spawn prog opener args then {\n    let spawned = monotime ()",
            ),
            (
                "    let shown = present active i (clone views)",
                "    let readyat = monotime ()\n    let shown = present active i (clone views)",
            ),
            (
                "    active.views = Some views",
                r"""    let shownat = monotime ()
    print "TRACE times " ((start - files.began) / 1us) " " ((checkedat - start) / 1us) " " ((granted - checkedat) / 1us) " " ((spawned - granted) / 1us) " " ((readyat - spawned) / 1us) " " ((shownat - readyat) / 1us) " " ((shownat - files.began) / 1us) "\n"
    active.views = Some views""",
            ),
        )
        if "after" in mode:
            edit(
                "sys/home/drawings.g",
                (
                    """    let binding = if let b = resolve files.source then b else return fs.Offline, fs.FileInfo { }
    if !ap.equal binding.argument (sourceof std.open_file.OpenFile) then return fs.Unavailable, fs.FileInfo { }""",
                    """    -- Retention already checked the declaration for this H.""",
                ),
            )
        if "gap" in mode:
            edit(
                "sys/home/drawings.g",
                (
                    "  let checkedat = monotime ()",
                    r"""  if files.pending == files.Open && std.ap.equal selected.entry files.source then {
    print "TRACE before spawn\n"
    std.time.sleep 4500ms
    let again = if let b = resolve selected.entry then b else return fs.Offline
    if !ap.equal again.argument binding.argument || !ap.equal again.code binding.code then return fs.Unavailable
  }
  let checkedat = monotime ()"""
                    if "after" in mode
                    else r"""  if files.pending == files.Open && std.ap.equal selected.entry files.source then {
    print "TRACE before spawn\n"
    std.time.sleep 4500ms
  }
  let checkedat = monotime ()""",
                ),
            )
        edit(
            "std/scene/host.g",
            (
                "      clients[k].presented = true",
                r"""      if !clients[k].listed && clients[k].cell >= 0x80000000 then print "TRACE present " ((monotime () - sys.home.files.began) / 1000ns) "\n"
      clients[k].presented = true""",
            ),
        )
        path = Path(
            subprocess.check_output(
                ["gmake", "-s", "runtime-app", f"APP_SRC={tree}", "APP=sys.home.drawings.main"],
                text=True,
            ).splitlines()[-1]
        )
        assert path.name.startswith("runtime-app.")
        shutil.copyfile(path / "app.bin", d / (mode + ".bin"))
        shutil.rmtree(path)
        print(mode, flush=True)
