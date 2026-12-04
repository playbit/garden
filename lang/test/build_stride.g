-- expect: ok
-- run: stride: 10 odd primes to 31, 167 to 1000
-- A loop that steps by a variable inside a loop that moves its start and
-- step: the sieve strikes the odd multiples of each odd prime p from p * p
-- on, by 2 * p. Clang 23 vectorizes the inner loop and computes its trip
-- count 128 bits wide, a division the C compiler calls __udivti3 for,
-- which the runtime has (cell/div.c): the Makefile's link of this program
-- fails without it. Whether another clang calls it is that compiler's
-- choice; llvm-nm on this program's object says. The limits come through
-- a channel, so that clang cannot fold them.
global composite arr 1024 byte
-- The odd primes from 3 to r, r below 1024.
fn oddprimes r int -> int = {
  for i in 0..composite.len { composite[i] = 0 }
  var n = 0
  var p = 3
  while p <= r {
    if composite[p] == 0 then {
      n = n + 1
      var q = p * p
      while q <= r {
        composite[q] = 1
        q = q + 2 * p
      }
    }
    p = p + 2
  }
  n
}
fn main = {
  let tx, rx = channel int 2
  try send tx 31
  try send tx 1000
  let a = oddprimes (try recv rx)
  let b = oddprimes (try recv rx)
  print "stride: " a " odd primes to 31, " b " to 1000\n"
  drop tx
  drop rx
}
