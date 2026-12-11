-- tests.user_old: the earlier form of tests.user's root, a User of a name
-- and an age (docs/lang.md 3, "A type that changed"; docs/lang_plan.md
-- A8c). Each form is run under one binary path, so that they share the
-- table: `cp _build/tests/user_old.g.bin _build/user.bin`, then `./run.sh
-- _build/user.bin`. On an empty table it makes Ann, 30; on what it or the
-- later form committed it adds a year to the age and commits, and keeps
-- the fields of the later form, which it does not know, as they were.
-- run: user_old: read , age 0
-- run: user_old: committed Ann, age 30
-- run: (tests.user on the same path, then:)
-- run: user_old: read Ann, age 30
-- run: user_old: committed Ann, age 31

type User = rec name buffer 32 byte, age int

persist user User

fn main = {
  print "user_old: read " user.name[0..user.name.len] ", age " user.age "\n"
  if user.name.len == 0 then {
    for c in "Ann" { push user.name c }
    user.age = 30
  } else user.age = user.age + 1
  commit user
  print "user_old: committed " user.name[0..user.name.len] ", age " user.age "\n"
}
