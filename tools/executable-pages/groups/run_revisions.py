"""Time the two links, then exercise the complete files offline on Garden."""
from collections import defaultdict
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
import subprocess
import tempfile
from time import perf_counter_ns

from revisions import HISTORY, MODES, OUT, binary, cases, flat, linker, place, relocate, report, test
from execute import BUILD, display, instance, paths, wait
from timing import times


def builds(peer):
    sdk, support = flat.objects('objects'), flat.objects('support')
    page = (linker.DIR / 'runtime.bin').read_bytes()
    target = (test.BUILD / 'target.bin').read_bytes()
    objects = linker.bundle(sdk + [b''] + support)
    for app, commits in HISTORY.items():
        label = app + '.' + commits[-1]
        job = report.read_input(label)
        expected = {mode: binary(label, mode).read_bytes() for mode in MODES}
        samples = defaultdict(list)

        def timed(stage, fn, *args, **kwargs):
            start = perf_counter_ns()
            result = fn(*args, **kwargs)
            if trial >= 0:
                samples[stage].append((perf_counter_ns() - start) / 1e6)
            return result

        for trial in range(-1, 6):
            dest = OUT / 'timed.in'
            timed('export', subprocess.run, [test.BUILD / 'export', '--program', 'src', app + '.main', dest],
                  check=True)
            stream = dest.read_bytes()
            assert stream == (OUT / (label + '.in')).read_bytes()
            assert timed('guest', linker.link, peer, target, stream, objects, page,
                         writer=job.flat[4] & 1) == job.flat
            for mode in MODES if trial % 2 == 0 else reversed(MODES):
                obj = job.elf
                if mode == 'blocks':
                    layout = timed('place', place, job)
                    obj = timed('rewrite', relocate.rewrite, job, layout)
                data, table = timed(mode, linker.control, sdk + [obj] + support, page, False)
                assert data == expected[mode]
                if mode == 'blocks':
                    timed('verify', flat.verify, job, layout, data, table, target, page)
        for stage, values in samples.items():
            print(app, stage, 'ms', times(values))


@contextmanager
def desktop(home):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        with instance(Path(tmp), BUILD) as (_, console, garden):
            try:
                garden('boot', 'offscreen=1', 'network=0', 'service=0', 'home=0', 'gateway=1',
                       'source=2', 'gpu=3', home, '_build/apps/gateway.g.bin',
                       '_build/apps/source.bin', '_build/apps/gpu.g.bin')
                wait(lambda: 'home: on screen' in console.read_text(), 'Home frame')
                yield garden
                log = console.read_text()
                assert ': fault:' not in log and 'cc-service: build' not in log
            except BaseException:
                print(console.read_text(errors='replace')[-2000:])
                raise


def launch(garden, *clients):
    for n, client in enumerate(clients, 1):
        key = sha256(client.read_bytes()).hexdigest()
        assert key in garden('push', client)
        response = garden('start', key, f'client{n}', 'client')
        assert 'first frame' in response, response
        wait(lambda: garden('tree').count('512x512 image') >= n, 'Sketch canvases')


def applications():
    for label, app, _ in cases():
        if app == 'tests.text':
            continue
        for mode in MODES:
            print('running', label, mode)
            image = binary(label, mode)
            if app == 'sys.home':
                with desktop(image):
                    pass
            else:
                with desktop('_build/apps/home.g.bin') as garden:
                    launch(garden, image)
    for mode in MODES:
        home = binary('sys.home.' + HISTORY['sys.home'][-1], mode)
        sketch = binary('sketch.' + HISTORY['sketch'][-1], mode)
        with desktop(home) as garden:
            launch(garden, sketch, binary('sketch.guard', mode))
            with desktop(binary('sys.home.guard', mode)):
                assert garden('tree').count('512x512 image') >= 2
        print('overlap passed', mode)


def frames():
    for app, commits in HISTORY.items():
        samples = defaultdict(list)
        for trial in range(6):
            for mode in MODES if trial % 2 == 0 else reversed(MODES):
                ms = display(app + '.' + commits[-1], mode)
                print('frame', app, trial, mode, ms)
                samples[mode].append(ms)
        for mode in MODES:
            print(app, mode, 'frame ms', times(samples[mode]))


def outlines():
    samples = defaultdict(list)
    for trial in range(10):
        for mode in MODES if trial % 2 == 0 else reversed(MODES):
            count, ns = paths('bench', mode)
            assert count == 2160000
            samples[mode].append(ns)
            print('paths', trial, mode, ns)
    for mode in MODES:
        assert paths('bench.changed', mode)[0] == 2160000
        print(mode, 'ns/path', times(samples[mode]))
    print('paired %', times([100 * (b / a - 1) for a, b in zip(samples['stock'], samples['blocks'])]))


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    test.session(builds, batch=True)
    outlines()
    frames()
    applications()
