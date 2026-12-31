-- What sys.text_editor.rewrite offers for a passage and a model's whole answer,
-- with no window and no model.
fn check passage str, answer str, want str = {
  use sys.text_editor.rewrite
  trim rewrite.passage
  for b in passage { push rewrite.passage b }
  trim rewrite.answer
  for b in answer { push rewrite.answer b }
  trim rewrite.note
  let _ = std.ui.set (ref rewrite.field) rewrite.text ""
  rewrite.fit ()
  let got = if rewrite.note.len > 0 then rewrite.note[0..rewrite.note.len] else rewrite.text[0..rewrite.field.len]
  if !sys.text_editor.controls.same got want then {
    print "of [" passage "] and [" answer "] came [" got "]\n"
    panic "rewrite: FAILED\n"
  }
}

-- Left out or added by the model.
-- Asked for.
-- A fence.
-- A character cut in half.
-- A text as long as a file may be fits with its fence, and no longer one.
fn main = {
  check "a\n" "b" "b\n"
  check "a" "\nb\n" "b"
  check "\n\n  a\n  b\n\n" "c\n  d" "\n\n  c\n  d\n\n"
  check "    a\n    b\n" "a b" "    a b\n"
  check "a " "b\n" "b "
  check "a\nb\n" "  a\n  b\n" "  a\n  b\n"
  check "    a\n\n    b\n" "a\n\nb\n" "a\n\nb\n"
  check "a\n" "a\n\n" "a\n\n"
  check "  a" "    a" "    a"
  check "a\n" "```g\nb\n```" "b\n"
  check "a\nb\n" "```\n  a\n  b\n```\n" "  a\n  b\n"
  check "```\na\n```\n" "```\nb\n```" "```\nb\n```\n"
  check "a\n" "```\nb\n```\nThat is b." "```\nb\n```\nThat is b.\n"
  check "a" "```\n```" "The model gave no text."
  check "a" "\n \n" "The model gave no text."
  var half = buffer 4 byte
  for b in "caf" { push half b }
  push half 195
  check "a\n" half "caf\n"
  var long = buffer 4200 byte
  for b in "```\n" { push long b }
  for _ in 0..4095 { push long 97 }
  for b in "\n```" { push long b }
  check "a\n" long long[4..4100]
  check "\na\n" long "The new text would exceed 4096 bytes."
  print "rewrite: ok\n"
}
