-- One person's copy of the project, on a program's own records as Home mounts
-- it, with the paired link's grants. The host trusts both people here.
const ANNA int = 1

const BEN int = 2

-- start counts the boots of this disk. Each one is a writer of its own.
type Volume = rec
  root rchan std.fs.Attach,
  who int,
  start int,
  asks rchan arr byte,
  answers wchan arr byte

fn author who int, start int -> std.fs.Epoch = {
  var epoch = arr 2 u64
  epoch[0] = u64 who
  epoch[1] = u64 (start + 1)
  epoch
}

fn frames input rchan arr byte, output wchan sys.fs.peer.Frame = {
  for bytes in input {
    if let q = decode sys.fs.peer.Frame bytes then if !send output q then return
  }
}

fn packets input rchan sys.fs.peer.Frame, output wchan arr byte = {
  for f in input { if !send output (encode f) then return }
}

-- Each names every boot of both. A disk sends only what it wrote itself.
fn grants who int, start int -> arr sys.fs.peer.GRANTS sys.fs.peer.Grant = {
  use sys.fs.peer
  var out = arr peer.GRANTS peer.Grant
  var n = 0
  for side in 0..2 {
    for i in 0..start + 1 {
      if n == out.len then return out
      let other = ANNA + BEN - who
      let name = if i == start then arr 2 u64 else author (if side == 0 then who else other) i
      out[n] = peer.Grant { name, 1, 2, 99999, side }
      n = n + 1
    }
  }
  out
}

fn main v Volume = {
  use sys.fs
  let first = 10000 * v.who + 1000 * v.start
  var m = fs.Mount { root = clone v.root, filesystem = try decode arr 16 byte "weather-reviewed", error = fs.MOUNT_COLLECTION, first = first, last = first + 999, epoch = author v.who v.start }
  let mounted = fs.restore m std.fs.Ok
  assert mounted == std.fs.Ok
  let ask, asked = channel fs.peer.Frame 1
  let answer, answered = channel fs.peer.Frame 1
  let _ = spawn coro frames (clone v.asks) ask
  let _ = spawn coro packets answered (clone v.answers)
  let _ = spawn coro fs.peer.serve (grants v.who v.start) asked answer
  fs.sessions m mounted
}
