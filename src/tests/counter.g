-- tests.counter: the twin of the C tests/counter.c in the language
-- (docs/lang.md 3, "Persistent roots"; docs/lang_plan.md A8a): one
-- persistent root, the count of the starts that ran on this instance's
-- table, read before main, incremented as plain memory and committed,
-- which waits for the drive, so that it is on disk before the line is
-- printed: 1 on the first boot, 2 on the next. The C counter keeps its
-- count in Bedrock's heap; this one is the entry count of the table.
-- run: counter: 1
-- run: counter: 2, on the next boot

persist count int

fn main = {
  count = count + 1
  commit count
  print "counter: " count "\n"
}
