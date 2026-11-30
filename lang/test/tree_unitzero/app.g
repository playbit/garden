-- Every unit of 0 here is safe under its use, so the rule for 0 does not
-- change which names a use binds. longlibs.unit is tried before xs.deeper.
-- With the units of xs.deeper in full until then, the if would pass 100
-- columns and longlibs.unit would pay for its line.
fn wide threshold int -> int = {
  let a = if threshold > 2@longlibs.unit.KB then { 3@longlibs.unit.KB + 1 } else { 0@app.xs.deeper.ms }
  a + 0@app.xs.deeper.ms + 0@app.xs.deeper.ms + 0@app.xs.deeper.ms + 0@app.xs.deeper.ms + 0@app.xs.deeper.ms
}
