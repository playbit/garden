-- The index of a pinned set of visible rows (possibly from several file
-- systems). A direct row has a blob; an inverse row has an immediate target.
type Binding = rec
  file File,
  blob str,
  target File,
  active bool

fn rebuild rows view Row -> buffer Binding = {
  var index = buffer Binding
  for r in rows {
    if r.fields.alias.target.id > 0 then push index Binding { file = r.file, target = r.fields.alias.target, active = r.active }
    if !r.active && r.fields.body.bytes.len > 0 then push index Binding { file = r.file, blob = r.fields.body.bytes }
  }
  index
}

fn below rows view Row, file File, scope File -> bool = {
  if file.fs != scope.fs then return false
  var i = rowof rows file
  for depth in 0..rows.len {
    if i < 0 then break
    if samefile rows[i].file scope then return true
    i = rowof rows File { file.fs, rows[i].parent }
  }
  false
}

fn allowed rows view Row, file File, scopes slice File -> bool = {
  for scope in scopes { if below rows file scope then return true }
  false
}

fn contains files view File, f File -> bool = {
  for v in files { if samefile v f then return true }
  false
}

-- Expand the inverse index from authorized direct bodies. Every intermediate
-- alias must be reachable under one of the supplied physical grants.
fn refs rows view Row, bindings view Binding, scopes slice File, blob str -> buffer File = {
  var hits = buffer File
  if blob.len == 0 then return hits
  for b in bindings { if equal b.blob blob && allowed rows b.file scopes then push hits b.file }
  for depth in 0..bindings.len {
    let n = hits.len
    for b in bindings {
      if b.active && contains hits b.target && !contains hits b.file && allowed rows b.file scopes then push hits b.file
    }
    if n == hits.len then break
  }
  hits
}

fn lookup rows view Row, parent File, name str -> int = {
  for r in rows {
    if r.file.fs == parent.fs && r.parent == parent.id && equal r.name name then return r.file.id
  }
  0
}

fn listing rows view Row, parent File -> buffer Row = {
  var result = buffer Row
  for r in rows {
    if r.file.fs != parent.fs || r.parent != parent.id then continue
    push result r
    var j = result.len - 1
    while j > 0 && names.compare result[j - 1].name result[j].name > 0 {
      let old = result[j]
      result[j] = result[j - 1]
      result[j - 1] = old
      j = j - 1
    }
  }
  result
}
