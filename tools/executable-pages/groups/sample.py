"""Add an executable revision check and an in-cell workload to the #450 inputs."""
import shutil

import collect

BENCH = r'''fn main = {
  use std.text.truetype std.text.inter
  print "reader " (truetype.be "" 0 0) "\n"
  let f = try truetype.open inter.FONT
  let glyph = try truetype.glyph inter.FONT f 233
  let freq = cpuHz ()
  var count = 0
  for _ in 0..6 {
    let start = cpuTicks ()
    for _ in 0..10000 {
      let path = try truetype.path inter.FONT f glyph 0
      count = count + path.curves.len
    }
    let ticks = cpuTicks () - start
    print "paths " count " " (ticks * 1000000000 / freq) "\n"
  }
'''


def extra(build, changed):
    for label, tree in [('bench', 'src'), ('bench.changed', changed)]:
        source = collect.OUT / (label + '.src')
        shutil.copytree(tree, source, dirs_exist_ok=True)
        file = source / 'tests/text.g'
        text = file.read_text()
        assert text.count('fn main = {') == 1
        file.write_text(text.replace('fn main = {', BENCH))
        build(label, 'tests.text', source)


if __name__ == '__main__':
    collect.run(extra)
