import shutil
import subprocess
from pathlib import Path

d = Path("_build/prep")
t = d / "gateway-src"
shutil.copytree("src", t, ignore=shutil.ignore_patterns("c", "tests", ".base"), dirs_exist_ok=True)
p = t / "sys/gateway/home.g"
s = p.read_text().replace(
    "30 => p.len >= 8 && load u32 p 4 == gateway.SOURCE_RUNTIME | gateway.SOURCE_IF_ROOT",
    """30 => p.len >= 8 && (load u32 p 4 == gateway.SOURCE_RUNTIME | gateway.SOURCE_IF_ROOT || management && p.len == source.HEADER && load u32 p 4 == gateway.SOURCE_BUILD_PINNED && p[192] != 0 && p[784] != 0)""",
)
assert "p[784]" in s
p.write_text(s)
p = t / "sys/gateway/service/source.g"
s = p.read_text().replace(
    "  if op == 0 || op > LAST_OP",
    """  if (op == 33 || op == BUILD && load u32 payload 4 == std.gateway.SOURCE_BUILD_PINNED) && payload[192] != 0 && (out.homeGeneration == 0 || !home.management) then {
    done out (u32 std.gateway.MsgSource) INVALID
    return
  }
  if op == 0 || op > LAST_OP""",
)
p.write_text(s)
b = Path(
    subprocess.check_output(
        ["gmake", "-s", "runtime-app", "APP_SRC=" + str(t), "APP=sys.gateway.main"], text=True
    ).splitlines()[-1]
)
shutil.copyfile(b / "app.bin", d / "gateway.bin")
