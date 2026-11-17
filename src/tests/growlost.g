-- tests.growlost: the twin of tests.chain that grows without committing
-- (docs/lang.md 3, "Persistent roots"; docs/lang_plan.md A8b): what was not
-- committed is gone at the next start, the growth of a root's object too.
-- Every start checks the numbers it reads back, pushes 100,000 more and
-- commits them, then pushes 400,000 more, 3.2 MB, which grows the root's
-- space by two blocks, and ends without a commit: the next start finds
-- the committed length.
-- run: growlost: read back 0, committed 100000, then 500000 without commit
-- run: growlost: read back 100000, committed 200000, then 600000 without commit, on the next boot

persist list buffer int;

fn main = {
  let found = list.len;
  for k in 0..found { assert list[k] == k; };
  for i in 0..100000 { push list (found + i); };
  commit list;
  let committed = list.len;
  for i in 0..400000 { push list (0 - 1); };
  print "growlost: read back " found ", committed " committed ", then " list.len " without commit\n";
};
