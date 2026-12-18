"""Time the compiler stages separately from the in-cell runs."""
from hashlib import sha256
from statistics import median
import subprocess
from time import perf_counter_ns

from flat import MODES, OUT, WORLD, binary, linker, objects, relocate, report, test


def times(samples):
    return '/'.join(f'{v:.3f}' for v in (median(samples), min(samples), max(samples)))


def measure(peer):
    sdk, support = objects('objects'), objects('support')
    page = (linker.DIR / 'runtime.bin').read_bytes()
    target = (test.BUILD / 'target.bin').read_bytes()
    inputs = linker.bundle(sdk + [b''] + support)
    for label in ('sketch', 'sys.home', WORLD):
        samples = {}
        roots = report.FONT if label == WORLD else report.TEXT

        def timed(name, function, *args, **kwargs):
            start = perf_counter_ns()
            result = function(*args, **kwargs)
            if trial >= 0:
                samples.setdefault(name, []).append((perf_counter_ns() - start) / 1e6)
            return result

        source = (OUT / (label + '.in')).read_bytes()
        expected = {m: binary(label, m).read_bytes() for m in MODES}
        for trial in range(-1, 5):
            exporters = (test.BUILD / 'export', OUT / 'export')
            for tool in exporters if trial % 2 else reversed(exporters):
                dest = OUT / 'timed.in'
                timed(str(tool), subprocess.run, [tool, '--program', 'src', label + '.main', dest],
                      stdout=subprocess.PIPE, check=True)
                assert dest.read_bytes() == source
            result = timed('N7', linker.link, peer, target, source, inputs, page,
                           writer=expected['stock'][4] & 1)
            assert result == expected['stock']
            job = timed('read', report.read_input, label)
            for mode in MODES[trial:] + MODES[:trial]:
                obj = job.elf
                if mode != 'stock':
                    layout = timed(mode + ' place', relocate.place, job, roots, mode)
                    obj = timed(mode + ' object', relocate.rewrite, job, layout)
                data, table = timed(mode + ' host', linker.control, sdk + [obj] + support, page, False)
                assert data == expected[mode]
                if mode != 'stock':
                    timed(mode + ' verify', relocate.verify, job, layout, data,
                          {k.encode(): v for k, v in table.items()})
                    if trial >= 0:
                        cost = samples[mode + ' place'][-1] + samples[mode + ' object'][-1]
                        samples.setdefault(mode + ' transform', []).append(cost)
                if mode == 'packed':
                    start = table['cell_main'][0] - linker.BASE + layout.begin
                    length = (layout.stop - layout.begin) // report.PAGE * report.PAGE
                    known = expected[mode][start:start + length]
                    digest = sha256(known).digest()
                    view = memoryview(data)[start:start + length]
                    t = perf_counter_ns()
                    for _ in range(1000):
                        assert sha256(view).digest() == digest and view.tobytes() == known
                    if trial >= 0:
                        samples.setdefault('match us', []).append((perf_counter_ns() - t) / 1e6)
        samples['identity delta'] = [a - b for a, b in zip(samples[str(OUT / 'export')],
                                                          samples[str(test.BUILD / 'export')])]
        for name, values in samples.items():
            print(label, name, times(values))


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    test.session(measure, batch=True)
