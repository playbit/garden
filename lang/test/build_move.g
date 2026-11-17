-- expect: ok
-- run: 3 0 1 2 6 0
-- An element of 4 KiB pushed onto a buffer, its field a fresh value: the C
-- copies the value through a temporary to the buffer's end, and clang's
-- MemCpyOpt makes the two copies one, a call to memmove, since it cannot
-- prove the value and the buffer's end apart. The runtime defines memmove
-- (cell/mem.c), and the Makefile links every program here with the runtime.
type Page = rec words arr 512 int;
fn main = {
  var xs = buffer Page;
  for i in 0..3 {
    push xs Page { words = arr 512 int };
    xs[i].words[0] = i;
    xs[i].words[511] = 2 * i;
  };
  var sum = 0;
  for p in xs { sum = sum + p.words[511]; };
  print xs.len " " xs[0].words[0] " " xs[1].words[0] " " xs[2].words[0] " " sum " " xs[2].words[1] "\n";
};
