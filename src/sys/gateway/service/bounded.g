-- The one test that Home may have running. It is a program built from files
-- that Home sent, without a window, in temporary storage and a fixed share
-- of memory. Home asks for it on behalf of an agent, so the bound is kept
-- here: a new test ends the last one, and time or the end of Home's link
-- ends it too, whatever Home does.
global running opt Target

global ends MonoTime

-- source.link lets Home have a preview without a window only as a test.
fn of q Request -> bool = q.flags & INIT_START_PREVIEW != 0 && q.flags & std.gateway.CLIENT == 0

-- Home may be gone by the time that init answers.
fn began made Target, linked bool = {
  running = Some made
  ends = monotime ()
  if linked then ends = ends + std.gateway.TEST_SECONDS * 1sec
}

-- The last previews with a window that this Home started. A person ends one
-- from Home, which may stop no other program. Ended ones count too, so this
-- is well over the 16 that Home lists (sys.home.versions, running).
const SHOWN int = 64

global shown arr SHOWN Target = arr SHOWN Target
global nshown int

fn windowed q Request -> bool = q.flags & INIT_START_PREVIEW != 0 && q.flags & std.gateway.CLIENT != 0

fn show made Target = {
  shown[nshown % SHOWN] = made
  nshown = nshown + 1
}

-- A STOP's payload that names the test or one of those windows, in the
-- incarnation that was started, and no other cell.
fn names payload str -> bool = {
  if let t = running then if std.ap.equal payload (encode t) then return true
  for i in 0..(if nshown < SHOWN then nshown else SHOWN) {
    if std.ap.equal payload (encode shown[i]) then return true
  }
  false
}

fn deadline -> opt MonoTime = if let _ = running then Some ends else None

fn sooner other opt MonoTime -> opt MonoTime = {
  let mine = if let t = deadline () then t else return other
  if let t = other then if t < mine then return other
  Some mine
}

-- Home's link ended. The main loop stops the test, since init may be
-- answering something else now. The windows stay, and the next Home did not
-- start them.
fn expire = {
  ends = monotime ()
  nshown = 0
}

fn due -> bool = if let t = deadline () then t <= monotime () else false

-- For a wait on Source, which can take longer than a test may. Init is
-- idle then. Its answer comes on its own Channel (waitreply).
fn halt service ref State -> bool = {
  let t = if let t = running then t else return false
  running = None
  let q = Request { kind = INIT_STOP, cell = u64 t.cell, incarnation = t.incarnation }
  if let tx = service.initTx then {
    let status = submit service false (clone tx) (encode q) ""
    service.initTx = Some tx
    return status >= 0
  }
  false
}

-- Init refuses this when the test has ended by itself.
fn stop state ref gateway.State, out ref Output = {
  let t = if let t = running then t else return
  running = None
  let _ = ask state out { kind = INIT_STOP, cell = u64 t.cell, incarnation = t.incarnation } ""
}
