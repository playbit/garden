"""Independent stock and padded N7 builds. Run in an archived tree, passing the Git checkout."""
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import collect
import flat
import sample
from flat import OUT, binary, linker, relocate, report, test

MODES = ('stock', 'blocks')
HISTORY = {
    'sys.home': '6881b4aa 4cad9140 4bde03cf cd806388 4b9a9387 e8e02530 2eeb1ab4 87e0fca5 5bf97018'.split(),
    'sketch': '92a4f7d2 b77cf290 ac5f4ae7 14718310 973e584f 1bacff34 cd806388 2eeb1ab4'.split(),
}
# Consecutive app edits inside #456 and #423, before squash.
DEVELOPMENT = {
    'sys.home': 'e41da2ee 69945870 4e19b34d a7dc0257 9d92d552'.split(),
    'sketch': '7275a712 864b30a3 5a9ba87c cbf9ddfe'.split(),
}
EDITS = ('local', 'title', 'guard', 'add', 'literal', 'overflow')


def place(job):
    # Relative to cell_main. Round even the last, partial block so that
    # a change there can leave the literal pool in place.
    code = bytearray()
    positions = {}
    budget = job.end * 3 // 100
    for n, (i, (body, _)) in enumerate(job.funcs.items(), 1):
        positions[i] = len(code)
        code.extend(body)
        if n % 16 == 0 or n == len(job.funcs):
            gap = -len(code) % 512
            if gap <= budget:
                code.extend(bytes(gap))
                budget -= gap
    assert 0 <= len(code) - job.end <= job.end * 3 // 100
    return relocate.Layout(set(), positions, 0, len(code), {}, {}, bytes(code))


def cases():
    for app, commits in HISTORY.items():
        for rev in commits + DEVELOPMENT[app] + list(EDITS):
            yield app + '.' + rev, app, rev
    yield 'bench', 'tests.text', 'bench'
    yield 'bench.changed', 'tests.text', 'guard'


def sources(repo, tree, app, rev):
    shutil.copytree('src', tree)
    if app in HISTORY and rev in HISTORY[app] + DEVELOPMENT[app]:
        roots = ['sketch']
        if app == 'sys.home':
            roots += ['sys/home', 'sys/desktop']
        paths = []
        for root in roots:
            shutil.rmtree(tree / root)
            paths.extend(['src/' + root, 'src/' + root + '.g'])
        archive = subprocess.check_output(['git', '-C', repo, 'archive', rev, *paths])
        subprocess.run(['tar', '-x', '-C', tree.parent], input=archive, check=True)
        return

    def replace(name, before, after):
        path = tree / name
        data = path.read_text()
        assert data.count(before) == 1
        path.write_text(data.replace(before, after))

    if app == 'tests.text':
        replace('tests/text.g', 'fn main = {', sample.BENCH)
    home = app == 'sys.home'
    if rev in ('guard', 'overflow'):
        check = 'if off < 0 || off > data.len - n then return -1'
        extra = ''.join(f'if n == -{i} then return -1\n  ' for i in range(1, 33))
        replace('std/text/truetype.g', check, ('if n <= 0 || ' + check[3:]) if rev == 'guard' else extra + check)
    elif rev == 'local':
        if home:
            replace('sys/home.g', 'fn selectmachine m int = {',
                    'fn selectmachine m int = {\n  if m < 0 then return')
        else:
            replace('sketch/client.g', 'fn pick owner u64 = {',
                    'fn pick owner u64 = {\n  if owner == 0 then return')
    elif rev == 'add':
        entry = 'fn main boot rchan std.gateway.Boot = {' if home else 'fn main startup std.start.Grants = {'
        replace(app.replace('.', '/') + '.g', entry,
                'fn announce = print "starting\\n"\n\n' + entry + '\n  announce ()')
    elif rev in ('title', 'literal'):
        file = 'sys/home.g' if home else 'sketch/client.g'
        if rev == 'title':
            title = '"My Garden"' if home else '"Sketch"'
            replace(file, title, title[:-1] + '!"')
        else:
            message = 'home: missing display acknowledgement channel' if home else 'ui.title "Page full'
            replace(file, message, message + ' detail.' * 1024)


def build(peer, repo, order):
    compile_app = collect.compiler(peer)
    sdk, support = flat.objects('objects'), flat.objects('support')
    page = (linker.DIR / 'runtime.bin').read_bytes()
    target = (test.BUILD / 'target.bin').read_bytes()
    for label, app, rev in order:
        with tempfile.TemporaryDirectory(dir=OUT) as tmp:
            tree = Path(tmp) / 'src'
            sources(repo, tree, app, rev)
            compile_app(label, app, tree)
        job = report.read_input(label)
        layout = place(job)
        obj = relocate.rewrite(job, layout)
        data, table = linker.control(sdk + [obj] + support, page, False)
        counts = flat.verify(job, layout, data, table, target, page)
        assert len(data) <= linker.PROGRAM_MAX
        binary(label, 'blocks').write_bytes(data)
        print(label, len(job.funcs), job.end, len(layout.code) - job.end, dict(counts),
              sha256(job.flat).hexdigest(), sha256(data).hexdigest())


if __name__ == '__main__':
    collect.prepare()
    repo = Path(sys.argv[1]).resolve()
    jobs = list(cases())
    test.session(lambda peer: build(peer, repo, jobs), batch=True)
    # Only compare after both sessions have completed. The second session
    # regenerates all intermediate inputs, including the checked streams.
    again = [('again.' + label, app, rev) for label, app, rev in reversed(jobs)]
    test.session(lambda peer: build(peer, repo, again), batch=True)
    for label, _, _ in jobs:
        for mode in MODES:
            assert binary(label, mode).read_bytes() == binary('again.' + label, mode).read_bytes()
    print('reproduced', 2 * len(jobs), 'complete executables')
