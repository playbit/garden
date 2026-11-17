-- tests.ping: ping and pong across two cells (docs/lang_plan.md A7,
-- docs/measurements/lang-a7-actors.md), the twin of tests/ping.c and tests/pong.c
-- in one binary: main creates a 64 KiB Memory object, fills it with a
-- pattern, and spawns pong with a clone of its capability, which reads,
-- and the receiving and sending handles of two unbuffered channels; pong
-- maps the object, verifies the pattern and answers every value with the
-- value plus one. After the first answer, 1,000 round trips timed with
-- the counter, each a send and a recv in each cell. The drop of the first
-- channel's wchan ends pong's loop, and the second channel's close, when
-- pong's wchan goes, ends main's. Exit 0.
-- run: pong: the pattern checks out
-- run: ping: pong has the pattern
-- run: ping: 1000 round trips in <ms> ms: <ns> ns per round trip
-- run: pong: ok
-- run: ping: ok

const ROUNDS int = 1000;
const WORDS int = 8192;

fn main = {
  let mem = try memcreate (WORDS * 8);
  let bytes = try map mem;
  for i in 0..WORDS { store bytes (i * 8) (pattern i); };
  let atx, arx = channel int;
  let btx, brx = channel int;
  let p = try spawn pong (clone mem) arx btx;
  let freq = hz ();
  if freq == 0 then panic "ping: CNTFRQ_EL0 is zero\n";
  try send atx 0;
  assert try recv brx == 1;
  print "ping: pong has the pattern\n";
  var sum = 0;
  let t0 = ticks ();
  for i in 0..ROUNDS { try send atx i; sum = sum + try recv brx; };
  let t = ns (ticks () - t0) freq;
  print "ping: " ROUNDS " round trips in " (t / 1000000) " ms: " (t / ROUNDS) " ns per round trip\n";
  assert sum == ROUNDS * (ROUNDS + 1) / 2;
  drop atx;
  for v in brx { panic "ping: a value pong did not send\n"; };
  print "ping: ok\n";
};

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;
fn pattern i int -> int = i * 2654435761 % 1000000007 + 7;

fn pong mem cap Memory, a rchan int, b wchan int = {
  let bytes = try map mem;
  for i in 0..WORDS { assert load int bytes (i * 8) == pattern i; };
  print "pong: the pattern checks out\n";
  for v in a { try send b (v + 1); };
  print "pong: ok\n";
};
