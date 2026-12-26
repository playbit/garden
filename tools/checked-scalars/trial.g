-- Private messages. Drop the last writer before handing out any bytes.
type Result = rec status int, size int, memory cap Memory, ticks int, begin int, end int
type Request = rec input cap Memory, size int, start int, reply wchan Result
type Boot = rec jobs rchan Request, ready wchan int, service opt wchan Request

fn freeze bytes str -> cap Memory = {
  let m = try memcreate (if bytes.len == 0 then 4096 else (bytes.len + 4095) / 4096 * 4096)
  {
    let dst = try map m
    std.blit dst[0..bytes.len] bytes
  }
  clone m
}

fn answer job Request, read (fn str, ref buffer byte -> int, int), consume (fn str, str -> cap Memory, int) = {
  let data = map slice byte job.input
  assert job.size >= 0 && job.size <= data.len
  let source = data[0..job.size]
  var out = buffer byte
  while cpuTicks () < job.start { }
  let begin = cpuTicks ()
  let status, ticks = read source out
  let end = cpuTicks ()
  if status == 0 then {
    let result, size = consume source out[0..out.len]
    try send job.reply Result { status, size, result, ticks, begin, end }
  } else try send job.reply Result { status, out.len, freeze out[0..out.len], ticks, begin, end }
}

fn main initial Boot = {
  var boot = initial
  try send boot.ready (cpuHz ())
  if let tx = boot.service then {
    for job in boot.jobs { answer job { src result => perform src result (Some (clone tx)) } { src data => enumerate src data } }
  } else {
    for job in boot.jobs { answer job { src result => perform src result None } { src data => enumerate src data } }
  }
}

-- Untimed client observation, including a match on the actual typed value.
fn decimal out ref buffer byte, n int = {
  var digits = arr 20 byte
  var pos = 20
  var left = n
  if n < 0 then push out 45
  loop {
    let d = left % 10
    pos = pos - 1
    digits[pos] = digit (if d < 0 then -d else d)
    left = left / 10
    if left == 0 then break
  }
  for i in pos..20 { push out digits[i] }
}

fn enumerate source str, data str -> cap Memory, int = {
  var out = buffer byte
  use sys.compiler.scalar
  let width = (encode scalar.Row { value = scalar.Signed { 0 } }).len
  assert data.len % width == 0 && data.len / width <= 64
  var last = 0
  for i in 0..data.len / width {
    let row = try decode scalar.Row data[i * width..(i + 1) * width]
    assert last <= row.declaration && row.declaration < row.name && row.name < row.stop
    assert row.stop < row.initializer && row.initializer < row.end && row.end <= source.len
    last = row.end
    for c in source[row.name..row.stop] { push out c }
    match row.value {
      scalar.Signed n => {
        for c in " int " { push out c }
        decimal out n
      }
      scalar.Unsigned n => {
        for c in " u32 " { push out c }
        decimal out (int n)
      }
    }
    push out 32
    decimal out row.declaration
    push out 32
    decimal out row.end
    push out 32
    decimal out row.initializer
    push out 32
    decimal out row.end
    let form = if row.literal then " literal\n" else " computed\n"
    for c in form { push out c }
  }
  return freeze out[0..out.len], out.len
}
