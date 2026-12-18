"""Repeat the same desktop test with a finer observation of Sketch's canvas."""
from contextlib import contextmanager
import runpy
import re
import time

import run

ordinary = run.execution.wait
instance = runpy.run_path('tests/source-runtime.py')['instance']


@contextmanager
def observed(*args):
    with instance(*args) as (name, console, garden):
        def measure(op, *params):
            result = garden(op, *params)
            if op == 'start':
                match = re.search(r'(\d+) us after the load', result)
                assert match, result
                print('frame_us', match[1], flush=True)
            return result
        yield name, console, measure


def wait(probe, what):
    if what != 'Sketch canvas':
        return ordinary(probe, what)
    deadline = time.monotonic() + 30
    polls = 0
    while time.monotonic() < deadline:
        polls += 1
        if probe():
            print('polls', polls, flush=True)
            return
        time.sleep(.002)
    raise RuntimeError(what)


if __name__ == '__main__':
    run.execution.wait = wait
    run.suite.OUT = run.OUT
    for sample in range(11):
        for suffix in (('', '.control') if sample % 2 else ('.control', '')):
            run.execution.trial(observed, sample, suffix)
