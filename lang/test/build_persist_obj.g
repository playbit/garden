-- expect: ok
-- Roots that are objects of their own (lang.md 3, "Persistent roots";
-- lang_plan.md A8b): a buffer, a rec holding one with links between its
-- elements, an arr, a packed enum, an enum one of whose variants holds an
-- arr and an opt of an arr, each a space mapped in the high half; a
-- fixed-size root beside them, an entry of the table; one commit of roots
-- of both kinds; a root's bytes printed, which go through RAM; and a trim
-- of a root, which empties it and keeps its blocks.
type Item = rec key int, next opt link Item;
type List = rec count int, items buffer Item;
type Shape = enum Dot | Circle r float;
type Label = enum Num n int | Str s arr byte;
persist log buffer int;
persist list List;
persist name arr byte;
persist shape packed Shape;
persist label Label;
persist note opt arr byte;
persist starts int;
fn main = {
  starts = starts + 1;
  push log starts;
  let first = push list.items Item { 1, None };
  let second = push list.items Item { 2, None };
  second.next = first;
  list.count = list.items.len;
  name = copy "garden";
  shape = Circle { 1 };
  label = Str { copy "root" };
  note = Some (copy "kept");
  print name "\n";
  commit starts log list name shape label note;
  trim log;
  exit 0;
};
