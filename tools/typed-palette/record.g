fn index_of name str -> int = {
  for i in 0..7 { if lex.same name (sys.home.appearance.key i) then return i }
  -1
}

fn record_value t ref types.Table, tree ref types.Source -> Result = {
  var schema = u32 0
  var value = u32 0
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let n = tree.nodes[int d.node]
    let name = tree.input.source[d.name..d.end]
    if n.kind == parse.Type && lex.same name "Palette" && n.b == 0 then schema = d.node else if n.kind == parse.Constant && lex.same name "PALETTE" then value = d.node else if n.kind == parse.Constant && lex.same name "ACCENT" then {
      let helper = instance.field_type t tree n 0
      if t.items[int helper].kind != types.U32 || t.values[i].state != fold.FOLDED then return Shape
    } else return Shape
  }
  if schema == 0 || value == 0 then return Shape
  let decl = tree.nodes[int value]
  let id = instance.field_type t tree decl 0
  let ty = t.items[int id]
  if ty.kind != types.Named || ty.a != schema then return Shape
  let body = tree.nodes[int tree.nodes[int schema].a]
  if body.kind != parse.Record then return Shape
  var field = body.a
  var order = buffer 7 int
  while field != 0 {
    let f = tree.nodes[int field]
    let part = instance.field_type t tree f 0
    let i = index_of (types.spelling tree f)
    if i < 0 || t.items[int part].kind != types.U32 || order.len == 7 then return Shape
    push order i
    field = f.next
  }
  if order.len != 7 || t.error.len != 0 then return Shape
  let init = tree.nodes[int decl.b]
  if init.kind != parse.Construct then return Shape
  var arg = init.a
  var count = 0
  var p = sys.home.look.Palette { }
  while arg != 0 {
    let a = tree.nodes[int arg]
    if count == 7 then return Shape
    let named = a.kind == parse.Named
    let i = if named then index_of (types.spelling tree a) else order[count]
    if i < 0 then return Shape
    -- instance.constant_field checks and discards this number.
    let x = fold.numeric t tree (if named then a.a else arg) 0 types.U32 true
    if t.error.len != 0 || x.negative != 0 then return Shape
    sys.home.appearance.setcolor p i (u32 x.magnitude)
    count = count + 1
    arg = a.next
  }
  -- Named construction permits omission. Require every field.
  if count != 7 then return Shape
  publish p
}
