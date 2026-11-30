-- expect: E021 f:2 RootEscapes x -> keep
-- expect: E021 g:2 RootEscapes x -> p.a
-- expect: E021 h:2 RootEscapes items -> cur
-- expect: E021 k:1 RootEscapes a temporary -> s
-- A reference stored where it outlives its root (lang.md 2): into a
-- global, into a field of a value bound outside its block, a var
-- reference retargeted into a shorter-lived buffer, and a slice of a
-- temporary bound past its statement. m is fine: x and p die together.
type Item = rec id int, w float
type Pair = rec a ref Item
global base Item = Item { 0, 0 }
global keep opt ref Item
fn f = { var x = Item { 1, 0 }; keep = ref x; }
fn g = { var p = Pair { ref base }; { var x = Item { 1, 0 }; p.a = ref x; }; }
fn h pool ref buffer Item = {
  var cur = ref pool[0]
  { var items = buffer Item; push items Item { 1, 0 }; cur = ref items[0]; }
  print cur.id
}
fn fetch -> arr byte = copy "abc"
fn k = { let s = (fetch ())[0..1]; print s; }
fn m1 = { var x = Item { 1, 0 }; var p = Pair { ref base }; p.a = ref x; }
