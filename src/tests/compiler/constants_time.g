-- How long an editor waits for a file's checked constants, from its bytes
-- to the last row and the end of the program that checked them.
-- run: compiler constants: 200 checks of 1 constant
const ROUNDS int = 200

const SMALL str = "const FONT_SIZE int = 14\n"

fn time source str, want int = {
  var times = buffer ROUNDS int
  for _ in 0..ROUNDS {
    use sys.compiler.constants
    let begin = monotime ()
    let out, rows = channel constants.Constant 4
    let child = try spawn prog constants.main (try constants.request "example/reader.g" source out)
    var n = 0
    for c in rows {
      assert c.form == constants.Literal
      n = n + 1
    }
    assert try await child == 0 && n == want
    push times ((monotime () - begin) / 1us)
  }
  for i in 1..ROUNDS {
    let t = times[i]
    var j = i
    while j > 0 && times[j - 1] > t {
      times[j] = times[j - 1]
      j = j - 1
    }
    times[j] = t
  }
  print "compiler constants: " ROUNDS " checks of " want " constant" (if want == 1 then "" else "s") " in " source.len " bytes: median " times[ROUNDS / 2] " us, p95 " times[ROUNDS * 95 / 100] " us, longest " times[ROUNDS - 1] " us\n"
}

-- Many definitions beside the constants cost the check as well.
fn main = {
  time SMALL 1
  var text = buffer byte
  for i in 0..8 {
    for b in "const A" { push text b }
    push text (byte (65 + i))
    for b in " int = 14 -- a size in points\n\n" { push text b }
  }
  for i in 0..40 {
    for b in "fn f" { push text b }
    push text (byte (97 + i / 10))
    push text (byte (48 + i % 10))
    for b in " n int -> int = if n > AA then n * AB + AC else n - AD\n\n" { push text b }
  }
  time text 8
}
