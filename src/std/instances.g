-- A complete replacement on each change. Slot zero is this boot. Only
-- the prefix through count is live. A detached view has no remote rows.
type View = rec
  generation u64,
  online byte,
  count byte,
  ids arr 32 arr 16 byte

fn find v ref View, id arr 16 byte -> int = {
  for i in 0..int v.count { if ap.equal v.ids[i] id then return i }
  -1
}
