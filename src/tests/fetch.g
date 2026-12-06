-- tests.fetch: the coroutine example of lang.md 4 in one cell
-- (docs/lang_plan.md A6b). main starts a server and two fetches, then
-- awaits both; a fetch calls open, which makes a reply channel, sends its
-- wchan to the server inside the request and keeps the rchan, so it suspends
-- inside a call that the signature does not say; the server answers each
-- request with a document, an arr byte, on the reply channel, where it
-- lands on the fetch's own stacks and is copied into main's binding by
-- the await. The request channel's two handles live in a global, so that
-- open finds the server. The server's wchan of each reply drops with the
-- request it came in, which frees the reply channel once the fetch has its
-- rchan dropped too. A relay also forwards an awaited tuple of two buffers
-- and a scalar before a replacement producer takes its child's stacks.
-- run: fetch: 100 200
-- run: fetch: aaaa bbbb
-- run: fetch: ok

type Queue = rec tx wchan Req, rx rchan Req
type Req = rec id int, reply wchan arr byte

fn document id int -> arr byte = {
  var d = buffer byte
  for _ in 0..id * 100 { push d (if id == 1 then 97 else 98) }
  copy d[0..d.len]
}

fn fetch id int -> arr byte = {
  let src = open id
  try recv src
}

fn buffers seed int, done wchan int -> buffer int, int, buffer int = {
  var xs = buffer int
  var ys = buffer int
  for i in 0..1024 {
    push xs (seed + i)
    push ys (seed - i)
  }
  xs, seed, ys
}

fn relay done wchan int -> buffer int, int, buffer int = {
  let child = spawn coro buffers 17 (clone done)
  try await child
}

fn payload seed int, writer wchan int -> buffer int, wchan int = {
  var ids = buffer int
  push ids seed
  ids, writer
}

-- The synchronous helper's stack is shared. Each completed result owns
-- its buffer, including when an explicitly returned handle must be dropped.
fn reply seed int, writer wchan int -> buffer int, wchan int = { return payload seed writer }

-- The relay drops done on return. Its child has released its stacks
-- and the next buffers invocation takes them while job is still held.
fn forwarded = {
  let done, finished = channel int
  let job = spawn coro relay done
  if let _ = recv finished then panic "unexpected message"
  let written, closed = channel int
  let replacement = spawn coro buffers 91 written
  if let _ = recv closed then panic "unexpected message"
  var saved = await job
  var scratch = buffer int
  for i in 0..1024 { push scratch i }
  let left, original, right = try saved
  assert original == 17 && left.len == 1024 && right.len == 1024
  for i in 0..1024 { assert left[i] == 17 + i && right[i] == 17 - i }
  let dst = ref saved
  dst = await replacement
  var later = buffer int
  for i in 0..1024 { push later i }
  let xs, seed, ys = try saved
  assert seed == 91 && xs.len == 1024 && ys.len == 1024
  for i in 0..1024 { assert xs[i] == 91 + i && ys[i] == 91 - i }
}

-- The saved result owns the last writer until it leaves scope.
fn main = {
  forwarded ()
  let _ = spawn coro serve
  let a = spawn coro fetch 1
  let b = spawn coro fetch 2
  let x, y = await a, b
  let dx = try x
  let dy = try y
  print "fetch: " dx.len " " dy.len "\n"
  print "fetch: " dx[0..4] " " dy[0..4] "\n"
  let writer, reader = channel int
  {
    let first = spawn coro reply 17 (clone writer)
    let second = spawn coro reply 91 (clone writer)
    let third = spawn coro reply 42 writer
    drop third
    let ids, _ = try await first
    assert ids.len == 1 && ids[0] == 17
    let _ = await second
  }
  if let _ = recv reader then panic "unexpected message"
  print "fetch: ok\n"
  exit 0
}

fn open id int -> rchan arr byte = {
  let tx, rx = channel arr byte 1
  try send q.tx Req { id, tx }
  rx
}

global q Queue = queue ()

fn queue -> Queue = {
  let t, r = channel Req
  Queue { t, r }
}

fn serve = { for r in q.rx { try send r.reply (document r.id) } }
