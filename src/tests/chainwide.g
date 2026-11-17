-- tests.chainwide: the later form of tests.chain's root, an object of its
-- own whose type gained fields (docs/lang.md 3, "A type that changed";
-- docs/lang_plan.md A8c): each entry a weight, and the chain a count of
-- the starts of this form, which goes before the field that grows. Run
-- under the earlier form's binary path, `cp _build/tests/chainwide.g.bin
-- _build/chain.bin`, after `cp _build/tests/chain.g.bin _build/chain.bin`
-- and its runs: the start rewrites the object into one of this form,
-- every element moved, and says so; this start walks the chain back by its
-- links, as tests.chain does, and adds 1,000 entries with a weight. The
-- earlier form on the object after it ends at its start: it cannot read
-- a later form in place.
-- run: persist chain: its object rewritten from an earlier form, 200000 elements, ...
-- run: chainwide: read back 200000 entries of 2 boots, 200000 walked back by their links, 0 weighed, 1 start of this form
-- run: chainwide: boot 3 committed, 201000 entries

type Entry = rec
  boot int,
  n int,
  prev opt link Entry,
  weight int;

type Chain = rec boots int, wide int, entries buffer Entry;

persist chain Chain;

-- How many entries the links reach from the last one back, each one less
-- than the entry it is reached from.
fn walk -> int = {
  if chain.entries.len == 0 then return 0;
  var count = 1;
  var cur = ref chain.entries[chain.entries.len - 1];
  loop {
    if let p = cur.prev then { assert p.n == cur.n - 1; cur = p; count = count + 1; } else break;
  };
  count;
};

fn weighed -> int = {
  var count = 0;
  for e in chain.entries { if e.weight != 0 then count = count + 1; };
  count;
};

fn main = {
  chain.wide = chain.wide + 1;
  print "chainwide: read back " chain.entries.len " entries of " chain.boots " boots, " (walk ()) " walked back by their links, " (weighed ()) " weighed, " chain.wide " start of this form\n";
  chain.boots = chain.boots + 1;
  for i in 0..1000 {
    let n = chain.entries.len;
    let e = push chain.entries Entry { chain.boots, n, None, 1 };
    if n > 0 then e.prev = ref chain.entries[n - 1];
  };
  commit chain;
  print "chainwide: boot " chain.boots " committed, " chain.entries.len " entries\n";
};
