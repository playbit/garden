"""Separate diagnostic build. Hold the checked table live to sample its RAM charge."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from guest import build
from run import prepare

sys.path.insert(0, "tests")
from importlib import import_module
home = import_module("home-drawings")


def sample(binary):
    with tempfile.TemporaryDirectory() as profile:
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(256 << 20)
        link = home.BUILD / (home.NAME + ".store.img")
        link.symlink_to(disk)
        try:
            home.garden("boot", "background=1", "network=0", "service=0", "gateway=1",
                        binary, "_build/apps/gateway.g.bin")
            for marker in ("clock", "palette"):
                home.wait_console("sample " + marker, timeout=15)
                print(marker, home.garden("cells"), flush=True)
                assert "done " + marker not in home.CONSOLE.read_text()
            home.wait_console("done palette", timeout=15)
        finally:
            subprocess.run([home.BUILD / "garden", "halt", "-n", home.NAME], timeout=30)
            link.unlink(missing_ok=True)


def probe(folder, mode):
    tree = prepare(folder, mode)
    driver = '''fn pause name str = {
  print "sample " name "\\n"
  let until_time = monotime () + 2sec
  while monotime () < until_time { }
  print "done " name "\\n"
}

'''
    if mode == "g":
        target = "  let tokens = tree.input.tokens"
        path = tree / "sys/home/checked.g"
        s = path.read_text()
        assert s.count(target) == 1
        path.write_text(s.replace(target, '  tests.held.pause (if tree.definitions.len == 1 then "clock" else "palette")\n' + target))
        driver += '''fn main = {
  assert (sys.home.checked.check checks.CLOCK).items.len == 1
  assert (sys.home.checked.check checks.REFERENCE).items.len == 7
  let end = monotime () + 2sec
  while monotime () < end { }
}
'''
    else:
        driver += '''fn main = {
  let c = sys.home.clock.parse "offset_minutes = -480\\n"
  pause "clock"
  assert c.offset == -480
  let p = sys.home.appearance.parse "window = #1E1E1E\\ntext = #F0F0F0\\naccent = #2F6FD0\\ndesktop = #101418\\ntitle = #C8CDD2\\nsky = #26323C\\nhighlight = #2F6FD0\\n"
  pause "palette"
  assert p.palette.accent == 0x2F6FD0
  let end = monotime () + 2sec
  while monotime () < end { }
}
'''
    (tree / "tests/held.g").write_text(driver)
    return build(tree, "tests.held.main", folder / "held")


if __name__ == "__main__":
    for mode in ("text", "g"):
        folder = Path(tempfile.mkdtemp(dir="_build")).resolve().relative_to(Path.cwd())
        sample(probe(folder, mode))
