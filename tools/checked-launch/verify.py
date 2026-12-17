import re
from pathlib import Path

r = Path(__file__).parent
expected = None
for case in ("p0", "p1", "v0", "v1"):
    p = r / "evidence" / case

    def log(phase, p=p):
        return (p / (phase + ".log")).read_text()

    out = (r / (case + ".txt")).read_text()
    assert "\npassed\n" in out
    assert "midflight moved main" in out
    assert out.count("kept original") == 4
    assert [
        log(phase).count("cc-service: build ")
        for phase in (
            "coldboot",
            "cold",
            "restartboot",
            "restart",
            "changed",
            "comment",
            "moved",
            "drop",
            "absent",
        )
    ] == [1, 1, int(case[0] == "v"), int(case[0] == "v"), 1, 0, 0, 0, 0]
    assert log("gap").count("TRACE walk collect ") == 3
    assert (
        log("gap").index("TRACE before spawn")
        < log("gap").index("TRACE walk collect")
        < log("gap").index("-home.bin#")
    )
    assert log("gap").count("cc-service: build ") == int(case != "p1")
    assert len(list(p.glob("Other*.log"))) == 2
    assert len(list(p.glob("Original*.log"))) == 1
    for other in p.glob("Other*.log"):
        content = other.read_text()
        assert "cc-service: build " not in content and "-home.bin#" not in content
    warm = [log("warm" + str(i)) for i in range(5)]
    for w in warm:
        assert "cc-service: build " not in w and w.count("TRACE walk ") == int(case[1] == "0")
        assert "TRACE present " in w and "-home.bin#" in w
    if case[1] == "1":

        def result(l):
            return re.search(r"TRACE result H=(\w{64}) D=(\w{64}) P=(\w{64}) B=(\w{64})", l).groups()

        assert log("cold").count("TRACE walk sketch.window.main ") == 1
        assert "TRACE local receipt" in log("cold")
        if case == "p1":
            [probe] = p.glob("Original*.log")
            assert result(probe.read_text()) == result(log("retained"))
            assert "TRACE local receipt" in probe.read_text()
            assert "TRACE authenticated receipt" in log("retained")
        entry = result(log("cold"))
        expected = expected or entry
        assert entry == expected and all(result(w) == entry for w in warm)
        for phase in ("restart", "moved", "gap"):
            assert entry == result(log(phase))
        comment = result(log("comment"))
        changed = result(log("changed"))
        assert comment[0] != entry[0] and comment[1:] == entry[1:]
        assert changed[1] == entry[1] and all(changed[i] != entry[i] for i in [0, 2, 3])
        assert "TRACE pin refused" in log("absent") and "TRACE pin refused" in log("drop")
        assert "TRACE held publication" in log("gap").split("TRACE before spawn")[0]
        assert "cc-service: build " not in log("gap").split("TRACE before spawn")[1]
        assert "TRACE scan " not in "".join(
            log(k) for k in ["cold", "restart", "comment", "changed", "gap", "moved"]
        )
        assert all("TRACE declaration refused" in x.read_text() for x in p.glob("Other*.log"))
    print(case, "ok")
print("checked opening", *expected)
