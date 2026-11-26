-- tests.embed: a small home that shows other clients' pictures inside its
-- window (cell/scene.h, SCENE_NODE_CELL; docs/m5.md 4; docs/home.md 5). Run
-- as the home, home=, beside tests/clicker as cell 2 and tests.clicker as
-- cell 3, which the home has the whole display beside and which are drawn
-- only where it shows them: a box of 680 by 480 at 280, 40 shows cell 2
-- and gives it the keys without a click (std.ui.givekeys); the button Next at
-- the top left shows cell 3 there instead, dimmed, and gives it the keys,
-- which come back to the home 1.6 s later (std.ui.takekeys); the next Next
-- shows nothing. Two runs drew the same 13 pictures, the last
-- 8ddbb88ae320b65a. tests/embed.input types a key and presses a rect of each
-- clicker through the box, types a key the home hears, and presses where
-- the box was once it shows nothing, which no clicker hears. The home
-- prints what it does, and every key it hears; it ends 4 s after it
-- shows nothing, after the clickers. The script leaves the home most of a
-- second to take each click, its frames coming every other refresh or
-- so beside two clients that present every frame. tests.nothome beside it, a client
-- that is no home, puts a CELL node and asks for the keys, both refused.
-- ./run.sh compositor=0 gpu=5 home=1 input=tests/embed.input frames=400
-- _build/apps/compositor.g.bin _build/tests/embed.g.bin _build/tests/clicker.bin
-- _build/tests/clicker.g.bin _build/tests/nothome.g.bin _build/apps/gpu.bin
-- run: embed: showing cell 2, the keys to it
-- run: embed: on screen
-- run: nothome: a CELL node refused for its reason, 9, and KEYS refused, as a client that is no home's
-- run: clicker: key 30 down for node 0
-- run: clicker: pointer enter node 10 at 40,30, t <ms> ms ... down, up, leave
-- run: embed: showing cell 3 dimmed, the keys to it
-- run: clicker: key 30 down for node 0
-- run: clicker: pointer enter node 11 at 40,30, t <ms> ms ... down, up
-- run: embed: the keys back to the home
-- run: embed: key 30
-- run: embed: showing nothing
-- run: embed: done
-- run: clicker: 5 pointer messages, 2 key messages; on: 10
-- run: clicker: 5 pointer messages, 2 key messages; on: 11

fn main = {
  if let h = std.gateway.open () then {
    var w = std.ui.windowon (clone h.out) (clone h.inbox)
    step (ref w)
    loop {
      if std.ui.due () then {
        std.ui.frame (ref w) { screen () }
        frames = frames + 1
        if frames == 1 then print "embed: on screen\n"
        if next then step (ref w)
        if state == 1 && !taken && ticks () - since >= hz () * 16 / 10 then {
          std.ui.takekeys (ref w)
          taken = true
          print "embed: the keys back to the home\n"
        }
        if state == 2 && ticks () - since >= hz () * 4 then {
          print "embed: done\n"
          exit 0
        }
        std.ui.again ()
      } else std.ui.handle (try recv w.inbox)
    }
  } else panic "embed: FAILED: no home: run with home=<this cell>\n"
}

-- The clickers' cells, by their places on the line.
const CLICKER u32 = 2

const GCLICKER u32 = 3
const PAPER u64 = 0x3C0028FE286027C9
const INK u64 = 0x3C003C003C003C00
const BUTTON u64 = 0x3C00311B30682FBB

-- What the home shows: 0 cell 2, 1 cell 3 dimmed, 2 nothing; -1 before
-- the first step. next is a click on Next, since the ticks when the state
-- last changed, and taken that the keys came back in state 1.
global state int = -1

global next bool = false
global frames int = 0
global since int = 0
global taken bool = false

-- The next state, and the keys to what it shows.
fn step w ref std.ui.Window = {
  next = false
  state = state + 1
  since = ticks ()
  if state == 0 then {
    std.ui.givekeys w CLICKER
    print "embed: showing cell 2, the keys to it\n"
  } else if state == 1 then {
    std.ui.givekeys w GCLICKER
    print "embed: showing cell 3 dimmed, the keys to it\n"
  } else print "embed: showing nothing\n"
  std.ui.again ()
}

-- A row: the sidebar with Next and what is shown, and the box.
fn screen = {
  let n = std.ui.keys ()
  for i in 0..n { print "embed: key " std.ui.keycodes[i] "\n" }
  std.ui.used n
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = std.ui.FILL, color = PAPER }
  std.ui.open std.ui.Box { w = 240, h = std.ui.FILL, pad = 16, gap = 8 }
  let p = std.ui.press 1 std.ui.Box { w = std.ui.FILL, h = 24, padx = 8, across = std.ui.Center, color = BUTTON }
  std.ui.text "Next" INK
  std.ui.close ()
  if p.clicked && state < 2 then {
    next = true
    std.ui.again ()
  }
  std.ui.text (if state == 0 then "cell 2" else if state == 1 then "cell 3, dimmed" else "nothing") INK
  std.ui.close ()
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, pad = 40 }
  if state == 0 then std.ui.show CLICKER false std.ui.Box { w = 680, h = 480 } else if state == 1 then std.ui.show GCLICKER true std.ui.Box { w = 680, h = 480 }
  std.ui.close ()
  std.ui.close ()
}
