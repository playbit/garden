-- tests.chain: a persistent root that grows across boots (docs/lang.md 3,
-- "Persistent roots"; docs/lang_plan.md A8b): a buffer that is not
-- fixed-size, so the root is an object of its own, a space mapped in the
-- high half that grows as the buffer does. Every start walks the chain back
-- from its last entry by the links between the entries, checking each,
-- pushes 100,000 more, 2.4 MB, each linked to the one before, more than a
-- block, and commits the chain, which waits for the drive. The first
-- start finds no object and makes one, empty.
-- run: chain: read back 0 entries of 0 boots, 0 walked back by their links
-- run: chain: boot 1 committed, 100000 entries
-- run: chain: read back 100000 entries of 1 boots, 100000 walked back by their links, on the next boot
-- run: chain: boot 2 committed, 200000 entries

type Entry = rec boot int, n int, prev opt link Entry
type Chain = rec boots int, entries buffer Entry

persist chain Chain

-- How many entries the links reach from the last one back, each one less
-- than the entry it is reached from.
fn walk -> int = {
  if chain.entries.len == 0 then return 0
  var count = 1
  var cur = ref chain.entries[chain.entries.len - 1]
  loop {
    if let p = cur.prev then {
      assert p.n == cur.n - 1
      cur = p
      count = count + 1
    } else break
  }
  count
}

fn main = {
  print "chain: read back " chain.entries.len " entries of " chain.boots " boots, " (walk ()) " walked back by their links\n"
  chain.boots = chain.boots + 1
  for i in 0..100000 {
    let n = chain.entries.len
    let e = push chain.entries Entry { chain.boots, n, None }
    if n > 0 then e.prev = ref chain.entries[n - 1]
  }
  commit chain
  print "chain: boot " chain.boots " committed, " chain.entries.len " entries\n"
}
