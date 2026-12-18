"""Run each complete binary in its own disposable Garden with stock supporting programs."""
from hashlib import sha256
from pathlib import Path
import re
import runpy
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns

from flat import BENCH, CLIENTS, EDITS, MODES, WORLD, binary
from desktop_case import BUILD, wait

instance = runpy.run_path('tests/source-runtime.py')['instance']


def boot(*args):
    log = subprocess.check_output(['./run.sh', 'incognito=1', *args], stderr=subprocess.STDOUT,
                                  text=True, timeout=120)
    assert ': fault:' not in log and 'cc-service:' not in log, log[-1800:]
    return log


def display(label, mode):
    app = binary(label, mode)
    if label == WORLD:
        log = boot('compositor=0', 'gpu=1', 'frames=2', app, '_build/apps/gpu.g.bin')
        assert 'mask, occlusion and perspective passed' in log, log[-1800:]
        return
    if label == 'sys.compositor':
        log = boot('compositor=0', 'gpu=2', app, '_build/tests/gpu_ask.g.bin', '_build/apps/gpu.g.bin')
        assert 'a frame showed them as an image, nothing refused' in log, log[-1800:]
        return
    home = label.startswith('sys.home')
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        with instance(Path(tmp), BUILD) as (_, console, garden):
            start = perf_counter_ns()
            garden('boot', 'offscreen=1', 'network=0', 'service=0', 'home=0', 'gateway=1',
                   'source=2', 'gpu=3', app if home else '_build/apps/home.g.bin',
                   '_build/apps/gateway.g.bin', '_build/apps/source.bin', '_build/apps/gpu.g.bin')
            wait(lambda: 'home: on screen' in console.read_text(), 'Home frame')
            if not home:
                key = sha256(app.read_bytes()).hexdigest()
                assert key in garden('push', app)
                start = perf_counter_ns()
                result = garden('start', key, 'sample', 'client')
                assert 'first frame' in result, result
                if label in ('sketch', 'local', 'sketch.changed'):
                    wait(lambda: '512x512 image' in garden('tree'), 'Sketch canvas')
                if label == 'sys.ui_gallery':
                    wait(lambda: 'gallery: on screen' in console.read_text(), 'Gallery')
                if label == 'tests.ui_demo':
                    wait(lambda: 'ui_demo: on screen' in console.read_text(), 'UI Demo')
            elapsed = perf_counter_ns() - start
            log = console.read_text()
            assert ': fault:' not in log and 'cc-service: build' not in log, log[-1800:]
            return elapsed / 1e6


def paths(label, mode):
    log = boot(binary(label, mode))
    assert 'bedrock: cell 0: exit 0:' in log and 'component cycle passed' in log, log[-1800:]
    assert ('reader -1\n' if label.endswith('.changed') else 'reader 0\n') in log
    batches = re.findall(r'^paths (\d+) (\d+)$', log, re.M)
    assert len(batches) == 6 and int(batches[0][0]) > 0
    assert all(int(n) == (i + 1) * int(batches[0][0]) for i, (n, _) in enumerate(batches))
    return int(batches[-1][0]), median(int(ns) / 10000 for _, ns in batches[1:])


def outlines():
    counts = set()
    samples = {mode: [] for mode in MODES}
    for trial in range(10):
        order = MODES[trial % 5:] + MODES[:trial % 5]
        for mode in order if trial < 5 else reversed(order):
            count, ns = paths(BENCH[0], mode)
            counts.add(count)
            samples[mode].append(ns)
            print('paths ns', trial, mode, count, ns)
    for mode in MODES:
        counts.add(paths(BENCH[1], mode)[0])
        values = samples[mode]
        change = [100 * (v / stock - 1) for v, stock in zip(values, samples['stock'])]
        print(mode, 'ns/path median min max', median(values), min(values), max(values),
              'paired percent', median(change), min(change), max(change))
    assert len(counts) == 1


def applications():
    for label in (*CLIENTS, *EDITS, WORLD):
        for mode in MODES:
            print('running', label, mode, flush=True)
            print('passed', label, mode, display(label, mode), flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    outlines()
    applications()
