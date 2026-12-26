fn scalars t ref types.Table, tree ref types.Source -> Result = {
  var p = sys.home.look.Palette { }
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let decl = tree.nodes[int d.node]
    if decl.kind != parse.Constant then return Shape
    let ty = instance.field_type t tree decl 0
    let item = t.values[i]
    if t.error.len != 0 || t.items[int ty].kind != types.U32 || item.state != fold.FOLDED then return Shape
    let name = tree.input.source[d.name..d.end]
    var j = 0
    while j < 7 {
      let key = sys.home.appearance.key j
      if key.len == name.len then {
        var k = 0
        while k < key.len && name[k] + 32 == key[k] { k = k + 1 }
        if k == key.len then break
      }
      j = j + 1
    }
    if j == 7 then return Shape
    if item.magnitude > 0xffffff then return RGB
    sys.home.appearance.setcolor p j (u32 item.magnitude)
  }
  -- Whole already rejected duplicate definitions.
  if tree.definitions.len != 7 then return Shape
  publish p
}

fn clock_value t ref types.Table, tree ref types.Source -> Result = {
  var found = false
  var minutes = 0
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let decl = tree.nodes[int d.node]
    if decl.kind != parse.Constant then return Shape
    let ty = instance.field_type t tree decl 0
    let item = t.values[i]
    if t.error.len != 0 || t.items[int ty].kind != types.Int || item.state != fold.FOLDED then return Shape
    let name = tree.input.source[d.name..d.end]
    if lex.same name "HOURS" then continue
    if !lex.same name "OFFSET_MINUTES" then return Shape
    if item.magnitude > 840 then return Range
    minutes = if item.negative != 0 then -(int item.magnitude) else int item.magnitude
    if minutes < sys.home.clock.FIRST || minutes > sys.home.clock.LAST then return Range
    found = true
  }
  if !found then return Shape
  minutes_read = minutes
  OK
}
