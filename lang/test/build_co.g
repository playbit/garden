-- expect: ok
-- suspends: fn double
-- suspends: fn relay
-- suspends: fn waiter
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
-- returns), and a var task reassigned, which drops the task it held. An
-- awaited value is bound before it is printed: print writes each argument
-- as it is evaluated, and the waiter prints while main awaits.
fn square n int -> int = n * n;
fn double ch chan int -> int = { let v = try recv ch; v * 2; };
fn relay ch chan int, n int -> int = { let d = double ch; d + n; };
fn waiter ch chan int = { let v = recv ch; if v then panic "co: a value\n" else print "co: canceled\n"; };
fn main = {
  let ch = channel int 1;
  let a = go double ch;
  let b = go square 3;
  try send ch 3;
  let x, y = await a, b;
  let t = go relay ch 20;
  try send ch 5;
  print "co: " (try x) " " (try y) "\n";
  let r = try await t;
  print "co: " r "\n";
  { let w = go waiter ch; };
  var u = go square 1;
  u = go square 2;
  let s = try await u;
  print "co: " s "\n";
  print "co: ok\n";
  exit 0;
};
