-- expect: ok
-- suspends: fn square need 0
-- suspends: fn double need 0
-- suspends: fn relay need 0
-- suspends: fn waiter need 0
-- suspends: fn main
-- run: co: 6 9
-- run: co: 30
-- run: co: canceled
-- run: co: 4
-- run: co: ok
-- Coroutines (lang.md 4): go of a function that suspends and of one that
-- does not, await of one task and of two, a task without a result, a
-- coroutine called directly, which runs inside its caller, a task dropped
-- at scope exit, which cancels its coroutine (its recv returns None and it
-- returns), and a var task reassigned, which drops the task it held. The
-- one receiving handle is cloned for each coroutine that reads from it. An
-- awaited value is bound before it is printed: print writes each argument
-- as it is evaluated, and the waiter prints while main awaits. The report
-- names every root go starts with its stack need, square's line saying it
-- never suspends.
fn square n int -> int = n * n;
fn double ch rchan int -> int = { let v = try recv ch; v * 2; };
fn relay ch rchan int, n int -> int = { let d = double ch; d + n; };
fn waiter ch rchan int = { let v = recv ch; if v then panic "co: a value\n" else print "co: canceled\n"; };
fn main = {
  let tx, rx = channel int 1;
  let a = go double (clone rx);
  let b = go square 3;
  try send tx 3;
  let x, y = await a, b;
  let t = go relay (clone rx) 20;
  try send tx 5;
  print "co: " (try x) " " (try y) "\n";
  let r = try await t;
  print "co: " r "\n";
  { let w = go waiter (clone rx); };
  var u = go square 1;
  u = go square 2;
  let s = try await u;
  print "co: " s "\n";
  print "co: ok\n";
  exit 0;
};
