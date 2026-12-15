#!/usr/bin/env python3
"""Check the refusal-to-sleep protocol independently of the guest transport."""
from itertools import product


def check(caller, full, refunds, releases, broken=None):
    # Each action is serialized by Bedrock. A full CQ holds an older item.
    # There is one outstanding disk denial, with no other cause of progress.
    epoch = observed = 1
    ticket = observed if caller == "direct" else None
    armed = pending = delivered = asleep = False
    for step, count in zip(("cleanup", "result", "arm", "sleep", "drain"), releases):
        epoch += count
        if armed and ticket != epoch:
            pending, armed = True, False
        if step == "cleanup" and caller == "direct":
            before = epoch
            # Advance the shared observation for other waiters. Only
            # the caller can discount its own serialized cleanup.
            epoch += refunds
            if broken == "sample late" or (broken != "count refund" and observed == before):
                ticket = epoch
        elif step == "result" and caller == "owner":
            # The owner hands off the observation in ACK, even if delivered late.
            ticket = epoch if broken == "resample ACK" else observed
        elif step == "arm":
            assert ticket is not None
            if ticket != epoch:
                pending = True
            else:
                armed = True
        elif step == "sleep":
            asleep = not (delivered or full)
        elif step == "drain":
            full = False
        if pending and not full:
            assert not delivered, "duplicate indication"
            pending, delivered, asleep = False, True, False
    if any(releases):
        return delivered and not (armed or pending or asleep)
    # Once an older queue entry drains, WAIT may park again.
    return armed and not (pending or delivered)


if __name__ == "__main__":
    cases = 0
    for caller, full, releases in product(("direct", "owner"), (False, True),
                                          product(range(3), repeat=5)):
        for refunds in ((0, 1, 300) if caller == "direct" else (0,)):
            assert check(caller, full, refunds, releases), (caller, full, refunds, releases)
            cases += 1
    assert not check("direct", False, 2, (0,) * 5, "count refund")
    assert not check("direct", False, 2, (1, 0, 0, 0, 0), "sample late")
    assert not check("owner", True, 0, (0, 1, 0, 0, 0), "resample ACK")
    print(f"{cases} schedules passed. All three broken protocols failed.")
