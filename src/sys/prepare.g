-- A request selects an entry and its exact named argument declaration.
-- The service owns the sole reply writer. Dropping the reader cancels
-- delivery, even if the checked build finishes afterwards.
type Hash = arr 32 byte

type Request = rec source Hash, declaration Hash
type Reply T = rec source Hash, status int, program opt cap prog T

fn ask service wchan arr byte, source Hash, declaration Hash -> int, opt cap prog T = call service (encode Request { source, declaration }) source

-- Init can hold every binary that a revision needs, whatever a collection,
-- a restart or another toolchain does. Hold answers 0 once that is durable.
-- Status builds nothing and answers 1 for a complete hold, 0 for none.
type Op = enum#u32 Hold#1 | Status#2

type Keep = rec
  source Hash,
  declaration Hash,
  op Op,
  zero u32

fn keep service wchan arr byte, source Hash, declaration Hash, op Op -> int, opt cap prog T = call service (encode Keep { source, declaration, op, 0 }) source

-- Init is busy while it builds or starts something else. Ask again for a
-- while, as the caller may hold up a person's other work.
fn call service wchan arr byte, message arr byte, source Hash -> int, opt cap prog T = {
  let deadline = monotime () + 15sec
  loop {
    let writer, answers = channel (Reply T) 1
    if !sendraw service message writer then return -8, None
    var answer = if let a = recv answers then a else { return -8, None }
    for i in 0..32 { if answer.source[i] != source[i] then return -1, None }
    if answer.status != BUSY || monotime () >= deadline then return answer.status, answer.program
    std.time.sleep 250ms
  }
}

const BUSY int = -7

-- Nothing is kept for this choice, and this boot can build nothing.
const NOCOMPILER int = -36
