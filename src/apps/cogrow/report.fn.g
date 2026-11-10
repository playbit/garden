fn report what view byte, n int, ticks int, freq int = {
  let t = ns ticks freq;
  print "cogrow: " n " " what ": " ticks " ticks, " t " ns, " (t / n) "." (t % n * 100 / n / 10) (t % n * 100 / n % 10) " ns each\n";
};
