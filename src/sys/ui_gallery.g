-- sys.ui_gallery: what the scene's library draws, a page a feature, with
-- its controls (docs/ui_plan.md 3.11): each step's first caller, the
-- place to tune a detail, and a test whose frames are hashed. A
-- compositor client:
--   ./run.sh incognito=1 compositor=0 gpu=2 frames=2 _build/apps/compositor.g.bin
--     _build/programs/sys/ui_gallery.g.bin _build/apps/gpu.bin
-- python3 tests/ui-gallery.py boots it twice, steps the display's scale
-- from a half to four and says whether each frame's hash is the same in
-- both boots; then it opens the Motion page, moves it, and hashes each
-- at rest. It stays until the instance halts.
-- run: gallery: on screen

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "UI Gallery", about = "What the UI library draws, a page a feature", main = prog main }

fn main = {
  use std.ui
  var w = ui.window ()
  var frames = 0
  loop {
    if ui.due () then {
      ui.frame (ref w) { screen () }
      frames = frames + 1
      if frames == 1 then print "gallery: on screen\n"
    } else ui.handle (try recv w.inbox)
  }
}

-- The colours of Home's design (docs/home.md 2): the chrome, a card on
-- it, ink and grey ink, a selected row, a person's bubble, the chip.
const CHROME u64 = 0x3C00000000000000

const CARD u64 = 0x3C003C003C003C00
const INK u64 = 0x3C00000000000000
const GREY u64 = 0x3666000000000000
const ONCHROME u64 = 0x3C003C003C003C00
const DIMCHROME u64 = 0x36663C003C003C00
const SELECTED u64 = 0x3C002DD02DD02DD0
const BUBBLE u64 = 0x3C00362F362F362F
const CHIP u64 = 0x3C00283D283D283D
const RULE u64 = 0x3C0039C939C939C9

-- A blue and a red, for what has two colours, and the blue at half its
-- opacity.
const BLUE u64 = 0x3C003B3334CD2800

const RED u64 = 0x3C00280030003A00
const HALFBLUE u64 = 0x38003B3334CD2800

-- The page shown, and whether the Motion page's things are moved.
global page int = 0

global moved bool = false

-- The window: the chrome, a title and the pages' names on it, of which a
-- click shows one, and that page on a card.
fn screen = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, h = ui.FILL, color = CHROME, pad = 8, gap = 8 } {
    ui.box ui.Box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 8, across = ui.Center } {
      ui.text "UI Gallery" ONCHROME
      for i in 0..2 {
        let p = ui.press (100 + i) ui.Box { row = true, h = 24, padx = 8, across = ui.Center, color = (if i == page then SELECTED else 0), radius = 3 } {
          ui.text (if i == 0 then "Boxes" else "Motion") (if i == page then ONCHROME else DIMCHROME)
        }
        if p.clicked && page != i then {
          page = i
          ui.again ()
        }
      }
    }
    ui.box ui.Box { w = ui.FILL, h = ui.FILL, color = CARD, radius = 6, pad = 24, gap = 24 } {
      if page == 0 then boxes () else motion ()
    }
  }
}

-- A part of a page: its title over what the caller describes next.
fn heading title str = std.ui.text title INK

-- A row of swatches, which the block describes.
fn swatches body (fn) = std.ui.box std.ui.Box { row = true, w = std.ui.FILL, gap = 16 } { body () }

-- A swatch b with what it shows said under it.
fn swatch b std.ui.Box, said str = {
  use std.ui
  ui.box ui.Box { gap = 6, across = ui.Center } {
    ui.rect b
    ui.text said GREY
  }
}

-- v in decimal.
fn number v int -> buffer 16 byte = {
  var t = buffer 16 byte
  var d = arr 12 byte
  var m = 12
  var x = v
  loop {
    m = m - 1
    d[m] = digit (x % 10)
    x = x / 10
    if x == 0 then break
  }
  for c in d[m..12] { push t c }
  t
}

-- Boxes (docs/ui_plan.md 3.3): corners of every radius from square to a
-- disc, borders inside the edge over the fill, and the pieces of Home's
-- design that are boxes.
fn boxes = {
  use std.ui
  heading "Corners"
  swatches {
    for i in 0..7 {
      let r = if i == 0 then 0 else if i == 1 then 3 else if i == 2 then 6 else if i == 3 then 12 else if i == 4 then 16 else if i == 5 then 24 else 32
      ui.key i
      swatch ui.Box { w = 64, h = 64, color = INK, radius = r } (number r)
    }
    ui.key 7
    swatch ui.Box { w = 128, h = 64, color = INK, radius = 32 } "32"
    ui.key 8
    swatch ui.Box { w = 24, h = 64, color = INK, radius = 32 } "32"
  }
  heading "Borders"
  swatches {
    for i in 0..4 {
      let b = if i == 0 then 1 else if i == 1 then 2 else if i == 2 then 4 else 8
      ui.key i
      swatch ui.Box { w = 64, h = 64, color = CARD, radius = 12, border = b, bordercolor = INK } (number b)
    }
    ui.key 4
    swatch ui.Box { w = 64, h = 64, radius = 12, border = 2, bordercolor = BLUE } "no fill"
    ui.key 5
    swatch ui.Box { w = 64, h = 64, color = RED, radius = 12, border = 8, bordercolor = HALFBLUE } "half"
    ui.key 6
    swatch ui.Box { w = 64, h = 64, color = BLUE, border = 4, bordercolor = INK } "square"
    ui.key 7
    swatch ui.Box { w = 64, h = 64, color = BLUE, radius = 32, border = 4, bordercolor = INK } "disc"
  }
  heading "Home"
  ui.box ui.Box { row = true, w = ui.FILL, gap = 16 } {
    ui.box ui.Box { w = 320, color = CHROME, radius = 6, pad = 8, gap = 0 } {
      row "Crash Reporter" false
      row "City Builder" true
      row "Notes" false
    }
    ui.box ui.Box { w = 320, color = CHROME, radius = 6, pad = 16, gap = 12 } {
      ui.box ui.Box { row = true, w = ui.FILL, along = ui.End } {
        ui.box ui.Box { w = 256, padx = 12, pady = 8, color = BUBBLE, radius = 16 } {
          ui.para "Why does City Builder's memory keep growing?" INK
        }
      }
      ui.box ui.Box { w = ui.FILL, h = 72, color = BUBBLE, radius = 16, pad = 4, gap = 8 } {
        ui.box ui.Box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 6, across = ui.Center, color = CHIP, radius = 12 } {
          ui.icon ui.icons.Circle true
          ui.text "City Builder on MacBook M5" ONCHROME
        }
        ui.box ui.Box { padx = 8 } { ui.text "Let's make something" GREY }
      }
    }
    ui.box ui.Box { gap = 12 } {
      ui.box ui.Box { row = true, gap = 0, color = CARD, radius = 6, border = 1, bordercolor = RULE, pad = 4 } {
        tool ui.icons.BookOpen false
        tool ui.icons.Reload true
        tool ui.icons.Trash false
      }
    }
  }
}

-- A row of Home's sidebar on the chrome, 24 high: the selected one on a
-- box whose corners are 3 round.
fn row said str, selected bool = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 8, across = ui.Center, color = (if selected then SELECTED else 0), radius = 3 } {
    ui.icon ui.icons.Circle true
    ui.text said ONCHROME
  }
}

-- A button of a card's tools, 32 a side, its corners 3 round: the one
-- held down on grey.
fn tool icon std.ui.icons.Icon, held bool = {
  use std.ui
  ui.box ui.Box { w = 32, h = 32, along = ui.Center, across = ui.Center, color = (if held then RULE else 0), radius = 3 } {
    ui.icon icon false
  }
}

-- Motion (docs/ui_plan.md 3.4): a box in a lane for each curve, which a
-- click on Move sends to the lane's other end and the next one back; and
-- a box whose size, corners and color change together by a spring. The
-- scene moves them: this program describes where they are to be and
-- sleeps.
fn motion = {
  use std.ui std.scene
  heading "Curves"
  let p = ui.press 200 ui.Box { row = true, h = 24, padx = 12, across = ui.Center, color = INK, radius = 12 } {
    ui.text "Move" CARD
  }
  if p.clicked then {
    moved = !moved
    ui.again ()
  }
  ui.box ui.Box { w = ui.FILL, gap = 8 } {
    for i in 0..7 {
      let curve = if i < 2 then scene.Spring else if i == 2 then scene.Linear else if i == 3 then scene.Ease else if i == 4 then scene.EaseIn else if i == 5 then scene.EaseOut else scene.EaseInOut
      let said = if i == 0 then "spring" else if i == 1 then "spring, bounce 0.4" else if i == 2 then "linear" else if i == 3 then "ease" else if i == 4 then "ease in" else if i == 5 then "ease out" else "ease in out"
      ui.key i
      ui.box ui.Box { row = true, w = ui.FILL, h = 32, gap = 12, across = ui.Center } {
        ui.box ui.Box { w = 160 } { ui.text said GREY }
        ui.box ui.Box { row = true, w = 480, h = 32, color = BUBBLE, radius = 16, along = (if moved then ui.End else ui.Start) } {
          ui.rect ui.Box { w = 32, h = 32, color = BLUE, radius = 16, curve = curve, duration = 600, bounce = (if i == 1 then f32 0.4 else f32 0) }
        }
      }
    }
  }
  heading "Size, corners and color"
  ui.rect ui.Box { w = (if moved then 240 else 64), h = 64, color = (if moved then RED else BLUE), radius = (if moved then 32 else 6), curve = scene.Spring, duration = 500, bounce = 0.25 }
}
