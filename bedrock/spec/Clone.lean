import Std.Tactic.BVDecide

/- CAP_CLONE after handle validation and before reservation (docs/mailbox.md §5).
   The source mask is 32 bits, but the ring argument is still 64 bits.
   Keep the ABI values here independent of the C implementation. -/
namespace Clone

def permits (kind held : BitVec 32) (request : BitVec 64) : Bool :=
  let space := kind == 3
  let clipboard := kind == 8
  let source := held.zeroExtend 64
  let duplicate := source &&& 0x10 != 0
  let access := request &&& ~~~0x30
  let delegation := request &&& 0x30
  let read := source &&& 1 != 0
  let snapshot := source &&& 0x40 != 0
  let pin := space && access == 0x40 && (read || snapshot)
  let ordinary := (access &&& source == access) && !(space && snapshot) &&
    (clipboard || (access &&& 2 == 0))
  duplicate && (delegation &&& source == delegation) && access != 0 && (pin || ordinary)

-- The only bit a child may gain is SNAPSHOT in exchange for live Space READ.
theorem attenuation (kind held : BitVec 32) (request : BitVec 64)
    (h : permits kind held request = true) :
    request &&& ~~~(held.zeroExtend 64) = 0 ∨
      (kind = 3 ∧ held &&& 1 = 1 ∧ request &&& ~~~0x30 = 0x40 ∧
       request &&& ~~~(held.zeroExtend 64) = 0x40) := by
  unfold permits at h
  bv_decide

-- A second clone cannot grant anything the original could not grant directly.
theorem transitive (kind held child : BitVec 32) (request : BitVec 64)
    (first : permits kind held (child.zeroExtend 64) = true)
    (second : permits kind child request = true) :
    permits kind held request = true := by
  unfold permits at *
  bv_decide

end Clone

-- ringtest --clones emits one line per call. Reject an out-of-range
-- field before converting it to a bit vector.
private def check (line : String) : IO Bool := do
  let some [seed, pos, kind, held, request, answer] :=
      (line.trimAscii.toString.splitOn " ").mapM String.toNat?
    | throw <| IO.userError s!"malformed clone record: {line}"
  unless kind < 2^32 && held < 2^32 && request < 2^64 && answer < 2 do
    throw <| IO.userError s!"out of range clone record: {line}"
  let allowed := Clone.permits (BitVec.ofNat 32 kind) (BitVec.ofNat 32 held) (BitVec.ofNat 64 request)
  unless allowed == (answer == 1) do
    throw <| IO.userError s!"seed {seed}, byte {pos}, CAP_CLONE kind {kind}, held {held}, requested {request}: core {answer}, Lean {allowed.toNat}"
  return allowed

def main : IO Unit := do
  let input ← IO.getStdin
  let mut count := 0
  let mut granted := 0
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    if ← check line then granted := granted + 1
    count := count + 1
  if count == 0 then throw <| IO.userError "no CAP_CLONE decisions to compare"
  IO.println s!"conform: {count} CAP_CLONE rights decisions agree ({granted} allowed, {count - granted} denied)"
