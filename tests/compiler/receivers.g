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
  print "select receivers: " x " " y "\n"
}
