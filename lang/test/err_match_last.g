-- expect: E001 f:1 Unexpected expected "}": _ is the last arm, got "1"
-- _ matches what no other arm does, so no arm comes after it (lang.md 2,
-- "Expressions and statements").
fn f i int -> int = match i {
  _ => 0
  1 => 2
}
