-- The last checks of a program, the counterpart of lang/program.c. What
-- the types and the placement leave open turns on the whole program or on
-- where a value goes: which types cross cells, which spawns name their
-- cell, and whether a variable-size value converted to another type is
-- built in place. Every global's initializer is walked, then each function
-- instance the program reaches, once whatever the number of its call
-- sites. Nothing here changes what the earlier passes found.

type Op = enum#byte Value#0 | Convert#1 | Place#2 | Statement#3 | Line#4 | Close#5 | Drop#6 | Lay#7 | Release#8 | Hold#9 | Bind#10 | Arguments#11 | Leave#12 | Awaited#13 | Lend#14 | Sent#15 | Printed#16 | Message#17 | Spawned#18 | Started#19 | Arms#20 | Case#21 | Received#22 | Enqueue#23 | Global#24 | Body#25 | Done#26 | Carry#27 | Raw#28

-- A step's children are added in the order they run and then reversed, so
-- the walk needs no recursion and reads as the program does. sunk says that
-- the stack pass gives the value no stack, since it goes to a place. in_place
-- says that the walk here builds it there. A try between the two hides the
-- place, which leaves the value none. node is a type for the steps on types.
type Step = rec
  op Op,
  sunk bool,
  in_place bool,
  node u32,
  want u32,
  mark int,
  count int

-- The walk's own state holds no reference, so that the tables beside it
-- can grow and shrink. The functions to walk are two lists linked through
-- the queue's entries. issued counts the collected issues already printed.
type Walk = rec
  function u32,
  result u32,
  function_result u32,
  initializer bool,
  lending bool,
  frames u32,
  inputs u32,
  inlined u32,
  last_inlined u32,
  called u32,
  last_called u32,
  issued int,
  depth int,
  held_count int,
  held_mark int,
  held arr HELD u32,
  steps buffer Step

const LAID_VALUE byte = 1
const LAID_DROP byte = 2

-- Past this many open locals, one's drop is walked at once.
const HELD int = 1024

const CASES int = 32

fn add w ref Walk, step Step = { w.depth = instance.save w.steps w.depth step }
fn value w ref Walk, node u32, want u32, sunk bool = add w { op = Value, node = node, want = want, sunk = sunk }
fn on_type w ref Walk, op Op, id u32 = add w { op = op, node = id }
fn close w ref Walk, mark int = add w { op = Close, mark = mark }

-- Refusals name no type by its alias: nothing after the checker reads one.
fn plain t ref types.Table, tree ref types.Source, id u32 -> u32 = {
  if id == 0 then return 0
  if t.items[int id].plain == 0 then types.normalize t tree (int id)
  t.items[int id].plain
}

fn type_of t ref types.Table, tree ref types.Source, inferred view u32, node u32 -> u32 = plain t tree inferred[int node]
fn nothing kind types.Kind -> bool = kind == types.Invalid || kind == types.Unit || kind == types.Never

-- One refusal is met wherever a value of its type is read. Those that say
-- once are printed once for their code, place and text.
fn finish out ref buffer byte, line ref buffer byte, once bool = {
  if line[line.len - 1] != 10 then push line 10
  if once then {
    var start = 0
    for i in 0..out.len {
      if out[i] == 10 then {
        if lex.same out[start..i + 1] line[0..line.len] then return
        start = i + 1
      }
    }
  }
  parse.put out line[0..line.len]
}

fn begin t ref types.Table, tree ref types.Source, code byte -> buffer byte = {
  var line = buffer byte
  t.code = code
  unit.heading line tree t ""
  t.code = 0
  line
}

fn clear t ref types.Table = {
  t.error = buffer 128 byte
  t.code = 0
  t.subject = 0
  t.expected = 0
  t.actual = 0
}

fn tell out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, once bool = {
  var line = buffer byte
  var cycles = buffer u32
  unit.diagnostic line cycles[0..0] s tree t
  clear t
  finish out line once
}

-- Say why a layout failed and let the walk go on with what was measured,
-- so that each type is refused once. A holder's slices are said with it,
-- not again with every type around it.
fn failed out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, w ref Walk, id u32 -> bool = {
  let error = t.error
  let code = t.code
  let subject = t.subject
  let expected = t.expected
  let actual = t.actual
  let count = if let issues = t.issues then issues.len else 0
  while w.issued < count {
    let item = if let issues = t.issues then issues[w.issued] else types.Issue { }
    w.issued = w.issued + 1
    t.error = item.message
    t.code = item.code
    t.subject = item.subject
    t.expected = item.expected
    t.actual = item.actual
    tell out t tree s false
  }
  t.error = error
  t.code = code
  t.subject = subject
  t.expected = expected
  t.actual = actual
  if t.error.len == 0 then return false
  let bad = int (if t.actual == 0 then id else plain t tree t.actual)
  let holder = lex.same t.error[0..t.error.len] "unsupported slice holder"
  tell out t tree s false
  while t.layouts.len <= bad { push t.layouts placement.Value { } }
  if t.layouts[bad].state < placement.COMPLETE then t.layouts[bad] = placement.Value { alignment = 1, state = placement.COMPLETE, laid = t.layouts[bad].laid }
  if holder then t.layouts[bad].flags = t.layouts[bad].flags & 255 - placement.SLICE
  true
}

fn layout out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32 -> placement.Value = {
  let ty = int id
  if ty == 0 then return placement.Value { }
  if ty < t.layouts.len && t.layouts[ty].state >= placement.COMPLETE then return t.layouts[ty]
  loop {
    placement.layout t tree fields t.layouts id
    if !failed out t tree s w id then break
  }
  t.layouts[ty]
}

fn varies out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32 -> bool = (layout out t tree s fields w id).shape != placement.FIXED
fn holds_handle out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32 -> bool = (layout out t tree s fields w id).flags & placement.HANDLE != 0

-- The type of every value the program computes has a layout, and so has
-- what a view, a slice or a reference in it reaches. What lies behind a
-- handle has one only where it is dropped: the values a receiver or a task
-- still holds.
fn lay out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, step Step = {
  let id = int step.node
  if id == 0 then return
  let drop = step.op == Release
  let mark = if drop then LAID_DROP else LAID_VALUE
  while t.layouts.len <= id { push t.layouts placement.Value { } }
  if t.layouts[id].laid & mark != 0 then return
  t.layouts[id].laid = t.layouts[id].laid | mark
  if drop && !holds_handle out t tree s fields w step.node then return
  let ty = t.items[id]
  match ty.kind {
    types.Named => {
      let _ = layout out t tree s fields w step.node
      types.expand t tree fields step.node
      let named = t.items[id]
      for i in int named.first..int (named.first + named.count) { on_type w step.op fields[i] }
    }
    types.Tuple => {
      var list = ty.a
      while list != 0 {
        on_type w step.op t.items[int list].a
        list = t.items[int list].b
      }
    }
    types.Array | types.Buffer | types.Fixed => {
      let _ = layout out t tree s fields w step.node
      on_type w step.op ty.a
    }
    types.Optional => {
      let inner = t.items[int ty.a].kind
      if inner != types.Ref && inner != types.View && inner != types.Link then {
        let _ = layout out t tree s fields w step.node
      }
      on_type w step.op ty.a
    }
    types.Bound | types.Packed => on_type w step.op ty.a
    types.View | types.Slice | types.Ref => { if !drop then on_type w Lay ty.a }
    types.Receive | types.Task => { if drop then on_type w Release ty.a }
    _ => { }
  }
}

-- A local is open from here to the end of its scope, where, or at a return
-- before it, it is dropped.
fn hold out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32 = {
  if id == 0 || int id < t.layouts.len && t.layouts[int id].laid & LAID_DROP != 0 || !holds_handle out t tree s fields w id then return
  if w.held_count == HELD then on_type w Release id else {
    w.held[w.held_count] = id
    w.held_count = w.held_count + 1
  }
}

fn drop_from w ref Walk, mark int = {
  var i = w.held_count
  while i > mark {
    i = i - 1
    on_type w Release w.held[i]
  }
}

fn transferable out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32, report bool -> bool = {
  if id == 0 then return false
  let _ = layout out t tree s fields w id
  loop {
    placement.mailbox_message t tree fields t.layouts id
    if t.error.len == 0 then return true
    let message = t.error[0..t.error.len]
    if t.code == 29 || lex.same message "capability stays in its cell" || lex.same message "handle stays in its cell" then break
    if !failed out t tree s w id then return true
  }
  if report then tell out t tree s true else clear t
  false
}

fn message out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, messages ref buffer 256 u32, w ref Walk, id u32 = {
  if id == 0 then return
  let _ = layout out t tree s fields w id
  placement.check_message t tree fields t.layouts messages id
  let _ = failed out t tree s w id
}

-- A value of type have where want is wanted, and the value cannot be built
-- in place. A variable-size opt or packed value is built only where it
-- goes, since converting one elsewhere needs a stack that nothing gave it.
-- an offset from its own address, which only a field has
fn convert_one out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, have u32, wanted u32 = {
  var want = wanted
  let source = t.items[int have]
  while want != 0 && have != want && !nothing source.kind {
    let ty = t.items[int want]
    match ty.kind {
      types.Ref | types.View | types.Slice => return
      types.Link => {
        var line = begin t tree 26
        parse.put line "a link is stored only into a field"
        finish out line false
        return
      }
      types.Tuple => { if source.kind == types.Tuple then return }
      types.Optional => {
        if source.kind == types.Optional && have != ty.a || t.items[int ty.a].kind == types.Link then return
        if !varies out t tree s fields w want then {
          want = ty.a
          continue
        }
      }
      _ => { }
    }
    if !varies out t tree s fields w want then return
    var line = begin t tree 26
    unit.type_name line t tree have
    parse.put line " converted to "
    unit.type_name line t tree want
    parse.put line (if ty.kind == types.Optional then " here needs an explicit Some" else " here needs a binding first")
    finish out line false
    return
  }
}

fn convert out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, have u32, want u32 = {
  if have == 0 || want == 0 || have == want then return
  if t.items[int have].kind != types.Tuple || t.items[int want].kind != types.Tuple then {
    convert_one out t tree s fields w have want
    return
  }
  var left = t.items[int have].a
  var right = t.items[int want].a
  while left != 0 && right != 0 {
    convert_one out t tree s fields w t.items[int left].a t.items[int right].a
    left = t.items[int left].b
    right = t.items[int right].b
  }
}

fn token tree ref types.Source, n parse.Node -> lex.Kind = tree.input.tokens[int n.token].kind

-- Whether the node makes a new value, rather than naming one or choosing
-- among them.
fn makes tree ref types.Source, node u32 -> bool = {
  let n = types.operand tree node
  match n.kind {
    parse.Call | parse.Construct => true
    parse.Prefix => token tree n == lex.Copy
    parse.Name => {
      if token tree n != lex.Upper then return false
      let index = fold.declaration tree n
      index < 0 || tree.nodes[int tree.definitions[index].node].kind != parse.Constant
    }
    _ => false
  }
}

-- A new variable-size value read where it stands has a stack of its own,
-- but for one whose place a try hides and any in a global's initializer.
fn stacked out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32, sunk bool, what str = {
  if !sunk && !w.initializer || !varies out t tree s fields w id then return
  var line = begin t tree 26
  if what.len != 0 then parse.put line what else {
    parse.put line "a value of "
    unit.type_name line t tree id
  }
  parse.put line " has no stack"
  finish out line false
}

-- A string where its value is read, its literal's or a constant's.
fn string out ref buffer byte, t ref types.Table, tree ref types.Source, n parse.Node = {
  let item = tree.input.tokens[int n.token]
  if n.kind != parse.String || !item.bad_escape then return
  let text = types.spelling tree n
  var i = 1
  while i < text.len - 1 {
    if text[i] == 92 then {
      i = i + 1
      let c = if i < text.len - 1 then text[i] else 32
      if lex.escape c < 0 then {
        var line = begin t tree 10
        parse.put line "unknown escape "
        push line 92
        push line c
        finish out line false
        return
      }
    }
    i = i + 1
  }
}

fn name out ref buffer byte, t ref types.Table, tree ref types.Source, n parse.Node = {
  let index = fold.declaration tree n
  if index < 0 then return
  let decl = tree.nodes[int tree.definitions[index].node]
  if decl.kind != parse.Constant then return
  let body = tree.nodes[int decl.b]
  if body.kind == parse.Construct then {
    let d = tree.definitions[index]
    var line = begin t tree 36
    parse.put line tree.input.source[d.name..d.end]
    parse.put line ": a constant of a record, which no program reads yet"
    finish out line true
  } else string out t tree body
}

-- The builtin that a call's head names, "" for none.
fn builtin tree ref types.Source, head parse.Node -> str = {
  if head.kind != parse.Name then return ""
  let target = tree.refs[int head.token]
  if target >= 0x80000000 then return ""
  if target == 0 then return types.spelling tree head
  let index = fold.declaration tree head
  if index < 0 then return ""
  let d = tree.definitions[index]
  let decl = tree.nodes[int d.node]
  if decl.kind != parse.Function || decl.c != 0 then "" else tree.input.source[d.name..d.end]
}

-- A type in parentheses, "(Pair int str)", which the parser makes a call.
-- Some v is the one value with an upper-case head.
fn type_word tree ref types.Source, node u32 -> bool = {
  let n = types.operand tree node
  if n.kind != parse.Call then return false
  let head = types.operand tree n.a
  token tree head == lex.Upper && !lex.same (types.spelling tree head) "Some"
}

fn values tree ref types.Source, w ref Walk, list u32 = {
  var arg = list
  while arg != 0 {
    if !type_word tree arg then value w arg 0 false
    arg = tree.nodes[int arg].next
  }
}

fn into out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, node u32, want u32 = {
  if varies out t tree s fields w want then add w { op = Place, node = node, want = want } else value w node want (lends t want)
}

-- A new array has no stack where a field takes a view of it.
fn lends t ref types.Table, want u32 -> bool = {
  var id = want
  while id != 0 && t.items[int id].kind == types.Optional { id = t.items[int id].a }
  id != 0 && t.items[int id].kind == types.View
}

-- A program function by its declaration, 0 when no instance is one.
fn function_of q ref instance.Queue, member u32 -> u32 = {
  for i in 0..q.functions.len { if q.functions[i].member == member then return u32 (i + 1) }
  0
}

-- One that runs in its caller's frame goes before the functions called, so
-- that the refusals of a coroutine's body stand together. Instances that
-- differ by a type's name alone are one.
fn enqueue q ref instance.Queue, w ref Walk, target u32 = {
  if target == 0 then return
  var id = target
  let f = q.functions[int id - 1]
  if f.arity != 0 || f.blocks[0] != 0 then {
    let same = instance.lookup q f (instance.bucket f)
    if same != 0 then id = same
  }
  let entry = ref q.functions[int id - 1]
  if entry.reached then return
  entry.reached = true
  if entry.blocks[0] != 0 || entry.suspends then {
    if w.inlined == 0 then w.inlined = id else q.functions[int w.last_inlined - 1].follows = id
    w.last_inlined = id
  } else {
    if w.called == 0 then w.called = id else q.functions[int w.last_called - 1].follows = id
    w.last_called = id
  }
}

-- The record or variant that a construction or an arm names, as its field
-- list and the position of the first one among its type's fields.
fn members tree ref types.Source, ty types.Type, target u32 -> u32, int = {
  let body = tree.nodes[int tree.nodes[int ty.a].a]
  if body.kind == parse.Record then return body.a, int ty.first
  var slot = int ty.first
  var variant = body.a
  while variant != 0 {
    let v = tree.nodes[int variant]
    if v.token + 1 == target then return v.a, slot
    var field = v.a
    while field != 0 {
      slot = slot + 1
      field = tree.nodes[int field].next
    }
    variant = v.next
  }
  0, slot
}

-- a link takes the reference as it is, its field's address known
fn construction out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, node u32 = {
  let id = type_of t tree inferred node
  if id == 0 || t.items[int id].kind != types.Named then return
  types.expand t tree fields id
  let n = tree.nodes[int node]
  let first, start = members tree t.items[int id] tree.refs[int n.token]
  var arg = n.a
  var next = first
  var position = start
  while arg != 0 {
    let a = tree.nodes[int arg]
    var field = next
    var slot = position
    if a.kind == parse.Named then {
      field = first
      slot = start
      while field != 0 && !lex.same (types.spelling tree tree.nodes[int field]) (types.spelling tree a) {
        field = tree.nodes[int field].next
        slot = slot + 1
      }
    } else if field != 0 then {
      next = tree.nodes[int field].next
      position = position + 1
    }
    if field != 0 then {
      let want = fields[slot]
      into out t tree s fields w (if a.kind == parse.Named then a.a else arg) (if t.items[int want].kind == types.Link then u32 0 else want)
    }
    arg = a.next
  }
}

fn refuse_type out ref buffer byte, t ref types.Table, tree ref types.Source, code byte, first str, id u32, last str = {
  var line = begin t tree code
  parse.put line first
  unit.type_name line t tree id
  parse.put line last
  finish out line true
}

-- What the bytes of a decode can be: flat, with no handle, of a fixed
-- layout or a slice message's.
fn decodable out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32 -> bool = {
  let item = layout out t tree s fields w id
  if item.flags & placement.HANDLE != 0 then {
    refuse_type out t tree 25 "" id " holds a handle, which bytes cannot carry"
    return false
  }
  if item.shape == placement.FIXED || item.shape == placement.HELD && t.items[int id].kind == types.Named then return true
  refuse_type out t tree 29 "decode of a variable-size type, " id ""
  false
}

-- What a report or an event of Bedrock's is read as, a fixed record.
fn system_record out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32, what str -> bool = {
  let item = layout out t tree s fields w id
  if item.flags & placement.HANDLE == 0 && item.shape == placement.FIXED then return true
  var line = begin t tree 25
  parse.put line what
  push line 32
  unit.type_name line t tree id
  parse.put line (if item.flags & placement.HANDLE != 0 then " holds a handle, which Bedrock's bytes cannot carry" else ": a type of variable size, where Bedrock writes a fixed record")
  finish out line true
  false
}

-- A program has one record type of each kind of event.
fn event out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, id u32, word str = {
  let channel = t.items[int id]
  if channel.kind != types.Receive || !system_record out t tree s fields w channel.a word then return
  let input = lex.same word "std.input.events"
  let prior = if input then w.inputs else w.frames
  if prior == channel.a then return
  if prior == 0 then {
    if input then w.inputs = channel.a else w.frames = channel.a
    return
  }
  var line = begin t tree 8
  parse.put line word
  push line 32
  unit.type_name line t tree channel.a
  parse.put line (if input then ": the input events are " else ": the frame events are ")
  unit.type_name line t tree prior
  parse.put line " in this program"
  finish out line true
}

-- The functions that a print calls, which no node of the program names.
fn printer out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, w ref Walk, word str = {
  let owner = (bind.lookup b s tree.input word).owner
  if owner != 0 && tree.nodes[int tree.definitions[int owner - 1].node].kind == parse.Function then {
    enqueue q w (function_of q (owner - 1))
    return
  }
  var line = begin t tree 7
  parse.put line word
  parse.put line ", which print expands to (final)"
  finish out line false
}

fn printed out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, inferred view u32, w ref Walk, args u32 = {
  var arg = args
  var literal = args != 0
  while arg != 0 {
    let n = types.operand tree arg
    if n.kind != parse.String && !instance.string_constant tree n then literal = false
    arg = n.next
  }
  if literal then return
  arg = args
  while arg != 0 {
    let word = resolve.printer (instance.through t (type_of t tree inferred arg)).kind
    printer out t tree s b q w (if word.len == 0 then "printbytes" else word)
    arg = tree.nodes[int arg].next
  }
  printer out t tree s b q w "printflush"
}

-- The argument that std.instance.start and its kin give a new instance.
-- Only start_program can still know its type if the argument never returns.
fn start_type t ref types.Table, tree ref types.Source, inferred view u32, args u32 -> u32 = {
  var last = args
  while tree.nodes[int last].next != 0 { last = tree.nodes[int last].next }
  var id = type_of t tree inferred last
  if t.items[int id].kind == types.Never then id = type_of t tree inferred tree.nodes[int tree.nodes[int args].next].next
  if t.items[int id].kind == types.Ref then id = t.items[int id].a
  t.items[int id].a
}

-- a loan uses Bedrock even within a cell, so its whole message crosses
-- an exported writer needs the wire layout of a typed gift
fn builtin_call out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, node u32, word str = {
  let args = tree.nodes[int node].b
  let id = type_of t tree inferred node
  let ty = t.items[int id]
  let second = if args == 0 then u32 0 else tree.nodes[int args].next
  let first_type = if args == 0 then u32 0 else type_of t tree inferred args
  if lex.same word "push" then {
    into out t tree s fields w second (instance.through t first_type).a
    value w args 0 false
    return
  }
  if lex.same word "send" || lex.same word "std.mailbox.post" then {
    if t.items[int first_type].kind != types.Send then return
    value w args 0 false
    add w { op = Lend }
    value w second 0 false
    add w { op = Sent, node = second, want = t.items[int first_type].a, in_place = w.lending }
    return
  }
  if lex.same word "newobj" then {
    value w args 0 false
    let elem = t.items[int first_type].a
    if elem == type_of t tree inferred second then value w second 0 false else into out t tree s fields w second elem
    return
  }
  if lex.same word "std.display.frames" || lex.same word "std.input.events" then {
    event out t tree s fields w id word
    return
  }
  if lex.same word "bedrock" || lex.same word "binary" || lex.same word "prog" || lex.same word "sourceof" then return
  if lex.same word "std.mailbox.split" then {
    let results = t.items[int ty.a]
    if !transferable out t tree s fields w t.items[int results.a].a true then return
  } else if lex.same word "decode" then {
    if ty.kind != types.Optional || !decodable out t tree s fields w ty.a then return
  } else if lex.same word "std.display.info" then {
    if ty.kind != types.Optional || !system_record out t tree s fields w ty.a word then return
  } else if lex.same word "sendraw" then {
    let gift = type_of t tree inferred tree.nodes[int second].next
    if t.items[int gift].kind == types.Send && !transferable out t tree s fields w gift true then return
  } else if lex.same word "std.instance.start" || lex.same word "std.instance.start_program" then {
    let argument = start_type t tree inferred args
    if !transferable out t tree s fields w argument true then return
    values tree w args
    on_type w Message argument
    return
  }
  if lex.same word "lend" then w.lending = true
  values tree w args
  if lex.same word "drop" then on_type w Release first_type
  if lex.same word "trim" then on_type w Release (instance.through t first_type).plain
  if lex.same word "print" then add w { op = Printed, node = args }
  if lex.same word "std.mailbox.packets" then {
    var list = ty.a
    while list != 0 {
      on_type w Message t.items[int t.items[int list].a].a
      list = t.items[int list].b
    }
  }
}

-- The function type of a parameter, whose call runs the caller's block.
fn block_parameter t ref types.Table, tree ref types.Source, q ref instance.Queue, w ref Walk, head parse.Node -> u32 = {
  if w.function == 0 then return 0
  let f = q.functions[int w.function - 1]
  var param = tree.nodes[int tree.definitions[int f.member].node].a
  var list = t.items[int (plain t tree f.signature)].a
  while param != 0 && list != 0 {
    let p = tree.nodes[int param]
    if lex.same (types.spelling tree p) (types.spelling tree head) then return t.items[int list].a
    param = p.next
    list = t.items[int list].b
  }
  0
}

fn call out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, q ref instance.Queue, fields ref buffer u32, inferred view u32, targets view u32, w ref Walk, node u32 = {
  let n = types.operand tree node
  let head = types.operand tree n.a
  let id = type_of t tree inferred node
  if token tree head == lex.Upper then {
    if varies out t tree s fields w id then add w { op = Place, node = n.b, want = t.items[int id].a } else value w n.b id false
    return
  }
  let word = builtin tree head
  if word.len != 0 then {
    builtin_call out t tree s fields inferred w node word
    return
  }
  let target = targets[int node]
  if target == 0 then {
    let f = block_parameter t tree q w head
    add w { op = Arguments, node = n.b, want = t.items[int f].a }
    return
  }
  let callee = tree.nodes[int tree.definitions[int q.functions[int target - 1].member].node]
  if callee.flags == 1 then {
    refuse_raw out t tree "raw fn " (types.spelling tree callee)
    return
  }
  let signature = plain t tree q.functions[int target - 1].signature
  add w { op = Arguments, node = n.b, want = t.items[int signature].a }
  on_type w Enqueue target
}

fn block tree ref types.Source, w ref Walk, node u32, want u32, in_place bool, sunk bool, top bool = {
  var item = tree.nodes[int node].b
  var number = 0
  while item != 0 {
    number = number + 1
    if top then add w { op = Line, count = number }
    let next = tree.nodes[int item].next
    add w (if next == 0 then Step { op = Statement, node = item, want = want, in_place = in_place, sunk = sunk } else Step { op = Statement, node = item })
    item = next
  }
  close w w.held_count
}

-- The type of a result list, Unit for none. 0 asks for no value.
fn result_type t ref types.Table, tree ref types.Source, signature u32 -> u32 = {
  let id = plain t tree (instance.result t signature)
  if nothing t.items[int id].kind then 0 else id
}

-- A block is walked where it is written, a return in it giving its result.
fn arguments t ref types.Table, tree ref types.Source, w ref Walk, step Step = {
  if step.node == 0 then return
  let arg = tree.nodes[int step.node]
  let id = t.items[int step.want].a
  let ty = t.items[int id]
  if arg.kind == parse.Block && ty.kind == types.Function then {
    let leave = Step { op = Leave, want = w.result, mark = w.held_mark }
    w.result = result_type t tree id
    w.held_mark = w.held_count
    var list = ty.a
    while list != 0 {
      on_type w Bind t.items[int list].a
      list = t.items[int list].b
    }
    block tree w step.node w.result false false false
    add w leave
  } else {
    value w step.node id false
    on_type w Lay id
  }
  add w { op = Arguments, node = arg.next, want = t.items[int step.want].b }
}

fn spawn_site out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, node u32 = {
  let n = tree.nodes[int node]
  let call = resolve.invocation tree.nodes n
  if n.flags != 3 then {
    let target = targets[int node]
    if target == 0 then return
    if n.flags == 2 then {
      var line = buffer byte
      let named = validate.spawn_site line t tree b s q edges n tree.definitions[int t.member] (int q.functions[int target - 1].vertex - 1)
      if line.len != 0 then finish out line true
      if !named then return
    }
    enqueue q w target
    let signature = plain t tree q.functions[int target - 1].signature
    add w { op = Spawned, node = call.b, want = t.items[int signature].a, in_place = n.flags == 1 }
    return
  }
  let argument = t.items[int (type_of t tree inferred (instance.program_head tree call))].a
  if call.b != 0 && !transferable out t tree s fields w argument true then return
  var count = 0
  var binding = n.b
  while binding != 0 {
    let item = tree.nodes[int binding]
    count = count + 1
    if count == 32 || (types.spelling tree item).len > 64 then {
      var line = begin t tree 4
      parse.put line "a spawn takes at most 31 bindings of at most 64 bytes"
      finish out line false
      return
    }
    binding = item.next
  }
  value w call.a 0 false
  if call.b != 0 then {
    value w call.b (if varies out t tree s fields w argument then u32 0 else argument) false
    on_type w Message argument
  }
}

-- After one argument of a spawn, before the next. A child cell's first
-- message crosses, and a start that fails drops it.
fn started out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, messages ref buffer 256 u32, inferred view u32, w ref Walk, step Step = {
  let want = t.items[int step.want].a
  if !varies out t tree s fields w want then {
    if !step.in_place then {
      if !transferable out t tree s fields w want true then return
      message out t tree s fields messages w want
      on_type w Release want
    }
    add w { op = Convert, node = type_of t tree inferred step.node, want = want }
  }
  add w { op = Spawned, node = tree.nodes[int step.node].next, want = t.items[int step.want].b, in_place = step.in_place }
}

-- Whether the node is a recv or an await of one task, whose value lands
-- straight in the place it goes to, also under a try.
fn lands tree ref types.Source, node u32 -> bool = {
  let n = types.operand tree node
  if n.kind == parse.Await then return tree.nodes[int n.a].next == 0
  n.kind == parse.Call && lex.same (builtin tree (types.operand tree n.a)) "recv"
}

-- The parts of a node, whose own value has a place.
-- a try hands its place on, but for a slice message, whose opt has a
-- stack of its own unless it is received
fn expression out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, node u32, sunk bool = {
  let n = types.operand tree node
  match n.kind {
    parse.String => string out t tree n
    parse.Name => name out t tree n
    parse.Call => call out t tree s q fields inferred targets w node
    parse.Construct => construction out t tree s fields inferred w node
    parse.Field | parse.Unary => value w n.a 0 false
    parse.Index | parse.Binary | parse.Range => {
      if n.a != 0 then value w n.a 0 false
      if n.b != 0 then value w n.b 0 false
    }
    parse.Prefix => {
      if n.flags != 0 then {
        spawn_site out t tree s b q fields edges inferred targets w node
        return
      }
      var passes = sunk && token tree n == lex.Try
      if passes then {
        let id = type_of t tree inferred node
        let held = t.items[int id].kind == types.Named && (layout out t tree s fields w id).shape == placement.HELD
        if held && !lands tree n.a then passes = false
      }
      value w n.a 0 passes
    }
    parse.At => refuse_raw out t tree "at" ""
    parse.Assembly => refuse_raw out t tree "asm" ""
    parse.Await => {
      let many = tree.nodes[int n.a].next != 0
      var task = n.a
      while task != 0 {
        value w task 0 false
        add w { op = Awaited, node = task, sunk = sunk && !many }
        task = tree.nodes[int task].next
      }
    }
    parse.Let | parse.Assign | parse.Return | parse.Assert | parse.Panic | parse.If | parse.IfLet | parse.Match | parse.Select | parse.Multi | parse.Block | parse.Loop | parse.While | parse.For => {
      let id = type_of t tree inferred node
      add w { op = Statement, node = node, want = (if nothing t.items[int id].kind then u32 0 else id), sunk = sunk }
    }
    _ => { }
  }
}

-- T where opt T is wanted
fn place out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, node u32, wanted u32 = {
  let id = type_of t tree inferred node
  if id == 0 || wanted == 0 then return
  var want = wanted
  while id != want && t.items[int id].kind != types.Never && t.items[int want].kind == types.Optional {
    want = t.items[int want].a
  }
  let n = types.operand tree node
  let tried = n.kind == parse.Prefix && token tree n == lex.Try
  let source = if tried then n.a else node
  if lands tree source then {
    let origin = tree.nodes[int source]
    if origin.kind == parse.Await then value w origin.a 0 false else expression out t tree s b q fields edges inferred targets w source false
    if !tried then on_type w Lay id
    return
  }
  if id != want && t.items[int want].kind == types.Packed then {
    value w node 0 true
    return
  }
  match n.kind {
    parse.If | parse.IfLet | parse.Match | parse.Select | parse.Block => add w { op = Statement, node = node, want = want, in_place = true, sunk = true }
    _ => {
      if makes tree node then {
        expression out t tree s b q fields edges inferred targets w node false
        on_type w Lay id
      } else value w node 0 true
    }
  }
}

fn reference t ref types.Table, id u32 -> bool = {
  let ty = t.items[int id]
  let kind = if ty.kind == types.Optional then t.items[int ty.a].kind else ty.kind
  kind == types.Ref || kind == types.View || kind == types.Slice
}

-- A reference retargets what holds one, and any other value is written
-- through, over one that is dropped.
fn assign out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, n parse.Node = {
  if reference t (type_of t tree inferred n.b) then value w n.b 0 false else {
    let target = (instance.through t (type_of t tree inferred n.a)).plain
    into out t tree s fields w n.b target
    on_type w Release target
  }
  value w n.a 0 false
}

-- The value a pattern takes apart: a new one is held until the pattern's
-- scope ends, and one that has a name already by its own scope.
fn scrutinee t ref types.Table, tree ref types.Source, inferred view u32, w ref Walk, node u32 = {
  value w node 0 false
  let kind = (types.operand tree node).kind
  if kind != parse.Name && kind != parse.Field && kind != parse.Index then on_type w Hold (type_of t tree inferred node)
}

fn arm_names t ref types.Table, tree ref types.Source, fields ref buffer u32, w ref Walk, arm parse.Node, scrutinized u32 = {
  if arm.a == 0 then return
  var id = (instance.through t scrutinized).plain
  if t.items[int id].kind == types.Packed then id = t.items[int id].a
  let ty = t.items[int id]
  if ty.kind == types.Optional then {
    on_type w Bind ty.a
    return
  }
  if ty.kind != types.Named then return
  types.expand t tree fields id
  let first, start = members tree t.items[int id] tree.refs[int tree.nodes[int arm.c].token]
  var field = first
  var slot = start
  while field != 0 {
    on_type w Bind (read_type t tree fields[slot])
    field = tree.nodes[int field].next
    slot = slot + 1
  }
}

fn read_type t ref types.Table, tree ref types.Source, id u32 -> u32 = plain t tree (instance.read_type t id instance.Component parse.Arm)

-- What a for binds: each value received or a copy of each element.
fn loop_name t ref types.Table, tree ref types.Source, w ref Walk, id u32 = {
  let ty = t.items[int id]
  if ty.kind == types.Receive then on_type w Bind ty.a else if ty.kind != types.Range then on_type w Bind (read_type t tree (instance.through t id).a)
}

fn channel_type t ref types.Table, tree ref types.Source, inferred view u32, node u32 -> types.Type = {
  let ty = t.items[int (type_of t tree inferred node)]
  if ty.kind == types.Optional then t.items[int ty.a] else ty
}

-- What the cases wait on, one after another: a channel to receive from or
-- an offer to one, dropped unless its case is the one taken. After the last
-- come the bodies, with the names that the cases bind.
fn waits out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, first Step = {
  var step = first
  while step.node != 0 && tree.nodes[int step.node].a == 0 {
    step.node = tree.nodes[int step.node].next
  }
  if step.node == 0 then {
    drop_from w step.mark
    w.held_count = step.mark
    var c = step.count
    while c != 0 {
      let n = tree.nodes[c]
      if n.d != 0 && n.b == 0 && token tree n != lex.Await then {
        let binding = types.intern t types.Optional (channel_type t tree inferred n.a).a 0
        on_type w Bind (plain t tree binding)
      }
      add w { op = Statement, node = n.c, want = step.want, in_place = step.in_place, sunk = step.sunk }
      close w step.mark
      c = int n.next
    }
    return
  }
  let n = tree.nodes[int step.node]
  if n.d != 0 && earlier tree step == CASES then {
    var line = begin t tree 4
    parse.put line "more than 32 cases"
    finish out line false
    w.held_count = step.mark
    return
  }
  value w n.a 0 false
  if n.b != 0 then {
    let elem = (channel_type t tree inferred n.a).a
    value w n.b (if varies out t tree s fields w elem then u32 0 else elem) false
    if t.items[int (type_of t tree inferred n.b)].kind != types.Never then on_type w Hold elem
  }
  step.op = Received
  add w step
}

-- The channel cases before this one, which a select has room for 32 of.
fn earlier tree ref types.Source, step Step -> int = {
  var count = 0
  var c = step.count
  while c != 0 && c != int step.node {
    let n = tree.nodes[c]
    if n.a != 0 && n.d != 0 then count = count + 1
    c = int n.next
  }
  count
}

fn received out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, step Step = {
  let n = tree.nodes[int step.node]
  let elem = (channel_type t tree inferred n.a).a
  if w.initializer && n.b == 0 && token tree n != lex.Await && varies out t tree s fields w elem then {
    stacked out t tree s fields w elem true "a received value"
    w.held_count = step.mark
    return
  }
  var next = step
  next.op = Case
  next.node = n.next
  add w next
}

fn statement out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, inferred view u32, w ref Walk, step Step = {
  let n = tree.nodes[int step.node]
  let mark = w.held_count
  match n.kind {
    parse.Let => {
      let id = type_of t tree inferred n.b
      if varies out t tree s fields w id then add w { op = Place, node = n.b, want = id } else value w n.b 0 false
      on_type w Hold id
    }
    parse.Assign => assign out t tree s fields inferred w n
    parse.Return => {
      if n.a != 0 then add w { op = Statement, node = n.a, want = (if n.b != 0 then w.function_result else w.result) }
      add w { op = Drop, mark = (if n.b != 0 then 0 else w.held_mark) }
    }
    parse.Break | parse.Continue => { }
    parse.Assert | parse.Panic => value w n.a 0 false
    parse.If | parse.IfLet => {
      scrutinee t tree inferred w n.a
      if n.kind == parse.IfLet then on_type w Bind t.items[int (type_of t tree inferred n.a)].a
      add w (if n.c != 0 then Step { op = Statement, node = n.b, want = step.want, in_place = step.in_place, sunk = step.sunk } else Step { op = Statement, node = n.b })
      close w mark
      if n.c != 0 then add w { op = Statement, node = n.c, want = step.want, in_place = step.in_place, sunk = step.sunk }
    }
    parse.Match => {
      scrutinee t tree inferred w n.a
      add w { op = Arms, node = step.node, want = step.want, in_place = step.in_place, sunk = step.sunk }
      close w mark
    }
    parse.Select => add w { op = Case, node = n.a, want = step.want, in_place = step.in_place, sunk = step.sunk, mark = mark, count = int n.a }
    parse.Multi => {
      let ty = t.items[int step.want]
      var list = if ty.kind == types.Tuple then ty.a else u32 0
      var item = n.a
      while item != 0 {
        value w item t.items[int list].a false
        list = t.items[int list].b
        item = tree.nodes[int item].next
      }
    }
    parse.Block => block tree w step.node step.want step.in_place step.sunk false
    parse.Loop => add w { op = Statement, node = n.a }
    parse.While | parse.For => {
      value w n.a 0 false
      if n.kind == parse.For then loop_name t tree w (type_of t tree inferred n.a)
      add w { op = Statement, node = n.b }
      close w mark
    }
    _ => {
      if step.in_place && varies out t tree s fields w step.want then add w { op = Place, node = step.node, want = step.want } else value w step.node step.want step.sunk
    }
  }
}

fn arms t ref types.Table, tree ref types.Source, fields ref buffer u32, inferred view u32, w ref Walk, step Step = {
  let n = tree.nodes[int step.node]
  let id = type_of t tree inferred n.a
  var arm = n.b
  while arm != 0 {
    let a = tree.nodes[int arm]
    arm_names t tree fields w a id
    add w { op = Statement, node = a.b, want = step.want, in_place = step.in_place, sunk = step.sunk }
    close w w.held_count
    arm = a.next
  }
}

fn act out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, messages ref buffer 256 u32, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, step Step = match step.op {
  Value => {
    let id = type_of t tree inferred step.node
    if makes tree step.node then stacked out t tree s fields w id step.sunk ""
    expression out t tree s b q fields edges inferred targets w step.node step.sunk
    on_type w Lay id
    if step.want != 0 && step.want != id then add w { op = Convert, node = id, want = step.want }
  }
  Convert => convert out t tree s fields w step.node step.want
  Place => place out t tree s b q fields edges inferred targets w step.node step.want
  Statement => statement out t tree s fields inferred w step
  Line => t.statement = u32 step.count
  Close => {
    drop_from w step.mark
    w.held_count = step.mark
  }
  Drop => drop_from w step.mark
  Lay | Release => lay out t tree s fields w step
  Hold => hold out t tree s fields w step.node
  Bind => {
    on_type w Lay step.node
    on_type w Hold step.node
  }
  Arguments => arguments t tree w step
  Leave => {
    drop_from w w.held_mark
    w.held_count = w.held_mark
    w.result = step.want
    w.held_mark = step.mark
  }
  Awaited => {
    let ty = t.items[int (type_of t tree inferred step.node)]
    if ty.kind == types.Task then stacked out t tree s fields w ty.a step.sunk "an awaited value"
  }
  Lend => w.lending = false
  Sent => {
    if (!w.lending || transferable out t tree s fields w step.want true) && !varies out t tree s fields w step.want then add w { op = Convert, node = type_of t tree inferred step.node, want = step.want }
    on_type w Release step.want
    w.lending = step.in_place
  }
  Printed => printed out t tree s b q inferred w step.node
  Message => message out t tree s fields messages w step.node
  Spawned => {
    if step.node != 0 && step.want != 0 then {
      value w step.node 0 false
      on_type w Lay t.items[int step.want].a
      var next = step
      next.op = Started
      add w next
    }
  }
  Started => started out t tree s fields messages inferred w step
  Arms => arms t tree fields inferred w step
  Case => waits out t tree s fields inferred w step
  Received => received out t tree s fields inferred w step
  Enqueue => enqueue q w step.node
  Global => global_value out t tree s fields w step.node
  Body => body t tree q edges inferred targets w step.node
  Done => program.swap_operands t q.functions[int step.node - 1] inferred
  Carry => carry out t tree s fields messages w step.node
  Raw => refuse_raw out t tree (if tree.nodes[int step.node].kind == parse.Align then "align" else "section") " on a global"
}

-- Take the first step, then what it adds.
fn run out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, messages ref buffer 256 u32, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, first Step = {
  add w first
  while w.depth != 0 {
    w.depth = w.depth - 1
    let step = w.steps[w.depth]
    let start = w.depth
    act out t tree s b q fields messages edges inferred targets w step
    for i in 0..(w.depth - start) / 2 {
      let swapped = w.steps[start + i]
      w.steps[start + i] = w.steps[w.depth - 1 - i]
      w.steps[w.depth - 1 - i] = swapped
    }
  }
}

fn global_value out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, w ref Walk, node u32 = {
  let n = tree.nodes[int node]
  let written = instance.field_type t tree n 0
  let id = plain t tree written
  on_type w Lay id
  if n.c != 0 then on_type w Raw n.c
  if n.b == 0 || n.c != 0 then return
  add w { op = Line, count = 1 }
  into out t tree s fields w n.b id
}

-- Raw code reads or writes what no cell may (A9).
fn refuse_raw out ref buffer byte, t ref types.Table, tree ref types.Source, what str, name str = {
  var line = begin t tree 31
  parse.put line what
  parse.put line name
  parse.put line " (A9)"
  finish out line true
}

-- The body of an instance. The types that differ from the shared ones are
-- put on the nodes first, and Done takes them off.
fn body t ref types.Table, tree ref types.Source, q ref instance.Queue, edges slice instance.Call, inferred view u32, targets view u32, w ref Walk, id u32 = {
  let f = q.functions[int id - 1]
  w.function = id
  program.swap_operands t f inferred
  for edge in edges[f.first..f.end] { if edge.node != 0 then targets[int edge.node] = edge.target }
  let signature = plain t tree f.signature
  w.function_result = result_type t tree signature
  w.result = w.function_result
  w.held_count = 0
  w.held_mark = 0
  on_type w Lay w.result
  var list = t.items[int signature].a
  while list != 0 {
    on_type w Bind t.items[int list].a
    list = t.items[int list].b
  }
  let start = tree.nodes[int tree.definitions[int f.member].node].c
  if tree.nodes[int start].kind == parse.Block then block tree w start w.result false false true else add w { op = Statement, node = start, want = w.result }
  close w 0
  on_type w Done id
}

-- The channels a message carries: what one of them moves is a message too.
-- A handle is at a fixed offset, so none lies past the first field whose
-- size varies.
fn carry out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fields ref buffer u32, messages ref buffer 256 u32, w ref Walk, id u32 = {
  if !holds_handle out t tree s fields w id then return
  let ty = t.items[int id]
  match ty.kind {
    types.Send | types.Receive => message out t tree s fields messages w ty.a
    types.Optional => {
      let inner = t.items[int ty.a]
      if inner.kind == types.Send || inner.kind == types.Receive then message out t tree s fields messages w inner.a
    }
    types.Fixed => on_type w Carry ty.a
    types.Named => {
      if tree.nodes[int tree.nodes[int ty.a].a].kind != parse.Record then return
      for i in int ty.first..int (ty.first + ty.count) {
        if (layout out t tree s fields w fields[i]).shape >= placement.SIZED then break
        on_type w Carry fields[i]
      }
    }
    _ => { }
  }
}

-- Two limits of an executable. A blob has one slot however many constants
-- name it, and the default store has one writer: its private records or
-- the persistent roots. The status, 2 for a program refused whole. The
-- native compile finds both where it reads the records and lays out storage.
fn whole out ref buffer byte, t ref types.Table, tree ref types.Source -> int = {
  var blobs = buffer u32
  var records = false
  var roots = false
  for member in tree.program {
    let d = tree.definitions[int member]
    if d.roles & resolve.LIVE == 0 then continue
    let decl = tree.nodes[int d.node]
    if decl.kind == parse.Persist then roots = true else if decl.kind == parse.Constant && tree.nodes[int decl.b].kind == parse.Blob then {
      var known = false
      for prior in blobs {
        if lex.same (types.spelling tree tree.nodes[int prior]) (types.spelling tree tree.nodes[int decl.b]) then known = true
      }
      if !known then push blobs decl.b
    } else if (decl.kind == parse.Function || decl.kind == parse.Global) && !records then {
      for node in tree.nodes[int d.node..validate.end tree (int member)] {
        if validate.record_call tree node then records = true
      }
    }
  }
  let full = blobs.len > 60
  if !full && !(records && roots) then return 0
  t.statement = unit.NOWHERE
  var line = begin t tree (if full then 4 else 30)
  parse.put line (if full then "more than 60 blobs in a program" else "private records and persistent roots need separate stores")
  finish out line false
  if full then 1 else 2
}

-- Check the program rooted at the source's root, each refusal printed in
-- the walk's order. The passes before this one refused nothing. targets is
-- scratch, a word for each node.
-- an initializer's calls are no function's: its nodes keep these
-- a type met behind a handle joins the table
fn check out ref buffer byte, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, b ref bind.Bindings, q ref instance.Queue, fields ref buffer u32, messages ref buffer 256 u32, edges slice instance.Call, inferred view u32, targets view u32 = {
  for i in 0..targets.len { targets[i] = 0 }
  for edge in edges { if edge.node != 0 then targets[int edge.node] = edge.target }
  var w = Walk { initializer = true }
  t.member = u32 s.root
  t.statement = 0
  let declared = types.declared t tree tree.nodes[int s.definitions[s.root].node]
  let root = plain t tree declared
  let first = t.items[int root].a
  if first != 0 then {
    let argument = t.items[int first].a
    if transferable out t tree s fields w argument true then message out t tree s fields messages w argument
    run out t tree s b q fields messages edges inferred targets w { op = Lay, node = argument }
  }
  for member in tree.program {
    let d = tree.definitions[int member]
    if tree.nodes[int d.node].kind != parse.Global || d.roles & resolve.LIVE == 0 then continue
    t.member = member
    t.statement = 0
    run out t tree s b q fields messages edges inferred targets w { op = Global, node = d.node }
  }
  w.initializer = false
  enqueue q w (function_of q (u32 s.root))
  while w.inlined != 0 || w.called != 0 {
    let id = if w.inlined != 0 then w.inlined else w.called
    let f = q.functions[int id - 1]
    if w.inlined != 0 then w.inlined = f.follows else w.called = f.follows
    t.member = f.member
    let decl = tree.nodes[int tree.definitions[int f.member].node]
    if decl.flags == 1 then {
      t.statement = 0
      refuse_raw out t tree "raw fn " (types.spelling tree decl)
      continue
    }
    t.statement = 1
    run out t tree s b q fields messages edges inferred targets w { op = Body, node = id }
  }
  t.member = u32 s.root
  t.statement = unit.NOWHERE
  var i = 0
  while i < messages.len {
    let id = messages[i]
    if t.items[int id].kind != types.Array && transferable out t tree s fields w id false then run out t tree s b q fields messages edges inferred targets w { op = Carry, node = id }
    i = i + 1
  }
}
