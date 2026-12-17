-- Same entry type as sys.bootstrap.Startup. The local caller provides
-- only this Channel and its own label, data and budget.
type Start = rec ready wchan int

persist plays int

fn main start Start = {
  bedrock platform.BEDROCK
  let reply, result = channel int
  let voice = try spawn prog tone.main reply
  let note = try recv result
  assert try await voice == 0
  plays = plays + 1
  commit plays
  print "Music Box: play " plays " note " note "\n"
  if plays > 1 then {
    let report, output = channel int
    let worker = try spawn prog exporter.main "exporter" report
    let sample = try recv output
    assert try await worker == 0
    print "Music Box: export " sample "\n"
  }
  try send start.ready 1
}
