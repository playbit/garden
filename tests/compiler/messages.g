-- run: messages: 19 23 42
type Parcel = rec n int, tag byte, valid bool

fn offer out wchan Parcel, n int = {
  try send out Parcel { n, byte n, true }
}

fn read inbox rchan Parcel -> int = {
  let p = select { recv inbox next => try next }
  assert p.valid && int p.tag == p.n
  p.n
}

fn choose left rchan arr byte, right rchan arr byte -> arr byte = {
  let result = select {
    recv left next => if next then next else return copy ""
    recv right next => next
  }
  try result
}

type Input = rec n int, pending arr byte

fn read_bytes input ref Input, rx rchan arr byte = {
  input.pending = try recv rx
  assert input.n == 19 && input.pending.len == 3 && input.pending[1] == 119
}

type Local = rec memory opt cap Memory, reply opt wchan int

-- A private queue deeper than SYS_CHANNEL_DEPTH carries both an
-- owned Memory and a local endpoint. Retire unread grants on close.
fn private = {
  let tx, rx = channel Local 17
  let reply, answer = channel int 1
  try send tx Local { memcreate 4096, Some (clone reply) }
  try send tx Local { memcreate 8192, Some reply }
  drop tx
  {
    var item = try recv rx
    drop rx
    let writer = if let w = item.reply then w else panic "missing writer"
    let memory = if let m = item.memory then m else panic "missing Memory"
    try send writer (memsize memory)
  }
  assert (try recv answer) == 4096
  if recv answer then panic "retained writer"
}

fn main = {
  private ()
  -- The second transferable queue needs more slots than remain
  -- in the private arena. Both queues must enforce the wire limit.
  let first, left = channel arr byte 16
  let second, right = channel arr byte 16
  var big = arr 4001 byte
  assert !send first (copy big[0..4001])
  assert !send second (copy big[0..4001])
  try send first (copy big[0..4000])
  try send second (copy "two")
  assert (try recv left).len == 4000
  var input = Input { n = 19 }
  read_bytes input (clone right)
  try send first (copy "tail")
  let part = choose left right
  assert part.len == 4 && part[3] == 108
  let tx, rx = channel Parcel 1
  var p = Parcel { 19, 19, true }
  try send tx p
  p.n = 0
  let a = spawn coro offer (clone tx) 23
  let b = spawn coro offer (clone tx) 42
  yield ()
  drop tx
  let x = read (clone rx)
  let y = read (clone rx)
  let z = read (clone rx)
  try await a
  try await b
  select { recv rx next => if next then panic "extra"; default => panic "open" }
  assert x + y == z
  let out, inbox = channel Parcel
  let r = spawn coro read inbox
  yield ()
  offer out 42
  assert (try await r) == z
  let sendbyte, getbyte = channel byte 1
  try send sendbyte (byte 255)
  assert (try recv getbyte) == 255
  print "messages: " x " " y " " z "\n"
  exit 0
}
