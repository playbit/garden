-- A link that leaves its view names the view again. It follows a branch by
-- its stable ID or opens one exact revision, and it carries no permission:
-- Home looks only in the views it was given. The two kinds are spelled
-- out so that a person can tell which one they are about to send.
--
--   garden:1/branch/<id>/<file>/<filesystem>
--   garden:1/revision/<revision>/<file>/<filesystem>
--
-- Filesystem and revision are base58, the numbers decimal. Each value has
-- one spelling, so two links to the same place are the same text. The
-- filesystem is last so that a link that lost its end can only name a
-- project nobody has, never another file in this one.
const PREFIX str = "garden:1/"

const MAX int = 128

type Link = rec selector views.Selector, file int

fn text s views.Selector, file int -> buffer MAX byte = {
  let exact = !std.ap.equal s.revision (arr 32 byte)
  var out = buffer MAX byte
  for b in PREFIX { push out b }
  for b in if exact then "revision/" else "branch/" { push out b }
  if exact then {
    for b in std.base58.encode s.revision { push out b }
  } else for b in look.num "" s.branch {
    push out b
  }
  push out 47
  for b in look.num "" file { push out b }
  push out 47
  for b in std.base58.encode s.filesystem { push out b }
  out
}

-- The end of the part that starts at s, at a slash or the end.
fn part whole str, s int -> int = {
  var e = s
  while e < whole.len && whole[e] != 47 { e = e + 1 }
  e
}

-- A positive decimal in its only spelling, or 0.
fn number digits str -> int = {
  if digits.len == 0 || digits.len > 19 || digits[0] == 48 then return 0
  var n = 0
  for b in digits {
    if b < 48 || b > 57 || n > (9223372036854775807 - int (b - 48)) / 10 then return 0
    n = n * 10 + int (b - 48)
  }
  n
}

-- Sixteen leading zero bytes make an ID the size decode32 reads, which
-- then refuses every spelling but one.
fn id digits str -> opt arr 16 byte = {
  if digits.len > 22 then return None
  var padded = buffer 44 byte
  for _ in 0..16 { push padded 49 }
  for b in digits { push padded b }
  if let bytes = std.base58.decode32 padded then {
    for b in bytes[0..16] { if b != 0 then return None }
    return Some (try decode arr 16 byte bytes[16..32])
  }
  None
}

fn parse whole str -> opt Link = {
  if whole.len > MAX || !real.starts whole PREFIX then return None
  let a = part whole PREFIX.len
  let b = part whole (look.min whole.len (a + 1))
  let c = part whole (look.min whole.len (b + 1))
  if c >= whole.len then return None
  let kind = whole[PREFIX.len..a]
  let value = whole[a + 1..b]
  var link = Link { file = number whole[b + 1..c] }
  if link.file == 0 then return None
  if let filesystem = id whole[c + 1..whole.len] then link.selector.filesystem = filesystem else return None
  if data.same kind "branch" then {
    link.selector.branch = number value
    if link.selector.branch == 0 then return None
  } else if data.same kind "revision" then {
    if let revision = std.base58.decode32 value then link.selector.revision = revision else return None
    if std.ap.equal link.selector.revision (arr 32 byte) then return None
  } else return None
  Some link
}

-- What a person typed or pasted. A link to a retired branch, a view this
-- Home was not given and a branch that never was all read the same.
fn open pane ref files.Browser -> std.fs.Status = {
  if let link = parse pane.input[0..pane.field.len] then {
    let v = views.find link.selector
    if v < 0 || !views.granted v then return std.fs.Missing
    files.choice = files.Entry { view = v, id = link.file }
    return std.fs.Ok
  }
  std.fs.Invalid
}

-- Whether the field still holds a link into this version.
fn names pane ref files.Browser, s views.Selector -> bool = {
  if let link = parse pane.input[0..pane.field.len] then return views.same link.selector s
  false
}

-- An exact revision that no window has shown yet.
fn unseen pane ref files.Browser -> opt views.Selector = {
  if let link = parse pane.input[0..pane.field.len] then {
    if !std.ap.equal link.selector.revision (arr 32 byte) && views.find link.selector < 0 then return Some link.selector
  }
  None
}
