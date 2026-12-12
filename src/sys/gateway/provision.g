-- The operator can reserve a provisioning profile before depositing a
-- credential. Subsequent setup must use the same endpoints and trust roots.
type State = rec
  writer opt wchan arr byte,
  prefix int,
  total int,
  profile arr 4000 byte

fn post state ref State, bytes str -> int = {
  if let tx = state.writer then {
    var writer = tx
    let result = std.mailbox.submit writer bytes
    state.writer = Some writer
    return result
  }
  -6
}

fn apply state ref State, selectonly bool, p str -> int = {
  if let writer = state.writer then state.writer = Some writer else return -6
  if p.len == 0 || p[0] == 255 then return if selectonly then -1 else post state p
  if let parts = ap.profileparts p then {
    let prefix = parts.prefix
    let tail = parts.suffix
    if selectonly && prefix != tail then return -1
    if state.prefix > 0 && (!std.ap.equal state.profile[0..state.prefix] p[0..prefix] || !std.ap.equal state.profile[state.prefix..state.total] p[tail..p.len]) then return -200
    let result = if selectonly then post state "" else post state p
    if result >= 0 && state.prefix == 0 then {
      state.prefix = prefix
      state.total = prefix + p.len - tail
      for i in 0..prefix { state.profile[i] = p[i] }
      for i in tail..p.len { state.profile[prefix + i - tail] = p[i] }
    }
    return result
  }
  -1
}
