-- tests.fieldbench: what a text field costs the cell that owns the
-- display (std.scene.field), which shapes, wraps and edits its text.
-- A field of many rows, 224 units wide and six rows high, holds 4, 16
-- and 64 KiB of words, first with a line feed every 600 bytes and then
-- with none, one paragraph: what putting all of it in takes, which
-- shapes and wraps every paragraph; a character typed at its end and
-- one typed in its middle, each of which shapes its paragraph anew and
-- moves the rows after it; and the rows a draw shapes, the ones that
-- show. No display and no GPU: the times are the cell's own.
--   ./run.sh incognito=1 _build/tests/fieldbench.g.bin
-- run: fieldbench: done
global sample arr 65536 byte = arr 65536 byte

-- Nanoseconds since ticks t0.
fn since t0 int -> int = (cpuTicks () - t0) * 1000000000 / cpuHz ()

-- A byte less than the field's most, so that a character more has room.
fn main = {
  use std.scene.field
  let words = "The quick brown fox jumps over the lazy dog, office affluent: 0123456789. "
  let e = field.make 0 1
  assert e == 0
  field.style e field.MULTI 0 (std.text.variation.coord 500) 880 16 (224 * 64) 96 8 11 false
  field.chosen[0] = e + 1
  field.keyscene = 0
  field.own e
  for one in 0..2 {
    for i in 0..sample.len {
      sample[i] = if one == 0 && i % 601 == 600 then 10 else words[i % words.len]
    }
    var n = 4096
    while n <= 65536 {
      let size = n - 1
      field.selectall e
      let _ = field.key e field.KEY_BACKSPACE 0 0
      let t0 = cpuTicks ()
      assert field.paste e sample[0..size] 0
      let put = since t0
      assert field.fields[e].len == size
      let rows = field.fields[e].rows
      let rounds = 20
      var now = u64 1000000000
      var atend = 0
      var inside = 0
      for where in 0..2 {
        for _ in 0..rounds {
          field.move e (if where == 0 then size else size / 2) false
          let t1 = cpuTicks ()
          assert field.key e field.KEY_X 0 now == field.CHANGED
          if where == 0 then atend = atend + since t1 else inside = inside + since t1
          now = now + 1000000000
          assert field.key e field.KEY_BACKSPACE 0 now == field.CHANGED
          now = now + 1000000000
        }
      }
      field.move e (size / 2) false
      field.reveal e
      let first, last = field.shows e
      var glyphs = 0
      let t2 = cpuTicks ()
      for _ in 0..rounds {
        for r in first..last {
          let run = field.rowrun e r
          glyphs = glyphs + run.glyphs.len
        }
      }
      let draw = since t2 / rounds
      print "fieldbench: " size " bytes in " rows " rows, " (if one == 0 then "paragraphs of 600" else "one paragraph") ": put in whole in " (put / 1000) " us; a character typed at the end " (atend / rounds / 1000) " us, in the middle " (inside / rounds / 1000) " us; a draw shapes " (last - first) " rows, " (glyphs / rounds) " glyphs, in " (draw / 1000) " us\n"
      n = n * 4
    }
  }
  print "fieldbench: done\n"
}
