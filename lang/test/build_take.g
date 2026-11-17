-- expect: ok
-- run: 0 1 2 3
-- run: 10 13
-- run: closed
-- run: 2 taken, 1 left
-- run: plain read twice: 7
-- run: taken once
-- Handles in a collection (lang.md 4, "Handles are single-owner"): an opt
-- part of a var, or of what a reference reaches, gives its handle up to a
-- move and is None after. Channels held in an arr n T and found by index, a
-- handle taken out of a received record's field, the same through a ref
-- parameter, a channel whose last wchan the collection's drop closes,
-- handles in a buffer, and a generic function whose instance for a plain
-- type reads where its instance for a handle takes.
type Msg = rec n int;
type Note = rec tx opt wchan Msg, n int;
fn tell txs ref arr 4 opt wchan Msg, k int, n int -> bool = if let t = txs[k] then {
  let ok = send t Msg { n };
  txs[k] = Some t;
  ok;
} else false;
fn main = {
  var txs = arr 4 opt wchan Msg;
  let tx, rx = channel Msg 8;
  for k in 0..4 { txs[k] = Some (clone tx); };
  drop tx;
  for k in 0..4 { try tell txs k k; };
  for k in 0..4 { print (try recv rx).n (if k < 3 then " " else "\n"); };
  let ntx, nrx = channel Note 2;
  let mtx, mrx = channel Msg 2;
  try send ntx Note { tx = Some mtx, n = 10 };
  var note = try recv nrx;
  if let t = note.tx then { try send t Msg { note.n }; try send t Msg { note.n + 3 }; };
  print (try recv mrx).n " " (try recv mrx).n "\n";
  if let none = note.tx then print "still held\n";
  { let keep = txs; };
  if recv rx then print "open\n" else print "closed\n";
  var held = buffer opt rchan Msg;
  for k in 0..3 { let a, b = channel Msg 1; push held (Some b); try send a Msg { k }; };
  var taken = 0;
  for k in 0..2 { if let r = held[k] then { if recv r then taken = taken + 1; }; };
  var left = 0;
  for k in 0..3 { if let r = held[k] then left = left + 1; };
  print taken " taken, " left " left\n";
  var ns = arr 2 opt int;
  ns[0] = Some 7;
  let a = peek ns;
  if let v = peek ns then print "plain read twice: " v "\n";
  var ws = arr 2 opt wchan Msg;
  let wtx, wrx = channel Msg 1;
  ws[0] = Some wtx;
  let first = peek ws;
  if let again = peek ws then print "taken twice\n" else print "taken once\n";
  exit 0;
};
fn peek xs ref arr 2 opt T -> opt T = { let x = xs[0]; x; };
