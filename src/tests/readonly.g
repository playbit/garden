-- tests.readonly: the deliberate write through a READ-only capability, the
-- twin of tests/readonly.c (docs/lang_plan.md A7). clone of a Memory
-- capability is CAP_CLONE with READ (docs/mailbox.md 5): the cell maps the
-- clone, reads through it what it stored through its own handle, then
-- stores to it. The runtime installed those pages read-only, so the store
-- is a permission fault inside the cell: a fault record with FAR in the
-- window region, and the run ends. A fault test like tests/fault.
-- run: readonly: read 42 through the read-only mapping; now writing to it
-- run: sv: cell 0: fault ...

fn main = {
  let mem = try memcreate 4096;
  let rw = try map mem;
  store rw 0 42;
  let ro = clone mem;
  let bytes = try map ro;
  assert load int bytes 0 == 42;
  print "readonly: read 42 through the read-only mapping; now writing to it\n";
  store bytes 0 43;
  print "readonly: not reached\n";
  exit 1;
};
