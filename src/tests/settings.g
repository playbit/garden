-- tests.settings: roots in a namespace under the program's (docs/lang.md 3,
-- "Its name"): a root is kept under its name relative to the program's
-- namespace, so tests.settings.brush.size is the entry brush.size of the
-- instance's table and tests.settings.starts the entry starts. Every start
-- counts itself and grows the brush by a half, commits both roots in one
-- transaction and prints them.
-- run: settings: start 1, brush.size 0.5
-- run: settings: start 2, brush.size 1.0, on the next boot

persist starts int;

fn main = {
  starts = starts + 1;
  brush.size = brush.size + 0.5;
  commit starts brush.size;
  print "settings: start " starts ", brush.size " brush.size "\n";
};
