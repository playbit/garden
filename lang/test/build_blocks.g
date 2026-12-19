-- expect: ok
-- run: 2 2.5 206 6 3.5 30 -1 5 1
-- Instances and blocks (lang.md 2, "Definitions"): a generic function as
-- one C function per instance, a function with block parameters inlined
-- at its call site with the blocks inlined where it calls them, so a
-- block reads and writes the caller's locals; "it", named parameters, a
-- block with a result, return from, a block nested in a block.
fn same x T -> T = x
fn each n int, f (fn int) = { for i in 0..n { f i } }
fn fold n int, z T, f (fn T, int -> T) -> T = { var acc = z; for i in 0..n { acc = f acc i }; acc }
fn find n int, key int -> int = { each n { if it == key then return it * 10 from find }; -1 }
fn apply f (fn -> int) -> int = f ()
fn main = {
  let a = same 2
  let b = same 2.5
  var total = 0
  each 4 { total = total + it }
  let sum = fold 4 0 { acc i => acc + i }
  let fsum = fold 3 0.5 { acc _ => acc + 1 }
  let found = find 5 3
  let missing = find 5 9
  let five = apply { 5 }
  -- The condition's loop must not replace the outer break's cleanup boundary.
  while (apply { loop { break }; 1 }) == 1 { break }
  let nested = fold 2 0 { acc i => { each 1 { total = total + 100 }; acc + i } }
  print a " " b " " total " " sum " " fsum " " found " " missing " " five " " nested "\n"
  exit 0
}
