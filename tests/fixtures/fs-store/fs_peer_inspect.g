-- Dump physical fields as well as effective names. Projecting a retained
-- prefix also checks the installed indexes, conditional tokens and heads.
fn digest d opt std.fs.Digest = { if let key = d then blobs.hex key else print "-" }

-- Redeliver an installed group through the receiving owner's admission path.
-- Bind the modified bytes to their own correct digest for the identity conflict.
-- A fresh identity whose parent has yet to arrive also leaves no record. The
-- same bytes in this disk's own journal are damage.
fn replay = {
  use sys.fs sys.fs.peer
  var slot = 0
  for i in 0..fs.history.len { if fs.history[i].op == std.fs.COPY && fs.history[i].info.file == 1000 then slot = i + 1 }
  if slot == 0 then return
  let saved = fs.history[slot - 1]
  var grants = arr peer.GRANTS peer.Grant
  grants[0] = peer.Grant { saved.stamp.epoch, 100, 1000, 1099, 1 }
  var installed = -1
  var header = peer.description (slot - 1)
  var bytes = buffer byte
  for _ in 0..header.size { push bytes 0 }
  assert recordread (fs.key slot) 0 bytes == bytes.len
  let count = fs.history.len
  assert peer.publish grants (ref header) bytes installed == std.fs.Ok && installed == slot - 1
  bytes[16] = bytes[16] ^ 1
  header.digest = sha256 bytes
  assert peer.publish grants (ref header) bytes installed == std.fs.Conflict
  header.index = 999
  store bytes 56 (u64 header.index)
  store bytes (fs.group_wire.HEADER + 16) (u64 999)
  header.digest = sha256 bytes
  assert peer.publish grants (ref header) bytes installed == std.fs.Missing
  assert fs.cache.stage bytes.len == 0 && fs.cache.write 0 bytes == 0 && fs.cache.finish header.digest >= 0
  assert fs.group_wire.replay header.digest bytes.len bytes[0..8] == std.fs.Damaged
  assert recorddrop header.digest >= 0
  assert fs.history.len == count && fs.projection.check ()
  print "fspeer: duplicate, conflicting identity and missing dependency checked\n"
}

fn main boot rchan sys.fs.Mount = {
  use sys.fs
  var m = try recv boot
  assert fs.mount (ref m) == std.fs.Ok
  replay ()
  for row in fs.publication.rows {
    let id = row.file.id
    let n = fs.tree.byid id
    let info = fs.tree.infoat n fs.history.len
    print "ROW " id " " row.parent " "
    blobs.hex row.name
    print " /"
    blobs.hex info.kind
    print " "
    blobs.hex info.descriptor
    print " "
    if let alias = info.alias then {
      blobs.hex alias.filesystem
      print "." alias.file
    } else print "-"
    print " "
    digest fs.backlinks.rows[n][fs.backlinks.BODIES].key
    print " "
    digest fs.backlinks.rows[n][fs.backlinks.ALIASES].key
    print " " info.revision.epoch[0] " " info.revision.epoch[1] " " info.revision.serial "\n"
  }
  for h in fs.projection.currentheads {
    print "HEAD " h.id " " h.body.stamp.replica[0] " " h.body.stamp.replica[1] " " h.body.stamp.seq " "
    blobs.hex h.body.bytes
    print "\n"
  }
  for i in 0..fs.history.len {
    let record = fs.peer.description i
    assert record.op == 0
    print "RECORD "
    blobs.hex record.digest
    print "\n"
  }
  let own = fs.receipt 100 (fs_client.id 11)
  if own != 0 then print "fspeer: request 11 made file " fs.history[own - 1].info.file "\n"
  print "fspeer: verified archive " fs.history.len " groups " fs.publication.groups.len "\n"
  fs.sessions (ref m) std.fs.Ok
}
