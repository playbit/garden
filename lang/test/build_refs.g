-- expect: ok
-- run: 2
-- run: 3 2 1.0 0 2 1.0 0
-- run: 1 1
-- References as C pointers (lang.md 2, "Binding and references"): the
-- implicit ref at a ref parameter, a write through a ref parameter, a
-- let reference that writes through, a var reference retargeted and
-- written through, copy, an opt ref narrowed and retargeted to, a ref
-- stored in a field and read back as an opt ref; a ref of a buffer, a
-- local's and a global's returned, which is the buffer's own pointer.
type Item = rec id int, w float
type Node = rec key int, next opt ref Node
fn bump r ref int = { r = 3 }
fn inc item ref Item = { item.id = item.id + 1 }
fn first xs ref arr 3 Item -> ref Item = ref xs[0]
global log buffer int
fn logref -> ref buffer int = ref log
fn add xs ref buffer int = { push xs 5 }
fn nested x opt opt ref int = { }
fn start i ref cap Instance, p ref cap prog int, h ref opt cap Space, d ref opt cap Space = {
  let _, _, _ = std.instance.start_program i "x" p 1 h d (loop { })
}
fn divergent c bool = {
  if c then start (loop { }) (loop { }) (loop { }) (loop { })
  if c then { let _, _ = std.clipboard.device.open (loop { }) }
  if c then { let _ = spawn coro nested (loop { }) }
  if c then nested (loop { })
  bump (if c then { return } else { return })
}
fn main = {
  divergent false
  var x = 1
  bump x
  var items = arr 3 Item
  items[1] = Item { 7, 0.5 }
  inc items[1]
  let f = first items
  f.w = 2
  var r = ref items[0]
  r = ref items[1]
  r = Item { 2, 1 }
  let y = copy r
  var cur = ref items[2]
  let link = Some cur
  if link then { cur = link }
  var head = Node { 1, None }
  var second = Node { 2, None }
  head.next = ref second
  let nx = head.next
  if let nn = nx then print nn.key "\n"
  print x " " items[1].id " " items[1].w " " f.id " " y.id " " y.w " " cur.id "\n"
  var bs = buffer int
  let rb = ref bs
  add rb
  add (logref ())
  print bs.len " " log.len "\n"
  exit 0
}
