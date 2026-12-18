-- expect: E024 saved:0 NotFlat opt cap prog0 holds cap prog0
-- expect: E027 borrow:1 Moved p, which its form uses as a handle after this
-- expect: E027 overwrite:2 Moved target assigned over, which drops the handle its form uses after this
-- expect: E027 moved:2 Moved p moved at moved:1
-- expect: E025 encode_it:1 Schema cap prog0 holds a handle, which bytes cannot carry
fn consume p cap prog int -> int = { drop p; return 1 }
fn borrow p cap prog int = { let _ = spawn prog p (consume p) }
fn overwrite p cap prog int, q cap prog int = {
  var target = p
  let _ = spawn prog target { target = q; 42 }
}
fn moved p cap prog0, out wchan cap prog0 = {
  try send out p
  let _ = spawn prog p ()
}
fn encode_it p cap prog0 = { let _ = encode p }
persist saved opt cap prog0
fn main = commit saved
