"""Offline lowering experiment on the C emitted by this revision of G.
Run after build.py. No compiler, sources or ABI in the checkout are patched.
"""
from pathlib import Path
import re
import shutil
import subprocess

out = Path('_build/investigation')
tree = out / 'src'
shutil.copy('tools/channel-study/fixed.g', tree / 'tests/fixed.g')
(tree / 'tests/model.g').write_text('''fn main = {
  tests.llm_ask.rebind ()
  tests.llm_ask.blockedreply ()
  tests.llm_ask.readywithbacklog ()
  print "llm controls ok\\n"
}
''')


(tree / 'tests/cancel.g').write_text('''fn main = {
  let wire, pending = channel int
  let t = spawn coro tests.fixed.parked wire
  yield ()
  drop t
  yield ()
  var count = 0
  for v in pending { assert v == 99; count = count + 1 }
  print "delivered " count "\\n"
}
''')


def cut(s, begin, end, insert=''):
    i = s.index(begin)
    return s[:i] + insert + s[s.index(end, i + len(begin)):]


def fixed(c, rule):
    # Apply a hand placement map only to the selected test programs.
    def site(m):
        if rule in ('client', 'relay') and m[1] == '0':
            # In late.g only, make the mock client's inbox transferable.
            # Vary just bindclient's depth-zero link to that inbox.
            if m[2] == '1' or (m[2] == '0' and rule == 'relay'):
                return m[0].replace('g_chan_new', 'remote_new')
        if rule == 'all' or (rule == 'room' and m[2] != '64') or (rule == 'mixed' and m[2] == '2'):
            return m[0].replace('g_chan_new', 'remote_new')
        return m[0]

    c, sites = re.subn(r' = g_chan_new\((.*), (\d+), \d+\);', site, c)
    assert sites > 0
    if rule == 'mixed':
        assert sites == 7 and c.count(' = remote_new(') == 3
    if rule in ('client', 'relay'):
        assert sites == 5 and c.count(' = remote_new(') == 1 + (rule == 'relay')
    c = cut(c, 'static int g_promote(struct g_chan* ch);', '/* Why g_bedrock_msg')
    c = cut(c, '/* Before replaying even', '/* Even a same-cell borrower', '''
G_RT int64_t remote_new(int64_t elem, int64_t depth, uint32_t tag) {
    static int64_t reader;
    int64_t h = g_chan_new(elem, 0, tag);
    struct g_chan* ch = g_chan_at(h);
    int64_t w = cell_channel_create((uint64_t)depth,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &reader);
    if (w <= 0) G_FAIL("fixed: creation failed\\n");
    ch->bedrock_r = reader;
    if (!g_count_reader(ch)) G_FAIL("fixed: cannot count\\n");
    ch->bedrock_w = w;
    ch->bedrock = 1;
    return h;
}

''')
    c = c.replace('if (!ch->bedrock && !g_promote(ch)) {',
                  'if (!ch->bedrock) { g_refused = G_NO_WAY;')
    c = cut(c, '    if (!ch->bedrock && (!ch->readers || !g_promote(ch)))',
            '    return g_bedrock_send(ch, h, src, size, next);',
            '    if (!ch->bedrock) G_FAIL("fixed: local loan\\n");\n')
    c = cut(c, '        if (co->w[k].seq == G_SEQ_DRAIN)', 'if (co->w[k].is_send)', '        ')
    c = cut(c, '    if (g_drainq &&', '\n}')
    c = cut(c, '            if (me->w[k].seq == G_SEQ_DRAIN)', '\n        }')
    c = cut(c, '        /* No ROOM event can report', '        return 0;')
    c = cut(c, '    if (g_refused == G_BUFFERED)', '\n}')
    c = cut(c, 'enum { G_SEQ_ROOM =', 'struct g_wait {', 'enum { G_SEQ_ROOM = -1 };\n')
    c = c.replace(' && co->w[k].seq != G_SEQ_DRAIN', '').replace('wait = G_SEQ_LOCAL;', 'wait = 0;')
    c = c.replace('G_NO_WAY, G_BUFFERED', 'G_NO_WAY')
    c = re.sub(r'(?m)^\t+if \(co->refused == G_BUFFERED\) \{\n[^\n]+\n\t+\}\n', '', c)
    assert all(s not in c for s in ('g_promote(', 'g_buffer_transferable', 'g_drainq', 'G_BUFFERED'))
    return c


# The unmodified control cancels after the task is created. Also allow
# waitdelivery to actually park at send before the first cancellation.
late = Path('src/tests/llm_ask.g').read_text()
late = late[late.index('fn blockedreply ='):late.index('-- A client may have replies buffered')]
late = late.replace('    if i == 0 then llm.asked', '    if i == 0 then yield ()\n    if i == 0 then llm.asked')
late = late.replace('  assert (try std.llm.header refused)', r'''  if llm.tok.same refused "blocked" then {
    print "stale piece before control reply\n"
    return
  }
  assert (try std.llm.header refused)''')
late = late.replace('  llm.outs[1] =', r'''  print "control reply first\n"
  llm.outs[1] =''')
(tree / 'tests/late.g').write_text('fn main = blockedreply ()\nfn fail why str = { panic why }\n' + late)

cases = [
    ('fixed', 'mixed'), ('model', 'current'), ('model', 'local'), ('model', 'all'),
    ('ping', 'current'), ('ping', 'all'), ('cancel', 'local'), ('cancel', 'all'),
    ('room', 'room'), ('select_send', 'all'), ('late', 'local'), ('late', 'all'),
    ('late', 'client'), ('late', 'relay')
]
for name, rule in cases:
    d = out / (name + '-' + rule)
    d.mkdir(exist_ok=True)
    c = subprocess.check_output(['_build/lang', 'build', tree, f'tests.{name}.main'], text=True)
    (d / 'study.g.c').write_text(c if rule == 'current' else fixed(c, rule))
    subprocess.run(['_build/app-backend', '--direct', '_build/app.env', d / 'study.g.c', d], check=True)
