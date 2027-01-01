-- Prepare source records from a directory and send them to
-- tests/compiler/prepare.py, which compares them with the C graph's.
fn put tx wchan arr byte, status u32, bytes str = {
  var header = arr 4 byte
  store header 0 status
  try send tx (copy header[0..4])
  sendbytes tx bytes
}

-- A request is whether to send root hashes alone, a base for paths, a
-- directory and root names. All but the first have their length before
-- them. A tree that is refused has one answer.
fn answer data str, tx wchan arr byte = {
  use sys.compiler.prepare
  let hashes = data[0] != 0
  let base = 5 + int (load u32 data 1)
  let first = base + 4
  let end = first + int (load u32 data base)
  var errors = buffer byte
  let started = monotime ()
  let ok = prepare.directory data[first..end] data[5..base] errors { tree refs =>
    let opened = monotime ()
    var pos = end
    var total = 0
    while pos < data.len {
      let n = int (load u32 data pos)
      let root = data[pos + 4..pos + 4 + n]
      pos = pos + 4 + n
      var why = buffer byte
      let size = prepare.closure tree refs root why
      total = total + size
      if size == 0 then put (clone tx) 1 why[0..why.len] else {
        let records = try memcreate ((size + 4095) / 4096 * 4096)
        let dst = try map records
        prepare.write tree dst
        put (clone tx) 0 dst[0..(if hashes then 32 else size)]
      }
    }
    print "counts listed " tree.counts.listed " files " tree.counts.files " bytes " tree.counts.bytes " tokens " tree.unit.tokens.len " nodes " tree.parser.nodes.len " definitions " tree.nodes.len " walks " tree.counts.tries " retries " tree.counts.retries "\n"
    print "prepare us open " (int ((opened - started) / 1us)) " roots " (int ((monotime () - opened) / 1us)) " bytes " total "\n"
  }
  if !ok then put tx 2 errors[0..errors.len]
}

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 48 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    answer bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}
