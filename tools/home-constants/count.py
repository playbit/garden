"""Count nonblank, non-comment lines. Keep whole functions together."""
from pathlib import Path
import re
import sys


def count(path, names=""):
    total = 0
    found = set()
    include = not names
    for line in path.read_text().splitlines():
        if m := re.match(r"^(fn|global|type|const|persist) (\w+)", line):
            include = not names or m[1] == "fn" and m[2] in names.split()
            if include:
                found.add(m[2])
        if include and line.strip() and not line.lstrip().startswith("--"):
            total += 1
    assert not set(names.split()) - found, (path, names)
    return total


def census(tree, trial):
    clock = tree / "sys/home/clock.g"
    appearance = tree / "sys/home/appearance.g"
    print("lines", tree)
    for label, path, names in [
        ("clock reader and validation", clock, "parse" if trial else "space parse number"),
        ("clock writer", clock, "compose"),
        ("clock publication", clock, "publish"),
        ("appearance reader and validation", appearance, "index parse" if trial else "parse"),
        ("hex field and display", appearance, "number hex"),
        ("appearance writer", appearance, "compose literal" if trial else "compose"),
        ("appearance publication", appearance, "write duplicate use_shown"),
        ("contrast", appearance, "legible"),
        ("dependency handling", appearance, "refresh replace") if trial else
        ("clock format tests", tree / "tests/home_clock.g", "formats refuses"),
    ]:
        print(label, count(path, names))
    if not trial:
        print("appearance format tests", count(tree / "tests/home_appearance.g", "formats refuses takes"))
    print("Home total for affected files", sum(count(tree / f"sys/{name}.g") for name in
          ["home", "home/settings", "home/clock", "home/appearance", "home/appearance/page"]))
    if trial:
        for name in ("checked", "actions", "checks", "picker", "clock_test", "observe", "fixed"):
            print(name, count(Path(__file__).parent / (name + ".g")))


if __name__ == "__main__":
    census(Path("src"), False)
    census(Path(sys.argv[1]), True)
