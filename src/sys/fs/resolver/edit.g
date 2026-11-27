-- Materialize a subtree deletion at the author's snapshot, once. A receiver
-- only tests the IDs and causal context of the resulting immutable group.
fn deletion rows view Row, file File -> buffer Fact = {
  var changes = buffer Fact
  if file.id == 1 || rowof rows file < 0 then return changes
  for r in rows {
    if index.below rows r.file file then push changes Fact { op = Delete, id = r.file.id }
  }
  changes
}

-- Reaffirm only placements selected by cycle fallback on either path. An
-- ancestor might be common to both paths; issue one fact for its binding.
fn move rows view Row, file File, parent File, name str, stamp Stamp -> buffer Fact = {
  var changes = buffer Fact
  let i = rowof rows file
  let p = rowof rows parent
  if file.fs != parent.fs || i < 0 || p < 0 || rows[p].active || !names.component name || file.id == 1 || index.below rows parent file then return changes
  let r = rows[i]
  if r.parent == parent.id && equal r.name name || r.maxrank == 0xFFFFFFFFFFFFFFFF then return changes
  push changes Fact { op = Move, id = file.id, fields = r.fields, parent = parent.id, name = name, rank = r.maxrank + 1, origin = stamp }
  for path in 0..2 {
    var j = if path == 0 then rowof rows File { file.fs, r.parent } else p
    for depth in 0..rows.len {
      let ancestor = rows[j]
      if ancestor.parent == 0 then break
      if ancestor.fallback then {
        if ancestor.maxrank == 0xFFFFFFFFFFFFFFFF then return buffer Fact
        var added = false
        for f in changes { if f.id == ancestor.file.id then added = true }
        if !added then push changes Fact { op = Fallback, id = ancestor.file.id, parent = ancestor.parent, name = ancestor.requested, rank = ancestor.maxrank + 1, origin = ancestor.origin }
      }
      j = rowof rows File { file.fs, ancestor.parent }
    }
  }
  changes
}

-- Make a named entry's metadata patch from the selected base. Repeating the
-- same type or immediate alias preserves its assignment and emits no edit.
fn metadata row Row, stamp Stamp, kind str, target File -> opt Fact = {
  if !validtarget target || !names.utf8 kind then return None
  var fields = row.fields
  let typechanged = !equal fields.kind.bytes kind
  let aliaschanged = !samefile fields.alias.target target
  if typechanged == aliaschanged || row.active && !aliaschanged then return None
  if aliaschanged && target.id > 0 && row.children then return None
  if typechanged then fields.kind = Value { stamp, kind }
  if aliaschanged then fields.alias = Alias { stamp, target }
  Some Fact { op = Change, id = row.file.id, fields = fields }
}
