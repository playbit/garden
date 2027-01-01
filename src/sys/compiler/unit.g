-- A raw unit has no supplied bindings. Keep every file, including
-- declarations outside a selected program, in the same token space.
type File = rec
  prefix int,
  end int,
  path int,
  stop int,
  text int,
  token int

fn read data str, u ref lex.Unit, files ref buffer File, out ref buffer byte -> int = {
  var i = 0
  while i < data.len {
    var begin = arr 3 int
    var end = arr 3 int
    for j in 0..3 {
      if data.len - i < 4 then return 2
      begin[j] = i + 4
      end[j] = begin[j] + int (load u32 data i)
      if end[j] > data.len then return 2
      i = end[j]
    }
    let prefix = data[begin[0]..end[0]]
    let path = data[begin[1]..end[1]]
    if prefix.len != 0 && prefix[prefix.len - 1] != 47 then return 2
    var start = 0
    var depth = 0
    for j in 0..prefix.len {
      if prefix[j] != 47 then continue
      let word = prefix[start..j]
      if start == 0 && lex.same word "prelude" then {
        parse.put out "lang: "
        parse.put out path
        parse.put out ": prelude.g is the root namespace's file, so no namespace of the root is named prelude\n"
        return 2
      }
      var valid = word.len != 0 && word.len <= 64 && lex.lower word[0]
      for c in word { if !lex.lower c && !lex.digit c && c != 95 then valid = false }
      if !valid then {
        parse.put out "lang: "
        parse.put out path
        parse.put out ": a namespace is a lower word with no capital, of at most 64 bytes\n"
        return 2
      }
      depth = depth + 1
      if depth > 8 then {
        parse.put out "lang: "
        parse.put out path
        parse.put out ": namespaces nest deeper than 8\n"
        return 2
      }
      start = j + 1
    }
    push files File { begin[0], end[0], begin[1], end[1], begin[2], u.tokens.len }
    let issue = lex.scan_at u data[begin[2]..end[2]] begin[2]
    if issue.len != 0 then {
      parse.put out issue
      return 2
    }
  }
  0
}

fn parse_files s ref snapshot.Snapshot, data str, u ref lex.Unit, p ref parse.Parser, text ref buffer byte, out ref buffer byte -> int = {
  var files = buffer File
  let status = read data u files out
  if status != 0 then return status
  definitions s data "" files u p text out
}

-- An empty file or directory still introduces a namespace. A diagnostic
-- names a file by its path after base.
fn definitions s ref snapshot.Snapshot, data str, base str, files ref buffer File, u ref lex.Unit, p ref parse.Parser, text ref buffer byte, out ref buffer byte -> int = {
  parse.put text data
  for f in files { for j in f.prefix..f.end { if data[j] == 47 then text[j] = 46 } }
  var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
  for i in 0..files.len {
    let f = files[i]
    let standalone = i == 0 && s.standalone
    p.pos = f.token
    p.comments = 0
    p.last = 0
    p.site = parse.Site { f.prefix, f.end, f.text, (if standalone then 0 else 1) }
    var path = buffer byte
    parse.put path base
    parse.put path data[f.path..f.stop]
    parse.file p input path[0..path.len] (Some (ref out))
    if p.fault != parse.OK then return 1
    if out.len != 0 then continue
    var id = p.first
    while id != 0 {
      let n = p.nodes[int id]
      let name = text.len
      parse.put text input.source[f.prefix..f.end]
      parse.put text (parse.spelling input (int n.token))
      if s.definitions.len == 65535 then return 2
      push s.definitions snapshot.Definition { name = name, end = text.len, token = int n.token, node = id, text = i }
      id = n.next
    }
  }
  if out.len != 0 then return 1
  let source = text[0..text.len]
  let issue = snapshot.namespaces s source
  if issue.len != 0 then {
    parse.put out issue
    return 1
  }
  for f in files {
    if f.prefix == f.end || namespace s source source[f.prefix..f.end - 1] != 0 then continue
    if s.spaces.len == 2048 then {
      parse.put out "lang: more than 2048 namespaces\n"
      return 2
    }
    var depth = 0
    for c in source[f.prefix..f.end] { if c == 46 then depth = depth + 1 }
    push s.spaces snapshot.Namespace { start = f.prefix, end = f.end, depth = depth }
  }
  0
}

type Import = rec token u32, space int

-- A required name has no stored form without its binding: a use, or a
-- name that a use or another binding already has.
type Issue = rec
  member int,
  start int,
  end int,
  token int,
  bare bool,
  dependent bool,
  required bool,
  dotted bool,
  cause u32

type Names = rec
  preparing bool,
  walked bool,
  imports ref buffer Import,
  aliases ref buffer Import,
  issues ref buffer Issue,
  messages ref buffer byte

fn namespace s ref snapshot.Snapshot, data str, name str -> int = {
  for i in 2..s.spaces.len {
    let ns = s.spaces[i]
    if ns.end - ns.start == name.len + 1 && lex.same data[ns.start..ns.end - 1] name then return i
  }
  0
}

fn site out ref buffer byte, code str, input ref parse.Input, d snapshot.Definition, statement int = {
  parse.put out code
  push out 32
  parse.put out input.source[d.name..d.end]
  push out 58
  parse.decimal out statement
  push out 32
}

-- A stored tree keeps a function without a body. The compiler refuses the
-- program that reaches one.
fn declarations b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, stored bool, out ref buffer byte -> str = {
  var collisions = buffer byte
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    let decl = p.nodes[int d.node]
    let word = parse.spelling input (int decl.token)
    let name = input.source[d.name..d.end]
    if word.len > 64 then {
      site out "E004" input d 0
      parse.put out "Limit a name longer than 64 bytes\n"
      continue
    }
    let pos = bind.slot b s input name
    if lex.same word "None" || lex.same word "Some" then {
      site out "E006" input d 0
      parse.put out "Duplicate "
      parse.put out word
      parse.put out " is the opt constructor\n"
    }
    if lex.same word "it" then {
      site out "E006" input d 0
      parse.put out "Duplicate it is a block's parameter\n"
    }
    let prior = b.slots[pos].owner
    let system = d.ns == 1 && !s.standalone && bind.declarable word || instance.belongs name "std."
    let bodyless = decl.kind == parse.Function && decl.c == 0 && (system || d.ns == 1 || !stored)
    if s.standalone && d.text != 0 && d.ns == 1 && decl.kind == parse.Function && decl.c == 0 then continue
    if prior != 0 then {
      let earlier = p.nodes[int s.definitions[int prior - 1].node]
      if !stored && earlier.kind == parse.Function && earlier.c == 0 && decl.c != 0 then {
        site collisions "E006" input d 0
        parse.put collisions "Duplicate "
        parse.put collisions word
        parse.put collisions " is defined twice\n"
        continue
      }
      site out "E006" input d 0
      parse.put out "Duplicate "
      parse.put out word
      parse.put out (if bodyless then " is declared twice\n" else " is defined twice\n")
      continue
    }
    if bodyless && !system then {
      site out "E032" input d 0
      parse.put out "Undefined "
      parse.put out word
      parse.put out " has no body\n"
      if s.standalone then continue
    }
    if namespace s input.source name != 0 then {
      site collisions "E028" input d 0
      parse.put collisions "Namespace "
      parse.put collisions word
      parse.put collisions " is a namespace and a definition\n"
    }
    b.slots[pos] = bind.Symbol { u32 (i + 1), decl.token }
  }
  parse.put out collisions[0..collisions.len]
  bind.variants b s input p { i word reserved =>
    var d = s.definitions[i]
    let ns = s.spaces[d.ns]
    var path = buffer byte
    parse.put path input.source[ns.start..ns.end]
    parse.put path word
    let sym = bind.lookup b s input path[0..path.len]
    if sym.owner != 0 && s.definitions[int sym.owner - 1].token > d.token then d = s.definitions[int sym.owner - 1]
    site out (if word.len > 64 then "E004" else "E006") input d 0
    if word.len > 64 then {
      parse.put out "Limit a name longer than 64 bytes\n"
      return true
    }
    parse.put out "Duplicate "
    parse.put out word
    parse.put out (if reserved then " is the opt constructor\n" else " is defined twice\n")
    true
  }
}

-- Count only statements of the outermost function block. The parser
-- keeps use directives on a separate list, outside statement numbering.
fn locate input ref parse.Input, d snapshot.Definition, token int, target int -> int, int, int = {
  var start = d.token
  while start < token && input.tokens[start].kind != lex.Equal { start = start + 1 }
  if start == token then return 0, start, token
  start = start + 1
  while start < token && input.tokens[start].kind == lex.Comment { start = start + 1 }
  if input.tokens[start].kind != lex.Lbrace then return 1, start, token
  var first = start + 1
  var depth = 0
  var number = 1
  var directive = false
  for i in start..token {
    match input.tokens[i].kind {
      lex.Lbrace => depth = depth + 1
      lex.Rbrace => {
        depth = depth - 1
        if depth == 0 then return number, first, i
      }
      lex.Use => if depth == 1 then directive = true
      lex.Semi => if depth == 1 then {
        if !directive && number == target then return number, first, i
        if !directive then number = number + 1
        first = i + 1
        directive = false
      }
      _ => { }
    }
  }
  number, first, token
}

fn statement input ref parse.Input, d snapshot.Definition, token int -> int = {
  let number, _, _ = locate input d token 0
  number
}

fn unknown_type names ref Names, s ref snapshot.Snapshot, input ref parse.Input, member int, token int, name str = {
  let d = s.definitions[member]
  let at_type = d.token != 0 && input.tokens[d.token - 1].kind == lex.Type
  site names.messages "E005" input d (if at_type then 0 else statement input d token)
  parse.put names.messages "UnknownType \""
  parse.put names.messages name
  parse.put names.messages "\" is not a type\n"
}

fn missing names ref Names, r ref resolve.Scope, s ref snapshot.Snapshot, input ref parse.Input, token int, name str, pending bool, unknown bool = {
  let member = int r.current - 1
  let d = s.definitions[member]
  let start = names.messages.len
  let at_type = d.token != 0 && input.tokens[d.token - 1].kind == lex.Type
  if unknown then unknown_type names s input member token name else {
    site names.messages "E007" input d (if at_type then 0 else statement input d token)
    parse.put names.messages "Unresolved "
    parse.put names.messages name
    parse.put names.messages (if pending then " (pending)\n" else " (final)\n")
  }
  push names.issues Issue { member, start, names.messages.len, token, false, false, false, false, 0 }
}

fn duplicate names ref Names, r ref resolve.Scope, s ref snapshot.Snapshot, input ref parse.Input, token int, label str, required bool = {
  let member = int r.current - 1
  let d = s.definitions[member]
  let start = names.messages.len
  site names.messages "E006" input d (statement input d token)
  parse.put names.messages "Duplicate "
  parse.put names.messages label
  parse.put names.messages " is already bound\n"
  push names.issues Issue { member, start, names.messages.len, token, false, false, required, false, 0 }
}

-- The local a use can collide with, or 0. A nameless block that takes no
-- one value only reserves a slot, and an outer it is still in sight.
fn named r ref resolve.Scope, p ref parse.Parser, input ref parse.Input, word str -> u32 = {
  var i = r.count
  while i > 0 {
    i = i - 1
    let e = p.nodes[int r.locals[i]]
    let same = if e.kind == parse.Block then r.values[i] == r.locals[i] && lex.same word "it" else lex.same word (parse.spelling input (int e.token))
    if same then return u32 (i + 1) | 0x80000000
  }
  0
}

-- Search outward only for the first component. Once a namespace
-- has been selected, a missing child cannot fall back to a sibling.
-- A unit is named after a number. It hides nothing elsewhere.
-- A capital ends a type's name, which C looks up whole.
-- After a number, what the language itself names is no constant.
fn reference names ref Names, r ref resolve.Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, n parse.Node, op resolve.Op, field bool = {
  let d = s.definitions[int r.current - 1]
  if op == resolve.BindValue || op == resolve.Local then {
    let label = if op == resolve.Local && n.kind == parse.Block then "it" else parse.spelling input (int n.token)
    if op == resolve.BindValue && !lex.same label "_" && resolve.local r p input label != 0 then {
      duplicate names r s input (int n.token) label false
      return
    }
    for i in 0..r.imports {
      if lex.same label (parse.spelling input (int names.imports[i].token)) then {
        duplicate names r s input (int n.token) label true
        break
      }
    }
    return
  }
  let here = s.spaces[d.ns]
  let prefix = input.source[here.start..here.end]
  let qualifier = if n.kind == parse.Construct then n.b else n.a
  let first = int (if qualifier == 0 then n.token else p.nodes[int qualifier].token)
  let absolute = first > 0 && input.tokens[first - 1].kind == lex.Full
  let importing = n.kind == parse.Path
  let word = parse.spelling input first
  let bare = qualifier == 0 && !field && !importing
  let measure = first > 0 && input.tokens[first - 1].offset + input.tokens[first - 1].length == input.tokens[first].offset && (input.tokens[first - 1].kind == lex.Integer || input.tokens[first - 1].kind == lex.Decimal)
  var local = if absolute || measure || lex.upper word[0] && n.kind != parse.NamedType then u32 0 else resolve.local r p input word
  names.walked = measure
  let bound = if local == 0 then local else named r p input word
  if importing then local = bound
  if qualifier == 0 && !importing && local != 0 && bound == local then {
    r.refs[first] = local
    r.refs[input.tokens.len + first] = r.values[int (local & 0x7fffffff) - 1]
    return
  }
  var space = 0
  var alias = false
  if !absolute && (field || qualifier != 0 || importing) then {
    var i = r.imports
    while i > 0 {
      i = i - 1
      let item = names.imports[i]
      if lex.same word (parse.spelling input (int item.token)) then {
        space = item.space
        alias = true
        break
      }
    }
  }
  if !alias && local != 0 && qualifier == 0 && !importing then {
    r.refs[first] = local
    r.refs[input.tokens.len + first] = r.values[int (local & 0x7fffffff) - 1]
    return
  }
  let alias_space = space
  var path = buffer byte
  if alias then {
    let ns = s.spaces[space]
    parse.put path input.source[ns.start..ns.end - 1]
  } else if !absolute then parse.put path prefix
  var token = first
  var blocked = importing && local != 0
  var taken = false
  loop {
    let part = parse.spelling input token
    var sym = bind.Symbol { }
    var passed = bind.Symbol { }
    if !alias || token != first then {
      loop {
        let base = path.len
        parse.put path part
        sym = bind.lookup b s input path[0..path.len]
        space = namespace s input.source path[0..path.len]
        if bare && space != 0 then {
          space = 0
          if base == prefix.len then taken = true
        }
        if (!bare || !s.standalone || d.text != 0 || parse.primitive word || parse.constructor word || resolve.builtin word) && sym.owner != 0 && first == token && !absolute && !(measure && bare) && lex.lower word[0] && p.nodes[int s.definitions[int sym.owner - 1].node].kind == parse.Constant then {
          if passed.owner == 0 && qualifier == 0 && !importing then passed = sym
          if base == prefix.len then taken = true
          sym = bind.Symbol { }
        }
        if space != 0 then taken = false
        if sym.owner != 0 || space != 0 || base == 0 || first != token then break
        var len = base - 1
        while len > 0 && path[len - 1] != 46 { len = len - 1 }
        trim path
        parse.put path prefix[0..len]
      }
    }
    if sym.owner == 0 && space == 0 && !parse.primitive word && !parse.constructor word && (!resolve.builtin word || lex.same word "sourceof") then sym = passed
    if measure && sym.owner != 0 then {
      let prelude = s.definitions[int sym.owner - 1]
      let entry = p.nodes[int prelude.node]
      if prelude.ns == 1 && entry.kind == parse.Function && entry.c == 0 then sym = bind.Symbol { }
    }
    let last = if field then input.tokens[parse.after input token].kind != lex.Dot else token == int n.token
    var limit = if field then token else int n.token
    if field then {
      var step = limit
      while input.tokens[step].kind == lex.Lower && input.tokens[parse.after input step].kind == lex.Dot {
        step = parse.after input (parse.after input step)
      }
      if input.tokens[step].kind == lex.Upper then limit = step
    }
    if sym.owner != 0 && field && limit != token then blocked = true
    if sym.owner != 0 && !blocked then {
      let target = s.definitions[int sym.owner - 1]
      let decl = p.nodes[int target.node]
      if !names.preparing && n.kind == parse.NamedType && last && decl.kind != parse.Type && op != resolve.Kind then {
        missing names r s input token word false true
        return
      }
      let builtin = target.ns == 1 && decl.kind == parse.Function && decl.c == 0
      if !importing && (last || field) && !builtin then {
        if !names.preparing then resolve.reach r s sym.owner (if op == resolve.ProgramOperand && decl.kind != parse.Function then resolve.Visit else op)
        r.refs[token] = sym.token + 1
        if let owners = b.owners then owners[token] = sym.owner
        return
      }
      if builtin && last && !absolute && first == token && !importing then return
      blocked = !builtin || space == 0
    }
    if last || space == 0 || blocked then {
      if last && importing && space != 0 && !blocked then {
        let label = parse.spelling input (int n.token)
        var used = named r p input label != 0
        for j in 0..r.imports {
          if lex.same label (parse.spelling input (int names.imports[j].token)) then used = true
        }
        if used then {
          duplicate names r s input (int n.token) label true
          return
        }
        let item = Import { n.token, space }
        if r.imports == names.imports.len then push names.imports item else names.imports[r.imports] = item
        r.imports = r.imports + 1
        return
      }
      if names.preparing then return
      if !absolute && first == token && last && !importing && !measure && resolve.intrinsic word then {
        if n.kind == parse.NamedType && n.b != 0 && word.len == 1 && lex.upper word[0] then {
          let begin = names.messages.len
          site names.messages "E009" input d (statement input d token)
          parse.put names.messages "Arity "
          parse.put names.messages word
          parse.put names.messages " takes no type arguments\n"
          push names.issues Issue { int r.current - 1, begin, names.messages.len, token, false, false, false, false, 0 }
        }
        return
      }
      let unknown = !absolute && first == token && last && n.kind == parse.NamedType
      var label = buffer byte
      if absolute || alias then push label 64
      if alias then {
        let ns = s.spaces[alias_space]
        parse.put label input.source[ns.start..ns.end - 1]
      } else parse.put label word
      var step = first
      while step != limit {
        step = parse.after input (parse.after input step)
        push label 46
        parse.put label (parse.spelling input step)
      }
      let plain = first == token && !absolute && last && !importing
      let within = !s.standalone && (prefix.len == 0 || path.len >= prefix.len && lex.same path[0..prefix.len] prefix)
      let whole = last || field && limit == token
      let ends = if absolute then prefix.len == 0 && whole else whole || !s.standalone
      let no_name = blocked || taken || space != 0 || op == resolve.Kind || lex.same word "it" && limit == first && !importing && !absolute || importing && s.standalone
      let pending = !no_name && (first == token && ends || within)
      missing names r s input token label[0..label.len] pending unknown
      names.issues[names.issues.len - 1].bare = plain && !unknown
      names.issues[names.issues.len - 1].required = importing
      names.issues[names.issues.len - 1].dotted = absolute || label.len != word.len
      if alias && !importing then push names.aliases Import { u32 first, alias_space }
      return
    }
    names.walked = true
    push path 46
    token = parse.after input (parse.after input token)
  }
}

-- The full name of the definition that a name stands for, or declares.
fn full_name out ref buffer byte, tree ref types.Source, token u32 = {
  let target = tree.refs[int token]
  let d = tree.definitions[types.member tree.definitions (if target == 0 || target >= 0x80000000 then token else target - 1)]
  parse.put out tree.input.source[d.name..d.end]
}

fn type_name out ref buffer byte, t ref types.Table, tree ref types.Source, id u32 = {
  var text = describe.Text { }
  describe.write text t tree id
  parse.put out text.bytes[0..text.bytes.len]
}

fn category code byte -> str = match code {
  4 => "Limit"
  5 => "UnknownType"
  6 => "Duplicate"
  7 => "Unresolved"
  8 => "Type"
  9 => "Arity"
  10 => "Literal"
  11 => "Generic"
  12 => "NonExhaustive"
  13 => "Discarded"
  14 => "Immutable"
  15 => "Escape"
  16 => "ReturnFrom"
  17 => "Recursion"
  19 => "Place"
  20 => "Flow"
  21 => "RootEscapes"
  22 => "Shrunk"
  23 => "Link"
  24 => "NotFlat"
  25 => "Schema"
  26 => "Stacks"
  27 => "Moved"
  28 => "Namespace"
  29 => "Actor"
  30 => "Persistent"
  31 => "Raw"
  32 => "Undefined"
  33 => "Persist"
  34 => "Select"
  36 => "Prog"
  37 => "Deprecated"
  38 => "Unused"
  _ => "Error"
}

fn comma out ref buffer byte, tree ref types.Source, first u32 = {
  let call = tree.nodes[int first]
  let head = tree.nodes[int call.a]
  let name = types.spelling tree head
  if call.kind == parse.Call && call.b != 0 && (lex.same name "commit" || lex.same name "print") then {
    var words = buffer byte
    var corrected = buffer byte
    parse.put words name
    parse.put corrected name
    var fits = true
    for group in 0..2 {
      var id = if group == 0 then call.b else call.next
      while id != 0 && fits {
        let arg = tree.nodes[int id]
        let atom = arg.kind == parse.Integer || arg.kind == parse.Decimal || arg.kind == parse.Name && tree.input.tokens[int arg.token].kind != lex.Full
        fits = atom && arg.a == 0 || arg.kind == parse.String || arg.kind == parse.Boolean
        if group != 0 then push words 44
        push words 32
        push corrected 32
        parse.put words (types.spelling tree arg)
        parse.put corrected (types.spelling tree arg)
        fits = fits && words.len < 128
        id = arg.next
      }
    }
    if fits then {
      parse.put out words[0..words.len]
      parse.put out ": the comma ends the call; write "
      parse.put out corrected[0..corrected.len]
      return
    }
  }
  parse.put out "the values after a comma: a call's arguments are separated by spaces, statements by \";\""
}

fn place out ref buffer byte, tree ref types.Source, id u32 = {
  var path = arr 64 u32
  var depth = 0
  var node = tree.nodes[int id]
  while depth < path.len && (node.kind == parse.Field || node.kind == parse.Index || node.kind == parse.Prefix) {
    path[depth] = if node.kind == parse.Field then node.token else u32 0
    if node.kind != parse.Prefix then depth = depth + 1
    node = tree.nodes[int node.a]
  }
  if node.kind == parse.Name || node.kind == parse.Global then parse.put out (types.spelling tree node) else parse.put out "the value"
  while depth > 0 {
    depth = depth - 1
    if path[depth] == 0 then parse.put out "[]" else {
      push out 46
      parse.put out (parse.spelling tree.input (int path[depth]))
    }
  }
}

-- Where a value is copied to (instance.copy_use).
fn copied_place out ref buffer byte, tree ref types.Source, node u32, context u32 = {
  match context {
    1 => parse.put out "the result"
    2 => parse.put out "the message"
    3 => parse.put out "the program argument"
    4 => parse.put out "the child initializer"
    5 => parse.put out "the block's result"
    _ => place out tree node
  }
}

fn borrow_diagnostic out ref buffer byte, tree ref types.Source, t ref types.Table, message str -> bool = {
  if t.code != 22 then return false
  if lex.same message "shrink ambiguous hold" then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " while its form uses a value or a place that may be one of several, which holds every binding as long-lived"
  } else if lex.same message "shrink under held place" then {
    place out tree t.subject
    parse.put out " under a reference into it held elsewhere"
  } else if lex.same message "shrink in block" then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " in a block, which the function it is given to does not see"
  } else if lex.same message "shrink read out" then {
    place out tree t.subject
    parse.put out " is read out of "
    if t.expected == 0 then parse.put out "a temporary" else parse.put out (instance.local_name tree t.expected)
  } else if lex.same message "block may shrink" then {
    place out tree t.subject
    parse.put out " is returned by "
    parse.put out (instance.local_name tree t.expected)
  } else if lex.same message "shrink ambiguous" then {
    place out tree t.subject
    parse.put out " reaches more than one root"
  } else return false
  true
}

fn link_diagnostic out ref buffer byte, tree ref types.Source, t ref types.Table, message str -> bool = {
  if lex.same message "mapped view requires its owning handle" then {
    if t.subject == 0 then parse.put out "a view with several possible roots" else parse.put out (instance.local_name tree t.subject)
    parse.put out " -> "
    type_name out t tree t.actual
    push out 46
    parse.put out (instance.local_name tree t.expected)
    return true
  }
  if lex.same message "a shrinkable global needs a single root" then {
    if t.subject != 0 then parse.put out (instance.local_name tree t.subject) else parse.put out "a temporary"
    parse.put out " joined with "
    if t.expected != 0 then parse.put out (instance.local_name tree t.expected) else parse.put out "a temporary"
    return true
  }
  if lex.same message "stored call result" then {
    let root = tree.definitions[int t.subject - 1]
    parse.put out (parse.spelling tree.input root.token)
    parse.put out " -> the result of "
    let target = tree.definitions[int t.actual - 1]
    parse.put out (parse.spelling tree.input target.token)
    return true
  }
  if lex.same message "ambiguous link" then {
    place out tree t.subject
    parse.put out " may be in another root than "
    place out tree t.expected
    return true
  }
  if t.code != 23 then return false
  if lex.same message "link read from a copy" then {
    place out tree t.subject
    parse.put out " is read from a copy"
  } else if lex.same message "link points outside its storage" then {
    place out tree t.subject
    parse.put out " is in "
    parse.put out (instance.local_name tree t.expected)
    parse.put out ", not "
    parse.put out (instance.local_name tree t.actual)
  } else if lex.same message "constructed link" then {
    if t.actual == 1 || t.actual == 5 then {
      copied_place out tree 0 t.actual
      parse.put out " holds a link into "
      parse.put out (instance.local_name tree t.expected)
      return true
    }
    parse.put out "a link into "
    parse.put out (instance.local_name tree t.expected)
    parse.put out (if t.actual == 6 then " in the value built aside for " else " is stored in ")
    copied_place out tree t.subject t.actual
    if t.actual == 6 then parse.put out ", which its copy would break"
  } else if lex.same message "links into two roots" then {
    parse.put out "links into two roots in one value"
  } else return false
  true
}

fn movement out ref buffer byte, tree ref types.Source, t ref types.Table, message str -> bool = {
  if t.code != 27 || t.subject == 0 then return false
  if lex.same message "ambiguous handle hold" then {
    place out tree t.subject
    parse.put out " while its form uses a handle from a place that may be one of several, which holds every binding as long-lived"
    return true
  }
  if lex.same message "ambiguous overwrite" then {
    place out tree t.subject
    parse.put out " assigned over, a place that may be one of several, while its form uses a handle that may be in "
    parse.put out (instance.local_name tree t.expected)
    parse.put out " after this"
    return true
  }
  if lex.same message "overwrite held part" || lex.same message "move held part" then {
    place out tree t.subject
    parse.put out (if lex.same message "overwrite held part" then " assigned over, in " else if t.actual != 0 then " may take a handle out of " else " out of ")
    parse.put out (instance.local_name tree t.expected)
    parse.put out (if t.actual != 0 then ", which its form uses after this" else ", whose handle its form uses after this")
    return true
  }
  if lex.same message "copy holds a handle" then {
    parse.put out "copy "
    place out tree t.subject
    parse.put out " holds a handle"
    return true
  }
  if lex.same message "loop copies a handle" then {
    parse.put out "for over "
    place out tree t.subject
    parse.put out " copies a handle"
    return true
  }
  var suffix = ""
  if lex.same message "cannot move a handle out of a global" then suffix = " is a global"
  if lex.same message "handle is lent" then suffix = " is lent"
  if lex.same message "handle moved in a block" then suffix = if t.actual == 0 then " moved in a block" else " dropped in a block"
  if lex.same message "handle moved in a loop" then suffix = if t.actual == 0 then " moved in a loop" else " dropped in a loop"
  if lex.same message "handle changes loan state in a loop" then suffix = " changes loan state in a loop"
  if lex.same message "form needs handle" then suffix = ", which its form uses as a handle after this"
  if lex.same message "assignment drops handle" then suffix = " assigned over, which drops the handle its form uses after this"
  if lex.same message "old handle in initializer" then suffix = " used in the value its assignment builds after dropping its old handles"
  if suffix.len == 0 then return false
  parse.put out (instance.local_name tree t.subject)
  parse.put out suffix
  true
}

fn application_diagnostic out ref buffer byte, t ref types.Table, tree ref types.Source, message str -> bool = {
  if lex.same message "a unit must follow a number" && t.code == 8 then {
    let name = parse.spelling tree.input (int t.subject)
    parse.put out name
    parse.put out " is a unit, named after a number: 1"
    parse.put out name
  } else if lex.same message "expected a numeric unit" then {
    full_name out tree t.subject
    parse.put out " is no unit: a unit is a constant of a number"
  } else if lex.same message "unit in channel depth" then parse.put out "a count from 1 to 65535 takes no unit: a literal or a constant" else if lex.same message "unit literal is not whole" || lex.same message "too many digits in unit literal" || lex.same message "quantity overflow" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out (parse.spelling tree.input (int t.expected))
    if lex.same message "too many digits in unit literal" then parse.put out " has more digits than a unit takes: 64 bits of them, 18 after the point" else if lex.same message "unit literal is not whole" then {
      parse.put out " is not whole: "
      type_name out t tree t.actual
      parse.put out " is "
      type_name out t tree t.items[int t.actual].plain
    } else {
      parse.put out " does not fit "
      type_name out t tree t.actual
    }
  } else if lex.same message "block return escapes" then {
    parse.put out (if t.subject == 0 then "a temporary" else instance.local_name tree t.subject)
    parse.put out " -> the block's result"
  } else if lex.same message "escape to place" then {
    if t.subject == 0 then parse.put out "a temporary" else parse.put out (instance.local_name tree t.subject)
    parse.put out " -> "
    place out tree t.expected
  } else if lex.same message "shrink through place" then {
    place out tree t.subject
    parse.put out " under "
    parse.put out (instance.local_name tree t.actual)
  } else if lex.same message "generic instance depth" then {
    parse.put out "the instances of "
    full_name out tree t.subject
    parse.put out " nest deeper than 32"
  } else if lex.same message "unbound temporary handle" then {
    type_name out t tree t.actual
    parse.put out ", which no binding holds: bind it first"
  } else if lex.same message "type argument needs parentheses" then {
    parse.put out "a type argument is one word: write ("
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " ...) in parentheses"
  } else if lex.same message "expected a transferable type" || lex.same message "missing element type" then parse.put out "expected a type" else if lex.same message "a string constant needs a string literal" then parse.put out "a string constant is a string literal" else if lex.same message "array needs a count" then {
    type_name out t tree t.actual
    parse.put out " has no empty value: an arr without a count is sized where it is made"
  } else if lex.same message "a type is not a value" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is a type, not a value"
  } else if lex.same message "expected a function parameter" || lex.same message "a variant takes its fields" then {
    let word = parse.spelling tree.input (int t.subject)
    parse.put out word
    parse.put out (if !lex.upper word[0] then " is not a function" else if names_variant tree t.subject then " is constructed with { }" else " is a type, not a function")
  } else if lex.same message "invalid count" || lex.same message "generic count" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out (if lex.same message "generic count" then " is a generic type where a count stands: write it and its arguments in parentheses" else " is not a count from 1 to 4294967295: a literal or a constant")
  } else if lex.same message "unit in count" then parse.put out "a count from 1 to 4294967295 takes no unit: a literal or a constant" else if lex.same message "expected a record" && t.actual == 0 && t.subject != 0 then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is a named type, which has no fields"
  } else if lex.same message "cannot divide a scalar by a quantity" then {
    parse.put out "a number / "
    type_name out t tree t.actual
    parse.put out " has no type"
  } else if lex.same message "cannot multiply two quantities" then {
    type_name out t tree t.expected
    parse.put out " * "
    type_name out t tree t.actual
    parse.put out " has no type: one side is a number"
  } else if lex.same message "wrong number of type arguments" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    if t.expected == 0 then parse.put out " takes no type arguments" else {
      parse.put out " takes "
      parse.decimal out (int t.expected)
      parse.put out (if t.expected == 1 then " type argument, got " else " type arguments, got ")
      parse.decimal out (int t.actual)
    }
  } else if lex.same message "unbound field variable" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " of "
    full_name out tree t.expected
    parse.put out " is not determined by "
    parse.put out (parse.spelling tree.input (int t.actual))
    parse.put out " or by what it is given to"
  } else if lex.same message "a point needs a named numeric span" then {
    parse.put out "a point is of a named number that is no point, got "
    parse.put out (types.spelling tree tree.nodes[int tree.nodes[int t.subject].a])
  } else if lex.same message "a named type takes no parameters" then parse.put out "a named type takes no parameters: a rec or an enum does" else if lex.same message "a named type is no second name" then {
    let node = tree.nodes[int t.subject]
    let i = fold.declaration tree node
    let kind = if i < 0 then parse.NamedType else tree.nodes[int tree.nodes[int tree.definitions[i].node].a].kind
    parse.put out "a named type is no second name for the "
    parse.put out (if kind == parse.Record then "rec " else if kind == parse.Enumeration then "enum " else "named type ")
    parse.put out (types.spelling tree node)
  } else if lex.same message "expected a numeric operand" && t.actual != 0 then {
    parse.put out "- on "
    type_name out t tree t.actual
    parse.put out ": a point has no opposite"
  } else if lex.same message "a point is not a unit" then {
    full_name out tree t.subject
    parse.put out " is no unit: it is a "
    type_name out t tree t.actual
    parse.put out ", a point, which has none"
  } else if lex.same message "in needs a view rooted in an earlier Memory field" then {
    let field = tree.nodes[int t.subject]
    parse.put out (types.spelling tree field)
    parse.put out " in "
    parse.put out (parse.spelling tree.input (int field.b))
    if t.expected == 0 then parse.put out ": in is for a rec's field, not a variant's" else if (instance.outer t t.actual).kind != types.View then {
      parse.put out ": in follows a view, got "
      type_name out t tree t.actual
    } else parse.put out " names no cap Memory field before it"
  } else if lex.same message "field only set at construction" then {
    let name = parse.spelling tree.input (int t.actual)
    parse.put out name
    push out 46
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is set where "
    parse.put out name
    parse.put out " is made"
  } else if lex.same message "incompatible argument" && t.code == 11 && t.subject != 0 then {
    type_name out t tree t.subject
    parse.put out " is "
    type_name out t tree t.expected
    parse.put out " and "
    type_name out t tree t.actual
  } else if lex.same message "unbound type variable" && (t.expected != 0 || t.actual != 0) then {
    if t.expected != 0 then type_name out t tree t.expected else {
      parse.put out "the result of "
      parse.put out (parse.spelling tree.input (int t.subject))
    }
    parse.put out " is not determined by the arguments"
  } else if lex.same message "prog needs a function" then {
    parse.put out (if t.expected == 4 then "prog takes a function of the tree, and " else "prog takes a function, and ")
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out (if t.expected == 1 then " is a type" else if t.expected == 2 then " is a constant" else if t.expected == 3 then " is a local" else " is a builtin")
  } else if t.subject != 0 && (lex.same message "a program needs a body, no result and at most one transferable argument" || lex.same message "a program with type variables or block parameters has no code hash") then {
    parse.put out "prog "
    full_name out tree t.subject
    parse.put out (if t.code == 11 then ": a function with type variables or block parameters has no code hash" else ": expected a program entry")
  } else if lex.same message "incompatible point operands" then {
    type_name out t tree t.expected
    push out 32
    parse.put out (parse.spelling tree.input (int t.subject))
    push out 32
    type_name out t tree t.actual
    parse.put out " has no type: a point takes its span, "
    type_name out t tree (if instance.span t t.expected != 0 then instance.span t t.expected else instance.span t t.actual)
    parse.put out ", added or taken away, and another of it taken away or compared"
  } else if lex.same message "duplicate pattern" then {
    if t.subject == 0 then push out 95 else parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is matched twice"
    if t.actual != 0 then {
      parse.put out ": every case of "
      type_name out t tree t.actual
      parse.put out " has an arm"
    }
  } else if lex.same message "expected a variant of the matched enum" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is not a variant of "
    type_name out t tree t.actual
  } else if lex.same message "type in pattern" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is a type, not a value"
  } else if lex.same message "wrong number of pattern bindings" then {
    parse.put out "the arm binds "
    parse.decimal out (int t.expected)
    parse.put out " names, the variant has "
    parse.decimal out (int t.actual)
    parse.put out " fields"
  } else return false
  true
}

fn layout_diagnostic out ref buffer byte, t ref types.Table, tree ref types.Source, message str -> bool = {
  if t.actual == 0 || t.code != 25 && t.code != 26 then return false
  let id = t.actual
  if lex.same message "message capability has no fixed offset" then {
    parse.put out "a capability in "
    type_name out t tree id
    parse.put out " has no fixed offset"
    return true
  }
  if lex.same message "slice element holds a borrow, link, handle or object" then {
    type_name out t tree id
    parse.put out " has elements that hold "
    let flags = byte t.subject
    parse.put out (if flags & placement.SLICE != 0 then "a slice" else if flags & placement.REFERENCE != 0 then "a reference" else if flags & placement.HANDLE != 0 then "a handle" else if flags & placement.LINK != 0 then "a link" else "an owned object")
    return true
  }
  var suffix = ""
  if lex.same message "variable-size field before the last field" then suffix = " has a variable-size field before its last"
  if lex.same message "multiple growable parts" then suffix = " has two growable parts"
  if lex.same message "variable-size tuple field" then suffix = " has a tuple with a variable-size field"
  if lex.same message "element has no inline size" then suffix = " has no inline size"
  if lex.same message "reference to a slice" then suffix = " is a reference to a slice, which is passed as itself"
  if lex.same message "variable-size elements" || lex.same message "variable-size slice elements" || lex.same message "variable-size array elements" then suffix = if t.expected == u32 placement.GROW then " has growable elements" else " has sized elements"
  if lex.same message "unsupported slice holder" then suffix = if t.items[int id].kind == types.Named && t.expected >= u32 placement.SIZED then " holds a slice and a variable-size field" else " cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer"
  if suffix.len == 0 then return false
  type_name out t tree id
  parse.put out suffix
  true
}

-- The statement of a refusal that has no site: the message table, which
-- no one definition owns.
const NOWHERE u32 = 0xffffffff

-- Whether the name at a token is a variant's, not its enum's.
fn names_variant tree ref types.Source, token u32 -> bool = {
  let target = tree.refs[int token]
  if target == 0 || target >= 0x80000000 then return false
  let decl = tree.nodes[int tree.definitions[types.member tree.definitions (target - 1)].node]
  if decl.kind != parse.Type || tree.nodes[int decl.a].kind != parse.Enumeration then return false
  var variant = tree.nodes[int decl.a].a
  while variant != 0 && tree.nodes[int variant].token + 1 != target {
    variant = tree.nodes[int variant].next
  }
  variant != 0
}

fn heading out ref buffer byte, tree ref types.Source, t ref types.Table, message str = {
  parse.put out "E0"
  if t.code < 10 then push out 48
  parse.decimal out (int t.code)
  if t.statement == NOWHERE then parse.put out " ?:0 " else site out "" tree.input tree.definitions[int t.member] (int t.statement)
  parse.put out (if lex.same message "global has no zero value" then "Missing" else category t.code)
  push out 32
}

fn transfer out ref buffer byte, tree ref types.Source, t ref types.Table, message str -> bool = {
  if lex.same message "variable-size mailbox message" then {
    parse.put out "a variable-size message across cells, "
    type_name out t tree t.actual
  } else if lex.same message "capability stays in its cell" || lex.same message "handle stays in its cell" then {
    type_name out t tree t.subject
    if t.actual == t.subject then parse.put out " stays in its cell" else {
      parse.put out " holds "
      type_name out t tree t.actual
      parse.put out ", which stays in its cell"
    }
  } else if lex.same message "more than 64 globals on stacks" then {
    parse.decimal out (int t.subject)
    parse.put out " globals on stacks, the limit is 64"
  } else return false
  true
}

-- A frozen application can encounter several independent message
-- refusals. Render each while the type and statement still belong to it.
fn application_error t ref types.Table, tree ref types.Source = {
  if t.error.len == 0 || t.member == types.NO_MEMBER then return
  if let out = t.output then {
    let message = t.error[0..t.error.len]
    heading out tree t message
    if !transfer out tree t message then parse.put out message
    push out 10
    t.error = buffer 128 byte
    t.code = 0
    t.actual = 0
    t.subject = 0
    t.expected = 0
  }
}

-- A cycle of calls is told by full names, one of constants by the names
-- as written.
fn diagnostic out ref buffer byte, cycles slice u32, s ref snapshot.Snapshot, tree ref types.Source, t ref types.Table = {
  let message = t.error[0..t.error.len]
  if t.member == types.NO_MEMBER && t.code == 26 then {
    parse.put out "E026 ?:0 Stacks "
    let _ = transfer out tree t message
    return
  }
  if t.code == 0 || t.member == types.NO_MEMBER then {
    let text = types.diagnostic t tree
    parse.put out text[0..text.len]
    return
  }
  let d = s.definitions[int t.member]
  heading out tree t message
  if transfer out tree t message then return
  if t.code == 25 && lex.same message "type contains itself" then {
    if t.actual != 0 then type_name out t tree t.actual else parse.put out (parse.spelling tree.input d.token)
    parse.put out " contains itself"
    return
  }
  if borrow_diagnostic out tree t message || link_diagnostic out tree t message || movement out tree t message || application_diagnostic out t tree message || layout_diagnostic out t tree message then return
  if lex.same message "suspended borrow" then {
    let root = tree.definitions[int t.subject - 1]
    parse.put out (parse.spelling tree.input root.token)
    parse.put out " under "
    if t.expected != 0 then parse.put out (instance.local_name tree t.expected) else if t.actual == 0 then parse.put out "a reference into it held elsewhere" else {
      parse.put out "argument "
      parse.decimal out (int t.actual)
    }
    parse.put out " across a suspension point"
  } else if lex.same message "coroutine result" then {
    let root = tree.definitions[int t.subject - 1]
    parse.put out (parse.spelling tree.input root.token)
    parse.put out " -> the coroutine's result"
  } else if lex.same message "unknown type operand" || lex.same message "unbound type" || lex.same message "unbound type letter" then {
    push out 34
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out "\" is not a type"
  } else if lex.same message "borrowed coroutine argument" then {
    if t.subject == 0 then parse.put out "a temporary" else parse.put out (instance.local_name tree t.subject)
    parse.put out " -> the coroutine"
  } else if lex.same message "copy holds links" then {
    copied_place out tree t.subject t.expected
    parse.put out " is a copy of "
    type_name out t tree t.actual
    parse.put out ", which holds links"
  } else if lex.same message "discarded values after a comma" then comma out tree t.subject else if lex.same message "tuple element has no value" then {
    parse.put out "value "
    parse.decimal out (int t.expected)
    parse.put out " of "
    parse.decimal out (int t.actual)
    parse.put out " has no value"
    if tree.nodes[int t.subject].kind == parse.Call then parse.put out ": a call's arguments are separated by spaces"
  } else if lex.same message "unsupported constant field" then {
    parse.put out "a constant of "
    type_name out t tree t.expected
    parse.put out ": field "
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is "
    type_name out t tree t.actual
    parse.put out ", which waits for a constant that needs one"
  } else if lex.same message "a constant needs a scalar, string or record type" then {
    parse.put out "a constant is a scalar, a str or a rec, not "
    type_name out t tree t.actual
  } else if lex.same message "string field requires literal" || lex.same message "unknown escape in field" || lex.same message "string field too long" || lex.same message "program field requires prog" then {
    parse.put out "field "
    parse.put out (parse.spelling tree.input (int t.subject))
    if lex.same message "string field requires literal" then parse.put out " is a string literal or a string constant" else if lex.same message "unknown escape in field" then parse.put out " holds an unknown escape" else if lex.same message "program field requires prog" then parse.put out " is a prog f" else {
      parse.put out " holds at most "
      parse.decimal out (int t.expected)
      parse.put out " bytes, got "
      parse.decimal out (int t.actual)
    }
  } else if lex.same message "integer constant overflow" && t.actual != 0 then {
    parse.put out "overflow in "
    type_name out t tree t.actual
  } else if t.code == 10 && (lex.same message "expected an integer constant" || lex.same message "a unit must follow a number") then {
    if t.subject == 0 then parse.put out "a constant is literals, constants and operators" else {
      parse.put out (parse.spelling tree.input (int t.subject))
      parse.put out " is not a constant"
    }
  } else if lex.same message "duplicate enum tag" then {
    parse.put out "duplicate enum tag "
    let tag, _ = parse.unsigned (parse.spelling tree.input (int t.subject)) 0xffffffffffffffff
    var scale = u64 1
    while scale <= tag / 10 { scale = scale * 10 }
    while scale != 0 {
      push out (byte (48 + tag / scale % 10))
      scale = scale / 10
    }
  } else if lex.same message "only u32 enum tags can persist" then {
    type_name out t tree t.actual
    parse.put out " has a "
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " tag, and a persistent root holds an enum#u32 or an ordinary enum"
  } else if lex.same message "wrong number of arguments to std.atomic.load" then parse.put out "std.atomic.load takes a type, the bytes and an offset" else if lex.same message "deprecated field" then {
    if t.actual != 0 then {
      parse.put out (parse.spelling tree.input (int t.actual))
      parse.put out " has the deprecated field "
      parse.put out (parse.spelling tree.input (int t.subject))
      parse.put out ": construct it by name"
    } else {
      let owner = s.definitions[types.member tree.definitions t.subject]
      parse.put out (types.spelling tree tree.nodes[int owner.node])
      push out 46
      parse.put out (parse.spelling tree.input (int t.subject))
      parse.put out " is read and never written"
    }
  } else if lex.same message "missing field without a zero value" then {
    type_name out t tree t.expected
    parse.put out " needs field "
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out ": "
    type_name out t tree t.actual
    parse.put out " has no zero value"
  } else if lex.same message "persistent root exceeds its entry" then {
    type_name out t tree t.actual
    parse.put out " is "
    parse.decimal out (int t.subject)
    parse.put out " bytes, more than an entry holds beside its schema, "
    parse.decimal out (int t.expected)
  } else if lex.same message "layout exceeds 4294967295 bytes" then {
    type_name out t tree t.actual
    parse.put out " has a layout larger than 4294967295 bytes"
  } else if lex.same message "message holds a reference" || lex.same message "persistent root holds a reference or handle" then {
    type_name out t tree t.subject
    if t.actual == t.subject then parse.put out (if instance.contains t tree t.actual instance.Handles then " is a handle" else " is a reference") else {
      parse.put out " holds "
      type_name out t tree t.actual
    }
  } else if lex.same message "bytes cannot carry a handle" then {
    type_name out t tree t.actual
    parse.put out " holds a handle, which bytes cannot carry"
  } else if lex.same message "a cell's first message is fixed-size" then {
    parse.put out "argument 1 of spawn cell is variable-size, "
    type_name out t tree t.actual
    parse.put out "; a cell's first message is fixed-size"
  } else if lex.same message "commit takes persistent roots by name" then parse.put out "commit takes persistent roots, each by its name" else if lex.same message "commit takes at least one persistent root" then parse.put out "commit takes the roots it writes, got none" else if lex.same message "unmatched handle" then {
    parse.put out "_ stands for "
    if t.subject == 0 then parse.put out "Some" else parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out ", whose handle no arm takes: give it an arm"
  } else if lex.same message "move from a part" then {
    place out tree t.subject
    parse.put out " is part of "
    var base = t.subject
    while tree.nodes[int base].kind == parse.Field || tree.nodes[int base].kind == parse.Index || tree.nodes[int base].kind == parse.Prefix {
      base = tree.nodes[int base].a
    }
    if tree.nodes[int base].kind == parse.Name then parse.put out (types.spelling tree tree.nodes[int base]) else parse.put out "a value"
    if t.expected != 0 then parse.put out ", which is no var"
  } else if t.code == 17 then {
    let short = tree.nodes[int d.node].kind == parse.Constant
    for member in cycles[int t.subject..int t.actual] {
      let def = s.definitions[int member]
      parse.put out (if short then parse.spelling tree.input def.token else tree.input.source[def.name..def.end])
      parse.put out " -> "
    }
    parse.put out (if short then parse.spelling tree.input d.token else tree.input.source[d.name..d.end])
  } else if lex.same message "parameterized block outside call" then parse.put out "a block with parameters is a function value, which is only an argument" else if lex.same message "a function is not a value" && t.subject != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " is a function, not a value"
  } else if lex.same message "wrong builtin signature" then {
    let name = tree.input.source[d.name..d.end]
    if t.expected == 0 then parse.put out "cannot resolve the signature of "
    parse.put out "the builtin "
    parse.put out name
    if t.expected != 0 then {
      parse.put out " is "
      type_name out t tree t.expected
      parse.put out ", declared "
      type_name out t tree t.actual
    }
  } else if t.code == 9 && (t.expected != 0 || t.subject != 0 && (lex.same message "wrong number of arguments" || lex.same message "wrong number of fields")) then {
    if lex.same message "wrong number of bindings" then {
      parse.decimal out (int t.expected)
      parse.put out (if t.expected == 1 then " value for " else " values for ")
      parse.decimal out (int t.actual)
      parse.put out (if t.actual == 1 then " name" else " names")
      return
    }
    let block = lex.same message "wrong number of block parameters"
    let fields = lex.same message "wrong number of fields"
    if block then parse.put out "the block takes " else if lex.same message "more than 32 print arguments" then parse.put out "print takes at most " else {
      parse.put out (parse.spelling tree.input (int t.subject))
      parse.put out " takes "
    }
    parse.decimal out (int t.expected)
    parse.put out (if fields then " field" else if block then " name" else " argument")
    if t.expected != 1 || !block then push out 115
    parse.put out ", got "
    parse.decimal out (int t.actual)
  } else if t.code == 12 then {
    type_name out t tree t.actual
    parse.put out " missing "
    if lex.same message "incomplete option match" then parse.put out (if t.subject == 1 then "None" else "Some") else if lex.same message "incomplete enum match" then parse.put out (parse.spelling tree.input (int t.subject)) else push out 95
  } else if t.code == 10 && t.actual != 0 && (lex.same message "integer literal out of range" || lex.same message "expected a signed integer" || lex.same message "decimal needs a floating point type") then {
    if t.expected != 0 then push out 45
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out (if lex.same message "decimal needs a floating point type" then " is not " else " does not fit ")
    type_name out t tree t.actual
  } else if lex.same message "None needs an optional context" then parse.put out "None fits no context" else if lex.same message "expected a boolean condition" || lex.same message "try needs a boolean or option" || lex.same message "copy needs a reference, view or slice" || lex.same message "expected an array, buffer, view or slice" then {
    parse.put out (if lex.same message "expected a boolean condition" then "expected bool or opt, got " else if lex.same message "try needs a boolean or option" then "try takes a bool or opt, got " else if lex.same message "copy needs a reference, view or slice" then "copy takes a reference, got " else "cannot index ")
    type_name out t tree t.actual
  } else value_diagnostic out s tree t message
}

fn value_diagnostic out ref buffer byte, s ref snapshot.Snapshot, tree ref types.Source, t ref types.Table, message str = {
  let d = s.definitions[int t.member]
  if lex.same message "expected unsigned operands" || lex.same message "expected numeric operands" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " on "
    type_name out t tree t.actual
    if lex.same message "expected unsigned operands" then parse.put out ": the bit operators take byte, u16, u32 and u64"
  } else if lex.same message "shift exceeds integer width" then {
    parse.put out "shift by "
    parse.decimal out (int t.subject)
    parse.put out ", the width of "
    type_name out t tree t.actual
    parse.put out " or more"
  } else if lex.same message "binding has no value" && t.subject != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " has no value"
  } else if lex.same message "name already bound" && t.subject != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " is already bound"
  } else if lex.same message "cannot print this type" then {
    parse.put out "cannot print "
    type_name out t tree t.actual
  } else if lex.same message "unresolved function" || lex.same message "unresolved name" || lex.same message "expected a local" then {
    let word = parse.spelling tree.input (int t.subject)
    parse.put out word
    parse.put out (if lex.same word "it" then " (final)" else " (pending)")
  } else if lex.same message "expected one handle argument" || lex.same message "conversion takes one argument" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " takes 1 argument, got "
    parse.decimal out (int t.actual)
  } else if lex.same message "buffer is not writable" then parse.put out "not writable" else if lex.same message "expected a buffer" then {
    parse.put out (if t.subject == 1 then "trim" else "push")
    parse.put out " needs a buffer, got "
    type_name out t tree t.actual
  } else if lex.same message "expected a range, collection or receive channel" then {
    parse.put out "for over "
    type_name out t tree t.actual
  } else if lex.same message "if let needs an option" then {
    parse.put out "if let needs an opt, got "
    type_name out t tree t.actual
  } else if lex.same message "expected a value argument" then {
    parse.put out "expected "
    type_name out t tree t.actual
    parse.put out ", got a block"
  } else if lex.same message "expected a variant" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is an enum: construct one of its variants"
  } else if lex.same message "duplicate field" then {
    parse.put out "field "
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is given twice"
  } else if (lex.same message "expected a record" || lex.same message "unknown field") && t.actual != 0 then {
    parse.put out "no field "
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " in "
    let item = instance.outer t t.actual
    type_name out t tree (if item.kind == types.Ref then item.a else t.actual)
  } else if t.code == 8 && t.expected != 0 then {
    parse.put out "expected "
    type_name out t tree t.expected
    parse.put out ", got "
    type_name out t tree t.actual
  } else if t.code == 38 || lex.same message "immutable binding" && t.actual == 2 then {
    parse.put out (instance.local_name tree t.subject)
    if t.code == 14 then parse.put out " is a let reference"
  } else if lex.same message "discarded result" || lex.same message "discarded temporary handle" then type_name out t tree t.actual else if lex.same message "channel capacity needs a literal or constant" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is not a count from 1 to 65535: a literal or a constant"
  } else if lex.same message "wrong select operand" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " on "
    type_name out t tree t.actual
  } else if lex.same message "expected an integer, option or enum match" then {
    parse.put out "match on "
    type_name out t tree t.actual
  } else if lex.same message "atomic load takes an integer type" then {
    parse.put out "std.atomic.load takes an integer type, got "
    type_name out t tree t.actual
  } else if lex.same message "atomic operation takes an integer" then {
    let target = s.definitions[int t.subject]
    parse.put out tree.input.source[target.name..target.end]
    parse.put out " takes an integer, got "
    type_name out t tree t.actual
  } else if lex.same message "load takes a number type" || lex.same message "packed needs an enum" then {
    parse.put out message
    parse.put out ", got "
    type_name out t tree t.actual
  } else if lex.same message "expected a number or matching enum tag" then {
    type_name out t tree t.subject
    parse.put out " takes a number, got "
    type_name out t tree t.actual
  } else if lex.same message "expected a Memory or sending handle gift" then {
    parse.put out "sendraw's gift is a Memory capability or a channel's sending handle, got "
    type_name out t tree t.actual
  } else if lex.same message "store needs a fixed-size value" then {
    parse.put out "store takes a fixed-size value, got "
    type_name out t tree t.actual
  } else if lex.same message "duplicate persistent key" then {
    let first = s.definitions[int t.subject]
    let ns = s.spaces[s.definitions[s.root].ns]
    let _, key = placement.key tree tree.input.source[ns.start..ns.end] t.member
    parse.put out tree.input.source[first.name..first.end]
    parse.put out " and "
    parse.put out tree.input.source[d.name..d.end]
    parse.put out " are both kept as "
    parse.put out key
  } else if lex.same message "handle already moved or dropped" && t.actual != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out (if t.actual >= 0x80000000 then " dropped at " else " moved at ")
    parse.put out (parse.spelling tree.input (int tree.nodes[int d.node].token))
    push out 58
    parse.decimal out (int (t.actual & 0x7fffffff))
  } else if lex.same message "expected a string constant" then {
    parse.put out (if tree.nodes[int tree.nodes[int d.node].b].kind == parse.Blob then "a blob is a str, not " else "expected ")
    type_name out t tree t.actual
    if tree.nodes[int tree.nodes[int d.node].b].kind != parse.Blob then parse.put out ", got str"
  } else if lex.same message "expected a constructor" then parse.put out "a construction names its type here: only a function's argument at a parameter of a named type leaves it out" else if lex.same message "expected a block argument" then {
    parse.put out "expected a block for "
    type_name out t tree t.actual
  } else if lex.same message "cannot copy an owned object" then parse.put out "an owned object field cannot be copied, use moveobj" else if lex.same message "expected an assignment target" then parse.put out "not a place" else if lex.same message "lend needs a Memory or Display binding" then parse.put out "lend takes a binding that owns cap Memory or cap Display" else if lex.same message "drop needs a local owner" then parse.put out "drop takes a binding that holds the handle" else if lex.same message "drop needs a handle" then {
    parse.put out "drop takes a handle, got "
    type_name out t tree t.actual
  } else if lex.same message "clone needs a channel or Memory" then {
    parse.put out "clone takes a wchan, an rchan or a Memory capability, got "
    type_name out t tree t.actual
    if t.items[int t.actual].kind == types.Task then parse.put out "; a task has one awaiter"
  } else if lex.same message "variable-size tuple elements" then {
    type_name out t tree t.actual
    parse.put out " has elements with variable-size tuple fields"
  } else if lex.same message "more than 32 variable-size roots" then {
    type_name out t tree t.actual
    parse.put out " is not fixed-size, and a program keeps at most 32 such roots"
  } else if lex.same message "spawn cell starts a function with no result" then {
    parse.put out message
    parse.put out ", got "
    type_name out t tree t.actual
  } else if lex.same message "invalid cell name" then {
    parse.put out "a spawn's name is 1 to 63 letters, digits, - and _, got "
    parse.put out (parse.spelling tree.input (int t.subject))
  } else if lex.same message "global has no zero value" || lex.same message "array element has no zero value" || lex.same message "persistent root has no zero value" then {
    type_name out t tree t.actual
    parse.put out " has no zero value"
  } else if lex.same message "not the enclosing function" then {
    parse.put out (parse.spelling tree.input (int t.subject))
    parse.put out " is not the enclosing function"
  } else if lex.same message "global initializer suspends" then {
    parse.put out "a global's initializer "
    if t.subject != 0 then {
      let fnc = tree.definitions[int t.subject - 1]
      parse.put out "calls "
      parse.put out tree.input.source[fnc.name..fnc.end]
      parse.put out ", which "
    }
    parse.put out "suspends"
  } else if lex.same message "element is read-only" && t.subject == 0 || lex.same message "cannot write through a slice" then parse.put out "an element of a slice, which is read-only" else if lex.same message "map requires plain elements" then {
    parse.put out "map requires plain elements, got "
    type_name out t tree t.actual
  } else if (lex.same message "immutable binding" || lex.same message "element is read-only") && t.subject != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out (if t.actual != 0 then " is a parameter" else " is a let")
  } else if lex.same message "static data changes root" || lex.same message "no reference changes root" then {
    parse.put out (if lex.same message "static data changes root" then "static data -> " else "nothing -> ")
    parse.put out (instance.local_name tree t.expected)
  } else if lex.same message "stored borrow of a shrinkable global" || lex.same message "reference changes root" then {
    let def = if lex.same message "reference changes root" then t.actual else t.subject
    if def != 0 then {
      let root = s.definitions[int def - 1]
      parse.put out (parse.spelling tree.input root.token)
    } else if t.subject != 0 then parse.put out (instance.local_name tree t.subject) else parse.put out "a temporary"
    parse.put out " -> "
    if lex.same message "stored borrow of a shrinkable global" && t.actual != 0 then {
      if t.expected == 0 then {
        place out tree t.actual
        return
      }
      type_name out t tree t.actual
      push out 46
    }
    if t.expected != 0 then parse.put out (instance.local_name tree t.expected) else parse.put out "the block's result"
  } else if lex.same message "reference outlives its storage" || lex.same message "reference outlives its block" then {
    if t.subject == 0 then parse.put out "a temporary" else parse.put out (instance.local_name tree t.subject)
    if t.expected != 0 then {
      parse.put out " -> "
      parse.put out (instance.local_name tree t.expected)
      return
    }
    parse.put out (if lex.same message "reference outlives its storage" then " -> the result" else if t.actual == 3 then " -> the case's value" else if t.actual == 2 then " -> the arm's value" else if t.actual == 1 then " -> the block's value" else " -> the branch's value")
  } else if (lex.same message "shrink under argument" || lex.same message "shrink under held reference" || lex.same message "shrink under live reference") && t.subject != 0 then {
    parse.put out (instance.local_name tree t.subject)
    parse.put out " under "
    if lex.same message "shrink under argument" then {
      parse.put out "argument "
      parse.decimal out (int t.actual)
    } else if t.actual == 0 then parse.put out "a reference into it held elsewhere" else parse.put out (instance.local_name tree t.actual)
    if t.expected != 0 then {
      let callee = tree.nodes[int tree.definitions[int t.expected - 1].node].token
      parse.put out ", by "
      parse.put out (parse.spelling tree.input (int callee))
    }
  } else if lex.same message "invalid bedrock digest" then parse.put out "bedrock needs a nonzero constant SHA-256 in lowercase hex" else if lex.same message "unknown capability kind" then parse.put out "cap takes a capability kind, prog T or prog0" else if lex.same message "return from outside a block" then parse.put out "not inside a block" else parse.put out message
}

fn block_site out ref buffer byte, tree ref types.Source, blocks slice u32, index int = {
  let token = tree.nodes[int blocks[index]].token
  let d = tree.definitions[types.member tree.definitions token]
  parse.put out tree.input.source[d.name..d.end]
  push out 58
  let number = statement tree.input d (int token)
  parse.decimal out number
  var ordinal = 1
  for prior in blocks[0..index] {
    if prior == blocks[index] then break
    if prior == 0 then continue
    let earlier = tree.nodes[int prior].token
    if types.member tree.definitions earlier == types.member tree.definitions token && statement tree.input d (int earlier) == number then ordinal = ordinal + 1
  }
  if ordinal > 1 then {
    push out 46
    parse.decimal out ordinal
  }
}

fn function_name out ref buffer byte, tree ref types.Source, t ref types.Table, f instance.Function, blocks slice u32, d snapshot.Definition = {
  parse.put out "fn "
  parse.put out tree.input.source[d.name..d.end]
  if f.arity != 0 then {
    let _ = types.declared t tree tree.nodes[int d.node]
    for i in 0..f.arity {
      push out 32
      parse.put out (parse.spelling tree.input (int t.variables[i]))
      push out 61
      type_name out t tree f.bindings[i]
    }
  }
  for block in f.blocks {
    if block == 0 then break
    parse.put out " {"
    block_site out tree blocks (int block - 1)
    push out 125
  }
}

type Frame = rec
  function u32,
  first u32,
  last u32,
  suspends bool,
  root bool,
  reached bool,
  need int

type Slot = rec owner u32, item u32, next u32

fn stack_items t ref types.Table, f instance.Function, frames view Frame, slots view Slot = {
  if f.first_use == 0 then return
  var owner = f.vertex
  for i in int f.first_use - 1..t.uses.len {
    let item = t.uses[i]
    if item.kind == instance.EnterBlock || item.kind == instance.LeaveBlock then {
      owner = item.token
      if item.kind == instance.EnterBlock then frames[int owner - 1].need = int item.stacks
    } else if (item.kind == instance.BindingStack || item.kind == instance.CopyStack) && item.stacks != 0 then {
      slots[int item.ordinal] = Slot { owner, u32 (i + 1), 0 }
    }
    if item.last then break
  }
}

fn allocation out ref buffer byte, tree ref types.Source, t ref types.Table, frame Frame, slots slice Slot, signature u32, names u32 = {
  if frame.need == 0 then {
    parse.put out " none"
    return
  }
  push out 32
  parse.decimal out frame.need
  var param = t.items[int t.items[int signature].plain].a
  var name = names
  var slot = 0
  while param != 0 && name != 0 {
    let arg = t.items[int param]
    if int arg.a < t.layouts.len && t.layouts[int arg.a].shape != placement.FIXED && !instance.borrows t arg.a then {
      push out 32
      parse.put out (parse.spelling tree.input (int tree.nodes[int name].token))
      push out 61
      parse.decimal out slot
      slot = slot + 1
    }
    name = tree.nodes[int name].next
    param = arg.b
  }
  var index = frame.first
  while index != 0 {
    let entry = slots[int index - 1]
    let item = t.uses[int entry.item - 1]
    for j in 0..frame.need {
      if item.stacks & u64 1 << u64 j == 0 then continue
      push out 32
      parse.put out (if item.token == 0 then "tmp" else parse.spelling tree.input (int item.token))
      push out 61
      parse.decimal out j
    }
    index = entry.next
  }
}

-- Function instances and their blocks share vertex numbering.
-- What only another program reaches (prog f) is left out, blocks too.
fn report out ref buffer byte, s ref snapshot.Snapshot, tree ref types.Source, t ref types.Table, q ref instance.Queue, edges slice instance.Call, order slice u16 = {
  var frames = buffer Frame
  var blocks = buffer u32
  for _ in 0..q.count {
    push frames Frame { }
    push blocks 0
  }
  for id in order { frames[int id].reached = true }
  for e in edges {
    if e.destination == 0 then continue
    let i = int e.destination - 1
    if e.caller == 0 && e.target == 0 then {
      blocks[i] = e.node
      frames[i].suspends = e.before != 0
    } else if tree.nodes[int e.node].kind == parse.Prefix && (e.caller == 0 || frames[int e.caller - 1].reached) then frames[i].root = true
  }
  var slots = buffer Slot
  for _ in t.uses { push slots Slot { } }
  for i in 0..q.functions.len {
    let f = q.functions[i]
    if !f.live then continue
    let index = int f.vertex - 1
    frames[index].function = u32 (i + 1)
    frames[index].suspends = f.suspends
    frames[index].need = f.stacks
    stack_items t f frames[0..frames.len] slots[0..slots.len]
  }
  for i in 0..slots.len {
    if slots[i].owner == 0 then continue
    let frame = ref frames[int slots[i].owner - 1]
    if frame.first == 0 then frame.first = u32 (i + 1) else slots[int frame.last - 1].next = u32 (i + 1)
    frame.last = u32 (i + 1)
  }
  for member in tree.program {
    let d = s.definitions[int member]
    if tree.nodes[int d.node].kind != parse.Global || t.values[int member].placement == 0 then continue
    parse.put out "global "
    parse.put out tree.input.source[d.name..d.end]
    push out 32
    parse.decimal out (int t.values[int member].placement - 1)
    push out 10
  }
  for pass in 0..2 {
    for id in order {
      let i = int id
      let frame = frames[i]
      if blocks[i] == 0 && frame.function == 0 then continue
      if pass == 1 then {
        if !frame.suspends && !frame.root then continue
        parse.put out (if frame.suspends then "suspends " else "coro ")
      }
      if blocks[i] != 0 then {
        parse.put out "block "
        block_site out tree blocks[0..blocks.len] i
        if pass == 0 then allocation out tree t frame slots[0..slots.len] 0 0
      } else {
        let f = q.functions[int frame.function - 1]
        let d = s.definitions[int f.member]
        if d.ns == 1 && (!s.standalone || d.text != 0) then continue
        function_name out tree t f blocks[0..blocks.len] d
        if pass == 0 then allocation out tree t frame slots[0..slots.len] f.signature (if instance.copies_parameters q f then tree.nodes[int d.node].a else 0)
      }
      push out 10
    }
  }
}

-- The token past an argument: a group, a name or a literal, and what is
-- read from it.
fn past_argument input ref parse.Input, first int -> int = {
  var i = first
  while input.tokens[i].kind == lex.Full || !parse.starts input.tokens[i].kind && input.tokens[i].kind != lex.Lbrace && parse.starts_expression input i parse.Normal {
    i = parse.after input i
  }
  loop {
    var depth = 0
    loop {
      match input.tokens[i].kind {
        lex.Lparen | lex.Lbrace | lex.Lbracket => depth = depth + 1
        lex.Rparen | lex.Rbrace | lex.Rbracket => depth = depth - 1
        lex.End => return i
        _ => { }
      }
      i = parse.after input i
      if depth <= 0 then break
    }
    if input.tokens[i].kind == lex.Dot then i = parse.after input i else if input.tokens[i].kind != lex.Lbracket then return i
  }
}

fn arity p ref parse.Parser, first u32 -> int = {
  var n = 0
  var id = first
  while id != 0 {
    n = n + 1
    id = p.nodes[int id].next
  }
  n
}

-- The checker reads no argument of a call with too few or too many, nor
-- one that stands where a block belongs. Their names stay unreported.
fn unread names ref Names, p ref parse.Parser, input ref parse.Input, call parse.Node, first_param u32, caller int = {
  let params = arity p first_param
  let args = arity p call.b
  var at_token = past_name input (int p.nodes[int call.a].token)
  var param = first_param
  var id = call.b
  while id != 0 {
    let next = past_argument input at_token
    let blocks = param != 0 && p.nodes[int p.nodes[int param].a].kind == parse.FunctionType
    if params != args || blocks && p.nodes[int id].kind != parse.Block then {
      for j in 0..names.issues.len {
        let issue = names.issues[j]
        if issue.member == caller && issue.token >= at_token && issue.token < next && !issue.dependent && !issue.required && !issue.dotted then names.issues[j].end = issue.start
      }
    }
    at_token = next
    id = p.nodes[int id].next
    if param != 0 then param = p.nodes[int param].next
  }
}

-- Names in the count arguments from token first are not read where the
-- checker refuses what is at token cause. Only that refusal drops them, and
-- never a dotted or full name or the path of a use, which are looked up
-- before. The outermost refusal comes last and is the one that counts.
fn unread_arguments names ref Names, input ref parse.Input, first int, count int, cause u32 = {
  var end = first
  for _ in 0..count { end = past_argument input end }
  for j in 0..names.issues.len {
    let issue = names.issues[j]
    if issue.token < first || issue.token >= end || issue.dependent || issue.required || issue.dotted then continue
    names.issues[j].cause = cause
  }
}

-- The token past a dotted name.
fn past_name input ref parse.Input, token int -> int = {
  var i = parse.after input token
  while input.tokens[i].kind == lex.Dot { i = parse.after input (parse.after input i) }
  i
}

-- A count is a literal or a constant, and the type that has it says so.
-- The first operand of a typed builtin is a type, also behind type words.
-- The walk saw both as values. The head of a call that is a field, and what
-- a spawn starts when it is no function, are refused for what they are, and
-- nothing after them is read. A full name is a name in every place.
fn type_words names ref Names, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, first int, end int = {
  for i in first..end {
    let n = p.nodes[i]
    var id = n.a
    var refused = n.kind == parse.Fixed
    var args = if refused then 1 else 0
    if n.kind == parse.Prefix && (n.flags == 1 || n.flags == 2) then {
      refused = true
      if p.nodes[int id].kind == parse.Call then {
        args = arity p p.nodes[int id].b
        id = p.nodes[int id].a
      }
      let owner = resolve.declaration b s p input p.nodes[int id]
      if owner != 0 && p.nodes[int s.definitions[int owner - 1].node].kind == parse.Function then continue
    } else if n.kind == parse.Call && p.nodes[int n.a].kind == parse.Field && resolve.declaration b s p input p.nodes[int n.a] == 0 then {
      refused = true
      args = arity p n.b
    }
    if refused then { while p.nodes[int id].kind == parse.Field { id = p.nodes[int id].a } }
    if !refused then {
      if n.kind != parse.Call || n.b == 0 then continue
      let head = p.nodes[int n.a]
      if head.kind != parse.Name || head.a != 0 then continue
      let name = parse.spelling input (int head.token)
      if !lex.same name "buffer" && !resolve.typed name p.nodes[int n.b].next then continue
      id = n.b
      while id != 0 && p.nodes[int id].kind == parse.Name && parse.constructor (parse.spelling input (int p.nodes[int id].token)) {
        id = p.nodes[int id].next
      }
    }
    if id == 0 then continue
    let operand = p.nodes[int id]
    if operand.kind != parse.Name || operand.a != 0 then continue
    let full = operand.token != 0 && input.tokens[int operand.token - 1].kind == lex.Full
    let word = parse.spelling input (int operand.token)
    if !refused && (full || !lex.upper word[0]) then continue
    if refused then {
      let start = if n.kind == parse.Call then parse.after input (int p.nodes[int n.a].token) else past_name input (int operand.token)
      unread_arguments names input (int operand.token) 1 operand.token
      unread_arguments names input start args operand.token
      continue
    }
    for j in 0..names.issues.len {
      let issue = names.issues[j]
      if issue.token != int operand.token || issue.start == issue.end then continue
      let start = names.messages.len
      unknown_type names s input issue.member issue.token word
      names.issues[j].start = start
      names.issues[j].end = names.messages.len
    }
  }
}

-- In argument position an empty block or one assignment can denote
-- a record. Resolve the nominal type in the callee's namespace. A use
-- of the field name as the left side was provisional during the walk.
-- A value parameter rejects a block before resolving its body.
-- Don't infer a construction or recheck a call from a signature
-- which could not be resolved. Its declaration owns the error.
-- A type can name another. A cycle of names ends at the count.
fn constructors names ref Names, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, scope ref resolve.Scope, first int, end int = {
  for i in first..end {
    let call = p.nodes[i]
    if call.kind != parse.Call || call.flags != 0 then continue
    let owner = resolve.declaration b s p input p.nodes[int call.a]
    if owner == 0 then continue
    let fnc = p.nodes[int s.definitions[int owner - 1].node]
    if fnc.kind != parse.Function then continue
    for j in 0..names.issues.len {
      let issue = names.issues[j]
      if issue.member != int owner - 1 || issue.start == issue.end then continue
      if statement input s.definitions[issue.member] issue.token != 0 then continue
      let caller = types.member s.definitions[0..s.definitions.len] call.token
      push names.issues Issue { member = caller, token = int call.token, dependent = true }
      break
    }
    if names.issues.len != 0 then unread names p input call fnc.a (types.member s.definitions[0..s.definitions.len] call.token)
    var param = fnc.a
    var arg = call.b
    while param != 0 && arg != 0 {
      let id = arg
      let n = p.nodes[int arg]
      let ty = p.nodes[int p.nodes[int param].a]
      arg = n.next
      param = p.nodes[int param].next
      if ty.kind != parse.NamedType then continue
      if !(n.kind == parse.Construct && n.flags != 0 || n.kind == parse.Block && n.a == 0 && n.c == 0) then continue
      let nominal = resolve.declaration b s p input ty
      if nominal == 0 then continue
      let decl = p.nodes[int s.definitions[int nominal - 1].node]
      if decl.kind != parse.Type then continue
      var body = p.nodes[int decl.a]
      for _ in 0..s.definitions.len {
        if body.kind != parse.NamedType then break
        let next = resolve.declaration b s p input body
        if next == 0 || p.nodes[int s.definitions[int next - 1].node].kind != parse.Type then break
        body = p.nodes[int p.nodes[int s.definitions[int next - 1].node].a]
      }
      if body.kind == parse.FunctionType then continue
      if n.kind == parse.Block then {
        if n.b != 0 then {
          let stmt = p.nodes[int n.b]
          if stmt.kind != parse.Assign || stmt.next != 0 || !parse.plain_name p input stmt.a then {
            let owner_index = types.member s.definitions[0..s.definitions.len] n.token
            for j in 0..names.issues.len {
              let issue = names.issues[j]
              if issue.member == owner_index && issue.token > int n.token && statement input s.definitions[owner_index] issue.token == statement input s.definitions[owner_index] (int n.token) then names.issues[j].end = issue.start
            }
            continue
          }
          let token = p.nodes[int stmt.a].token
          p.nodes[int n.b].kind = parse.Named
          p.nodes[int n.b].token = token
          p.nodes[int n.b].a = stmt.b
          p.nodes[int n.b].b = 0
          for j in 0..names.issues.len {
            if names.issues[j].token == int token then names.issues[j].end = names.issues[j].start
          }
        }
        p.nodes[int id].a = n.b
        p.nodes[int id].b = 0
        p.nodes[int id].kind = parse.Construct
      }
      scope.refs[int n.token] = decl.token + 1
      p.nodes[int id].flags = 0
    }
  }
}

-- A callback parameter can name an alias declared after its caller.
-- Seed type owners before the walk that records dependencies.
fn type_owners names ref Names, scope ref resolve.Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input = {
  scope.collect = true
  names.preparing = true
  for node in p.nodes {
    if node.kind != parse.NamedType then continue
    scope.current = u32 (types.member s.definitions[0..s.definitions.len] node.token + 1)
    reference names scope b s p input node resolve.Visit false
  }
  names.preparing = false
}

fn resolve_names names ref Names, t ref types.Table, scope ref resolve.Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, tree ref types.Source -> str = {
  type_owners names scope b s p tree.input
  let issue = resolve.check t scope b args sites s p tree.input { n op field =>
    reference names scope b s p tree.input n op field
    true
  }
  if issue.len == 0 then {
    constructors names b s p tree.input scope 1 p.nodes.len
    if names.issues.len != 0 then type_words names b s p tree.input 1 p.nodes.len
  }
  issue
}

-- Prelude declarations are a set. Once a prelude supplies any of
-- them, every system signature must be present, including unused ones.
fn prelude_signatures out ref buffer byte, names ref Names, b ref bind.Bindings, s ref snapshot.Snapshot, tree ref types.Source, t ref types.Table, all bool = {
  var first = -1
  var clock = u32 0
  let signatures = !all || names.issues.len == 0
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let n = tree.nodes[int d.node]
    if d.ns != 1 || n.kind != parse.Function || n.c != 0 then continue
    let word = types.spelling tree n
    if !bind.declarable word then continue
    if first < 0 then {
      first = i
      if signatures then clock = instance.clock_type t tree b s
    }
    var missing_name = false
    for issue in names.issues {
      if issue.member != i then continue
      missing_name = true
      parse.put out names.messages[issue.start..issue.end]
    }
    if missing_name || !signatures then continue
    t.member = u32 i
    t.statement = 0
    let sig = types.declared t tree n
    let required = instance.system_signature t clock word
    if t.error.len != 0 then {
      diagnostic out tree.program[0..0] s tree t
      push out 10
      return
    }
    if sig != required then {
      types.mismatch t "wrong builtin signature" required sig
      diagnostic out tree.program[0..0] s tree t
      push out 10
      trim t.error
      t.code = 0
      t.expected = 0
      t.actual = 0
    }
  }
  if !signatures || first < 0 then return
  var i = 0
  while i < bind.BUILTINS.len {
    let begin = i
    while i < bind.BUILTINS.len && bind.BUILTINS[i] != 32 { i = i + 1 }
    let name = bind.BUILTINS[begin..i]
    let sym = bind.lookup b s tree.input name
    if sym.owner == 0 || tree.nodes[int tree.definitions[int sym.owner - 1].node].c != 0 then {
      site out "E032" tree.input tree.definitions[first] 0
      parse.put out "Undefined the prelude declares no "
      parse.put out name
      push out 10
    }
    i = i + 1
  }
}

type Mode = enum#byte Declarations#0 | Program#1 | Definition#2 | Named#3 | Text#4 | Whole#5

fn duplicate_parameters out ref buffer byte, tree ref types.Source, d snapshot.Definition, first u32, kind str = {
  var id = first
  while id != 0 {
    let n = tree.nodes[int id]
    let name = types.spelling tree n
    var prior = first
    while prior != id {
      if lex.same name (types.spelling tree tree.nodes[int prior]) then {
        site out "E006" tree.input d 0
        parse.put out "Duplicate "
        parse.put out kind
        parse.put out name
        parse.put out " is defined twice\n"
        break
      }
      prior = tree.nodes[int prior].next
    }
    id = n.next
  }
}

fn layout_issue tree ref types.Source, item types.Issue -> bool = {
  if item.statement != 0 || item.member == types.NO_MEMBER || item.code < 24 || item.code > 26 then return false
  let kind = tree.nodes[int tree.definitions[int item.member].node].kind
  kind == parse.Type || kind == parse.Persist || kind == parse.Global
}

-- Unused locals are diagnosed when their block closes. An arm
-- closes inside its statement, the function block after the last.
fn outer_binding tree ref types.Source, issue types.Issue -> bool = {
  let decl = tree.nodes[int tree.definitions[int issue.member].node]
  if decl.kind != parse.Function || tree.nodes[int decl.c].kind != parse.Block then return false
  var id = tree.nodes[int decl.c].b
  while id != 0 {
    let n = tree.nodes[int id]
    if n.kind == parse.Let && tree.nodes[int n.a].token == issue.subject then return true
    id = n.next
  }
  false
}

-- References are checked in each function after those it calls, and in
-- the globals after every function.
fn rank q ref instance.Queue, item types.Issue -> u32 = if item.function != 0 then q.functions[int item.function - 1].rank else 0x100000 + item.member

-- When a tree's check comes to a report: the definition whose turn it is,
-- the function checked in that turn, and the statement.
type Turn = rec definition u32, function u32, statement u32

fn sooner a Turn, b Turn -> bool = {
  if a.definition != b.definition then return a.definition < b.definition
  if a.function != b.function then return a.function < b.function
  a.statement < b.statement
}

-- The turn of a body, or of its definition where no function was checked.
fn body_turn q ref instance.Queue, member u32, function u32, statement u32 -> Turn = {
  var i = int function
  while i == 0 || function == 0 && i <= q.functions.len && q.functions[i - 1].member != member {
    i = i + 1
  }
  if i > q.functions.len then return Turn { member, 0, 0 }
  Turn { q.functions[i - 1].rank, u32 i, 2 * statement + 1 }
}

-- C checks a body in the turn of the first that calls it. A signature, a
-- type or a constant is checked where it is first named.
fn turn q ref instance.Queue, tree ref types.Source, item types.Issue -> Turn = {
  if item.member == types.NO_MEMBER then return Turn { item.member, 0, 0 }
  let d = tree.definitions[int item.member]
  let decl = tree.nodes[int d.node]
  if item.function != 0 || decl.kind == parse.Function && item.statement != 0 then return body_turn q item.member item.function item.statement
  var first = Turn { item.member, 0, 0 }
  for i in 0..tree.input.tokens.len {
    if tree.refs[i] != u32 d.token + 1 then continue
    let member = types.member tree.definitions (u32 i)
    if member == int item.member then continue
    let user = tree.definitions[member]
    let number = statement tree.input user i
    var named = Turn { u32 member, 0, 0 }
    if tree.nodes[int user.node].kind == parse.Function && number != 0 then {
      named = body_turn q (u32 member) 0 (u32 number)
      if named.function == 0 then continue
      named.statement = named.statement - 1
    }
    if sooner named first then first = named
  }
  first
}

-- Limits from expanding concrete instances follow declaration checks.
-- The cycles of calls are looked for last of all.
fn issue_after tree ref types.Source, q ref instance.Queue, prior types.Issue, item types.Issue, before Turn, now Turn -> bool = {
  let cycle = lex.same item.message[0..item.message.len] "recursive call"
  if lex.same prior.message[0..prior.message.len] "recursive call" != cycle then return !cycle
  if prior.code == 4 || item.code == 4 then return prior.code == 4 && item.code != 4
  if layout_issue tree prior != layout_issue tree item then {
    if prior.code == 8 || item.code == 8 then return prior.member > item.member
    return layout_issue tree item
  }
  if q.declarations && (before.definition != now.definition || before.function != now.function || prior.member != item.member) then return sooner now before
  if q.declarations && prior.function != 0 && item.function != 0 then return false
  let placed = types.stage prior == 3 && types.stage item == 3
  let a = if placed then rank q prior else prior.member
  let b = if placed then rank q item else item.member
  if a == b && prior.code == 38 && item.code != 38 && outer_binding tree prior then return true
  if a == b && prior.code != 38 && item.code == 38 && outer_binding tree item then return false
  if a == b then return prior.statement > item.statement
  a > b
}

-- Whether a report about a reference follows from an earlier one of its
-- statement. A clash of roots says nothing of the reports after it. Two
-- values that outlive a block or copy links are two reports.
fn repeats prior types.Issue, item types.Issue -> bool = {
  if prior.function != item.function || prior.member != item.member || prior.statement != item.statement || prior.code != item.code then return false
  let before = prior.message[0..prior.message.len]
  let message = item.message[0..item.message.len]
  let same = lex.same before message
  if item.code == 23 then return same && prior.subject == item.subject && prior.expected == item.expected
  if !same && lex.same before "a shrinkable global needs a single root" then return false
  let outlives = "reference outlives its block"
  if same && lex.same message outlives && item.subject != 0 && prior.subject != item.subject then return false
  prior.expected == item.expected || item.expected == 0 || prior.actual != 0 && lex.same before outlives
}

-- A written type that is refused, where the subject is its token, belongs to
-- the declaration it is written in, whatever asked for that type.
fn written_type message str -> bool = lex.same message "unbound type" || lex.same message "unbound type letter" || lex.same message "wrong number of type arguments" || lex.same message "unknown capability kind" || lex.same message "packed needs an enum"

fn place_type tree ref types.Source, item ref types.Issue = {
  if item.subject == 0 || !written_type item.message[0..item.message.len] then return
  let member = types.member tree.definitions item.subject
  let decl = tree.nodes[int tree.definitions[member].node]
  if decl.kind == parse.Function && !lex.same item.message[0..item.message.len] "unbound type" then return
  var i = int decl.token
  while decl.kind != parse.Type && i < int item.subject {
    if tree.input.tokens[i].kind == lex.Equal then return
    i = i + 1
  }
  item.member = u32 member
  item.statement = 0
  item.function = 0
}

-- Make item the report that diagnostic writes.
fn say t ref types.Table, item types.Issue = {
  t.code = item.code
  t.member = item.member
  t.statement = item.statement
  t.subject = item.subject
  t.expected = item.expected
  t.actual = item.actual
  t.variables = item.variables
  t.error = item.message
}

-- A local is declared, but what it is bound to was refused.
fn follows tree ref types.Source, item types.Issue -> bool = item.code == 7 && item.subject != 0 && tree.refs[int item.subject] > 0x80000000 && lex.same item.message[0..item.message.len] "expected a local"

-- Whether a report of the name at this token stands.
fn named_issue names ref Names, token u32 -> bool = {
  for issue in names.issues {
    if issue.token == int token && issue.start != issue.end && issue.cause == 0 then return true
  }
  false
}

-- Whether the refusal that a report of a name waits on was made.
fn caused diagnostics slice types.Issue, item types.Issue -> bool = {
  if item.code != 0 || item.expected == 0 then return false
  for other in diagnostics {
    if other.code == 0 || other.subject != item.expected then continue
    let message = other.message[0..other.message.len]
    if other.code == 10 || lex.same message "the head of a call is a name" || message.len > 6 && lex.same message[0..6] "spawn " then return true
  }
  false
}

const REFUSED byte = 1
const TAINTED byte = 2

-- Mark each refused constant, and each definition that names one. A report
-- that a value there is no constant follows from that.
fn follow_constants diagnostics slice types.Issue, tree ref types.Source, marks ref buffer byte = {
  var any = false
  for item in diagnostics { if item.code == 10 || item.code == 8 then any = true }
  if !any then return
  for _ in tree.definitions { push marks 0 }
  for item in diagnostics {
    if item.member == types.NO_MEMBER then continue
    if tree.nodes[int tree.definitions[int item.member].node].kind == parse.Constant then marks[int item.member] = REFUSED
  }
  for i in 0..tree.input.tokens.len {
    let target = tree.refs[i]
    if target == 0 || target >= 0x80000000 then continue
    let named = types.member tree.definitions (target - 1)
    if marks[named] & REFUSED == 0 then continue
    let user = types.member tree.definitions (u32 i)
    if user != named then marks[user] = marks[user] | TAINTED
  }
}

-- Whether the report repeats another: on a body whose signature was refused,
-- on a use of what is defined twice, or on a use of a refused constant.
fn echoes diagnostics slice types.Issue, tree ref types.Source, marks slice byte, item types.Issue -> bool = {
  if item.member == types.NO_MEMBER then return false
  let message = item.message[0..item.message.len]
  let parameter = lex.same message "duplicate parameter"
  if item.code != 0 && (parameter || lex.same message "duplicate field name") then {
    for other in diagnostics {
      if other.code == 0 && other.expected == 0 && other.statement == 0 && (parameter || other.member == item.member) then return true
    }
  }
  let d = tree.definitions[int item.member]
  let decl = tree.nodes[int d.node]
  if decl.kind == parse.Function && item.statement != 0 then {
    for other in diagnostics {
      if other.member == item.member && other.statement == 0 && (other.code == 0 || other.code == 5) then return true
    }
  }
  if item.code != 10 && item.code != 8 || marks.len == 0 then return false
  if !lex.same message "expected a scalar constant" && !lex.same message "expected an integer constant" && !lex.same message "a unit must follow a number" && !lex.same message "expected a numeric unit" && !lex.same message "invalid count" then return false
  if item.subject == 0 then return marks[int item.member] & TAINTED != 0
  let target = tree.refs[int item.subject]
  if target == 0 || target >= 0x80000000 then return false
  let named = types.member tree.definitions (target - 1)
  if named != int item.member then return marks[named] & REFUSED != 0
  for other in diagnostics { if other.code == 17 && other.member == item.member then return true }
  false
}

-- The body and placement passes run in dependency order. A
-- standalone check presents errors in declaration order. The binding
-- pass has named what an initializer, one statement, does not find.
-- Every refusal says why, also one that only repeats a report which was
-- itself left out.
-- The names were found before. This one's binding was refused.
fn emit out ref buffer byte, diagnostics ref buffer types.Issue, names ref Names, cycles slice u32, s ref snapshot.Snapshot, tree ref types.Source, t ref types.Table, q ref instance.Queue = {
  var merge = q.declarations
  var last = 3
  for i in 0..diagnostics.len {
    place_type tree diagnostics[i]
    if diagnostics[i].code == 17 && diagnostics[i].expected != 0 then {
      diagnostics[i].statement = u32 (statement tree.input tree.definitions[int diagnostics[i].member] (int diagnostics[i].expected))
    }
    if written_type diagnostics[i].message[0..diagnostics[i].message.len] then merge = true
  }
  let empty = out.len
  for diagnostic in diagnostics {
    let stage = types.stage diagnostic
    if follows tree diagnostic then continue
    if stage != 0 && stage < last then last = stage
    if diagnostic.code == 0 || diagnostic.statement == 0 && diagnostic.code == 8 || stage == 3 then merge = true
  }
  if merge then {
    var turns = buffer Turn
    for item in diagnostics {
      push turns (if q.declarations then turn q tree item else Turn { 0, 0, 0 })
    }
    for i in 1..diagnostics.len {
      let issue_data = diagnostics[i]
      let now = turns[i]
      var j = i
      while j > 0 && issue_after tree q diagnostics[j - 1] issue_data turns[j - 1] now {
        diagnostics[j] = diagnostics[j - 1]
        turns[j] = turns[j - 1]
        j = j - 1
      }
      diagnostics[j] = issue_data
      turns[j] = now
    }
  }
  var marks = buffer byte
  follow_constants diagnostics[0..diagnostics.len] tree marks
  var cycle = buffer byte
  for i in 0..diagnostics.len {
    let item = diagnostics[i]
    if caused diagnostics[0..diagnostics.len] item || echoes diagnostics[0..diagnostics.len] tree marks[0..marks.len] item then continue
    if item.code == 0 then {
      parse.put out names.messages[int item.subject..int item.actual]
      continue
    }
    if types.stage item > last then continue
    if i > 0 && (item.code == 8 && lex.same item.message[0..item.message.len] "duplicate enum tag" || item.code == 10 && item.statement == 0) then {
      var repeated_tag = false
      for j in 0..i {
        if diagnostics[j].code != 0 && diagnostics[j].member == item.member && diagnostics[j].subject == item.subject then repeated_tag = true
      }
      if repeated_tag then continue
    }
    if item.code == 7 && lex.same item.message[0..item.message.len] "unresolved name" then {
      var named = false
      for prior in diagnostics {
        if prior.code == 0 && prior.member == item.member && !caused diagnostics[0..diagnostics.len] prior then named = true
      }
      if named then continue
    }
    let message = item.message[0..item.message.len]
    if written_type message || lex.same message "unknown type operand" then {
      var repeated = false
      for prior in diagnostics[0..i] {
        if prior.subject == item.subject && lex.same prior.message[0..prior.message.len] message then repeated = true
      }
      if repeated then continue
    }
    if item.code == 10 && lex.same message "invalid count" && named_issue names item.subject then continue
    if item.code == 5 && lex.same message "unbound type" && named_issue names item.subject then continue
    if follows tree item || item.code == 7 && lex.same message "expected a local" && named_issue names item.subject then continue
    let joined = item.code == 21 && item.actual == 1 && lex.same item.message[0..item.message.len] "a shrinkable global needs a single root"
    if (item.code == 21 || item.code == 23) && !joined then {
      var duplicate = false
      for prior in diagnostics[0..i] { if repeats prior item then duplicate = true }
      if duplicate then continue
    }
    if item.code == 38 then {
      var repeated = false
      for j in 0..i {
        let prior = diagnostics[j]
        if prior.member == item.member && (prior.code == 38 && prior.subject == item.subject || prior.code == 8 && prior.statement == item.statement) then repeated = true
      }
      if repeated then continue
    }
    say t item
    if lex.same message "type contains itself" then {
      var line = buffer byte
      diagnostic line cycles s tree t
      if lex.same line[0..line.len] cycle[0..cycle.len] then continue
      cycle = line
    }
    diagnostic out cycles s tree t
    push out 10
  }
  if out.len == empty && diagnostics.len != 0 then {
    say t diagnostics[0]
    diagnostic out cycles s tree t
    push out 10
  }
}

-- A bare binding in a single-expression arm has no following
-- statement in scope, even if a later name fails to resolve.
fn unused_arms tree ref types.Source, t ref types.Table, index int, d snapshot.Definition = {
  for n in tree.nodes {
    if n.kind != parse.If && n.kind != parse.IfLet then continue
    if types.member tree.definitions n.token != index then continue
    for side in 0..2 {
      let arm = tree.nodes[int (if side == 0 then n.b else n.c)]
      if arm.kind != parse.Let then continue
      let name = tree.nodes[int arm.a]
      if lex.same (types.spelling tree name) "_" then continue
      t.member = u32 index
      t.statement = u32 (statement tree.input d (int name.token))
      types.detail t 38 "unused binding" name.token 0 0
      let _ = types.collect t
    }
  }
}

-- Whether the walk over the names itself refused one: a name with a path,
-- or the path of a use. A tree's check ends there. A name of one word can
-- still be a local or a type letter, which the body's check says.
fn unfound names ref Names -> bool = {
  for item in names.issues {
    if (item.dotted || item.required) && item.start != item.end then return true
  }
  false
}

-- Tag uniqueness belongs to the declaration, even for an enum
-- that is never constructed.
-- With found, status 2 says that the file's names cannot be bound. A
-- later root would go on with those bound so far.
-- A tree's declarations are checked for names and types only, and covered
-- then says which of them were. What suspends, and what storage and
-- references do wrong, is left to the roots that follow, one at a time.
-- A type parameter defined twice is told before all else, as C finds it
-- while it gathers the names.
-- A field defined twice is told after what is wrong with the fields' types.
fn check_root s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, b ref bind.Bindings, scope ref resolve.Scope, names ref Names, args ref buffer bind.Argument, sites ref buffer bind.Call, mode Mode, covered view bool, programs view bool, found opt ref buffer constants.Constant, out ref buffer byte -> int = {
  var tree = types.Source { input = parse.Input { input.source, input.tokens }, nodes = p.nodes[0..p.nodes.len], refs = scope.refs[0..2 * input.tokens.len] }
  var uses = buffer instance.Use
  var loans = buffer instance.Loan
  var positions = buffer instance.LocalSlot
  var concrete = buffer placement.Concrete
  var layouts = buffer placement.Value
  var reads = buffer u32
  var pending = buffer u32
  var stores = buffer instance.Store
  let storage = try memcreate (((s.definitions.len + 1) * 16 + 4095) / 4096 * 4096)
  let values = try map fold.Entry storage
  var operands = buffer instance.Operand
  var parents = buffer u32
  var projections = buffer routes.Field
  var diagnostics = buffer types.Issue
  var cycles = buffer u32
  var waits = buffer u32
  var t = types.Table { check_only = mode == Whole || mode == Named, cycles = Some (ref cycles), waits = Some (ref waits), issues = Some (ref diagnostics), parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending, stores = ref stores }
  push t.items types.Type { }
  var order = buffer u32
  var executable = buffer u32
  let issue = if scope.collect then "" else resolve_names names t scope b args sites s p tree
  if issue.len != 0 then {
    parse.put out issue
    return if let _ = found then 2 else 1
  }
  if mode == Declarations then {
    if names.issues.len != 0 then {
      scope.all_text = true
      var queue = buffer u32
      let _ = reach.walk s b p scope tree.input args[0..args.len] false queue
    }
    for i in 0..s.definitions.len {
      let d = s.definitions[i]
      let n = p.nodes[int d.node]
      if n.kind == parse.Function && n.c == 0 && d.ns == 1 then continue
      covered[i] = true
      s.definitions[i].roles = resolve.LIVE | s.definitions[i].roles & resolve.CALLED
      push order (u32 i)
      programs[i] = n.kind == parse.Function && lex.same (types.spelling tree n) "main"
    }
    for edge in b.edges {
      let i = int edge.target
      if edge.roles & resolve.PROGRAM != 0 && p.nodes[int s.definitions[i].node].kind == parse.Function then {
        programs[i] = true
        s.definitions[i].roles = s.definitions[i].roles | resolve.PROGRAM
      }
    }
  } else {
    scope.all_text = mode == Text || mode == Whole
    let why = reach.mark s b p scope tree.input args[0..args.len] order executable
    if why.len != 0 then {
      parse.put out why
      return 1
    }
    for member in order { covered[int member] = true }
  }
  tree.definitions = s.definitions[0..s.definitions.len]
  tree.program = order[0..order.len]
  let previous_errors = out.len
  let standalone = mode == Whole || mode == Text || mode == Declarations
  var recover = true
  if !standalone then {
    for item in names.issues {
      if item.start != item.end && !item.bare && s.definitions[item.member].roles & resolve.LIVE != 0 then recover = false
    }
  }
  if mode == Declarations && unfound names then {
    for d in s.definitions {
      let decl = p.nodes[int d.node]
      if d.roles & resolve.LIVE != 0 && decl.kind == parse.Type then duplicate_parameters out tree d decl.b "parameter "
    }
    for i in 0..s.definitions.len {
      for item in names.issues {
        if item.member == i && (item.dotted || item.required) then parse.put out names.messages[item.start..item.end]
      }
    }
    return 1
  }
  if !s.standalone then prelude_signatures out names b s tree t (mode == Declarations)
  if mode == Declarations || out.len == 0 && (mode == Named || mode == Text || mode == Whole) then {
    let said = out.len
    validate.names out tree (s.standalone || mode == Declarations)
    if out.len != said then return 1
  }
  var fields_twice = buffer types.Issue
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    if d.roles & resolve.LIVE == 0 then continue
    let decl = p.nodes[int d.node]
    if decl.kind == parse.Function || decl.kind == parse.Type then {
      let start = out.len
      if decl.kind == parse.Type then duplicate_parameters out tree d decl.b "parameter "
      if out.len > start && (mode == Whole || mode == Declarations) then covered[i] = false
      var twice = buffer byte
      let body = if decl.kind == parse.Type then p.nodes[int decl.a] else parse.Node { }
      if decl.kind == parse.Function then duplicate_parameters twice tree d decl.a "parameter " else if body.kind == parse.Record then duplicate_parameters twice tree d body.a "field " else if body.kind == parse.Enumeration then {
        var variant = body.a
        while variant != 0 {
          duplicate_parameters twice tree d p.nodes[int variant].a "field "
          variant = p.nodes[int variant].next
        }
      }
      if twice.len != 0 then {
        if standalone && (mode == Declarations || previous_errors == 0) then {
          let begin = names.messages.len
          parse.put names.messages twice[0..twice.len]
          let refusal = types.Issue { member = u32 i, subject = u32 begin, actual = u32 names.messages.len }
          if decl.kind == parse.Function then {
            covered[i] = false
            push diagnostics refusal
          } else push fields_twice refusal
        } else parse.put out twice[0..twice.len]
      }
    }
    for item in names.issues {
      if item.member != i then continue
      let node = p.nodes[int d.node]
      if !s.standalone && d.ns == 1 && node.kind == parse.Function && node.c == 0 then continue
      if d.roles & resolve.LIVE == 0 then continue
      if d.deferred && d.roles & resolve.CALLED == 0 && decl.kind == parse.Function && !item.dotted && !item.required && (item.bare || item.cause != 0 || statement input d item.token != 0) then continue
      if item.start == item.end && !item.dependent then continue
      if (mode == Whole || mode == Declarations) && decl.kind == parse.Type && item.token != 0 && (input.tokens[item.token - 1].kind == lex.Lower && (lex.same (parse.spelling input (item.token - 1)) "arr" || lex.same (parse.spelling input (item.token - 1)) "buffer")) && input.tokens[parse.after input item.token].kind == lex.Lower then {
        let next = parse.spelling input (parse.after input item.token)
        if parse.primitive next || parse.constructor next then continue
      }
      let number = statement input d item.token
      if recover && (standalone || number != 0 && decl.kind == parse.Function && p.nodes[int decl.c].kind == parse.Block) && (mode == Declarations || out.len == previous_errors || previous_errors == 0) then {
        if number == 0 || decl.kind != parse.Function || p.nodes[int decl.c].kind != parse.Block then {
          if item.cause == 0 then {
            if covered[i] then unused_arms tree t i d
            covered[i] = false
          }
        }
        push diagnostics types.Issue { member = u32 i, statement = (if decl.kind == parse.Type then u32 0 else u32 number), subject = u32 item.start, expected = item.cause, actual = u32 item.end }
      } else parse.put out names.messages[item.start..item.end]
    }
  }
  var valid = buffer u32
  if standalone && (diagnostics.len != 0 || out.len != 0) then {
    for member in order { if covered[int member] then push valid member }
    tree.program = valid[0..valid.len]
  }
  if out.len != previous_errors && mode != Declarations && (mode != Whole || previous_errors != 0) || !s.standalone && mode != Declarations && previous_errors != 0 then return 1
  for member in tree.program {
    let decl = tree.nodes[int tree.definitions[int member].node]
    if decl.kind != parse.Type then continue
    let body = tree.nodes[int decl.a]
    if body.kind != parse.Enumeration || body.b == 0 then continue
    var variant = body.a
    while variant != 0 {
      t.member = member
      t.statement = 0
      types.check_variant t tree body variant
      if t.error.len != 0 && !types.collect t then break
      variant = tree.nodes[int variant].next
    }
  }
  fold.check t tree scope b s p args[0..args.len] sites[0..sites.len] true
  types.normalize t tree 1
  var q = instance.Queue { declarations = mode == Declarations, check_only = mode != Program }
  for i in 0..s.definitions.len {
    s.definitions[i].mark = 0
    s.definitions[i].reverse = 0
  }
  let entry = mode == Program || mode == Text && (bind.lookup b s tree.input "main").owner != 0
  if entry && diagnostics.len == 0 && t.error.len == 0 then {
    let d = s.definitions[s.root]
    if !instance.checked_program_target t tree d then {
      if out.len != 0 then return 1
      site out "E008" tree.input d 0
      parse.put out "Type a program needs a body, no result and at most one transferable argument\n"
      return 1
    }
    if mode == Program then instance.seed q t tree s.root s
  }
  if mode == Named || mode == Whole && (bind.lookup b s tree.input "main").owner != 0 then q.program = u32 s.root + 1
  var calls = buffer u32
  var pins = buffer arr 32 byte
  var schemas = buffer hash.Identity
  var postorder = buffer u16
  var fields = buffer u32
  var edges = buffer instance.Call
  var inferred = buffer u32
  var messages = buffer 256 u32
  let typed = mode == Text || mode == Program || mode == Whole
  if typed then {
    for _ in tree.nodes {
      push calls 0
      push inferred 0
    }
  }
  if t.error.len == 0 then instance.check q t tree b s edges calls pins executable[0..executable.len] fields schemas postorder messages (if typed then Some inferred[0..inferred.len] else None)
  if t.error.len == 0 && mode != Declarations then validate.suspensions tree t q edges[0..edges.len]
  if t.error.len == 0 && diagnostics.len == 0 && out.len == 0 && entry then {
    validate.spawned_programs out t tree b s q edges[0..edges.len]
    if out.len != 0 then return 1
    if executable.len != 0 then tree.program = executable[0..executable.len]
    let refused = late.whole out t tree
    if refused != 0 then return refused
    late.check out t tree s b q fields messages edges[0..edges.len] inferred[0..inferred.len] calls[0..calls.len]
    if out.len != 0 then return 1
  }
  if fields_twice.len != 0 then {
    let _ = types.collect_type t
    for refused in fields_twice { push diagnostics refused }
  }
  var told = diagnostics.len != 0
  if mode == Declarations then {
    for i in 0..s.definitions.len { covered[i] = false }
    let _ = types.collect_type t
    told = false
    for item in diagnostics { if types.stage item < 2 && !follows tree item then told = true }
  }
  if told || t.code != 0 && types.recovering t then {
    let _ = types.collect_type t
    emit out diagnostics names cycles[0..cycles.len] s tree t q
    return 1
  }
  if t.error.len != 0 then {
    diagnostic out cycles[0..cycles.len] s tree t
    push out 10
    return 1
  }
  if mode == Text && out.len == 0 && (bind.lookup b s tree.input "main").owner == 0 then {
    parse.put out "E007 ?:0 Unresolved fn main (pending)\n"
    return 1
  }
  if out.len != 0 then return 1
  if let rows = found then {
    constants.publish rows tree t s.root
    return 0
  }
  if mode == Named || mode == Whole then {
    report out s tree t q edges[0..edges.len] postorder[0..postorder.len]
  }
  0
}

-- Each root reaches its own definitions.
fn unmark s ref snapshot.Snapshot = {
  for i in 0..s.definitions.len {
    s.definitions[i].mark = 0
    s.definitions[i].roles = 0
  }
}

-- With found, check each constant of the first file by itself and add
-- what the checker knows of it there. One that fails leaves the others,
-- unless names cannot be bound in the file at all.
-- Two definitions of one name leave a control nothing to bind to.
fn check_unit s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, root str, build bool, found opt ref buffer constants.Constant, out ref buffer byte -> int = {
  var count = s.definitions.len
  for n in p.nodes { if n.kind == parse.Variant then count = count + 1 }
  if count > 65535 then return 2
  var b = bind.create (count + 1)
  let problem = declarations b s p input false out
  if problem.len != 0 then {
    parse.put out problem
    return 1
  }
  if root.len != 0 || build && !s.standalone then {
    let name = if root.len != 0 then root else "main"
    let sym = bind.lookup b s input name
    if sym.owner == 0 || sym.token != p.nodes[int s.definitions[int sym.owner - 1].node].token then {
      parse.put out "lang: no definition named "
      parse.put out name
      push out 10
      return 2
    }
    s.root = int sym.owner - 1
  }
  if s.standalone && root.len == 0 then {
    let entry = bind.lookup b s input "main"
    if entry.owner != 0 then s.root = int entry.owner - 1
  }
  if count == 0 then {
    parse.put out "0 definitions, 0 programs\n"
    return 0
  }
  var owners = buffer u32
  for _ in input.tokens { push owners 0 }
  b.owners = Some owners[0..owners.len]
  var scope = resolve.create input.tokens.len
  var imports = buffer Import
  var aliases = buffer Import
  var issues = buffer Issue
  var messages = buffer byte
  var names = Names { imports = ref imports, aliases = ref aliases, issues = ref issues, messages = ref messages }
  var args = buffer bind.Argument
  var sites = buffer bind.Call
  var marks = buffer bool
  for _ in 0..2 * s.definitions.len { push marks false }
  let covered = marks[0..s.definitions.len]
  let programs = marks[s.definitions.len..marks.len]
  if let rows = found then {
    if out.len != 0 then return 1
    for i in 0..s.definitions.len {
      if s.definitions[i].text != 0 || p.nodes[int s.definitions[i].node].kind != parse.Constant then continue
      s.root = i
      unmark s
      var why = buffer byte
      let status = check_root s p input b scope names args sites Named covered programs rows why
      if status == 2 then {
        parse.put out why
        return 1
      }
      if status != 0 then constants.refuse rows input s.definitions[i] why[0..why.len]
    }
    return 0
  }
  let mode = if s.standalone && root.len == 0 then if build then Text else Whole else if build then Program else if root.len == 0 then Declarations else Named
  let status = check_root s p input b scope names args sites mode covered programs None out
  if status != 0 || mode != Declarations then return status
  var total = 0
  for pass in 0..2 {
    for i in 0..s.definitions.len {
      if pass == 0 && !programs[i] || pass == 1 && covered[i] then continue
      let d = s.definitions[i]
      let decl = p.nodes[int d.node]
      if d.ns == 1 && decl.kind == parse.Function && decl.c == 0 then continue
      if pass == 0 then total = total + 1
      s.root = i
      unmark s
      let result = check_root s p input b scope names args sites (if pass == 0 then Program else Definition) covered programs None out
      if result != 0 then return result
    }
  }
  parse.decimal out s.definitions.len
  parse.put out " definitions, "
  parse.decimal out total
  parse.put out " programs\n"
  0
}
