-- Drafts owns a body as well as its physical children. The entire initial
-- snapshot is a single group, as would be a publication of a copied subtree.
fn base = {
  reset ()
  let e = edit 0 1 "Owner"
  var changes = buffer sys.fs.resolver.Fact
  var drafts = birth e 2 1 "Drafts" "folder"
  drafts.fields.kind = sys.fs.resolver.Value { e.stamp, "directory" }
  push changes drafts
  push changes (birth e 3 2 "report" "old")
  push changes (birth e 4 2 "old-notes" "notes")
  push changes (birth e 5 3 "page" "page")
  push changes (birth e 6 1 "photo" "photo")
  assert sys.fs.resolver.receive log facts e changes
  checkout 1
}

-- A second delete sees the direct edits, independently of the first.
fn cases = {
  for scenario in 0..8 {
    base ()
    remove (edit 1 1 "Owner") 2
    let anne = edit 1 2 "Anne"
    if scenario == 1 then submit anne (writebody anne 3 "new")
    if scenario == 2 then move anne 6 2 "photo"
    if scenario == 3 then move anne 3 1 "moved"
    if scenario == 4 then submit anne (writebody anne 5 "new page")
    if scenario == 5 then submit anne (writebody anne 2 "new folder")
    if scenario == 6 || scenario == 7 then {
      var both = buffer sys.fs.resolver.Fact
      push both (writebody anne 2 "new folder")
      push both (writebody anne 3 "new")
      assert sys.fs.resolver.receive log facts anne both
    }
    if scenario == 7 then {
      checkout 5
      remove (edit 5 3 "Other") 2
    }
    checkout (all ())
    absent 4
    if scenario != 4 then absent 5
    if scenario == 0 || scenario == 3 || scenario == 7 then absent 2
    if scenario == 0 || scenario == 2 || scenario == 5 || scenario == 7 then absent 3
    if scenario == 1 || scenario == 2 || scenario == 4 then {
      expect 2 1 "Drafts" ""
      assert (get 2).fields.kind.bytes.len == 0 && !(get 2).active
    }
    if scenario == 1 || scenario == 6 then expect 3 2 "report" "new"
    if scenario == 2 then expect 6 2 "photo" "photo"
    if scenario == 3 then expect 3 1 "moved" "old"
    if scenario == 4 then {
      expect 3 2 "report" ""
      expect 5 3 "page" "new page"
    }
    if scenario == 5 || scenario == 6 then expect 2 1 "Drafts" "new folder"
    assert permutations () > 0
  }
  for follow in 0..4 {
    base ()
    remove (edit 1 1 "Owner") 2
    let anne = edit 1 2 "Anne"
    submit anne (writebody anne 3 "new")
    checkout 7
    let e = edit 7 1 "Owner"
    if follow == 0 then move e 3 1 "away"
    if follow == 1 then remove e 3
    if follow == 2 then submit e (try setkind e 2 "restored")
    if follow == 3 then submit e (birth e 9 1 "Drafts" "fresh")
    checkout 15
    if follow < 2 then absent 2
    if follow == 2 then {
      remove (edit 15 1 "Owner") 3
      checkout 31
      expect 2 1 "Drafts" ""
      assert sys.fs.resolver.equal (get 2).fields.kind.bytes "restored"
    }
    if follow == 3 then {
      expect 2 1 "Drafts" ""
      expect 9 1 "Drafts [conflict: Owner]" "fresh"
      expect 3 2 "report" "new"
    }
    invariants rows
  }
  print "fs_resolver: observed deletion passed\n"
}
