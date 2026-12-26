-- Negative controls. Reinterpret only in this test, never for delivery.
type Swapped = rec text u32, window u32, accent u32, desktop u32, title u32, sky u32, highlight u32
type Signed = rec window i32, text u32, accent u32, desktop u32, title u32, sky u32, highlight u32
type Padded = rec window byte, text u32, accent u32, desktop u32, title u32, sky u32, highlight u32

fn mismatch = {
  let p = Swapped { }
  let c = try spawn prog trial.delivery.fixed p
  assert try await c == 0
}

fn probe = {
  let p = trial.reviewed ()
  -- A typed value has no record of which arguments were written.
  let partial = sys.home.look.Palette { window = p.window, text = p.text, accent = p.accent, desktop = p.desktop, title = p.title, sky = p.sky }
  assert partial.highlight == 0 && trial.accept partial
  let bytes = encode p
  let s = try decode Signed bytes
  let padded = try decode Padded bytes
  assert bytes.len == 28 && s.window == i32 p.window
  assert padded.window == 0x1E && padded.text == p.text
  let code = encode (prog trial.delivery.fixed)
  let signed = try decode prog Signed code
  if let _ = spawn prog signed s then panic "signed entry"
  let swapped = try decode prog Swapped code
  let input = Swapped { p.text, p.window, p.accent, p.desktop, p.title, p.sky, p.highlight }
  let child = try spawn prog swapped input
  assert try await child == 0
  print "probe done\n"
}

fn close = {
  let tx, rx = channel sys.home.look.Palette
  let child = try spawn prog trial.delivery.live trial.delivery.Feed { trial.reviewed (), rx }
  drop tx
  assert try await child == 0
}
