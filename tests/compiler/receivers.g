-- run: select receivers: 19 23
type Parcel = rec n int, valid bool

fn worker out wchan Parcel, gate rchan int = {
  assert try recv gate == 1
  try send out Parcel { 19, true }
  try send out Parcel { 23, true }
}

fn read input rchan Parcel, other rchan int -> int = select {
  recv input value => {
    let p = try value
    assert p.valid
    p.n
  }
  recv other _ => panic "unexpected wakeup"
}

type Text = rec text str

fn private_messages = {
  -- A private packed queue delivers a length and bytes, even when the
  -- sender handed the queue a pointer and length.
  let tx, rx = channel Text 17
  try send tx Text { "hello" }
  select {
    recv rx got => assert (try got).text.len == 5
    default => panic "empty"
  }
}

fn large out wchan arr 8192 byte = {
  var data = arr 8192 byte
  data[8191] = 73
  try send out data
}

fn fixed_messages = {
  -- The last byte lies beyond the page used by an ordinary message.
  let tx, rx = channel arr 8192 byte
  let sender = spawn coro large tx
  select { recv rx got => assert (try got)[8191] == 73 }
  try await sender
  let buffered, input = channel arr 8192 byte 1
  large buffered
  select {
    recv input got => assert (try got)[8191] == 73
    default => panic "empty"
  }
}

fn main = {
  let tx, rx = channel Parcel
  let gate, start = channel int
  let child = try spawn cell worker tx start
  let keep, other = channel int
  let a = spawn coro read (clone rx) (clone other)
  let b = spawn coro read (clone rx) other
  yield ()
  try send gate 1
  let x = try await a
  let y = try await b
  assert x == 19 && y == 23
  assert try await child == 0
  select {
    recv rx extra => if extra then panic "extra"
    default => panic "open"
  }
  drop keep
  private_messages ()
  fixed_messages ()
  print "select receivers: " x " " y "\n"
}
