-- tests.paint_kinds: the bits of a quad's kind as std.paint's shader,
-- src/std/paint.wgsl, names them, against the numbers std.paint writes
-- into an instance's kind. Each is a line of the shader, const NAME = Nu;,
-- read from std.paint.SHADER, the bytes the painter's pipelines are made
-- of, so a shader file that the constant does not name fails too. The
-- low bits are which quad it is, all of QuadKind's tags together; the
-- shader's FLAG_ENCODED_BIT is what FLAG_ENCODED has beside
-- FLAG_PREMULTIPLIED. Needs no window or GPU. Exits 1 at the first that
-- differs or is not there.
--   ./run.sh _build/tests/paint_kinds.g.bin
-- run: paint_kinds: 6 bits of a quad's kind in the shader are std.paint's
fn main = {
  use std.paint
  let kinds = u32 paint.BoxQuad | u32 paint.ImageQuad | u32 paint.OutlineQuad
  let flags = paint.FLAG_DIM | paint.FLAG_ENCODED
  if kinds & flags != 0 then fail "std.paint's flags overlap its quad kinds"
  if paint.FLAG_ENCODED & paint.FLAG_PREMULTIPLIED != paint.FLAG_PREMULTIPLIED then fail "std.paint.FLAG_ENCODED does not have FLAG_PREMULTIPLIED"
  check "QUAD_KIND_BITS" kinds
  check "ImageQuad" (u32 paint.ImageQuad)
  check "OutlineQuad" (u32 paint.OutlineQuad)
  check "FLAG_DIM" paint.FLAG_DIM
  check "FLAG_PREMULTIPLIED" paint.FLAG_PREMULTIPLIED
  check "FLAG_ENCODED_BIT" (paint.FLAG_ENCODED - paint.FLAG_PREMULTIPLIED)
  print "paint_kinds: 6 bits of a quad's kind in the shader are std.paint's\n"
}

-- Fails unless the shader gives name the number want.
fn check name str, want u32 = {
  let got = shader name
  if got < 0 then {
    print "paint_kinds: FAILED: std.paint.SHADER has no line const " name " = <n>u;\n"
    exit 1
  }
  if got != int want then {
    print "paint_kinds: FAILED: the shader's " name " is " got ", std.paint's is " (int want) "\n"
    exit 1
  }
}

-- The number of the shader's line const name = <digits>u;, or -1 when
-- it has no such line.
fn shader name str -> int = {
  let s = std.paint.SHADER
  var p = buffer 64 byte
  for c in "const " { push p c }
  for c in name { push p c }
  for c in " = " { push p c }
  var found = -1
  var pos = 0
  while pos + p.len <= s.len {
    if pos == 0 || int s[pos - 1] == 10 then {
      var same = true
      for i in 0..p.len { if s[pos + i] != p[i] then same = false }
      if same then {
        var i = pos + p.len
        var n = 0
        var digits = 0
        while i < s.len && int s[i] >= 48 && int s[i] <= 57 {
          n = n * 10 + int s[i] - 48
          digits = digits + 1
          i = i + 1
        }
        if digits > 0 && i + 1 < s.len && int s[i] == 117 && int s[i + 1] == 59 then found = n
        break
      }
    }
    pos = pos + 1
  }
  found
}

fn fail what str = {
  print "paint_kinds: FAILED: " what "\n"
  exit 1
}
