type Count = rec value int

persist exports Count

fn main report wchan int = {
  let reply, notes = channel int
  let voice = try spawn prog tone.main reply
  let note = try recv notes
  assert try await voice == 0
  let done, output = channel int
  let effect = try spawn prog gain.main done
  let level = try recv output
  assert try await effect == 0
  exports.value = exports.value + 1
  commit exports
  print "export worker: visit " exports.value "\n"
  try send report (note * level)
}
