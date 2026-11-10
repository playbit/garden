fn report name view byte, ops int, ticks int, freq int, clock int, unit view byte = {
  let t = ns ticks freq;
  print name ": " ops " ops in " (t / 1000000) " ms (CLOCK says " (clock / 1000000) " ms): " (t / ops) " ns " unit "\n";
};
