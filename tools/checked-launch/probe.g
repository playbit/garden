fn main request std.open_file.OpenFile = {
  var q = request
  var s = std.fs.Session { q.grant.tx, q.grant.rx, false }
  let file = std.fs.lookup s q.selected.target.file
  let status, r = std.session.inspect (ref s) file
  assert status == std.fs.Ok && std.fs.same r.revision q.selected.revision
  assert std.ap.equal r.entry q.selected.entry
  try send q.ready std.fs.Denied
}
