-- fmt: ok
-- The snippets of lang_research.md in the chosen syntax, as definitions.
fn mul bob int, cat int -> int = bob * cat;
fn send ch cap Channel, msg view byte, gift opt cap Any;
fn loops n int = { var items = buffer Item; for i in 0..n { push items Item { i, 0 }; }; };
fn add text view byte = { push doc.items text; };
fn each xs, n int;
fn filter xs view T, keep (fn T -> bool) -> buffer T;
fn branch x int -> int = if x > 2 then f x else g x;
fn index xs view int, i int, n int -> int = { let y = xs[i]; let z = xs[i + 1]; let s = xs[i..n]; y; };
fn refs items ref buffer Item -> int = { let first = ref items[0]; let x = copy r; cur = next; insert items 5; 0; };
raw fn flush = asm "dsb ishst";
raw fn ring -> Ring = { let r = at 0x7FFF0000 Ring; r; };
fn failure out wchan int, src rchan int -> int = { try send out 3; if let n = recv src then f n else break; 0; };
fn start url view byte -> task arr byte = { let a = go fetch url; a; };
fn spaces a int, b int -> int = a - -b;
