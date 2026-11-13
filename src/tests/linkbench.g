-- tests.linkbench: what the check of a value's links costs where it runs
-- (docs/lang.md 3, "Messages are flat" and "What may persist";
-- docs/measurements/lang-link-check.md). A root of 65,000 items, each but
-- the last linked to the next, about the most an entry holds, is
-- committed in turn with two roots of the same bytes that have a number
-- where the link is, whose check is their size alone, in another order
-- each round: the difference to them is the check commit makes before it
-- writes, which a start makes again when it reads the root, and the
-- difference between the two is the commits' own spread. A quarter of
-- such a root, 16,000 items in bytes as a peer would write them, is
-- decoded in turn as items and as numbers: the difference is the check
-- alone, which every read of such bytes makes. Then a message
-- of 240 such items, about the most a message across cells holds, is sent
-- and received on a channel of the cell in turn with its twin of numbers:
-- the difference is the check send makes, which a recv across cells
-- makes again. Run it with incognito=1, since every commit writes a
-- megabyte into the store.
-- run: linkbench: commit of 65000 links: <ns> ns on average, the fastest <ns> ns
-- run: linkbench: commit of 65000 numbers: <ns> ns on average, the fastest <ns> ns
-- run: linkbench: commit of 65000 numbers again: <ns> ns on average, the fastest <ns> ns
-- run: linkbench: decode of 16000 links: <ns> ns each (three such lines)
-- run: linkbench: decode of 16000 numbers: <ns> ns each (three such lines)
-- run: linkbench: send and recv of 240 links: <ns> ns each (three such lines)
-- run: linkbench: send and recv of 240 numbers: <ns> ns each (three such lines)
-- run: linkbench: ok

type Item = rec key int, next opt link Item;
type Twin = rec key int, next i32;
type Chain = rec items fix 65000 Item;
type Plain = rec items fix 65000 Twin;

persist chain Chain;
persist plain Plain;
persist again Plain;

type Long = rec items fix 16000 Item;
type Wide = rec items fix 16000 Twin;
type Batch = rec items fix 240 Item;
type Flat = rec items fix 240 Twin;

fn main = {
  let freq = hz ();
  if freq == 0 then panic "linkbench: CNTFRQ_EL0 is zero\n";
  for i in 0..64999 {
    chain.items[i].key = i;
    chain.items[i].next = ref chain.items[i + 1];
    plain.items[i].key = i;
    plain.items[i].next = i32 8;
    again.items[i].key = i;
    again.items[i].next = i32 8;
  };
  let rounds = 30;
  var sums = fix 3 int;
  var best = fix 3 int;
  for k in 0..3 { best[k] = 1000000000000; };
  for r in 0..rounds {
    for j in 0..3 {
      let k = (r + j) % 3;
      let t0 = ticks ();
      if k == 0 then { commit chain; } else if k == 1 then { commit plain; } else { commit again; };
      let dt = ticks () - t0;
      sums[k] = sums[k] + dt;
      if dt < best[k] then best[k] = dt;
    };
  };
  commits "links" (sums[0] / rounds) best[0] freq;
  commits "numbers" (sums[1] / rounds) best[1] freq;
  commits "numbers again" (sums[2] / rounds) best[2] freq;
  let m = try memcreate 266240;
  let bytes = try map m;
  for i in 0..16000 { store bytes (i * 16) Twin { i, i32 (if i < 15999 then 8 else 0) }; };
  for pass in 0..3 {
    decodes "links" (longs bytes[0..256000] 200) freq;
    decodes "numbers" (wides bytes[0..256000] 200) freq;
  };
  var b = Batch { fix 240 Item };
  var f = Flat { fix 240 Twin };
  for i in 0..239 { b.items[i].next = ref b.items[i + 1]; f.items[i].next = i32 8; };
  let bw, br = channel Batch 1;
  let fw, fr = channel Flat 1;
  let n = 20000;
  var got = 0;
  for pass in 0..3 {
    let t3 = ticks ();
    for k in 0..n { try send bw b; if let x = recv br then got = got + 1; };
    let t4 = ticks ();
    for k in 0..n { try send fw f; if let y = recv fr then got = got + 1; };
    let t5 = ticks ();
    sends "links" n (t4 - t3) freq;
    sends "numbers" n (t5 - t4) freq;
  };
  assert got == 6 * n;
  print "linkbench: ok\n";
  exit 0;
};

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;

fn commits what view byte, mean int, best int, freq int = {
  print "linkbench: commit of 65000 " what ": " (ns mean freq) " ns on average, the fastest " (ns best freq) " ns\n";
};

-- n decodes of the bytes as a Long, whose check reads 15,999 links, and
-- as a Wide, whose check is its size: the ticks they took. Each its own
-- function, which does not suspend, so that the 256,000 bytes decoded are
-- on the C stack and not in a coroutine's frame.
fn longs bytes view byte, n int -> int = {
  var got = 0;
  let t0 = ticks ();
  for k in 0..n { if decode Long bytes then got = got + 1; };
  let t1 = ticks ();
  assert got == n;
  return t1 - t0;
};

fn wides bytes view byte, n int -> int = {
  var got = 0;
  let t0 = ticks ();
  for k in 0..n { if decode Wide bytes then got = got + 1; };
  let t1 = ticks ();
  assert got == n;
  return t1 - t0;
};

fn decodes what view byte, ticks int, freq int = {
  print "linkbench: decode of 16000 " what ": " (ns ticks freq / 200) " ns each\n";
};

fn sends what view byte, n int, ticks int, freq int = {
  print "linkbench: send and recv of 240 " what ": " (ns ticks freq / n) " ns each\n";
};
