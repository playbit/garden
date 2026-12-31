-- A form evaluates some of its operands by address. The loans are
-- chained on its frame, so leaving the form releases exactly its holds.
fn keep t ref types.Table, tree ref types.Source, locals slice instance.Local, head u32, node u32, value u32, access instance.Access, handle bool -> u32 = {
  var source = instance.stored_loan t tree value access
  let slot = access.storage & instance.PARTIAL - 1
  if source == 0 && slot != 0 then source = instance.loan t { local = slot, root_name = access.token }
  if source == 0 then return head
  let paths = if !instance.chosen t source || !handle && ((instance.outer t value).kind == types.Ref || tree.nodes[int node].kind == parse.Index && tree.nodes[int tree.nodes[int node].a].kind == parse.If) then u32 0 else instance.print_places t tree node locals head
  instance.loan t { source = source, live = head, first_closed = u16 (locals.len + 1), alternatives = paths, handle = handle, by_address = (instance.outer t value).kind != types.Slice && (instance.outer t value).kind != types.View }
}

-- The destination is type checked first, but a fixed source and
-- its handle operands are evaluated before computing that address.
fn earlier t ref types.Table, first int, last int, source u32, handle bool = {
  if source == 0 then return
  for i in first..last {
    let site = t.uses[i]
    if site.kind != instance.LoanCheck then continue
    let index = int site.statement - 1
    let item = t.loans[index]
    if item.shrink == 0 && !item.handle_event then continue
    let original = t.loans[int source - 1]
    let head = instance.loan t { source = source, live = item.held, by_address = true, handle = handle, definition = original.definition, shrinking = original.shrinking }
    t.loans[index].held = head
  }
}

-- A place under an index is found before the value that is assigned.
fn indexed tree ref types.Source, node u32 -> bool = {
  var n = tree.nodes[int node]
  while n.kind == parse.Field { n = tree.nodes[int n.a] }
  n.kind == parse.Index
}

-- An option out of a part is taken already. The record holds nothing there.
fn result t ref types.Table, tree ref types.Source, frames view instance.Frame, locals view instance.Local, node u32, value u32, access instance.Access, result_type u32 = {
  if frames.len == 0 || !t.recording_body then return
  let frame = ref frames[frames.len - 1]
  let parent = tree.nodes[int frame.node]
  let n = tree.nodes[int node]
  let endpoint = (frame.send || frame.raw_send || frame.device) && node == parent.b || parent.kind == parse.Select && frame.arg != 0 && node == tree.nodes[int frame.arg].a && tree.nodes[int frame.arg].b != 0
  let choice = n.kind == parse.If || n.kind == parse.Match
  if !(choice && (endpoint && (instance.outer t value).kind != types.Send || parent.kind == parse.Prefix && tree.input.tokens[int parent.token].kind == lex.Try)) then instance.inplace t tree frames locals node value access result_type
  if (n.kind == parse.Index || n.kind == parse.Field) && !endpoint && parent.kind == parse.Call && instance.contains t tree value instance.Handles then {
    let _, usage = instance.destination t tree frames node value false result_type
    if usage == instance.Move then event t node access.loan (access.storage & instance.PARTIAL - 1) frame.held false
  }
  if n.kind == parse.Index && parent.kind == parse.IfLet && access.loan != 0 && instance.contains t tree value instance.Handles then {
    let slot = instance.local_slot tree locals tree.nodes[int n.a]
    if slot >= 0 && locals[slot].parameter && (instance.outer t locals[slot].ty).kind == types.View then instance.shrink t tree locals (slot + 1) 0 0 frame.held 0 0
  }
  if endpoint then {
    frame.held = keep t tree locals frame.held node value access true
  } else if parent.kind == parse.Construct then {
    if frame.owner_token != 0 && access.loan != 0 && instance.chosen t access.loan then return
    let handle = instance.contains t tree value instance.Handles
    if handle && (n.kind == parse.Field || n.kind == parse.Index) && (instance.outer t value).kind == types.Optional && !instance.contains t tree value instance.VariableSize then return
    let sized = instance.contains t tree frame.call.signature instance.VariableSize
    if handle && (!sized || frame.deferred_field == parent.a) || instance.borrows t value || instance.contains t tree value instance.VariableSize then {
      frame.held = keep t tree locals frame.held node value access handle
      if frame.owner_token != 0 && frame.held != 0 then t.loans[int frame.held - 1].in_field = true
      if handle && frame.held != 0 then frame.access.capture = t.loans[int frame.held - 1].source
    }
  } else if parent.kind == parse.Assign then {
    if node == parent.a then {
      let aside = access.loan != 0 && t.loans[int access.loan - 1].definition != 0 && instance.contains t tree value instance.Handles
      if !aside && indexed tree node && !instance.borrows t value && instance.contains t tree value instance.VariableSize then frame.held = keep t tree locals frame.held node value access false
    } else if tree.nodes[int parent.a].kind != parse.Name && n.kind != parse.Block && (instance.borrows t value || instance.contains t tree value instance.Handles) then {
      let handle = instance.contains t tree value instance.Handles
      let source = if access.capture != 0 then access.capture else instance.stored_loan t tree value access
      earlier t (int frame.use_start) (int frame.use_split) source handle
    }
  } else if parent.kind == parse.Call && lex.same (types.spelling tree tree.nodes[int parent.a]) "push" then {
    if node == parent.b then {
      frame.use_split = u32 t.uses.len
      let xs = instance.through t value
      if (xs.kind == types.Buffer || xs.kind == types.Bound) && instance.contains t tree xs.a instance.VariableSize then frame.held = keep t tree locals frame.held node value access false
    } else if !instance.contains t tree value instance.VariableSize then {
      let source = if access.linked != 0 then access.linked else if access.capture != 0 then access.capture else instance.stored_loan t tree value access
      earlier t (int frame.use_start) (int frame.use_split) source (instance.contains t tree value instance.Handles)
    }
  } else if parent.kind == parse.Prefix && parent.flags == 1 && instance.contains t tree value instance.Handles then {
    frame.held = keep t tree locals frame.held node value access true
  }
}

-- Check the original place after resolving calls, projections and
-- choices. An assignment can be checked before its held source.
fn event t ref types.Table, node u32, source u32, slot u16, held u32, writing bool = {
  if !t.recording_body || !types.recovering t then return
  let site = instance.loan t { operation = node, handle_event = true, writing = writing, source = source, local = slot, held = held, statement = t.statement }
  push t.uses (instance.use_site site 0 instance.LoanCheck)
}

fn check t ref types.Table, tree ref types.Source, item instance.Loan = {
  let n = tree.nodes[int item.operation]
  var id = item.held
  while id != 0 {
    let prior = t.loans[int id - 1]
    id = prior.live
    if !prior.handle then continue
    if item.far then {
      if item.writing then types.detail t 22 "shrink read out" item.operation item.root_name 0
      return
    }
    if prior.local == 0 || prior.local == instance.PARTIAL then continue
    var slot = prior.local
    var name = prior.root_name
    if prior.wide && prior.alternatives != 0 then {
      var path = prior.alternatives
      slot = 0
      while path != prior.live && path != 0 {
        let chosen = t.loans[int path - 1]
        if chosen.local == item.local then {
          slot = item.local
          name = chosen.root_name
          break
        }
        path = chosen.live
      }
      if slot == 0 then continue
    } else if prior.wide && !item.writing then {
      types.detail t 27 "ambiguous handle hold" item.operation 0 0
      return
    }
    if !item.wide && slot != item.local then continue
    if item.writing && item.wide then types.detail t 27 "ambiguous overwrite" item.operation name 0 else if n.kind == parse.Name && item.field == 0 then {
      types.detail t 27 (if item.writing then "assignment drops handle" else "form needs handle") n.token 0 0
    } else types.detail t 27 (if item.writing then "overwrite held part" else "move held part") item.operation name (if item.wide then 1 else 0)
    return
  }
}

-- A view declared in an owner follows it into the record. Other
-- operands holding that same view are outside the transfer.
fn root t ref types.Table, source u32 -> int = {
  var id = source
  while id != 0 {
    let item = t.loans[int id - 1]
    if item.prior != 0 || item.far then return 0
    if item.local != 0 then return int item.local
    id = item.source
  }
  0
}

fn transfer t ref types.Table, tree ref types.Source, frame ref instance.Frame, locals view instance.Local = {
  let slot = int frame.mapping_slot
  if slot > locals.len then return
  var id = frame.held
  while id != 0 {
    let item = t.loans[int id - 1]
    if !item.handle && !item.in_field && root t id == slot then {
      types.detail t 22 "shrink under held reference" locals[slot - 1].token 0 0
      let _ = types.collect t
      break
    }
    id = item.live
  }
  for i in 0..locals.len {
    let local = ref locals[i]
    if local.loan != 0 && instance.borrows t local.ty && root t local.loan == slot then local.moved_with_owner = t.statement
  }
}
