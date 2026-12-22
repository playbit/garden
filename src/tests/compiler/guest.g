-- One immutable checked request per compiler cell. On success the
-- caller gets an exact length and a read-only clone of the result.
type Job = rec input cap Memory, reply wchan arr byte

fn runtime target sys.compiler.input.Target, data str, dst view byte -> int, str = {
  use sys.compiler.arm64 sys.compiler.ssa
  var page = arm64.Buffer { bytes = dst[0..arm64.LIMIT] }
  if !arm64.begin page target then return 0, "invalid runtime target"
  var f = ssa.Func { }
  for entry in 1..4 {
    let why = ssa.build f data entry
    if why.len != 0 then return 0, why
    let err = ssa.optimize f 3
    if err.len != 0 then return 0, err
    if !arm64.emit page f true then return 0, "runtime encoding failed"
  }
  if !sys.compiler.linker.runtime target dst[0..page.size] then return 0, "invalid standalone runtime"
  return page.size, ""
}

fn descriptor data str -> sys.compiler.input.Target = sys.compiler.input.Target { int (load u32 data 0), int (load u32 data 4), int (load u32 data 8), int (load u32 data 12), data[16..34] }

fn compile data str, dst view byte -> int, str = {
  use sys.compiler.linker
  if data.len < 104 then return 0, "short request"
  let target = descriptor data
  let end = 104 + int (load u32 data 36)
  let limit = end + int (load u32 data 40)
  let extra = limit + int (load u32 data 44)
  if extra > data.len || data[34] > 2 || data[35] > 1 then return 0, "invalid request"
  let checked = data[104..end]
  if data[34] == 0 then return runtime target checked dst
  var obj = sys.compiler.arm64.object.create false
  var pool = sys.compiler.ssa.Pool { }
  let why = sys.compiler.program.encode obj pool checked
  if why.len != 0 then return 0, why
  var l = linker.Link { }
  if obj.catalog[0] == 0 || obj.writer != (data[35] == 1) then return 0, "bad program interface"
  let meta = linker.Metadata { writer = obj.writer }
  let literals = pool.bytes[0..pool.n]
  let sdk = data[limit..extra]
  let err = if data[34] == 1 then linker.flat l dst sdk obj literals target data[end..limit] meta else linker.linked l dst sdk obj literals target data[48..72] data[72..104] meta
  return l.size, err
}

fn main job Job = {
  let b = map slice byte job.input
  checked b (clone job.reply)
}

fn checked b str, tx wchan arr byte = {
  var reply = clone tx
  var output = try memcreate sys.compiler.linker.PROGRAM_MAX
  let n, why = compile b (try map output)
  if why.len > 0 then {
    try send reply (copy why)
    return
  }
  var size = arr 4 byte
  store size 0 (u32 n)
  assert std.mailbox.share reply size output >= 0
}

-- Test Source supplies a snapshot for applications. The independently
-- selected runtime still uses the checked runtime control.
fn frozen job Job = {
  let b = map slice byte job.input
  if b.len < 104 then {
    try send job.reply (copy "short request")
    return
  }
  let end = 104 + int (load u32 b 36)
  let limit = end + int (load u32 b 40)
  let size = limit + int (load u32 b 44)
  if size > b.len || b[34] > 2 || b[35] > 1 || b[34] != 0 && end < 136 then {
    try send job.reply (copy "invalid request")
    return
  }
  if b[34] == 0 then {
    checked b (clone job.reply)
    return
  }
  scan.packed_source b[104..end] 0xfffffff8 (clone job.reply) b[0..size]
}
