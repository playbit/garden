-- tests.uncommitted: the twin of the C tests/uncommitted.c in the language
-- (docs/lang.md 3, "Persistent roots"; docs/lang_plan.md A8a): what is not
-- committed is gone at the next start. Each start increments the root and
-- commits it, then increments it again and ends without a commit: the
-- next start's value is one more than the last committed, not two.
-- run: uncommitted: committed 1, then 2 without COMMIT
-- run: uncommitted: committed 2, then 3 without COMMIT, on the next boot

persist count int;

fn main = {
  count = count + 1;
  commit count;
  print "uncommitted: committed " count;
  count = count + 1;
  print ", then " count " without COMMIT\n";
};
