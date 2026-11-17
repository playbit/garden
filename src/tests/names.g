-- tests.names: records that hold strings (docs/lang.md 3, "Slices";
-- docs/lang_plan.md A12): people kept in a buffer, each a name and an
-- email, a str each, of 15 bytes or fewer in the slice's 16 and longer
-- ones in the second part of the buffer's stack. A name and a whole
-- record are replaced, which leaves what they held dead behind them;
-- the buffer is copied, which takes the records and their live strings
-- alone; the original is changed after the copy, and both are printed,
-- the copy as it was. A name borrowed before its field was written again
-- still reads what it read, since nothing is written over. Exit 0.
-- run: names: 4 people, 2 replaced, then copied: 4
-- run: names: the original, changed after the copy
-- run: names:   Ada, 36, ada.lovelace@analytical-engine.example
-- run: names:   Grace Brewster Murray Hopper, 85, grace@navy.example
-- run: names:   Katherine Johnson, 101, kj@nasa.example
-- run: names:   E. W. Dijkstra, 72, ewd@cs.utexas.edu
-- run: names: the copy
-- run: names:   Ada, 36, ada@example.com
-- run: names:   Grace Brewster Murray Hopper, 85, grace@navy.example
-- run: names:   Katherine Johnson, 101, kj@nasa.example
-- run: names:   Edsger W. Dijkstra, 72, ewd@cs.utexas.edu
-- run: names: borrowed before the change: Grace Hopper
-- run: names: ok

type Person = rec name str, age int, email str;

fn person name str, age int, email str -> Person = Person { name, age, email };

fn show title str, people view Person = {
  print "names: " title "\n";
  for p in people { print "names:   " p.name ", " p.age ", " p.email "\n"; };
};

fn main = {
  var people = buffer Person;
  push people Person { name = "Ada", age = 36, email = "ada@example.com" };
  push people (person "Grace Hopper" 85 "grace@navy.example");
  push people (person "Alan" 41 "alan@example.com");
  push people (person "Edsger W. Dijkstra" 72 "ewd@cs.utexas.edu");
  let before = people[1].name;
  people[1].name = "Grace Brewster Murray Hopper";
  people[2] = person "Katherine Johnson" 101 "kj@nasa.example";
  let kept = people;
  people[0].email = "ada.lovelace@analytical-engine.example";
  people[3].name = "E. W. Dijkstra";
  print "names: " people.len " people, 2 replaced, then copied: " kept.len "\n";
  show "the original, changed after the copy" people[0..people.len];
  show "the copy" kept[0..kept.len];
  print "names: borrowed before the change: " before "\n";
  assert before.len == 12 && kept[1].name.len == 28 && kept[3].name.len == 18;
  print "names: ok\n";
  exit 0;
};
