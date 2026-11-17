-- tests.userbad: a change of a root's type that the rules do not allow
-- (docs/lang.md 3, "A type that changed"): tests.userold's age renamed to
-- born, another field in its place. Run under the earlier form's binary
-- path, `cp _build/tests/userbad.g.bin _build/user.bin`, on what that form
-- committed, the start ends the cell with a line that names the root and
-- what differs, and the entry is left as it was for the earlier form.
-- run: persist user: user has age in its entry where the program has born
-- run: (a fault record)

type User = rec name buffer 32 byte, born int;

persist user User;

fn main = {
  print "userbad: read " user.name[0..user.name.len] ", born " user.born "\n";
  commit user;
};
