-- A request selects an entry and its exact named argument declaration.
-- The service owns the sole reply writer. Dropping the reader cancels
-- delivery, even if the checked build finishes afterwards.
type Hash = arr 32 byte

type Request = rec source Hash, declaration Hash
type Reply T = rec source Hash, status int, program opt cap prog T

fn ask service wchan arr byte, source Hash, declaration Hash -> int, opt cap prog T = {
  let writer, answers = channel (Reply T) 1
  if !sendraw service (encode Request { source, declaration }) writer then return -8, None
  var answer = if let a = recv answers then a else { return -8, None }
  for i in 0..32 { if answer.source[i] != source[i] then return -1, None }
  if answer.status != 0 then return answer.status, None
  if let p = answer.program then return 0, Some p
  -1, None
}
