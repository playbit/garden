fn deliver p ref Port, keeper ref std.vault.Link, target arr 16 byte, provider ref shared.Provider -> bool = {
  use membership.journal std.fs
  var package = buffer byte
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != fs.Ok || !blobs.same journal.current.origin self.account.id then return false
  var groups = buffer epoch_wire.STATEMENTS history.Item
  let size = history.plan groups
  if size < 0 || !keys.emit keeper target self groups package then return false
  if let port = provider.out then {
    provider.out = Some port
    if !retain keeper self provider then return false
  }
  if journal.writerstamp self journal.current.history[journal.current.count - 1].head 1 keeper != fs.Ok then return false
  if !reply p 0 (encode (u32 (package.len + size))) then return false
  history.sendbytes p package && history.sendgroups p keeper self groups
}

fn install p ref Port, keeper ref std.vault.Link, owner arr 16 byte, expected str -> bool = {
  use membership.journal membership.consent
  var packet = arr 2256 byte
  var receipt = arr 168 byte
  var length = arr 4 byte
  if !journal.current.pinned || !read p packet || !blobs.same expected (std.base58.encode (sha256 packet)) || !read p receipt || !read p length then return false
  if !blobs.same owner journal.current.origin || !blobs.same packet[8..24] journal.current.fs || !blobs.same packet[40..1992] journal.current.owner || !blobs.same packet[1992..2024] journal.current.floor then return false
  let ready, account = std.vault.fsaccount keeper
  if ready != std.vault.Ok then return false
  if let pair = consent.accounts (consent.issuer ()) owner account.id packet receipt then {
    let n = int (load u32 length 0)
    if n < keys.PREFIX || n > history.LIMIT then return false
    var header = arr keys.PREFIX byte
    if !read p header then return false
    let meta = keys.PREFIX + int (load u32 header 1177)
    if meta > keys.MAX || meta > n then return false
    var package = buffer byte
    membership.append package header
    for _ in keys.PREFIX..meta { push package 0 }
    if !read p package[keys.PREFIX..meta] || keys.install p keeper pair package (n - meta) != std.fs.Ok then return false
    return reply p 0 "GRDNKEYS"
  }
  false
}

-- Upload the encrypted carriers for every exported group. Repeated assignments to one descriptor need one retention receipt.
fn retain keeper ref std.vault.Link, self membership.journal.Subject, provider ref shared.Provider -> bool = {
  use membership.journal
  let head = journal.current.history[journal.current.count - 1].head
  for epoch in 0..journal.current.count {
    use std.fs
    let floor = journal.current.history[epoch].head
    let got, keys = private_blob.keys keeper floor journal.current.fs floor
    if got != std.vault.Ok then return false
    var domain = keys
    var included = buffer epoch_wire.STATEMENTS epochs.Key
    history.members epoch included
    var retained = buffer epoch_wire.FACTS fs.Digest
    for member in included {
      var signed = buffer byte
      var clock = u64 0
      if journal.recovery.retained keeper floor member signed clock != fs.Ok then return false
      var event = buffer byte
      if membership.statement journal.current signed event != fs.Ok then return false
      let body = signed[membership.STATEMENT + membership.SIG..signed.len]
      let offset = if load u64 signed 0 == membership.statementmagic 1 then 8 else 0
      let count = load int body offset
      for i in 0..count {
        let pos = offset + 8 + 32 * i
        let id = try decode fs.Digest body[pos..pos + 32]
        var known = false
        for item in retained { if blobs.same item id then known = true }
        if known then continue
        if retained.len == epoch_wire.FACTS then return false
        let saved = private_blob.uploadchecked domain id provider self.account.id {
          journal.writerstamp self head 1 keeper == fs.Ok
        }
        if saved != blobs.Ok then return false
        push retained id
      }
    }
  }
  true
}

fn handle m ref Mount, p ref Port, keeper ref std.vault.Link, command str, id arr 16 byte -> bool = {
  let text = std.base58.encode id
  let sep = 8 + text.len
  if command.len == sep && blobs.same command[0..8] "deliver." && blobs.same command[8..sep] text then {
    var provider = shared.Provider { m.provider }
    return deliver p keeper id provider
  }
  if command.len > sep + 1 && blobs.same command[0..8] "install." && blobs.same command[8..sep] text && command[sep] == 46 then return install p keeper id command[sep + 1..command.len]
  false
}

fn main startup rchan Boot = {
  var s = try bootservice startup
  var ok = false
  if let opened = custody s then {
    var keeper = opened
    ok = handle (ref s.boot.mount) (ref s.port) keeper s.command s.id
  }
  finish s ok
}
