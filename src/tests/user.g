-- tests.user: a persistent root whose type gained fields (docs/lang.md 3,
-- "A type that changed"; docs/lang_plan.md A8c). tests.userold's User was a
-- name and an age; this form marks the age deprecated and adds the year of
-- birth and an email, and reads what the earlier form committed, the new
-- fields zero, and turns the age into the year in plain code; it makes no
-- user of its own, and on an empty table commits only the count of its
-- starts, which makes the table a tree that a replicator syncs. Run under
-- the earlier form's binary path, `cp _build/tests/user.g.bin
-- _build/user.bin`, after it: the earlier form, run again, keeps born and
-- email as this one left them, which this one then reads back.
-- run: user: read Ann, age 30, born 0, email
-- run: user: committed Ann, born 1996, email ann@example.org
-- run: (tests.userold on the same path, then:)
-- run: user: read Ann, age 31, born 1996, email ann@example.org

type User = rec
  name buffer 32 byte,
  age int deprecated,
  born int,
  email buffer 32 byte;

persist user User;
persist starts int;

fn main = {
  starts = starts + 1;
  print "user: read " user.name[0..user.name.len] ", age " user.age ", born " user.born ", email " user.email[0..user.email.len] "\n";
  if user.name.len == 0 then {
    commit starts;
    print "user: no user yet, start " starts "\n";
    return;
  };
  if user.born == 0 then user.born = 2026 - user.age;
  if user.email.len == 0 then for c in "ann@example.org" { push user.email c; };
  commit user starts;
  print "user: committed " user.name[0..user.name.len] ", born " user.born ", email " user.email[0..user.email.len] "\n";
};
