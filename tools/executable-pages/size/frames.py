"""Time the first visible Sketch canvas in a disposable EL0 guest."""
from hashlib import sha256
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
from time import perf_counter_ns

import run
from desktop_case import BUILD, wait

OUT = run.OUT
TREE = OUT / 'canvas-src'


def insert(name, before, code):
    path = TREE / 'sys' / name
    source = path.read_text()
    assert source.count(before) == 1
    path.write_text(source.replace(before, code + before))


def prepare(peers):
    # These two EL0 processes share one VM's CNTVCT_EL0 counter.
    shutil.copytree('src', TREE, dirs_exist_ok=True)
    insert('gateway/service/cache.g', '  let r = ask state out q (if kind == PUSH', '''
  let began = if start then cpuTicks () else 0
''')
    insert('gateway/service/cache.g', '    emit out (u32 gateway.MsgStarted)', '''
    print "canvas start " result " " began " " (cpuHz ()) "\\n"
''')
    insert('desktop.g', 'fn treewrite ', '''
global measured bool = false
''')
    insert('desktop.g', '  add treeus took', '''
  if !measured then {
    let published = cpuTicks ()
    for i in 0..count {
      let r = ref f.frame.rows[i].tree
      if r.node.kind == std.scene.Box && r.node.paint == std.scene.ImagePaint && r.visw == 512 && r.vish == 512 then {
        measured = true
        print "canvas end " r.cell " " published "\\n"
        break
      }
    }
  }
''')
    files = run.objects('objects') + [b''] + run.objects('support')
    target = (run.test.BUILD / 'target.bin').read_bytes()
    page = (run.linker.DIR / 'runtime.bin').read_bytes()
    for app in ('sys.home', 'sys.gateway'):
        path = OUT / f'{app}.canvas.in'
        subprocess.run([run.suite.EXPORT, '--program', TREE, app + '.main', path], check=True)
        for peer, tag in zip(peers, ('base', 'one')):
            image, _ = run.linker.compare(peer, target, path, files, page)
            (OUT / f'{app}.canvas.{tag}.bin').write_bytes(image)


def trial(instance, sample, tag):
    def binary(app):
        return OUT / f'{app}.{tag}.bin'

    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        with instance(Path(tmp), BUILD) as (_, console, garden):
            t = perf_counter_ns()
            garden('boot', 'offscreen=1', 'network=0', 'service=0', 'home=0', 'gateway=1',
                   'source=2', 'gpu=3', binary('sys.home.canvas'), binary('sys.gateway.canvas'),
                   '_build/apps/source.bin', binary('sys.gpu'))
            wait(lambda: 'home: on screen' in console.read_text(), 'Home frame')
            home = perf_counter_ns() - t
            key = sha256(binary('sketch').read_bytes()).hexdigest()
            assert key in garden('push', binary('sketch'))
            result = garden('start', key, 'sketch', 'client')
            assert 'first frame' in result, result
            wait(lambda: 'canvas end ' in console.read_text(), 'Canvas event')
            tree = garden('tree')
            log = console.read_text()
            assert ': fault:' not in log and 'cc-service: build' not in log, log[-1200:]
            (cell, start, hz), = re.findall(r'canvas start (\d+) (\d+) (\d+)', log)
            (client, end), = re.findall(r'canvas end (\d+) (\d+)', log)
            assert client == cell and int(end) > int(start)
            assert re.search(rf'cell/{cell}/node/\d+ box .* visible \S+ 512x512 image', tree), tree
    print(json.dumps(dict(sample=sample, tag=tag, home_ns=home, ticks=int(end)-int(start),
                          hz=int(hz))), flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    run.session(prepare)
    instance = runpy.run_path('tests/source-runtime.py')['instance']
    for sample in range(321):
        for tag in (('base', 'one') if sample % 2 else ('one', 'base')):
            trial(instance, sample, tag)
