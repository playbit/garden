-- What a test's own source says that it prints: its `-- run: ` lines, in
-- order and nothing else, as tests/compiler/catalog.py reads them. A line
-- that begins with "bedrock: " is what Bedrock says about a cell. That is
-- not among what the program printed, so nothing is compared with it.
--
-- No program could print more and be compared: Bedrock's log keeps 32
-- pieces of 256 bytes.
const MAX int = 8192

const MARK str = "-- run: "
const BEDROCK str = "bedrock: "

-- False when there are more bytes than MAX.
fn expected files str, program str, out ref buffer byte -> bool = {
  var last = 0
  for i in 0..program.len { if program[i] == 46 then last = i }
  var path = buffer 160 byte
  if last > 128 then return false
  for c in program[0..last] { push path (if c == 46 then byte 47 else c) }
  for c in ".g" { push path c }
  let f = if let found = sys.review.find files path then found else return true
  said files[f.bytes.start..f.bytes.end] out
}

-- The same of one source file.
fn said text str, out ref buffer byte -> bool = {
  var pos = 0
  while pos < text.len {
    var end = pos
    while end < text.len && text[end] != 10 { end = end + 1 }
    let line = text[pos..end]
    pos = end + 1
    if line.len < MARK.len || !std.ap.equal line[0..MARK.len] MARK then continue
    let words = line[MARK.len..line.len]
    if words.len >= BEDROCK.len && std.ap.equal words[0..BEDROCK.len] BEDROCK then continue
    if out.len + words.len + 1 > MAX then return false
    for c in words { push out c }
    push out 10
  }
  true
}

-- Whether all that a program printed was compared with its source, and
-- whether it passed. whole says that nothing it printed is missing, and known
-- that want has every line that its source says.
fn judged code int, whole bool, known bool, want str, own str -> bool, bool = {
  let all = whole && known
  all && want.len > 0, code == 0 && all && (want.len == 0 || same want own)
}

-- Where the last most bytes of a text start: with a line, or where no line
-- does, with a character. What went wrong is at the end.
fn tail text str, most int -> int = {
  var start = text.len - most
  if start <= 0 then return 0
  while start < text.len && text[start - 1] != 10 { start = start + 1 }
  if start == text.len then start = text.len - most
  while start < text.len && text[start] & 0xC0 == 0x80 { start = start + 1 }
  start
}

fn digit b byte -> bool = b >= 48 && b <= 57

-- <us>, <ms>, <ns>, <ticks> and <n> stand for digits. <n.n> and <n.nn> have
-- one and two after a point.
fn slot text str -> int, int = {
  let words = "<us>   <ms>   <ns>   <ticks><n>    <n.n>  <n.nn> "
  let sizes = "4447356"
  for i in 0..7 {
    let n = int sizes[i] - 48
    if text.len >= n && std.ap.equal text[0..n] words[i * 7..i * 7 + n] then return n, if i < 5 then 0 else i - 4
  }
  0, 0
}

-- The line feed that ends either one does not count.
fn same want str, got str -> bool = matches (unended want) (unended got)

fn unended text str -> str = if text.len > 0 && text[text.len - 1] == 10 then text[0..text.len - 1] else text

fn matches want str, got str -> bool = {
  var i = 0
  var j = 0
  while i < want.len {
    let n, decimals = if want[i] == 60 then slot want[i..want.len] else 0, 0
    if n == 0 then {
      if j >= got.len || want[i] != got[j] then return false
      i = i + 1
      j = j + 1
      continue
    }
    let start = j
    while j < got.len && digit got[j] { j = j + 1 }
    if j == start then return false
    if decimals > 0 then {
      if j + decimals >= got.len || got[j] != 46 then return false
      for k in 1..decimals + 1 { if !digit got[j + k] then return false }
      j = j + 1 + decimals
    }
    i = i + n
  }
  j == got.len
}
