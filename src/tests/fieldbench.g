-- tests.fieldbench: what a text field costs the cell that owns the
-- display (std.scene.field), which shapes, wraps and edits its text.
-- A field of many rows, 224 units wide and six rows high, holds 4, 16
-- and 64 KiB of words, first with a line feed every 600 bytes and then
-- with none, one paragraph: what putting all of it in takes, which
-- shapes and wraps every paragraph; a character typed at its end and
-- one typed in its middle, each of which shapes its paragraph anew and
-- moves the rows after it; and the rows a draw shapes, the ones that
-- show. Then a field of one line holds 1, 4, 16 and 64 KiB, of words,
-- then of one word, then of the right parenthesis, which costs the
-- most of any character to shape, its end in view: a press there, the
-- pointer moved with the button held, a second press, which takes a
-- word, and the caret moved a word back from the end, each of which
-- shapes the row and walks it. No display and no GPU: the times are
-- the cell's own.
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
  let l = field.make 0 2
  field.style l 0 0 (std.text.variation.coord 500) 880 16 (224 * 64) 16 0 0 false
  field.chosen[0] = l + 1
  field.own l
  for solid in 0..3 {
    if solid == 1 then { for i in 0..sample.len { sample[i] = byte (97 + i % 26) } }
    if solid == 2 then { for i in 0..sample.len { sample[i] = 41 } }
    var n = 1024
    while n <= 65536 {
      let size = n - 1
      field.selectall l
      let _ = field.key l field.KEY_BACKSPACE 0 0
      assert field.paste l sample[0..size] 0 && field.fields[l].rows == 1
      let rounds = if n <= 4096 then 10 else if n <= 16384 then 3 else 1
      var pressns = 0
      var dragns = 0
      var secondns = 0
      var wordns = 0
      for _ in 0..rounds {
        field.move l size false
        field.reveal l
        let t3 = cpuTicks ()
        field.press l (100 * 64) 8 1 false
        pressns = pressns + since t3
        let t4 = cpuTicks ()
        field.drag l (140 * 64) 8
        dragns = dragns + since t4
        field.release ()
        let t5 = cpuTicks ()
        field.press l (100 * 64) 8 2 false
        secondns = secondns + since t5
        field.release ()
        field.move l size false
        let t6 = cpuTicks ()
        assert field.key l field.KEY_LEFT field.ALT 0 == field.CHANGED
        wordns = wordns + since t6
      }
      print "fieldbench: one row of " size " bytes, " (if solid == 0 then "words" else if solid == 1 then "one word" else "right parentheses") ": a press " (pressns / rounds / 1000) " us, the pointer moved with the button held " (dragns / rounds / 1000) " us, a second press " (secondns / rounds / 1000) " us, a word back " (wordns / rounds / 1000) " us\n"
      n = n * 4
    }
  }
  print "fieldbench: done\n"
}
