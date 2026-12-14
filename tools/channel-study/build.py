"""Build isolated G programs and a diagnostic image without editing Garden."""
from pathlib import Path
import shutil
import subprocess
import sys

out = Path('_build/investigation')
out.mkdir(parents=True, exist_ok=True)


def replace(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)


if sys.argv[1:] == ['probe']:
    c = Path('bedrock/cell.c').read_text()
    c = replace(c, 'static void lend_end(struct cell* c);',
                '#include "tools/channel-study/probe.h"\nstatic void lend_end(struct cell* c);')
    c = replace(c, 'case VM_EXIT_DOORBELL:   cell_drain(c);',
                'case VM_EXIT_DOORBELL:   bells++; cell_drain(c);')
    pos = c.index('    switch (s->op)', c.index('static int64_t dispatch(struct cell* c, const struct sys_slot* s) {'))
    c = c[:pos] + '''    if (s->op == SYS_OP_NOP) sample(c);
    if (s->op == SYS_OP_CHANNEL_CREATE) creates++;
''' + c[pos:]
    c = replace(c, 'slot->result = dispatch(c, &s);', '''slot->result = dispatch(c, &s);
            if (s.op == SYS_OP_MSG_SEND) {
                if ((int64_t)slot->result < 0) {
                    refused++;
                } else {
                    sends++;
                    payload_bytes += s.c;
                    child_sends += c->index != 0;
                }
            }''')
    c = replace(c, '    vm_destroy(&c->vm);', r'''    vm_destroy(&c->vm);
    print_str(BEDROCK_STDERR, "REAPED_NS ");
    print_u64(BEDROCK_STDERR, cpu(-1));
    print_str(BEDROCK_STDERR, "\n");''')
    (out / 'cell.c').write_text(c)
    sys.exit()

tree = out / 'src'
shutil.copytree('src', tree, dirs_exist_ok=True)


cpu_only = sys.argv[1:] == ['cpu']


def program(mode):
    # Generate the same hot loop for all placements. Each worker is alive
    # between markers. Every returned sequence number must match.
    body = []
    functions = ['fn mark -> int = cpuTicks ()']
    for name, width, batch, choice in [
        ('ping', 8, 1, False), ('burst', 8, 8, False), ('choice', 8, 1, True),
        ('large', 4000, 1, False), ('bulk', 4000, 8, False), ('split', 2048, 2, False)
    ]:
        if cpu_only and name != 'ping':
            continue
        typ = 'int' if width == 8 else f'arr {width // 8} int'
        depth = ' 8' if name in ('burst', 'bulk') else ''
        n = (200000 if mode == 'local' else 4000) // batch
        if cpu_only:
            n = 5000000 if mode == 'local' else 64000
        if width > 8 and mode == 'local':
            n //= 10
        functions.append(f'''
fn echo_{name} input rchan {typ}, output wchan {typ} = {{
  for v in input {{ try send output v }}
}}
''')
        worker = f'echo_{name} rx back'
        start = (f'let child = try spawn cell {worker}' if mode == 'cross'
                 else f'let child = spawn coro {worker}')
        finish = 'drop child' if mode == 'cross' else 'try await child'
        init = '' if width == 8 else f'var data = {typ}'
        if width == 8:
            send = 'try send tx seq'
            check = 'assert try recv inbox == seq'
        else:
            last = width // 8 - 1
            send = f'data[0] = seq\n      data[{last}] = 17 - seq\n      try send tx data'
            check = f'let v = try recv inbox\n      assert v[0] == seq && v[{last}] == 17 - seq'
        if choice:
            send = 'select { send tx seq => { }; recv inbox _ => panic "early reply" }'
            check = 'select { recv inbox got => assert got == seq }'
        if name in ('burst', 'bulk'):
            loop = f'''for j in 0..8 {{
      let seq = i * 8 + j
      {send}
    }}
    for j in 0..8 {{
      let seq = i * 8 + j
      {check}
    }}'''
        elif name == 'split':
            # Two successive 2 KiB echoes are one logical round trip.
            loop = f'''for j in 0..2 {{
      let seq = i * 2 + j
      {send}
      {check}
    }}'''
        else:
            loop = f'''let seq = i
    {send}
    {check}'''
        functions.append(f'''
fn run_{name} = {{
  let tx, rx = channel {typ}{depth}
  let back, inbox = channel {typ}{depth}
  {start}
  {init}
  var t = 0
  for i in 0..{n + 32} {{
    if i == 32 then t = mark ()
    {loop}
  }}
  let elapsed = mark () - t
  print "RESULT {name} {n} " elapsed " " (cpuHz ()) "\\n"
  drop tx
  for _ in inbox {{ panic "extra reply" }}
  {finish}
}}
''')
        body.append(f'run_{name} ()')
    if not cpu_only and mode != 'cross':
        for label, depth in [('empty', ''), ('eight', ' 8')]:
            count = 5000 if mode == 'local' else 128
            make = '\n    '.join(f'let w{i}, r{i} = channel int{depth}' for i in range(16))
            drop = '\n    '.join(f'drop w{i}\n    drop r{i}' for i in range(16))
            functions.append(f'''
fn life_{label} = {{
  var opening = 0
  var closing = 0
  var t = 0
  for j in 0..{count + 2} {{
    if j == 2 then t = mark ()
    let a = cpuTicks ()
    {make}
    let b = cpuTicks ()
    {drop}
    let c = cpuTicks ()
    if j >= 2 then {{
      opening = opening + b - a
      closing = closing + c - b
    }}
  }}
  let elapsed = mark () - t
  print "RESULT {label} {count * 16} " elapsed " " (cpuHz ()) " " opening " " closing "\\n"
  let a = mark ()
  let w, r = channel int{depth}
  let b = mark ()
  print "RESULT held_{label} 1 " (b - a) " " (cpuHz ()) "\\n"
  drop w
  drop r
}}
''')
            body.append(f'life_{label} ()')
    return '\n'.join(functions) + '\nfn main = {\n  ' + '\n  '.join(body) + '\n  print "study ok\\n"\n}\n'


for mode in ('local', 'forced', 'cross'):
    d = out / (('cpu-' if cpu_only else '') + mode)
    d.mkdir(exist_ok=True)
    (tree / 'tests/study.g').write_text(program(mode))
    shutil.copy(tree / 'tests/study.g', d)
    c = subprocess.check_output(['_build/lang', 'build', tree, 'tests.study.main'], text=True)
    if mode == 'forced':
        p = c.index('G_RT int64_t g_chan_new(')
        c = c[:p] + 'static int g_promote(struct g_chan* ch);\n' + c[p:]
        c = replace(c, '    ch->live = 1;\n    return i;', '''    ch->live = 1;
    if (!g_promote(ch) || !ch->bedrock || !ch->bedrock_w || !ch->bedrock_r)
        G_FAIL("did not force Bedrock\\n");
    return i;''')
    pos = c.index('static int64_t f_mark(void) {')
    end = c.index('\n}', pos)
    c = c[:pos] + '''static int64_t f_mark(void) {
    static int active;
    uint64_t t = cell_ticks();
    if (hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0)) G_FAIL("marker failed\\n");
    active = !active;
    return (int64_t)(active ? cell_ticks() : t);''' + c[end:]
    (d / 'study.g.c').write_text(c)
    if sys.argv[1:] != ['emit']:
        subprocess.run(['_build/app-backend', '--direct', '_build/app.env', d / 'study.g.c', d], check=True)
