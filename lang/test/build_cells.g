-- expect: ok
-- run: cells: buffered and parked values crossed in order: 1234
-- run: cells: a reply came back on the channel the request carried: 49
-- run: cells: the cell that got the Memory object stored into it: 42
-- run: cells: a cell whose handle another cell dropped is gone
-- run: cells: select: -1 then 100
-- run: cells: two receivers of one channel: 1 2
-- run: cells: a canceled receiver found -1
-- run: cells: after it the next value still arrives: 7
-- run: cells: a send to a cell that is gone is false
-- run: cells: a send into a queue with every slot used is false
-- run: cells: strings of length 0 2 0 crossed
-- run: cells: a select with default received 6 across cells
-- run: cells: sixteen requests of five handles each, buffered before their cell ran: 120
-- run: cells: unbuffered channels whose rchans left, held at once: 20
-- run: cells: a select beside a send to a busy cell took its other case: 100
-- run: cells: ten clones of one rchan sent to a cell that has not read them
-- run: cells: beside six clones another holder parked, the first's next still went
-- run: cells: ok
-- Channels across cells (lang.md 4, docs/lang_plan.md A7), each case its
-- own cells, main alone printing. A channel crosses with two values
-- buffered and a sender parked, and the other cell receives all four in
-- order, then the close. A request carries the wchan to answer on. A
-- Memory capability moves in a message and the cell that gets it stores
-- through it. A cell handle moves in a message, and the cell that takes it
-- lets it go, which ends the cell it names. A select with default finds a
-- channel not ready; one without waits on a channel of the cell and one
-- across cells, which a cell two spawns away answers through a handle
-- that was passed on. Two coroutines receive on one channel across cells,
-- each its value, in order. A canceled receiver finds None, and the credit
-- it left takes the next value into the cell, where the next recv finds
-- it. A send to a cell that returned is false. A seventeenth send into a
-- channel of sixteen that nobody reads is false, since sv has no event
-- for room. An empty string crosses. A select with default polls a
-- channel across cells and gets its values. Sixteen requests of five
-- handles each, buffered before the cell that answers them ran, take no
-- more records there than it has. Twenty unbuffered channels whose rchans
-- went to another cell cost their holder no buffer. A select whose first
-- case is a send to a cell that is not receiving parks on its second, a
-- channel of the cell, and runs that case when it completes. Ten clones
-- of one rchan go into a queue whose cell has not read them, eleven
-- capabilities to receive from one channel at once. A cell given one clone
-- of an rchan parks six clones of it in a queue nobody reads, and the
-- clone the first holder sends next goes as any other: what another
-- holder does with a channel takes nothing from this one.
type Req = rec n int, reply wchan int;
type Gift = rec mem cap Memory, back wchan int;
type Hand = rec c cell;
type Five = rec
  n int,
  a wchan int,
  b wchan int,
  c wchan int,
  d wchan int,
  e wchan int;
fn feeder ready wchan int, out wchan int = { try send ready 0; try send out 3; try send out 4; };
fn summer nums rchan int, total wchan int = {
  var s = 0;
  for v in nums { s = s * 10 + v; };
  try send total s;
};
fn server reqs rchan Req = { for r in reqs { try send r.reply (r.n * r.n); }; };
fn opener gifts rchan Gift = {
  for g in gifts {
    let b = try map g.mem;
    store b 0 (load int b 0 + 1);
    try send g.back (load int b 0);
  };
};
fn sleeper hold rchan int, gone wchan int = { for v in hold { try send gone v; }; };
fn reaper hands rchan Hand = { for h in hands { }; };
fn leaf out wchan int, done wchan int = { try send out 99; };
fn relay out wchan int = {
  let done, wait = channel int;
  let b = try spawn leaf out done;
  for v in wait { };
};
fn count out wchan int, first int, n int = { for i in 0..n { try send out (first + i); }; };
fn quitter nums rchan int, bye wchan int = { };
fn taker nums rchan int, got wchan int = {
  if let v = recv nums then try send got v else try send got (0 - 1);
};
fn nudge wake wchan int = { try send wake 0; };
fn keeper nums rchan int, hold rchan int, ready wchan int = {
  try send ready 0;
  for v in hold { };
};
fn measure texts rchan arr byte, out wchan int = { for t in texts { try send out t.len; }; };
fn fives reqs rchan Five = { for r in reqs { try send r.a r.n; }; };
fn drain jobs rchan rchan arr byte, out wchan int = {
  var n = 0;
  for r in jobs { n = n + 1; };
  try send out n;
};
fn hoard clones rchan rchan int, hold rchan int, ready wchan int = {
  try send ready 0;
  for v in hold { };
};
fn spender mine rchan int, sink wchan rchan int, done wchan int, hold rchan int = {
  for i in 0..6 { try send sink (clone mine); };
  try send done 0;
  for v in hold { };
};
fn main = {
  let ready, started = channel int 1;
  let tx, rx = channel int 2;
  let total, sum = channel int 1;
  try send tx 1;
  try send tx 2;
  let f = go feeder ready (clone tx);
  try recv started;
  let s = try spawn summer rx total;
  drop tx;
  try await f;
  print "cells: buffered and parked values crossed in order: " (try recv sum) "\n";
  let ask, reqs = channel Req;
  let sv = try spawn server reqs;
  let reply, answer = channel int 1;
  try send ask Req { 7, reply };
  print "cells: a reply came back on the channel the request carried: " (try recv answer) "\n";
  drop ask;
  let give, gifts = channel Gift;
  let o = try spawn opener gifts;
  let mem = try memcreate 4096;
  store (try map mem) 0 41;
  let back, opened = channel int 1;
  try send give Gift { mem, back };
  print "cells: the cell that got the Memory object stored into it: " (try recv opened) "\n";
  drop give;
  let stay, hold = channel int;
  let gone, left = channel int;
  let sl = try spawn sleeper hold gone;
  let pass, hands = channel Hand;
  let r = try spawn reaper hands;
  try send pass Hand { sl };
  for v in left { };
  print "cells: a cell whose handle another cell dropped is gone\n";
  drop pass;
  let out, far = channel int;
  let neartx, near = channel int;
  let first = select { recv far v => v; default => 0 - 1; };
  let rl = try spawn relay out;
  let second = select { recv near v => v; recv far v => v + 1; };
  print "cells: select: " first " then " second "\n";
  let nums, numsrx = channel int;
  let got, results = channel int 4;
  let t1 = go taker (clone numsrx) (clone got);
  let t2 = go taker (clone numsrx) (clone got);
  let c1 = try spawn count (clone nums) 1 2;
  let a = try recv results;
  let b = try recv results;
  print "cells: two receivers of one channel: " a " " b "\n";
  let wake, woke = channel int 1;
  let t3 = go taker (clone numsrx) (clone got);
  let n = go nudge wake;
  try recv woke;
  drop t3;
  print "cells: a canceled receiver found " (try recv results) "\n";
  let c2 = try spawn count nums 7 1;
  print "cells: after it the next value still arrives: " (try recv numsrx) "\n";
  let qt, qr = channel int;
  let bye, byes = channel int;
  let q = try spawn quitter qr bye;
  for v in byes { };
  let sent = send qt 5;
  print "cells: a send to a cell that is gone is " sent "\n";
  let ftx, frx = channel int 16;
  let hup, held = channel int;
  let kready, kstarted = channel int 1;
  let kp = try spawn keeper frx held kready;
  try recv kstarted;
  for i in 0..16 { try send ftx i; };
  let more = send ftx 16;
  print "cells: a send into a queue with every slot used is " more "\n";
  drop hup;
  let stx, srx = channel arr byte 4;
  let lens, lensrx = channel int 4;
  let ms = try spawn measure srx lens;
  try send stx (copy "");
  try send stx (copy "ab");
  try send stx (copy "");
  drop stx;
  print "cells: strings of length " (try recv lensrx) " " (try recv lensrx) " " (try recv lensrx) " crossed\n";
  let ptx, prx = channel int 4;
  let pc = try spawn count ptx 1 3;
  var seen = 0;
  var polls = 0;
  while seen < 6 {
    select { recv prx v => { seen = seen + v; }; default => { polls = polls + 1; }; };
    if polls > 1000000000 then panic "cells: a select with default never saw the other cell's values\n";
  };
  print "cells: a select with default received " seen " across cells\n";
  let ftx5, frx5 = channel Five 16;
  let ans, ansrx = channel int 16;
  for i in 0..16 {
    try send ftx5 Five { i, clone ans, clone ans, clone ans, clone ans, clone ans };
  };
  let fw = try spawn fives frx5;
  drop ftx5;
  drop ans;
  var fsum = 0;
  for v in ansrx { fsum = fsum + v; };
  print "cells: sixteen requests of five handles each, buffered before their cell ran: " fsum "\n";
  let jobs, jobsrx = channel rchan arr byte;
  let keep, kept = channel wchan arr byte 32;
  let drained, dn = channel int 1;
  let dw = try spawn drain jobsrx drained;
  for i in 0..20 { let wt, rt = channel arr byte; try send jobs rt; try send keep wt; };
  drop jobs;
  print "cells: unbuffered channels whose rchans left, held at once: " (try recv dn) "\n";
  let ntx, nrx = channel int;
  let hup2, held2 = channel int;
  let kready2, kstarted2 = channel int 1;
  let kp2 = try spawn keeper nrx held2 kready2;
  try recv kstarted2;
  let tick, tickrx = channel int;
  let nd = go nudge tick;
  let which = select { send ntx 5 => 0 - 1; recv tickrx v => v + 100; };
  print "cells: a select beside a send to a busy cell took its other case: " which "\n";
  drop hup2;
  let vtx, vrx = channel int;
  let ctx, crx = channel rchan int 16;
  let hup3, held3 = channel int;
  let kready3, kstarted3 = channel int 1;
  let hd = try spawn hoard crx held3 kready3;
  try recv kstarted3;
  for i in 0..10 { try send ctx (clone vrx); };
  print "cells: ten clones of one rchan sent to a cell that has not read them\n";
  let wtx, wrx = channel int;
  let sink, sunk = channel rchan int 16;
  let hup4, held4 = channel int;
  let spent, spentrx = channel int 1;
  let sp = try spawn spender (clone wrx) sink spent held4;
  try recv spentrx;
  try send ctx (clone wrx);
  print "cells: beside six clones another holder parked, the first's next still went\n";
  drop hup3;
  drop hup4;
  print "cells: ok\n";
};
