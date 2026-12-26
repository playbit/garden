-- One of two computers that have the same project with branches. They meet
-- only through their journals, which this test keeps on one disk.
const FAR int = 5000

-- Count a program's starts in its own records.
fn started -> int = {
  var nothing = arr 8 byte
  for n in 0..8 {
    let key = sha256 (encode n)
    if recordread key 0 nothing[0..0] == -66 then {
      assert recordstage 8 == 0 && recordwrite 0 "a start!" == 0 && recordfinish key >= 0
      return n
    }
  }
  panic "too many starts"
}

fn main inbox rchan std.fs.Attach = {
  use sys.fs
  let stage = started ()
  let near = stage % 2 == 0
  fs.journalbase = if near then 0 else FAR
  var m = fs.Mount { root = inbox, filesystem = try decode arr 16 byte "weather-reviewed", error = (if stage == 1 then fs.MOUNT_PROJECT else fs.MOUNT_COLLECTION), first = 2 + 1000 * stage, last = 1001 + 1000 * stage }
  m.epoch[0] = u64 (stage + 1)
  let mounted = fs.restore m std.fs.Ok
  assert mounted == std.fs.Ok
  if stage > 0 then deliver (if near then FAR else 0)
  fs.sessions m mounted
}

-- Take the other computer's records, which its journal has in order.
fn deliver other int = {
  for slot in 1..1024 {
    use sys.fs
    let key = fs.physicalkey (other + slot)
    var header = arr 72 byte
    let size = recordread key 0 header
    if size == -66 then return
    assert size > header.len && size <= fs.peer.MAX
    let stamp = try decode std.fs.Token header[40..64]
    var had = false
    for h in fs.history { if std.fs.same h.stamp stamp then had = true }
    if had then continue
    var bytes = buffer byte
    for _ in 0..size { push bytes 0 }
    assert recordread key 0 bytes == size
    let grant = fs.peer.Grant { stamp.epoch, load int header 64, 2, 9999, 1 }
    assert fs.group_wire.receive grant bytes == std.fs.Ok
  }
}
