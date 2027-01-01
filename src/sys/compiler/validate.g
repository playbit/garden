-- A declaration is allocated before its children, and the next one after
-- them. A frozen program is not parsed in the order of its definitions.
fn end tree ref types.Source, member int -> int = {
  var i = int tree.definitions[member].node + 1
  while i < tree.nodes.len && !declares tree.nodes[i].kind { i = i + 1 }
  i
}

fn declares kind parse.Kind -> bool = kind == parse.Function || kind == parse.Global || kind == parse.Type || kind == parse.Constant || kind == parse.Persist

-- What a spawned cell does with a definition. It runs a global's
-- initializer, and reads or writes a persistent root.
const HELD byte = 1

const READ byte = 2
const WROTE byte = 4

-- What a program that starts with root holds: ordinary dependencies, and
-- every printer of the prelude once it prints. A prog operand starts
-- another program and has its own storage.
fn closure tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, root int, marks view byte, pending ref buffer int = {
  hold marks pending root
  var printers = false
  var i = 0
  while i < pending.len {
    let member = pending[i]
    let d = tree.definitions[member]
    for j in 0..d.count {
      let edge = b.edges[int d.edge + j]
      if edge.roles & resolve.LIVE != 0 then hold marks pending (int edge.target)
    }
    if !printers then {
      for n in tree.nodes[int d.node..end tree member] {
        if n.kind == parse.Name && tree.refs[int n.token] == 0 && lex.same (types.spelling tree n) "print" then printers = true
      }
      if printers then {
        for k in 0..resolve.PRINTERS {
          let owner = (bind.lookup b s tree.input (resolve.printer_name k)).owner
          if owner != 0 then hold marks pending (int owner - 1)
        }
      }
    }
    i = i + 1
  }
}

fn hold marks view byte, pending ref buffer int, i int = {
  if marks[i] & HELD != 0 then return
  marks[i] = marks[i] | HELD
  push pending i
}

-- Follow the checked calls from the pending functions and blocks. A cell
-- that one of them spawns has a table of its own. The cycle check left
-- each call with the one before it from the same caller.
fn follow tree ref types.Source, edges slice instance.Call, last view u32, spawned bool, seen view byte, pending ref buffer int = {
  var i = 0
  while i < pending.len {
    var id = last[pending[i]]
    i = i + 1
    while id != 0 {
      let edge = edges[int id - 1]
      id = edge.before
      let n = tree.nodes[int edge.node]
      if spawned || n.kind != parse.Prefix || n.flags != 2 then hold seen pending (int edge.destination - 1)
    }
  }
}

-- Mark the roots that a cell started at a vertex reads and writes, and
-- return whether it has a name. The cell also runs the initializers of the
-- globals of its program. Its name comes from what it stores itself, a
-- program that it starts, or a cell of its own that has a name.
fn stores t ref types.Table, tree ref types.Source, q ref instance.Queue, edges slice instance.Call, vertex int, marks view byte -> bool = {
  var last = buffer u32
  var seen = buffer byte
  for _ in 0..q.count {
    push last 0
    push seen 0
  }
  for i in 0..edges.len { if edges[i].caller != 0 then last[int edges[i].caller - 1] = u32 (i + 1) }
  var pending = buffer int
  hold seen[0..seen.len] pending vertex
  follow tree edges last[0..last.len] true seen[0..seen.len] pending
  var named = false
  for item in t.stores { if item.vertex != 0 && seen[int item.vertex - 1] != 0 then named = true }
  for i in 0..seen.len { seen[i] = 0 }
  trim pending
  hold seen[0..seen.len] pending vertex
  for item in t.stores {
    if item.kind == instance.Initializes && marks[int item.owner] & HELD != 0 then hold seen[0..seen.len] pending (int item.target - 1)
  }
  follow tree edges last[0..last.len] false seen[0..seen.len] pending
  for item in t.stores {
    let here = if item.vertex == 0 then marks[int item.owner] & HELD != 0 else seen[int item.vertex - 1] != 0
    if !here || item.kind == instance.Initializes || item.kind == instance.Programs then continue
    named = true
    if item.target == 0 then continue
    let i = int item.target - 1
    marks[i] = marks[i] | (if item.kind == instance.Writes then WROTE else READ)
  }
  named
}

-- Whether a call works on the private records of the default store.
fn record_call tree ref types.Source, node parse.Node -> bool = {
  if node.kind != parse.Call then return false
  let callee = tree.nodes[int node.a]
  if callee.kind != parse.Name || tree.refs[int callee.token] != 0 then return false
  let op = types.spelling tree callee
  op.len >= 6 && lex.same op[0..6] "record" && bind.declarable op
}

-- The definition that a spawn starts, or -1.
fn spawned tree ref types.Source, n parse.Node -> int = {
  let call = resolve.invocation tree.nodes n
  var head = if n.flags == 3 then tree.nodes[int call.a].b else call.a
  let given_program = types.operand tree head
  if n.flags == 3 && given_program.kind == parse.Call && lex.same (types.spelling tree tree.nodes[int given_program.a]) "prog" && tree.refs[int tree.nodes[int given_program.a].token] == 0 then head = given_program.b
  fold.declaration tree (types.operand tree head)
}

type Site = rec node int, owner int, target int

-- Frozen definitions are parsed in namespace order, which may
-- differ from their order in the input token stream.
-- Whether the cell has the name it needs. A binding can still be wrong.
-- The vertex is that of the function that the spawn starts.
fn spawn_site out ref buffer byte, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, q ref instance.Queue, edges slice instance.Call, n parse.Node, d snapshot.Definition, vertex int -> bool = {
  let call = resolve.invocation tree.nodes n
  let root = spawned tree n
  if root < 0 then return true
  let fnc = tree.definitions[root]
  if tree.nodes[int fnc.node].kind != parse.Function then return true
  var marks = buffer byte
  for _ in tree.definitions { push marks 0 }
  var held = false
  if n.flags == 3 then {
    var pending = buffer int
    closure tree b s root marks[0..marks.len] pending
    for member in pending {
      if tree.nodes[int tree.definitions[member].node].kind == parse.Persist then held = true
    }
  } else {
    for member in tree.program {
      if tree.definitions[int member].roles & resolve.LIVE != 0 then marks[int member] = HELD
    }
  }
  let stored = stores t tree q edges vertex marks[0..marks.len] || held
  let original = tree.nodes[int n.a]
  let named = original.kind == parse.Call && original.b != call.b
  let given = if named then types.spelling tree tree.nodes[int original.b] else ""
  let full = tree.input.source[fnc.name..fnc.end]
  var end = full.len
  while end > 0 && full[end - 1] != 46 { end = end - 1 }
  if end != 0 then end = end - 1
  var start = end
  while start > 0 && full[start - 1] != 46 { start = start - 1 }
  let word = if named then given[1..given.len - 1] else if stored then full[start..end] else ""
  let kind = if n.flags == 3 then "spawn prog " else "spawn cell "
  let stmt = unit.statement tree.input d (int n.token)
  if named && !stored || stored && !named && (word.len == 0 || word.len > 63) then {
    unit.site out "E030" tree.input d stmt
    parse.put out "Persistent "
    parse.put out kind
    parse.put out full
    if named then {
      push out 32
      parse.put out given
      parse.put out " names a cell that keeps no persistent root\n"
    } else if word.len == 0 then {
      parse.put out " names its cell, and the root namespace has no word for it: write "
      parse.put out kind
      parse.put out full
      parse.put out " \"name\"\n"
    } else {
      parse.put out " names its cell by "
      parse.put out word
      parse.put out ", longer than a spawn's name of 63 bytes\n"
    }
    return false
  }
  var binding = n.b
  while binding != 0 {
    let item = tree.nodes[int binding]
    let name = types.spelling tree item
    if holding tree marks[0..marks.len] name & READ == 0 || bound tree n.b binding name then {
      unit.site out "E030" tree.input d stmt
      parse.put out "Persistent "
      parse.put out word
      parse.put out " has an unused or repeated binding "
      parse.put out name
      push out 10
      return true
    }
    binding = item.next
  }
  var refused = u32 0
  for i in 0..marks.len {
    let space = tree.nodes[int tree.definitions[i].node].b
    if marks[i] & READ == 0 || space == 0 then continue
    let name = parse.spelling tree.input (int space)
    if bound tree n.b 0 name && holding tree marks[0..marks.len] name & WROTE == 0 then continue
    if refused == 0 || precedes name (parse.spelling tree.input (int refused)) then refused = space
  }
  if refused == 0 then return true
  let space = parse.spelling tree.input (int refused)
  unit.site out "E030" tree.input d stmt
  parse.put out "Persistent "
  parse.put out word
  parse.put out (if bound tree n.b 0 space then " writes " else " needs ")
  parse.put out space
  push out 10
  true
}

-- What a cell does with the roots in a storage namespace.
fn holding tree ref types.Source, marks slice byte, space str -> byte = {
  var all = byte 0
  for i in 0..marks.len {
    let decl = tree.nodes[int tree.definitions[i].node]
    if marks[i] != 0 && decl.kind == parse.Persist && decl.b != 0 && lex.same space (parse.spelling tree.input (int decl.b)) then all = all | marks[i]
  }
  all
}

fn precedes a str, b str -> bool = {
  for i in 0..a.len {
    if i == b.len then return false
    if a[i] != b[i] then return a[i] < b[i]
  }
  a.len < b.len
}

-- Whether a spawn names a storage namespace before one of its bindings, or
-- at all.
fn bound tree ref types.Source, first u32, before u32, space str -> bool = {
  var binding = first
  while binding != before {
    let item = tree.nodes[int binding]
    if lex.same space (types.spelling tree item) then return true
    binding = item.next
  }
  false
}

-- A program that a spawn names is another executable. Its storage is
-- settled before the last checks of the one that spawns it. Take the
-- programs as they are defined, and stop after the first that a spawn is
-- wrong about.
fn spawned_programs out ref buffer byte, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, q ref instance.Queue, edges slice instance.Call = {
  var sites = buffer Site
  for item in t.stores {
    if item.kind != instance.Programs then continue
    var known = false
    for site in sites { if site.node == int item.target then known = true }
    if !known then push sites Site { int item.target, int item.owner, spawned tree tree.nodes[int item.target] }
  }
  for target in 0..tree.definitions.len {
    for i in 0..sites.len {
      let site = sites[sites.len - 1 - i]
      if site.target == target then {
        for f in q.functions {
          if int f.member == target then {
            let _ = spawn_site out t tree b s q edges tree.nodes[site.node] tree.definitions[site.owner] (int f.vertex - 1)
            break
          }
        }
      }
    }
    if out.len != 0 then return
  }
}

-- Qualified type words are looked up just like ordinary names.
-- If the word denotes a value, the next operand is already an argument.
fn type_operand out ref buffer byte, tree ref types.Source, d snapshot.Definition, n parse.Node = {
  let head = tree.nodes[int n.a]
  if head.kind != parse.Name || tree.refs[int head.token] != 0 || n.b == 0 then return
  let name = types.spelling tree head
  let arg = types.operand tree n.b
  if !resolve.typed name arg.next || arg.kind != parse.Name then return
  let owner = fold.declaration tree arg
  if owner < 0 || tree.nodes[int tree.definitions[owner].node].kind == parse.Type then return
  let stmt = unit.statement tree.input d (int head.token)
  unit.site out "E005" tree.input d stmt
  parse.put out "UnknownType \""
  parse.put out (types.spelling tree arg)
  parse.put out "\" is a definition here, not a type\n"
  if arg.next == 0 then return
  let value = tree.nodes[int arg.next]
  if value.kind == parse.Name && tree.refs[int value.token] == 0 && resolve.builtin (types.spelling tree value) then {
    unit.site out "E015" tree.input d stmt
    parse.put out "Escape "
    parse.put out (types.spelling tree value)
    parse.put out " is a function, not a value\n"
  }
  let limit = if lex.same name "load" then u32 2 else u32 1
  if boot.count tree arg.next > limit then {
    unit.site out "E009" tree.input d stmt
    parse.put out "Arity "
    parse.put out name
    parse.put out " has too many arguments\n"
  }
}

-- An arm must name the variant of the subject. If it resolves
-- elsewhere its payload names do not enter the arm's scope.
fn match_names out ref buffer byte, tree ref types.Source, d snapshot.Definition, n parse.Node = {
  let value = tree.nodes[int n.a]
  if value.kind != parse.Name || tree.refs[int value.token] <= 0x80000000 then return
  let id = tree.refs[tree.input.tokens.len + int value.token]
  if int id >= tree.nodes.len then return
  let param = tree.nodes[int id]
  if param.kind != parse.Parameter then return
  let nominal = tree.nodes[int param.a]
  if nominal.kind != parse.NamedType then return
  let owner = fold.declaration tree nominal
  if owner < 0 then return
  let def = tree.definitions[owner]
  let body = tree.nodes[int tree.nodes[int def.node].a]
  if body.kind != parse.Enumeration then return
  let stmt = unit.statement tree.input d (int n.token)
  var cursor = n.b
  while cursor != 0 {
    let arm = tree.nodes[int cursor]
    cursor = arm.next
    if arm.c == 0 then continue
    let head = tree.nodes[int arm.c]
    if head.kind != parse.Name || head.a != 0 || fold.declaration tree head == owner then continue
    let word = types.spelling tree head
    var variant = body.a
    while variant != 0 && !lex.same word (types.spelling tree tree.nodes[int variant]) {
      variant = tree.nodes[int variant].next
    }
    if variant == 0 then continue
    unit.site out "E008" tree.input d stmt
    parse.put out "Type "
    parse.put out word
    parse.put out " does not name "
    parse.put out tree.input.source[def.name..def.end - (types.spelling tree nominal).len]
    parse.put out word
    parse.put out " here\n"
    var binding = arm.a
    while binding != 0 {
      let label = tree.nodes[int binding]
      for i in int label.token + 1..tree.input.tokens.len {
        if tree.input.tokens[i].kind == lex.End || cursor != 0 && i >= int tree.nodes[int cursor].token then break
        if tree.refs[i] > 0x80000000 && tree.refs[tree.input.tokens.len + i] == binding then {
          unit.site out "E007" tree.input d stmt
          parse.put out "Unresolved "
          parse.put out (types.spelling tree label)
          parse.put out " (pending)\n"
        }
      }
      binding = label.next
    }
    unit.site out "E012" tree.input d stmt
    parse.put out "NonExhaustive "
    parse.put out (types.spelling tree nominal)
    parse.put out " missing "
    parse.put out word
    push out 10
  }
}

fn names out ref buffer byte, tree ref types.Source, standalone bool = {
  for n in tree.nodes {
    if n.kind != parse.Call && n.kind != parse.Match && n.kind != parse.Integer && n.kind != parse.Decimal then continue
    let d = tree.definitions[types.member tree.definitions n.token]
    if d.roles & resolve.LIVE == 0 then continue
    if n.kind != parse.Match && (standalone || d.deferred && d.roles & resolve.CALLED == 0) then continue
    if n.kind == parse.Match then match_names out tree d n else if n.kind == parse.Call then {
      type_operand out tree d n
      let head = types.operand tree n.a
      let target = fold.declaration tree head
      if head.kind != parse.Name || target < 0 || tree.nodes[int tree.definitions[target].node].kind != parse.Constant then continue
      unit.site out "E008" tree.input d (unit.statement tree.input d (int head.token))
      parse.put out "Type "
      parse.put out (types.spelling tree head)
      parse.put out " is not a function\n"
    } else if n.a != 0 then {
      let target = fold.declaration tree tree.nodes[int n.a]
      if target < 0 then continue
      let unit_decl = tree.definitions[target]
      if tree.nodes[int unit_decl.node].kind == parse.Constant then continue
      unit.site out "E010" tree.input d (unit.statement tree.input d (int n.token))
      parse.put out "Literal "
      parse.put out tree.input.source[unit_decl.name..unit_decl.end]
      parse.put out " is no unit: a unit is a constant of a number\n"
    }
  }
}

-- When earlier failures prevent placement, still finish independent
-- type declarations and expand the concrete types of valid signatures.
fn signatures t ref types.Table, tree ref types.Source, q ref instance.Queue, fields ref buffer u32 = {
  for member in tree.program {
    let decl = tree.nodes[int tree.definitions[int member].node]
    if decl.kind != parse.Type then continue
    let body = tree.nodes[int decl.a]
    if body.kind != parse.Constructor && body.kind != parse.Fixed then continue
    t.member = member
    t.statement = 0
    let _ = types.read t tree decl.a 0
    if t.code == 25 then {
      var first = member
      var node = body
      for _ in 0..64 {
        if node.kind == parse.Fixed then node = tree.nodes[int node.b] else if node.kind == parse.Constructor then node = tree.nodes[int node.a] else if node.kind == parse.NamedType then {
          let index = fold.declaration tree node
          if index < 0 || index == int member then break
          if index < int first then first = u32 index
          node = tree.nodes[int tree.nodes[int tree.definitions[index].node].a]
        } else break
      }
      if first == member then {
        t.member = member
        t.actual = types.intern t types.Alias tree.definitions[int member].node 0
        let _ = types.collect t
      } else {
        t.error = buffer 128 byte
        t.code = 0
        t.actual = 0
      }
    } else if t.error.len != 0 then {
      t.error = buffer 128 byte
      t.code = 0
    }
  }
  for f in q.functions {
    t.member = f.member
    t.statement = 0
    types.expand t tree fields f.signature
    if t.code == 4 then { let _ = types.collect t }
    if t.error.len != 0 then return
  }
}

-- The one reference that a message about a suspension names, as C does:
-- the first argument of the call, else the first root held elsewhere,
-- else the oldest binding. In a block it counts only what the block holds
-- itself: the call that runs the block suspends too, and checks the rest.
fn waiting t ref types.Table, item instance.Use -> u32, bool = {
  let own = u32 (item.stacks & 0xffffffff)
  let block = u32 (item.stacks >> 32)
  let outside = if block == 0 then u16 0 else t.loans[int block - 1].receiver
  var found = u32 0
  var order = 0
  var id = item.ordinal
  while id > block {
    let loan = t.loans[int id - 1]
    if loan.shrinking && loan.definition != 0 then {
      let place = if loan.token == own then int loan.argument else 256 + int t.values[int loan.definition - 1].mark
      if found == 0 || place <= order then {
        found = id
        order = place
      }
    }
    id = loan.live
  }
  if found != 0 then return found, true
  id = item.token
  while id != 0 {
    let loan = t.loans[int id - 1]
    if loan.shrinking && loan.definition != 0 && loan.token != 0 && loan.receiver > outside then found = id
    id = loan.live
  }
  found, false
}

fn waits t ref types.Table, f instance.Function = {
  for i in int f.first_use - 1..t.uses.len {
    let item = t.uses[i]
    if item.kind == instance.Suspension then {
      let id, held = waiting t item
      if id != 0 then {
        let loan = t.loans[int id - 1]
        t.statement = item.statement
        t.member = f.member
        types.detail t 22 "suspended borrow" loan.definition (if held then 0 else loan.token) (if held && loan.token == u32 (item.stacks & 0xffffffff) then u32 loan.argument + 1 else 0)
        if !types.collect t then return
      }
    }
    if item.last then break
  }
}

-- The function a call is in. The vertex of a block names no function,
-- so take the first of those that the block is written in.
fn caller q ref instance.Queue, edge instance.Call, member u32 -> u32 = {
  for i in 0..q.functions.len { if q.functions[i].vertex == u32 edge.caller then return u32 i + 1 }
  for i in 0..q.functions.len {
    if q.functions[i].live && q.functions[i].member == member then return u32 i + 1
  }
  0
}

-- Only the coroutines of this program run between its own steps, not
-- those of a program it starts.
fn suspensions tree ref types.Source, t ref types.Table, q ref instance.Queue, edges slice instance.Call = {
  var concurrent = false
  for edge in edges {
    let n = tree.nodes[int edge.node]
    if n.kind == parse.Prefix && n.flags == 1 && edge.target != 0 then {
      let target = q.functions[int edge.target - 1]
      if target.shrinking && target.definition != 0 then {
        let index = types.member tree.definitions n.token
        t.member = u32 index
        t.function = caller q edge t.member
        t.statement = u32 (unit.statement tree.input tree.definitions[index] (int n.token))
        types.detail t 21 "coroutine result" target.definition 0 0
        if !types.collect t then return
      }
      let member = types.member tree.definitions n.token
      let by = caller q edge (u32 member)
      if if by != 0 then q.functions[int by - 1].live else tree.definitions[member].roles & resolve.LIVE != 0 then concurrent = true
    }
  }
  if concurrent then {
    for i in 0..q.functions.len {
      let f = q.functions[i]
      t.function = u32 i + 1
      if f.live && f.first_use != 0 then waits t f
      if t.error.len != 0 then return
    }
    t.function = 0
  }
}
