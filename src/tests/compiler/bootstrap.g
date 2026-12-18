-- Only this parent has a peer port. The selection pins one compiler
-- executable for the entire session. Start a fresh cell for every job.
fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 2 * sys.compiler.linker.PROGRAM_MAX
    let request = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let bytes = try map request
      direct_link.read stream bytes[0..n]
    }
    let input = clone request
    drop request
    let reply, results = channel rebuild.Result
    let start = monotime ()
    let child = try spawn prog rebuild.main rebuild.Job { input, n, reply }
    var result = try recv results
    assert try await child == 0
    print "bootstrap ns " (int ((monotime () - start) / 1ns)) "\n"
    if let output = result.output then {
      let bytes = map slice byte output
      assert result.diagnostic.len == 0 && result.size > 0 && result.size <= bytes.len
      store header 0 (u32 0)
      try send tx (copy header[0..4])
      sendbytes (clone tx) bytes[0..result.size]
    } else {
      assert result.size == 0 && result.diagnostic.len > 0
      store header 0 (u32 result.diagnostic.len)
      try send tx (copy header[0..4])
      try send tx (copy result.diagnostic)
    }
  }
  print "compiler: done\n"
}
