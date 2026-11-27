-- Generate legal histories by choosing each branch operation independently.
-- With two replicas the third assignment observes the first branch. With
-- three it is concurrent with both. Enumerate all 4! delivery orders.
-- A dependent publication stays wholly invisible until its complete base
-- arrives. Same identity, changed contents must leave the history alone.
fn generated = {
  var runs = 0
  for replicas in 2..4 {
    for variant in 0..4 {
      reset ()
      let root = edit 0 1 "Base"
      submit root (birth root 2 1 "file" "v0")
      checkout 1
      let a = edit 1 1 "A"
      if variant % 2 == 0 then submit a (writebody a 2 "left") else submit a (try setkind a 2 "type")
      let b = edit 1 2 "B"
      if variant < 2 then submit b (writebody b 2 "right") else move b 2 1 "renamed"
      let ctx = if replicas == 2 then u64 3 else u64 1
      checkout ctx
      let c = edit ctx (if replicas == 2 then u64 1 else u64 3) "C"
      submit c (try setalias c 2 8 9)
      runs = runs + permutations ()
      let r = get 2
      assert r.active && r.fields.alias.target.fs == 8
      if variant == 0 then {
        assert sys.fs.resolver.equal r.fields.body.bytes "right" && heads.len == 2
        let clear = edit 15 2 "B"
        submit clear (try setalias clear 2 0 0)
        checkout 31
        let d = edit 31 2 "B"
        submit d (writebody d 2 "joined")
        checkout 63
        assert heads.len == 1 && sys.fs.resolver.equal heads[0].body.bytes "joined"
      }
      if variant == 1 then assert sys.fs.resolver.equal r.fields.kind.bytes "type" && sys.fs.resolver.equal r.fields.body.bytes "right"
      if variant == 2 then assert sys.fs.resolver.equal r.name "renamed" && sys.fs.resolver.equal r.fields.body.bytes "left"
      if variant == 3 then assert sys.fs.resolver.equal r.name "renamed" && sys.fs.resolver.equal r.fields.kind.bytes "type"
    }
  }
  reset ()
  let one = edit 0 1 "Owner"
  submit one (birth one 2 1 "one" "a")
  let two = edit 1 2 "Anne"
  var pair = buffer sys.fs.resolver.Fact
  push pair (birth two 3 2 "child" "b")
  push pair (birth two 4 1 "sibling" "c")
  assert sys.fs.resolver.receive log facts two pair
  checkout 2
  assert rows.len == 1
  checkout 3
  assert rows.len == 4
  var noop = buffer sys.fs.resolver.Fact
  push noop sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 2, fields = (get 2).fields }
  assert !sys.fs.resolver.receive log facts (edit 3 1 "Owner") noop
  pair[0].name = "forged"
  assert !sys.fs.resolver.receive log facts two pair && log.len == 2 && facts.len == 3
  var forged = try setkind (edit 3 1 "Owner") 2 "type"
  forged.fields.body.bytes = "changed behind the same stamp"
  submit (edit 3 1 "Owner") forged
  let child = edit 7 1 "Owner"
  submit child (birth child 8 1 "depends on forgery" "bad")
  let other = edit 0 3 "Other"
  submit other (birth other 9 1 "independent" "good")
  checkout 28
  assert rows.len == 2 && work.rejected == 0
  expect 9 1 "independent" "good"
  var incoming = buffer sys.fs.resolver.Group
  var changes = buffer sys.fs.resolver.Fact
  for i in 0..log.len { deliver (log.len - 1 - i) incoming changes }
  assert sys.fs.resolver.project 1 incoming changes rows heads work
  assert work.rejected == 2 && rows.len == 5 && (get 2).fields.kind.bytes.len == 0
  absent 8
  expect 9 1 "independent" "good"
  expect 2 1 "one" "a"
  print "fsresolver: generated histories passed, " runs " permutations\n"
}

fn measure distinct bool = {
  reset ()
  let root = edit 0 1 "Owner"
  var base = buffer sys.fs.resolver.Fact
  push base (birth root 2 1 "item" "body")
  for i in 0..12 { push base (birth root (10 + i) 1 "abcdefghijkl"[i..i + 1] "") }
  assert sys.fs.resolver.receive log facts root base
  for i in 0..12 {
    let mask = all ()
    checkout mask
    move (edit mask 1 "Owner") 2 (10 + (if distinct then i else i % 2)) "item"
  }
  let start = ticks ()
  assert sys.fs.resolver.project 1 log facts rows heads work
  let ns = (ticks () - start) * 1000000000 / hz ()
  var context = 0
  for g in log { context = context + g.edit.context.len }
  assert work.facts == 247 && work.edges == (if distinct then 25 else 15)
  print "fsresolver: distinct=" distinct " groups=" log.len " context stamps=" context " retained facts=" facts.len " projected fact visits=" work.facts " edges=" work.edges " edge comparisons=" work.comparisons " last merge ns=" ns "\n"
}
