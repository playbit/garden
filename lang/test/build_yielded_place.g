-- expect: ok
-- A choice between places that were there before it, one that holds a
-- mapping, is that place. It is read where it lies and moves nothing.
type Room = rec n int, m opt cap Memory
global one Room

fn main = {
  let k = one.n
  let other = Room { 3, None }
  print { one }.n
  print { { other } }.n
  print (match k { 2 => one; _ => { print k; one } }).n
  print (if k == 2 then one else { return }).n
}
