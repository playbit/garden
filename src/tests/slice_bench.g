-- tests.slice_bench: the numbers of docs/lang_plan.md A12, "Measured"
-- (docs/measurements/lang-a12-slices.md). A str argument, a borrow of 16
-- bytes, against an arr byte, which a call copies onto the parameter's
-- stack, at 16 bytes, 256 and 4 KiB; then a copy of a buffer of 10,000
-- records with two str fields against the same records with two counted
-- buffers of 32 bytes, with names that fit a slice's 16 bytes and names
-- that do not, which a copy writes behind the buffer's records. Each
-- timed three times. Exit 0.
-- run: slice_bench: a str argument of 16 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: an arr byte argument of 16 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: a str argument of 256 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: an arr byte argument of 256 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: a str argument of 4096 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: an arr byte argument of 4096 bytes: <n.n> ns a call, best of 3
-- run: slice_bench: a copy of 10000 records with str fields, short names: <ns> ns, <n.n> ns a record, best of 3
-- run: slice_bench: a copy of 10000 records with counted buffers, short names: <ns> ns, <n.n> ns a record, best of 3
-- run: slice_bench: a copy of 10000 records with str fields, long names: <ns> ns, <n.n> ns a record, best of 3
-- run: slice_bench: a copy of 10000 records with counted buffers, long names: <ns> ns, <n.n> ns a record, best of 3
-- run: slice_bench: ok

type Person = rec name str, age int, email str
type Fixed = rec name buffer 32 byte, age int, email buffer 32 byte

fn borrowed s str, i int -> int = int s[i % s.len]
fn copied a arr byte, i int -> int = int a[i % a.len]
fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

-- The best of three runs of calls, in ticks: each run n calls of
-- borrowed with bytes, or of copied with a when copying.
fn args bytes str, a arr byte, copying bool, n int -> int = {
  var best = 0
  var sum = 0
  for run in 0..3 {
    let t0 = cpuTicks ()
    if copying then {
      for i in 0..n { sum = sum + copied a i }
    } else {
      for i in 0..n { sum = sum + borrowed bytes i }
    }
    let t = cpuTicks () - t0
    if run == 0 || t < best then best = t
  }
  assert sum > 0
  best
}

fn argument size int, n int, freq int = {
  var b = buffer byte
  for i in 0..size { push b (byte (i % 200 + 1)) }
  let a = copy b[0..size]
  let s = args b[0..size] a false n
  let c = args b[0..size] a true n
  print "slice_bench: a str argument of " size " bytes: " (ns s freq / n) "." (ns s freq * 10 / n % 10) " ns a call, best of 3\n"
  print "slice_bench: an arr byte argument of " size " bytes: " (ns c freq / n) "." (ns c freq * 10 / n % 10) " ns a call, best of 3\n"
}

-- A name of i: of 7 to 9 bytes when short, else of 24 to 30, past what
-- a slice holds in its 16 bytes and within a counted buffer's 32.
fn name i int, long bool -> str = {
  let names = if long then "Augusta Ada King-Noel, Countess" else "Ada Grace Alan"
  if long then names[0..24 + i % 7] else names[0..7 + i % 3]
}

fn bytes to ref buffer 32 byte, s str = { for c in s { push to c } }

fn copies records int, long bool, freq int = {
  var people = buffer Person
  var fixed = buffer Fixed
  for i in 0..records {
    push people Person { name = name i long, age = i, email = name (i + 1) long }
    let f = push fixed Fixed { age = i }
    bytes f.name (name i long)
    bytes f.email (name (i + 1) long)
  }
  var best = 0
  var check = 0
  for run in 0..3 {
    let t0 = cpuTicks ()
    let c = people
    let t = cpuTicks () - t0
    check = check + c[records - 1].name.len
    if run == 0 || t < best then best = t
  }
  var bestf = 0
  for run in 0..3 {
    let t0 = cpuTicks ()
    let c = fixed
    let t = cpuTicks () - t0
    check = check + c[records - 1].name.len
    if run == 0 || t < bestf then bestf = t
  }
  assert check > 0
  let what = if long then "long names" else "short names"
  print "slice_bench: a copy of " records " records with str fields, " what ": " (ns best freq) " ns, " (ns best freq / records) "." (ns best freq * 10 / records % 10) " ns a record, best of 3\n"
  print "slice_bench: a copy of " records " records with counted buffers, " what ": " (ns bestf freq) " ns, " (ns bestf freq / records) "." (ns bestf freq * 10 / records % 10) " ns a record, best of 3\n"
}

fn main = {
  let freq = cpuHz ()
  if freq == 0 then panic "slice_bench: CNTFRQ_EL0 is zero\n"
  argument 16 1000000 freq
  argument 256 1000000 freq
  argument 4096 100000 freq
  copies 10000 false freq
  copies 10000 true freq
  print "slice_bench: ok\n"
  exit 0
}
