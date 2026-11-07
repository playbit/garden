-- expect: same
-- Concurrency (lang.md 4): go, await, spawn, channels, select.
fn tasks -> arr byte = {
  let a = go fetch "info_a";
  let b = go fetch "info_b";
  let x, y = await a, b;
  write x;
  write y;
  x;
};
fn fetch name view byte -> arr byte = { let ch = open name; try recv ch; };
fn actors = {
  let jobs = channel int;
  let results = channel int 16;
  let w = spawn worker jobs results;
  try send jobs 3;
  let r = try recv results;
  assert r == 30;
  close jobs;
};
fn worker jobs chan int, results chan int = { for v in jobs { try send results (v * 10); }; };
fn selects a chan int, b chan int, x int -> int = {
  select { recv a v => v; send b x => 0; default => 1; };
  select { };
  select { recv a v => { f v; g v; }; };
  0;
};
