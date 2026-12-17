-- sys.ui_gallery: what the scene's library draws, a page a feature, with
-- its controls (docs/scene.md 3.11): each feature's first caller, the
-- place to tune a detail, and a test whose frames are hashed. A
-- compositor client:
--   ./run.sh incognito=1 compositor=0 gpu=2 frames=2 _build/apps/compositor.g.bin
--     _build/programs/sys/ui_gallery.g.bin _build/apps/gpu.g.bin
-- python3 tests/ui-gallery.py boots it twice, steps the display's scale
-- from a half to four and says whether each frame's hash is the same in
-- both boots; then it opens the Motion page, moves it, and hashes each
-- at rest. It stays until the instance halts.
-- run: gallery: on screen

fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  let grant = ui.image.gpu (clone w.out)
  let asks, todo = channel Ask 1
  let done, shown = channel Shown 1
  let painting = spawn coro images_painter grant (clone w.out) todo done
  var frames = 0
  loop {
    if ui.due () then {
      let ch = clone w.out
      ui.frame (ref w) { screen (clone ch) }
      frames = frames + 1
      if frames == 1 then print "gallery: on screen\n"
      if page == IMAGES && made != wanted then {
        try send asks Ask { wanted, false, false }
        show (clone w.out) (try recv shown)
        ui.again ()
      }
      if page == LIVE && !nolive && (livemade != livewanted || livesmall != wantsmall) then {
        try send asks Ask { livewanted, true, wantsmall }
        let next = try recv shown
        if next.drawn then {
          live = next.live
          livemade = livewanted
          livesmall = wantsmall
        } else nolive = true
        ui.again ()
      }
    } else ui.handle (try recv w.inbox)
  }
  assert await painting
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
const STRIPE u64 = 0x3C003A663A663A66

-- A dark grey, for a black button the pointer is on.
const DARK u64 = 0x3C00340034003400

-- A blue and a red, for what has two colours, and the blue at half its
-- opacity.
const BLUE u64 = 0x3C003B3334CD2800

const RED u64 = 0x3C00280030003A00
const HALFBLUE u64 = 0x38003B3334CD2800
const HALFRED u64 = 0x3800280030003A00

-- The page shown, and whether the Motion page's things are moved.
global page int = 0

global moved bool = false

-- The pages, and the name of each.
const PAGES int = 17

global menuview int = 0

-- The Images page's place among them, and the Live page's.
const IMAGES int = 13

const LIVE int = 15

fn pagename i int -> str = match i {
  0 => "Boxes"
  1 => "Text"
  2 => "Motion"
  3 => "Sizes"
  4 => "Presence"
  5 => "List"
  6 => "Memo"
  7 => "States"
  8 => "Menus"
  9 => "Scopes"
  10 => "Fields"
  11 => "Canvas"
  12 => "Effects"
  13 => "Images"
  14 => "Backdrop"
  15 => "Live"
  _ => "Blending"
}

-- The Presence page: its chips, each by its number, the number the next
-- one gets, and whether the drawer is out.
global chips buffer 12 int = buffer 12 int

global nextchip int = 0
global drawer bool = false

-- The List page: how many rows the last description ran its block for.
global described int = 0

-- The Memo page: each block's run count and version, and the number
-- of clicks on Rebuild window.
global runs arr 3 int = arr 3 int

global versions arr 3 u64 = arr 3 u64
global rebuilds int = 0

-- The States page: how many times its button was clicked, and how many
-- times the page was described.
global clicks int = 0

global describes int = 0

-- The Menus page: which of its menus are open, the first one's menu of
-- its own too, and the row chosen last, 0 for none yet.
global menuopen bool = false

global moreopen bool = false
global edgeopen bool = false
global chosen int = 0

-- A shadow's black, at about a third.
const SHADE u64 = 0x359A000000000000

-- The window: the section menu on the left and the page on a card.
fn screen ch wchan std.scene.Msg = {
  use std.ui
  let outerpad = 8
  let gap = 8
  let rowh = 24
  let menugap = 4
  let menuh = (PAGES + 1) * rowh + PAGES * menugap
  let scrollmenu = ui.winh < menuh + 2 * outerpad
  let revealpage = scrollmenu && menuview != ui.winh
  menuview = ui.winh
  ui.box { row = true, w = ui.FILL, h = ui.FILL, color = CHROME, pad = outerpad, gap = gap } {
    let menu = ui.count
    ui.box { w = ui.HUG, h = ui.FILL, gap = menugap, scroll = scrollmenu } {
      ui.box { row = true, w = ui.FILL, h = rowh, padx = 8, across = ui.Center } {
        ui.text "UI Gallery" ONCHROME
      }
      for i in 0..PAGES {
        let p = ui.press (100 + i) { row = true, w = ui.FILL, h = rowh, padx = 8, across = ui.Center, color = (if i == page then SELECTED else 0), radius = 3 } {
          if revealpage && i == page then ui.reveal ()
          ui.text (pagename i) (if i == page then ONCHROME else DIMCHROME)
        }
        if p.clicked && page != i then {
          page = i
          ui.again ()
        }
      }
    }
    var pad = 24
    var pagewidth = 0
    if page == 1 || page == 6 then {
      ui.widths true
      let cardwidth = ui.winw - 2 * outerpad - gap - ui.els[menu].w
      if page == 1 && cardwidth < 320 then pad = 6
      pagewidth = ui.max 1 (cardwidth - 2 * pad)
    }
    ui.key (100 + page)
    let viewport = ui.count
    ui.box { row = true, w = ui.FILL, h = ui.FILL, color = CARD, radius = 6, clip = true } {
      let content = ui.count
      ui.box { w = ui.FILL, h = ui.FILL, pad = pad, gap = 24, scroll = page == 0 || page == 6 || page == 16 } {
        match page {
          0 => boxes ()
          1 => textpage (clone ch) pagewidth
          2 => motion ()
          3 => sizes ()
          4 => presence ()
          5 => rows ()
          6 => memos pagewidth
          7 => states ()
          8 => menus ()
          9 => scopes ()
          10 => fields ()
          11 => charts ()
          12 => effects ()
          13 => images ()
          14 => backdrops ()
          15 => lives ()
          16 => blending ()
          _ => wrapping ()
        }
      }
      if page != 1 then {
        ui.widths true
        let width = ui.els[content].hw
        if width > ui.els[content].w then {
          ui.els[content].b.minw = width
          ui.els[viewport].b.scroll = true
        }
      }
    }
  }
}

-- A part of a page: its title over what the caller describes next.
fn heading title str = std.ui.text title INK

-- A row of swatches, which the block describes.
fn swatches body (fn) = std.ui.box { row = true, w = std.ui.FILL, gap = 16 } { body () }

-- A swatch b with what it shows said under it.
fn swatch b std.ui.Box, said str = {
  use std.ui
  ui.box { gap = 6, across = ui.Center } {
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

-- Boxes (docs/scene.md 3.3): corners of every radius from square to a
-- disc, borders inside the edge over the fill, and the pieces of Home's
-- design that are boxes.
fn boxes = {
  use std.ui
  heading "Corners"
  swatches {
    for i in 0..7 {
      let r = match i {
        0 => 0
        1 => 3
        2 => 6
        3 => 12
        4 => 16
        5 => 24
        _ => 32
      }
      ui.key i
      swatch { w = 64, h = 64, color = INK, radius = r } (number r)
    }
    ui.key 7
    swatch { w = 128, h = 64, color = INK, radius = 32 } "32"
    ui.key 8
    swatch { w = 24, h = 64, color = INK, radius = 32 } "32"
  }
  heading "Borders"
  swatches {
    for i in 0..4 {
      let b = match i {
        0 => 1
        1 => 2
        2 => 4
        _ => 8
      }
      ui.key i
      swatch { w = 64, h = 64, color = CARD, radius = 12, border = f32 b, bordercolor = INK } (number b)
    }
    ui.key 4
    swatch { w = 64, h = 64, radius = 12, border = 2, bordercolor = BLUE } "no fill"
    ui.key 5
    swatch { w = 64, h = 64, color = RED, radius = 12, border = 8, bordercolor = HALFBLUE } "half"
    ui.key 6
    swatch { w = 64, h = 64, color = BLUE, border = 4, bordercolor = INK } "square"
    ui.key 7
    swatch { w = 64, h = 64, color = BLUE, radius = 32, border = 4, bordercolor = INK } "disc"
  }
  heading "Home"
  ui.box { row = true, w = ui.FILL, gap = 16 } {
    ui.box { w = 320, color = CHROME, radius = 6, pad = 8, gap = 0 } {
      row "Crash Reporter" false
      row "City Builder" true
      row "Notes" false
    }
    ui.box { w = 320, color = CHROME, radius = 6, pad = 16, gap = 12 } {
      ui.box { row = true, w = ui.FILL, along = ui.End } {
        ui.box { w = 256, padx = 12, pady = 8, color = BUBBLE, radius = 16 } {
          ui.para "Why does City Builder's memory keep growing?" INK
        }
      }
      ui.box { w = ui.FILL, h = 72, color = BUBBLE, radius = 16, pad = 4, gap = 8 } {
        ui.box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 6, across = ui.Center, color = CHIP, radius = 12 } {
          ui.icon ui.icons.Circle true
          ui.text "City Builder on MacBook M5" ONCHROME
        }
        ui.box { padx = 8 } { ui.text "Let's make something" GREY }
      }
    }
    ui.box { gap = 12 } {
      ui.box { row = true, gap = 0, color = CARD, radius = 6, border = 1, bordercolor = RULE, pad = 4 } {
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
  ui.box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 8, across = ui.Center, color = (if selected then SELECTED else 0), radius = 3 } {
    ui.icon ui.icons.Circle true
    ui.text said ONCHROME
  }
}

-- A button of a card's tools, 32 a side, its corners 3 round: the one
-- held down on grey.
fn tool icon std.ui.icons.Icon, held bool = {
  use std.ui
  ui.box { w = 32, h = 32, along = ui.Center, across = ui.Center, color = (if held then RULE else 0), radius = 3 } {
    ui.icon icon false
  }
}

-- Motion (docs/scene.md 3.4): a box in a lane for each curve, which a
-- click on Move sends to the lane's other end and the next one back; and
-- a box whose size, corners and color change together by a spring. The
-- scene moves them: this program describes where they are to be and
-- sleeps.
fn motion = {
  use std.ui std.scene
  if pixelgrid then {
    devicepixels ()
    return
  }
  heading "Curves"
  let p = ui.press 200 { row = true, h = 24, padx = 12, across = ui.Center, color = INK, radius = 12 } {
    ui.text "Move" CARD
  }
  if p.clicked then {
    moved = !moved
    ui.again ()
  }
  ui.box { w = ui.FILL, gap = 8 } {
    for i in 0..7 {
      let curve = if i < 2 then scene.Spring else if i == 2 then scene.Linear else if i == 3 then scene.Ease else if i == 4 then scene.EaseIn else if i == 5 then scene.EaseOut else scene.EaseInOut
      let said = match i {
        0 => "spring"
        1 => "spring, bounce 0.4"
        2 => "linear"
        3 => "ease"
        4 => "ease in"
        5 => "ease out"
        _ => "ease in out"
      }
      ui.key i
      ui.box { row = true, w = ui.FILL, h = 32, gap = 12, across = ui.Center } {
        ui.box { w = 160 } { ui.text said GREY }
        ui.box { row = true, w = 480, h = 32, color = BUBBLE, radius = 16, along = (if moved then ui.End else ui.Start) } {
          ui.rect { w = 32, h = 32, color = BLUE, radius = 16, curve = curve, duration = 600, bounce = (if i == 1 then f32 0.4 else f32 0) }
        }
      }
    }
  }
  heading "Size, corners and color"
  ui.rect { w = (if moved then 240 else 64), h = 64, color = (if moved then RED else BLUE), radius = (if moved then 32 else 6), curve = scene.Spring, duration = 500, bounce = 0.25 }
  if button 207 "Device pixels" then {
    pixelgrid = true
    ui.again ()
  }
}

global pixelgrid bool

-- A long line crosses packet boundaries. The neighbouring rectangles
-- start on odd units, so at fractional scale their shared edges move
-- to the same device pixel as the group scrolls.
fn devicepixels = {
  use std.ui
  if button 208 "Back to curves" then {
    pixelgrid = false
    ui.again ()
  }
  heading "Text and edges on device pixels"
  ui.box { w = 480, h = 99, scroll = true, color = BUBBLE, padx = 5, pady = 3, gap = 5 } {
    ui.text "Scroll this row" INK
    for j in 0..6 {
      ui.key j
      ui.box { gap = 3 } {
        let line = "One line across several packets, with the same glyph spacing."
        if j % 2 == 0 then ui.text line INK else ui.canvas 209 450 16 0 {
          let _ = ui.draw.text 0 0 line INK
        }
        ui.box { row = true } {
          ui.rect { w = 31, h = 7, color = RED }
          ui.rect { w = 47, h = 7, color = BLUE }
          ui.rect { w = 19, h = 7, color = RED }
        }
      }
    }
  }
}

-- A black pill with said on it, keyed k: true when clicked.
fn button k int, said str -> bool = {
  let p = std.ui.press k { row = true, h = 24, padx = 12, across = std.ui.Center, color = INK, radius = 12 } {
    std.ui.text said CARD
  }
  p.clicked
}

-- A share of a row, as b says, with said in its middle.
fn share b std.ui.Box, said str = {
  use std.ui
  var bb = b
  bb.row = true
  bb.along = ui.Center
  bb.across = ui.Center
  bb.radius = 3
  ui.box bb { ui.text said ONCHROME }
}

-- A bubble as wide as its text up to 200 units, where the text wraps.
fn bubble said str = {
  use std.ui
  ui.box { maxw = 200, padx = 12, pady = 8, color = BUBBLE, radius = 16 } { ui.para said INK }
}

-- Sizes (docs/scene.md 3.11): a box's size within its minimum and
-- maximum, whichever way it got it. Shares of a row that stop at a
-- maximum or start from a minimum, the others taking what that leaves;
-- a column no wider than its maximum, placed by its parent's alignment
-- in what it leaves; text that is as wide as it is long up to a width
-- and wraps there; and the same along a column's height.
fn sizes = {
  use std.ui
  heading "Shares of 600 units"
  ui.box { row = true, w = 600, h = 40, gap = 4, pad = 4, color = BUBBLE, radius = 6 } {
    share { w = ui.FILL, h = ui.FILL, maxw = 120, color = BLUE } "at most 120"
    share { w = ui.FILL, h = ui.FILL, color = INK } "what is left"
    share { w = ui.FILL, h = ui.FILL, minw = 280, color = RED } "at least 280"
  }
  heading "At most 320, in the middle, at the end"
  ui.box { row = true, w = 600, h = 40, pad = 4, along = ui.Center, color = BUBBLE, radius = 6 } {
    share { w = ui.FILL, h = ui.FILL, maxw = 320, color = INK } "320"
  }
  ui.box { row = true, w = 600, h = 40, pad = 4, along = ui.End, color = BUBBLE, radius = 6 } {
    share { w = ui.FILL, h = ui.FILL, maxw = 320, color = INK } "320"
  }
  ui.box { row = true, gap = 12, across = ui.Center } {
    heading "As wide as the text, up to 200"
    if button 704 "Line breaks" then {
      page = PAGES
      ui.again ()
    }
  }
  ui.box { row = true, w = 600, gap = 12 } {
    bubble "Short"
    bubble "A little longer"
    bubble "Long enough that it does not fit on one line of two hundred units"
  }
  heading "Shares of 120 units of height"
  ui.box { row = true, gap = 12 } {
    ui.box { w = 160, h = 120, gap = 4, pad = 4, color = BUBBLE, radius = 6 } {
      share { w = ui.FILL, h = ui.FILL, maxh = 24, color = BLUE } "at most 24"
      share { w = ui.FILL, h = ui.FILL, color = INK } "what is left"
    }
    ui.box { w = 160, h = 120, gap = 4, pad = 4, along = ui.Center, color = BUBBLE, radius = 6 } {
      share { w = ui.FILL, h = ui.FILL, maxh = 48, color = INK } "in the middle"
    }
    ui.box { w = 160, minh = 120, pad = 4, color = BUBBLE, radius = 6 } {
      share { w = ui.FILL, h = 24, color = RED } "at least 120"
    }
  }
}

-- Presence (docs/scene.md 3.4, 3.11): what comes into a description
-- comes in from somewhere, and what leaves it goes out to somewhere, by
-- its box's curve, and the boxes beside it move to their new places by
-- theirs. The scene moves all of it: a chip that left is not described
-- again, and goes when it has slid out under the lane's clip.
fn presence = {
  use std.ui
  if nextchip == 0 then {
    for c in 1..4 { push chips c }
    nextchip = 4
  }
  heading "Chips"
  ui.box { row = true, gap = 8 } {
    if button 300 "Add" && chips.len < 12 then {
      push chips nextchip
      nextchip = nextchip + 1
      ui.again ()
    }
    if button 301 "Remove the first" && chips.len > 0 then {
      var rest = buffer 12 int
      for i in 1..chips.len { push rest chips[i] }
      chips = rest
      ui.again ()
    }
  }
  ui.box { row = true, w = 720, h = 48, pad = 8, gap = 8, color = BUBBLE, radius = 6, clip = true } {
    for c in chips {
      ui.key c
      ui.box { row = true, w = 48, h = 32, along = ui.Center, across = ui.Center, color = BLUE, radius = 16, curve = std.scene.Spring, duration = 400, bounce = 0.2, entery = 48, exity = 48 } {
        ui.text (number c) ONCHROME
      }
    }
  }
  heading "A drawer"
  if button 302 (if drawer then "Close" else "Open") then {
    drawer = !drawer
    ui.again ()
  }
  ui.box { row = true, w = 720, h = 120, color = BUBBLE, radius = 6, clip = true } {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 12 } {
      ui.para "The drawer comes in from the right edge of this box and goes out to it, under the box's clip." INK
    }
    if drawer then {
      ui.key 1
      ui.box { w = 240, h = ui.FILL, pad = 12, color = CHROME, curve = std.scene.EaseOut, duration = 250, enterx = 240, exitx = 240 } {
        ui.text "Drawer" ONCHROME
      }
    }
  }
}

-- List (docs/scene.md 3.11): ten thousand rows, of which the block is
-- run for those in view and a few beside them. The line under it says
-- for how many. Its scrollbar is the scene's (3.9): the wheel shows it,
-- and the pointer drags its thumb. Under it a row that scrolls
-- sideways, whose bar lies along its lower edge.
fn rows = {
  use std.ui
  heading "Ten thousand rows"
  described = 0
  ui.list 1 { w = 480, h = ui.FILL, color = BUBBLE, radius = 6, pady = 4 } 10000 24 { i =>
    described = described + 1
    ui.box { row = true, padx = 12, gap = 12, across = ui.Center, color = (if i % 2 == 1 then STRIPE else 0) } {
      ui.box { w = 48 } { ui.text (number i) GREY }
      ui.text "A row of the list" INK
    }
  }
  ui.box { row = true, gap = 6 } {
    ui.text (number described) INK
    ui.text "rows described" GREY
  }
  ui.box { row = true, w = 480, h = 56, scroll = true, gap = 8, pad = 8, color = BUBBLE, radius = 6 } {
    for i in 0..40 {
      ui.box { w = 64, h = ui.FILL, along = ui.Center, across = ui.Center, color = STRIPE, radius = 3 } {
        if i == 0 then ui.text "Sideways" INK else ui.text (number i) INK
      }
    }
  }
}

-- Memo (docs/scene.md 3.11): three blocks reused across descriptions.
-- Changing one version runs that block again.
fn memos width int = {
  use std.ui
  heading "Memoized blocks"
  ui.box { w = width } {
    ui.para "Rebuilding the window reuses blocks whose versions stay the same. Change a block's version to run it again." INK
  }
  ui.box { row = true, gap = 16 } {
    for k in 0..3 {
      ui.box { gap = 8 } {
        ui.memo k versions[k] { w = 180, h = 72, pad = 12, gap = 6, color = BUBBLE, radius = 6 } {
          runs[k] = runs[k] + 1
          ui.text "Times this block ran" INK
          ui.text (number runs[k]) INK
        }
        if button (310 + k) "Change version" then {
          versions[k] = versions[k] + 1
          ui.again ()
        }
      }
    }
  }
  ui.box { row = true, gap = 8, across = ui.Center } {
    if button 320 "Rebuild window" then {
      rebuilds = rebuilds + 1
      ui.again ()
    }
    ui.text "Rebuild button clicks" INK
    ui.text (number rebuilds) INK
  }
}

-- States (docs/scene.md 3.9): a button and a row that look one way
-- while the pointer is on them and another while a button holds them.
-- The scene shows it: the program says the looks once, and is not told
-- of the pointer's coming and going, so the count of descriptions
-- stands while the pointer moves between the two. The button goes from
-- one look to the next by its curve; the row's label and icon turn
-- white with it at once.
fn states = {
  use std.ui
  describes = describes + 1
  heading "Hover and press, shown by the scene"
  ui.box { row = true, gap = 12, across = ui.Center } {
    let p = ui.press 400 { row = true, h = 24, padx = 12, across = ui.Center, color = INK, hover = DARK, pressed = BLUE, radius = 12, curve = std.scene.EaseOut, duration = 150 } {
      ui.text "Press" CARD
    }
    if p.clicked then {
      clicks = clicks + 1
      ui.again ()
    }
    ui.press 401 { row = true, h = 24, padx = 8, gap = 6, across = ui.Center, color = BUBBLE, hover = RULE, pressed = INK, radius = 3 } {
      ui.icon ui.icons.Circle false
      ui.states 0 1
      ui.text "A row" INK
      ui.states 0 CARD
    }
  }
  ui.box { row = true, gap = 6 } {
    ui.text (number clicks) INK
    ui.text "clicks," GREY
    ui.text (number describes) INK
    ui.text "descriptions of this page" GREY
  }
}

-- Menus (docs/scene.md 3.9): a box's shadow, the Gaussian of its shape,
-- by its blur and how far down it lies; and menus, each a box on a
-- surface of the scene that hangs from the button that opens it, over
-- everything and out of every clip. A press outside one, Escape, or
-- another menu ends it, which the compositor does and tells: the page
-- only says which are open. The first has a menu of its own on its last
-- row, to that row's right. The second hangs from a button at the
-- window's right edge and is wider than what is left there: the
-- compositor keeps it on the display.
fn menus = {
  use std.ui
  heading "Shadows"
  ui.box { row = true, w = ui.FILL, gap = 56, pady = 8 } {
    for i in 0..5 {
      let blur = match i {
        0 => 1
        1 => 2
        2 => 4
        3 => 8
        _ => 16
      }
      ui.key i
      swatch { w = 64, h = 64, color = CARD, radius = 12, shadow = f32 blur, shadowcolor = INK } (number blur)
    }
    ui.key 5
    swatch { w = 64, h = 64, color = CARD, radius = 12, shadow = 8, shadowy = 6, shadowcolor = SHADE } "8, 6 down"
    ui.key 6
    swatch { w = 64, h = 64, color = CARD, radius = 32, shadow = 8, shadowy = 6, shadowcolor = SHADE } "disc"
    ui.key 7
    swatch { w = 64, h = 64, color = BLUE, shadow = 12, shadowcolor = BLUE } "glow"
  }
  heading "Menus"
  ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Center } {
    let p = ui.press 500 { row = true, h = 24, padx = 12, across = ui.Center, color = (if menuopen then DARK else INK), hover = DARK, radius = 3 } { _ =>
      ui.text "Open a menu" CARD
      ui.menu 1 (ref menuopen) { w = 200, pady = 4, color = SELECTED, radius = 6, shadow = 10, shadowy = 4, shadowcolor = SHADE } {
        for i in 0..3 {
          if item (510 + i) (if i == 0 then "First" else if i == 1 then "Second" else "Third") then choose (i + 1)
        }
        ui.box { w = ui.FILL, pady = 4 } { ui.rule CHROME }
        let more = ui.press 520 { row = true, w = ui.FILL, h = 28, padx = 8, across = ui.Center, radius = 3, hover = DARK } { _ =>
          ui.text "More" ONCHROME
          ui.menu 2 (ref moreopen) { w = 160, pady = 4, color = SELECTED, radius = 6, shadow = 10, shadowy = 4, shadowcolor = SHADE } {
            for i in 0..2 {
              if item (530 + i) (if i == 0 then "Fourth" else "Fifth") then choose (i + 4)
            }
          }
        }
        if more.clicked then {
          moreopen = true
          ui.again ()
        }
      }
    }
    if p.clicked then {
      menuopen = true
      moreopen = false
      ui.again ()
    }
    ui.box { row = true, gap = 6 } {
      ui.text "chosen:" GREY
      ui.text (match chosen {
        0 => "none"
        1 => "First"
        2 => "Second"
        3 => "Third"
        4 => "Fourth"
        5 => "Fifth"
        _ => "Wide"
      }) INK
    }
    ui.rect { w = ui.FILL }
    let edge = ui.press 501 { row = true, h = 24, padx = 12, across = ui.Center, color = (if edgeopen then DARK else INK), hover = DARK, radius = 3 } { _ =>
      ui.text "At the edge" CARD
      ui.menu 3 (ref edgeopen) { w = 320, pady = 4, color = SELECTED, radius = 6, shadow = 10, shadowy = 4, shadowcolor = SHADE } {
        if item 540 "Wider than the room to its right" then choose 6
      }
    }
    if edge.clicked then {
      edgeopen = true
      ui.again ()
    }
  }
}

-- A row of a menu that says said, keyed k: true when clicked.
fn item k int, said str -> bool = {
  use std.ui
  let p = ui.press k { row = true, w = ui.FILL, h = 28, padx = 8, across = ui.Center, radius = 3, hover = DARK } {
    ui.text said ONCHROME
  }
  p.clicked
}

-- Row n of a menu was chosen: every menu closes.
fn choose n int = {
  chosen = n
  menuopen = false
  moreopen = false
  edgeopen = false
  std.ui.again ()
}

-- ---- Canvas ----

-- The Canvas page: which data its chart shows, how many times the
-- chart was drawn, and whether it is moved aside.
global chartdata int = 1

global chartdrawn int = 0
global chartaside bool = false

-- How many values the chart shows.
const SAMPLES int = 48

-- Value i of data seed, 5 to 100: a walk that a small generator steps.
fn sample seed int, i int -> int = {
  var s = seed * 7919 + 17
  var v = 50
  for _ in 0..i + 1 {
    s = (s * 1103515245 + 12345) % 2147483648
    v = v + s / 65536 % 33 - 16
    if v < 5 then v = 5
    if v > 100 then v = 100
  }
  v
}

-- The chart of data seed, 560 by 220: three lines across with what
-- each stands for, a bar a value, a dot over each bar at the mean of
-- the four values up to it, and what the bars and dots are.
fn chart seed int = {
  use std.ui.draw
  for q in 0..3 {
    let y = f32 (190 - q * 80)
    draw.box 32 y 528 1 0 RULE
    let _ = draw.text 0 (y - 8) (if q == 0 then "0" else if q == 1 then "50" else "100") GREY
  }
  var sum = 0
  for i in 0..SAMPLES {
    let v = sample seed i
    let h = 1.6 * f32 v
    draw.box (f32 (34 + i * 11)) (190 - h) 8 h 2 BLUE
    sum = sum + v
    if i >= 4 then sum = sum - sample seed (i - 4)
    let n = if i < 4 then i + 1 else 4
    let mean = f32 sum / f32 n
    draw.box (f32 (35 + i * 11)) (187 - mean * 1.6) 6 6 3 RED
  }
  draw.box 34 204 8 8 2 BLUE
  let wide = draw.text 48 200 "A value" INK
  draw.box (f32 (65 + wide)) 205 6 6 3 RED
  let _ = draw.text (f32 (77 + wide)) 200 "The mean of four" INK
}

-- Canvas (docs/scene.md 3.6): a rectangle its block draws in freely.
-- The chart's lines, bars, dots and labels are no elements and no
-- nodes: the canvas is one node, and they are its display list, which
-- the scene paints. The block is run when the canvas's version is not
-- what it was drawn with, here the number of its data, so moving the
-- chart draws nothing anew: Move puts a spacer before the box the
-- chart is in, and that box goes to its new place by its curve.
fn charts = {
  use std.ui
  heading "A chart, drawn on a canvas"
  ui.box { row = true, gap = 12, across = ui.Center } {
    if button 600 "New data" then {
      chartdata = chartdata + 1
      ui.again ()
    }
    if button 601 (if chartaside then "Move back" else "Move") then {
      chartaside = !chartaside
      ui.again ()
    }
    ui.text "Drawn" GREY
    ui.text (number chartdrawn) INK
    ui.text (if chartdrawn == 1 then "time" else "times") GREY
  }
  ui.box { row = true } {
    ui.rect { w = (if chartaside then 120 else 0) }
    ui.box { curve = std.scene.EaseOut, duration = 300 } {
      ui.canvas 610 560 220 (u64 chartdata) {
        chartdrawn = chartdrawn + 1
        chart chartdata
      }
    }
  }
}

-- ---- Effects ----

-- The Effects page: whether its agent is still at work, and how many
-- times the page was described.
global waiting bool = true

global effectsdescribed int = 0

-- A line of a text not there yet: a grey bar w wide.
fn bar w int = std.ui.rect { w = w, h = 10, radius = 5, color = GREY }

-- Effects (docs/scene.md 3.7): what waits shimmers. The scene keeps
-- the time and draws the frames, so the page is described once and the
-- program sleeps while the wave goes over it: the count does not grow.
-- A text of several rows and the bars beside a disc show one wave, a
-- band where it is on each. With the agent's answer nothing shimmers,
-- and the display rests.
fn effects = {
  use std.ui
  effectsdescribed = effectsdescribed + 1
  heading "A shimmer, on what waits"
  ui.box { row = true, gap = 12, across = ui.Center } {
    if button 700 (if waiting then "Answer" else "Wait") then {
      waiting = !waiting
      ui.again ()
    }
    ui.text "Described" GREY
    ui.text (number effectsdescribed) INK
    ui.text (if effectsdescribed == 1 then "time" else "times") GREY
  }
  if !waiting then {
    ui.text "The agent answered." INK
    return
  }
  ui.shimmer {
    ui.text "The agent: reading what you wrote" INK
    ui.box { w = 440 } {
      ui.para "A text that waits shimmers as one, however long. Each of its rows shows the same wave, a band at the same place in every row, and the rows are not told apart." GREY
    }
    ui.box { row = true, gap = 12, across = ui.Center } {
      ui.rect { w = 40, h = 40, radius = 20, color = GREY }
      ui.box { gap = 8 } {
        bar 280
        bar 360
        bar 200
      }
    }
  }
}

-- ---- Images ----

-- The Images page: the image it shows, which one of those it has
-- made that is, 0 for none yet, and which one it wants.
global shot std.ui.image.Image

global made int = 0
global wanted int = 1

-- Whether the image shown was drawn by the gallery's GPU device.
global bygpu bool = false

-- The image's size in pixels.
const PW int = 256

const PH int = 160

-- A channel's byte of v, of 255, three quarters of it in a dark square.
fn shade v int, dark bool -> byte = byte (if dark then v * 3 / 4 else v)

-- The page's image number n as the program fills it: red grows to
-- the right and green downward, blue steps with each image, and
-- squares of 16 pixels are darker in turn, the other ones in the next
-- image.
fn fill px view byte, n int = {
  for y in 0..PH {
    for x in 0..PW {
      let dark = (x / 16 + y / 16 + n) % 2 == 0
      let i = (y * PW + x) * 4
      px[i] = shade (x * 255 / (PW - 1)) dark
      px[i + 1] = shade (y * 255 / (PH - 1)) dark
      px[i + 2] = shade (n * 64 % 256) dark
      px[i + 3] = 255
    }
  }
}

-- The image's shader, src/sys/ui_gallery.wgsl.
const IMAGE_SHADER str = blob "3MCLPsgwXnCPR77PZa5J1aD1ik693kJGrBPkWViNcur6"

-- The shader's uniform: which image, and its size in pixels.
type Step = rec
  n u32,
  w u32,
  h u32,
  pad u32

-- What the gallery draws its image with on a GPU stream of its own
-- (std.ui.image.gpu): its device's queue, the pipeline of IMAGE_SHADER
-- with the uniform that says which image, and the texture it renders
-- into and reads back. The second pipeline is the same shader into a
-- texture of the format a shared one has (std.wgpu.shared), for the
-- Live page. ok is false for one that draws nothing.
type Painter = rec
  ok bool,
  queue std.wgpu.Queue,
  pipeline std.wgpu.RenderPipeline,
  group std.wgpu.BindGroup,
  livepipeline std.wgpu.RenderPipeline,
  livegroup std.wgpu.BindGroup,
  uniform std.wgpu.Buffer,
  target std.ui.image.Drawn

-- What the window asks of the painter: image n of the Images page, or,
-- with live, picture n on the Live page's texture, the small one or
-- not.
type Ask = rec n int, live bool, small bool

-- The painter's answer. To an image's ask: the image it made and sent,
-- and whether the GPU drew it. To a live one: the texture the picture
-- was drawn on and presented, or drawn false when no GPU device draws.
type Shown = rec image std.ui.image.Image, drawn bool, live std.wgpu.shared.Shared

-- The Live page's texture as the painter has it: the shared texture and
-- the view it renders into.
type Canvas = rec made bool, shared std.wgpu.shared.Shared, view std.wgpu.TextureView

-- The gallery's painter, beside its window: for each ask that comes
-- on todo it makes that image, sends it on the scene's channel ch, and
-- says on done which it is. With the two ends of a GPU stream in grant
-- it draws with a GPU device of its own (std.wgpu.connect), which it
-- asks for at the first ask, and without it fills the pixels
-- itself. It is another coroutine than the
-- window's, since a description is not made inside the block a GPU
-- stream runs (docs/lang.md, E022: a block shrinks no global).
--
-- A live ask's picture it draws on a texture it shares and presents
-- (std.wgpu.shared), which the window then shows: nothing is read back
-- or sent. The texture is of PW by PH pixels or, small, of half that
-- each way, and one of another size than the ask's is let go for a new
-- one, which the canvas shows from the window's next description; until
-- then the canvas has the old one's last picture.
fn images_painter grant std.wgpu.Grant, ch wchan std.scene.Msg, todo rchan Ask, done wchan Shown = {
  use std.wgpu std.ui.image
  var g = grant
  if let tx = g.tx then if let rx = g.rx then wgpu.connect tx rx false { gpu =>
    var p = Painter { }
    var ready = false
    var canvas = Canvas { }
    for a in todo {
      if !ready then {
        p = painter gpu
        ready = true
      }
      if a.live then {
        if !p.ok then {
          try send done Shown { }
          continue
        }
        let w = if a.small then PW / 2 else PW
        let h = if a.small then PH / 2 else PH
        if !canvas.made || int canvas.shared.width != w then {
          if canvas.made then {
            wgpu.texture_view.release gpu canvas.view
            wgpu.texture.release gpu canvas.shared.texture
          }
          let made = wgpu.shared.make gpu p.target.device (u32 w) (u32 h)
          canvas = Canvas { true, made, wgpu.texture.createview gpu made.texture }
        }
        render gpu (ref p) true canvas.view a.n w h
        wgpu.shared.present gpu canvas.shared
        try send done Shown { drawn = true, live = canvas.shared }
        continue
      }
      let object = try memcreate (PW * PH * 4)
      let px = try map object
      let drawn = p.ok && paint gpu (ref p) px a.n
      if !drawn then fill px a.n
      try send done Shown { image = image.send (clone ch) (clone object) px PW PH, drawn = drawn }
    }
  }
  for a in todo {
    if a.live then {
      try send done Shown { }
      continue
    }
    let object = try memcreate (PW * PH * 4)
    let px = try map object
    fill px a.n
    try send done Shown { image = image.send (clone ch) (clone object) px PW PH }
  }
}

-- The painter on the gallery's stream g, made once. It draws nothing
-- when the adapter does not, as that of a host without a GPU.
fn painter g ref std.wgpu.Gpu -> Painter = {
  use std.wgpu
  let adapter = try wgpu.requestadapter g
  if adapter.backend == wgpu.BACKEND_NULL then return Painter { }
  let dev = try wgpu.adapter.requestdevice g adapter
  painteron g dev (wgpu.device.getqueue g dev)
}

-- The painter on a device of stream g and its queue.
fn painteron g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue -> Painter = {
  use std.wgpu std.wgpu.device
  let module = device.createshadermodule g dev IMAGE_SHADER
  var buffers = arr 1 wgpu.VertexBufferLayout
  var attributes = arr 1 wgpu.VertexAttribute
  var targets = arr 1 wgpu.ColorTargetState
  let desc = wgpu.RenderPipelineDescriptor { vertex = module, fragment = module }
  let uniform = device.createbuffer g dev wgpu.BufferDescriptor { 16, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  var entries = arr 1 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 16 }
  var pipelines = arr 2 wgpu.RenderPipeline
  var groups = arr 2 wgpu.BindGroup
  for f in 0..2 {
    targets[0] = wgpu.ColorTargetState { format = (if f == 0 then wgpu.FORMAT_RGBA8UNORM else wgpu.FORMAT_RGBA16FLOAT), writemask = wgpu.COLOR_WRITE_ALL }
    pipelines[f] = device.createrenderpipeline g dev desc "vs" buffers[0..0] attributes[0..0] "fs" targets[0..1]
    groups[f] = device.createbindgroup g dev (wgpu.render_pipeline.getbindgrouplayout g pipelines[f] 0) entries[0..1]
  }
  Painter { true, queue, pipelines[0], groups[0], pipelines[1], groups[1], uniform, std.ui.image.drawn g dev queue PW PH }
}

-- The page's image number n drawn by the shader into p's texture and
-- read back into px: the bytes fill makes (tests.gpu_ask compares
-- them). False when the pixels did not come back.
fn paint g ref std.wgpu.Gpu, p ref Painter, px view byte, n int -> bool = {
  render g p false p.target.view n PW PH
  std.ui.image.pixels g (ref p.target) px[0..PW * PH * 4]
}

-- Image number n of w by h pixels drawn by the shader into view: a
-- view of p's own texture, or, with live, of a shared one.
fn render g ref std.wgpu.Gpu, p ref Painter, live bool, view std.wgpu.TextureView, n int, w int, h int = {
  use std.wgpu std.wgpu.render_pass
  wgpu.queue.writebuffer g p.queue p.uniform 0 (encode Step { u32 n, u32 w, u32 h, 0 })
  let encoder = wgpu.device.createcommandencoder g p.target.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g encoder attachments[0..1]
  render_pass.setpipeline g pass (if live then p.livepipeline else p.pipeline)
  render_pass.setbindgroup g pass 0 (if live then p.livegroup else p.group)
  render_pass.draw g pass 3 1 0 0
  render_pass.end g pass
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g p.queue commands
  wgpu.command_buffer.release g commands
  render_pass.release g pass
  wgpu.command_encoder.release g encoder
}

-- The image the painter made and sent is the page's from here, after
-- the description that asked for it, and the window is described again
-- with it. The one before is let go, which the compositor keeps until
-- the frame that shows the new one in its place. Every fourth image
-- has the same bytes, and the same bytes are one image, which one
-- release lets go: so the one before is let go only when the new one
-- is another, as it is not after four clicks read in one description.
fn show ch wchan std.scene.Msg, next Shown = {
  if made != 0 && !std.scene.samename shot.name next.image.name then std.ui.image.release ch shot
  shot = next.image
  made = wanted
  bygpu = next.drawn
}

-- Images (docs/scene.md 3.6): an image of the program's
-- own, drawn with its own GPU device where it has a stream and read
-- back, its pixels in a Memory object the compositor reads. One image
-- is drawn three times: a pixel a unit, at half that, and wider than
-- it is. Next asks for another: the page shows this one until the next
-- is made, after the description, and lets this one go then.
fn images = {
  use std.ui
  heading "An image of the program's own"
  ui.box { row = true, gap = 12, across = ui.Center } {
    if button 1300 "Next" then {
      wanted = wanted + 1
      ui.again ()
    }
    ui.text "Image" GREY
    ui.text (number made) INK
    if made != 0 then ui.text (if bygpu then "drawn by the gallery's GPU device" else "filled by the program") GREY
  }
  if made != 0 then ui.box { row = true, gap = 24 } {
    ui.image.draw shot PW PH
    ui.image.draw shot (PW / 2) (PH / 2)
    ui.image.draw shot 320 80
  }
  ui.box { w = 440 } {
    ui.para "The gallery draws the pixels with a GPU device of its own, on a stream the compositor vouched for, reads them back and sends them once. With no such stream it fills them itself, to the same bytes. The compositor draws them in each box that names the image, at the box's size, until the program lets the image go." GREY
  }
}

-- ---- Live ----

-- The Live page: the texture it shows, which picture of those the
-- gallery drew on it that is, 0 for none yet, and which it wants;
-- whether that texture is the small one, and whether the page wants
-- it so; and nolive, that no GPU device draws for the gallery.
global live std.wgpu.shared.Shared

global livemade int = 0
global livewanted int = 1
global livesmall bool = false
global wantsmall bool = false
global nolive bool = false

-- Live (docs/scene.md 3.6): a canvas that shows a texture
-- the gallery draws with its own GPU device, as it draws it. Nothing
-- is read back: the picture goes from the gallery's device to the
-- compositor's on the GPU (std.wgpu.shared, std.ui.image.show). Next
-- draws another picture on the texture, which the canvas shows with
-- no description. Smaller has the gallery draw on a texture of half
-- the pixels each way in the same canvas, so that a square of the
-- picture is twice as large there, and Larger has the first size
-- again.
fn lives = {
  use std.ui
  heading "A texture the program draws, shown as drawn"
  ui.box { row = true, gap = 12, across = ui.Center } {
    if button 1400 "Next" then {
      livewanted = livewanted + 1
      ui.again ()
    }
    if button 1401 (if wantsmall then "Larger" else "Smaller") then {
      wantsmall = !wantsmall
      ui.again ()
    }
    ui.text "Picture" GREY
    ui.text (number livemade) INK
    if livemade != 0 then ui.text (if livesmall then "on a texture of 128 by 80 pixels" else "on a texture of 256 by 160 pixels") GREY
    if nolive then ui.text "no GPU device draws for the gallery" GREY
  }
  if livemade != 0 then ui.image.show live PW PH
  ui.box { w = 440 } {
    ui.para "The gallery draws on a texture of its own GPU device and says when a picture is drawn. The compositor has a texture of its device that shows it, and the host passes each picture from the one to the other on the GPU: no pixel is read back, and a new picture needs no description. A canvas shows the whole texture, whatever the size of either." GREY
  }
}

-- ---- Backdrop ----

-- The Backdrop page: whether its bar of glass is faded.
global misted bool = false

-- A white and a black at a third, for a pane's tint, and a white at a
-- half for its edge.
const FROST u64 = 0x35553C003C003C00

const SMOKE u64 = 0x3555000000000000
const EDGE u64 = 0x38003C003C003C00

-- What the page's glass is over, w by h: stripes 16 wide, red, white,
-- blue and black in turn, and a line of text under them.
fn stripes w int, h int = {
  use std.ui
  ui.box { w = w, h = h, radius = 6, clip = true, color = BUBBLE } {
    ui.box { row = true, w = ui.FILL, h = h - 32 } {
      for i in 0..w / 16 {
        ui.rect { w = 16, h = ui.FILL, color = (if i % 4 == 0 then RED else if i % 4 == 1 then CARD else if i % 4 == 2 then BLUE else INK) }
      }
    }
    ui.box { row = true, w = ui.FILL, h = 32, padx = 8, across = ui.Center } {
      ui.text "Sharp under glass" INK
    }
  }
}

-- The stripes with a pane of glass, b at 128 by 64, over their middle,
-- and said under them.
fn glazed b std.ui.Box, said str = {
  use std.ui
  ui.box { gap = 6, across = ui.Center } {
    ui.box { h = 96, gap = -80, across = ui.Center } {
      stripes 160 96
      var pane = b
      pane.w = 128
      pane.h = 64
      ui.rect pane
    }
    ui.text said GREY
  }
}

-- Backdrop (docs/scene.md 3.8): a box whose fill is what the display
-- shows under it, blurred, which the compositor makes of the frame as
-- it stands when the box is drawn. A wider blur; a tint over it, round
-- corners and an edge; and a bar of glass over a list that scrolls
-- under it, which fades by a curve with what it says: the bar's fade
-- is on the glass and on its text, each.
fn backdrops = {
  use std.ui
  heading "Glass: what is under a box, blurred"
  swatches {
    glazed { backdrop = 2 } "By 2 units"
    glazed { backdrop = 8 } "By 8"
    glazed { backdrop = 24 } "By 24"
    glazed { backdrop = 64 } "By 64, the most"
  }
  heading "A tint, round corners and an edge"
  swatches {
    glazed { backdrop = 8, color = FROST, radius = 12 } "Frosted"
    glazed { backdrop = 8, color = SMOKE, radius = 12 } "Smoked"
    glazed { backdrop = 8, color = FROST, radius = 32, border = 1, bordercolor = EDGE } "With an edge"
  }
  heading "A bar of glass over what scrolls, which fades"
  ui.box { row = true, gap = 16, across = ui.Center } {
    if button 520 (if misted then "Show" else "Fade") then {
      misted = !misted
      ui.again ()
    }
    ui.box { w = 320, h = 128, gap = -128 } {
      ui.box { w = ui.FILL, h = 128, radius = 6, scroll = true, color = BUBBLE } {
        for i in 0..24 {
          ui.box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 8, across = ui.Center, color = (if i % 2 == 0 then STRIPE else RULE) } {
            ui.rect { w = 12, h = 12, radius = 6, color = (if i % 3 == 0 then RED else BLUE) }
            ui.text "A row under the bar" INK
          }
        }
      }
      ui.box { row = true, w = ui.FILL, h = 32, padx = 8, across = ui.Center, backdrop = 6, color = FROST, radius = 6, square = ui.BOTTOM, fade = (if misted then 0.7 else 0), curve = std.scene.EaseOut, duration = 300 } {
        ui.text "A bar of glass" INK
      }
    }
  }
}

-- ---- Scopes ----

-- The Scopes page: whether its card is faded.
global dimmed bool = false

-- A red square and a blue one over its right half, in a box that is
-- faded by fade, with said under them.
fn pair red u64, blue u64, fade f32, said str = {
  use std.ui
  ui.box { gap = 6, across = ui.Center } {
    ui.box { row = true, gap = -24, fade = fade } {
      ui.rect { w = 48, h = 48, color = red, radius = 6 }
      ui.rect { w = 48, h = 48, color = blue, radius = 6 }
    }
    ui.text said GREY
  }
}

-- Scopes (docs/scene.md 3.5): a box's fade takes of the box and of
-- what is in it as of one thing, so the square behind does not show
-- through the one in front where a fade is over both, as it does where
-- each is at half; two that are apart are each faded, which looks the
-- same and needs no picture of the two. A card fades by its curve. And
-- a box that clips or scrolls, clips to its round corners, one inside
-- another to both.
fn scopes = {
  use std.ui
  heading "A fade, of what overlaps as of one thing"
  swatches {
    pair HALFRED HALFBLUE 0 "Each at half"
    pair RED BLUE 0.5 "Faded by half"
    pair HALFRED HALFBLUE 0.5 "Each at half, faded by half"
    ui.box { gap = 6, across = ui.Center } {
      ui.box { row = true, gap = 8, fade = 0.5 } {
        ui.rect { w = 32, h = 48, color = RED, radius = 6 }
        ui.rect { w = 32, h = 48, color = BLUE, radius = 6 }
      }
      ui.text "Apart, faded by half" GREY
    }
  }
  heading "A fade by a curve"
  ui.box { row = true, gap = 16, across = ui.Center } {
    if button 500 (if dimmed then "Show" else "Fade") then {
      dimmed = !dimmed
      ui.again ()
    }
    ui.box { row = true, h = 40, padx = 12, gap = 8, across = ui.Center, color = BUBBLE, radius = 6, fade = (if dimmed then 0.8 else 0), curve = std.scene.EaseOut, duration = 300 } {
      ui.icon ui.icons.Circle false
      ui.text "A card that fades as one" INK
    }
  }
  heading "A clip with round corners"
  swatches {
    ui.box { gap = 6, across = ui.Center } {
      ui.box { w = 96, h = 64, radius = 16, clip = true, color = BUBBLE } {
        ui.rect { w = ui.FILL, h = 16, color = RED }
        ui.rect { w = ui.FILL, h = 32 }
        ui.rect { w = ui.FILL, h = 16, color = BLUE }
      }
      ui.text "A box that clips" GREY
    }
    ui.box { gap = 6, across = ui.Center } {
      ui.box { w = 96, h = 64, radius = 16, scroll = true, color = BUBBLE } {
        for i in 0..8 {
          ui.rect { w = ui.FILL, h = 16, color = (if i % 2 == 0 then STRIPE else RULE) }
        }
      }
      ui.text "One that scrolls" GREY
    }
    ui.box { gap = 6, across = ui.Center } {
      ui.box { w = 96, h = 64, radius = 32, clip = true, color = BUBBLE, pad = 8 } {
        ui.box { w = ui.FILL, h = ui.FILL, radius = 12, clip = true } {
          ui.rect { w = ui.FILL, h = ui.FILL, color = BLUE }
        }
      }
      ui.text "One inside another" GREY
    }
  }
}

-- ---- Fields ----

-- A field's box while its field has the keys.
const KEYED u64 = 0x3C003B9A3A6639C3

-- The Fields page's three fields, each a record and the text it edits,
-- which is the gallery's; what the gallery keeps of what a field copied
-- or cut, which is its own clipboard; the note last sent; and that the
-- field of many lines takes the keys at its next description.
global line std.ui.Field = std.ui.Field { }

global linetext arr 256 byte = arr 256 byte
global secret std.ui.Field = std.ui.Field { flags = std.ui.FIELD_SECRET }
global secrettext arr 32 byte = arr 32 byte
global note std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI | std.ui.FIELD_ENTER }
global notetext arr 65536 byte = arr 65536 byte
global clip buffer 256 byte = buffer 256 byte
global sent buffer 1027 byte = buffer 1027 byte
global tonote bool = false

-- What a field's copy or cut gave, kept as the gallery's clipboard:
-- false, and nothing kept, when it is more than the clipboard holds,
-- so that a cut takes out only what a paste can put back.
fn keep text str -> bool = {
  if text.len > 256 then return false
  trim clip
  for i in 0..text.len { push clip text[i] }
  true
}

-- Fields (std.ui, "Fields"): the text a field edits is the program's,
-- bytes of its own that it hands the field at each description. A
-- line, which a button puts in capitals where it is, the program
-- writing its own text and saying so by the field's version; a copy
-- or a cut in it goes to the gallery's
-- own clipboard, which a paste's key and a button put in; a secret
-- line of at most 32 bytes, shown as dots; and a field of many lines
-- that grows to six rows and gives its text away at Enter, as a
-- composer does, with a button that gives it the keys.
fn fields = {
  use std.ui
  heading "A line"
  ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Center } {
    let _ = ui.latin.field 1 (ref line) linetext { w = 280, padx = 8, pady = 6, color = STRIPE, keyed = KEYED, radius = 4, curve = std.scene.EaseOut, duration = 150 } INK "Type here" GREY (ui.latin.medium ()) { what _ text =>
      if what == ui.edit.PASTE then ui.paste (ref line) linetext clip else keep text
    }
    if button 600 "Capitals" then {
      for i in 0..line.len {
        if linetext[i] >= 97 && linetext[i] <= 122 then linetext[i] = linetext[i] - 32
      }
      line.version = line.version + 1
      ui.again ()
    }
    if button 601 "Paste" then { let _ = ui.paste (ref line) linetext clip }
    ui.text (number line.len) GREY
    ui.text "bytes" GREY
  }
  ui.box { row = true, w = ui.FILL, gap = 6 } {
    ui.text "copied:" GREY
    ui.cut clip INK ui.Start
  }
  heading "A secret"
  ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Center } {
    let _ = ui.hinted 2 (ref secret) secrettext { w = 280, padx = 8, pady = 6, color = STRIPE, keyed = KEYED, radius = 4 } INK "At most 32 bytes" GREY
    ui.text (number secret.len) GREY
    ui.text "bytes" GREY
  }
  heading "Many lines"
  ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Start } {
    if tonote then {
      ui.grab ()
      tonote = false
    }
    let submitted = ui.latin.field 3 (ref note) notetext { w = 320, minh = 40, maxh = 118, padx = 8, pady = 11, color = STRIPE, keyed = KEYED, radius = 8 } INK "Write a note. Enter sends it." GREY (ui.latin.medium ()) { what _ text =>
      if what == ui.edit.PASTE then ui.paste (ref note) notetext clip else keep text
    }
    if submitted then {
      trim sent
      var end = ui.min note.len 1024
      while end < note.len && end > 0 && notetext[end] & 0xc0 == 0x80 { end = end - 1 }
      for i in 0..end { push sent notetext[i] }
      if end < note.len then { for b in "…" { push sent b } }
      let _ = ui.set (ref note) notetext ""
    }
    if button 603 "Fill 64 KiB" then {
      var prose = arr 65536 byte
      let phrase = "The garden path turns at the gate and runs between two rows of trees. "
      for i in 0..prose.len { prose[i] = if i % 80 == 79 then 10 else phrase[i % phrase.len] }
      let _ = ui.set (ref note) notetext prose
    }
    if button 602 "Give it the keys" then {
      tonote = true
      ui.again ()
    }
  }
  if note.len == notetext.len then ui.text "64 KiB limit reached" GREY
  if sent.len > 0 then bubble sent
}

global selectionfield std.ui.Field
global selectiontext arr 128 byte

-- Sizes opens this page of the same text wrapping as its available
-- width changes. Addresses, punctuation and glued text exercise the
-- default opportunities and prohibitions of Unicode line breaking.
const FONT_SAMPLE str = "Garden 🍃 日本語"

fn wrapping = {
  use std.ui
  heading "Line breaks"
  for i in 0..3 {
    let width = match i {
      0 => 180
      1 => 288
      _ => 420
    }
    ui.box { row = true, gap = 12 } {
      ui.box { w = 44 } { ui.text (number width) GREY }
      ui.box { w = width, pad = 8, gap = 8, color = BUBBLE, radius = 6 } {
        ui.selectable "Follow the well-marked path—east of the gate." INK
        ui.para "garden/projects/text/layout/rows" INK
        ui.para "Total ($12,345.67) for 24 seats. Family 👨‍👩‍👧." INK
      }
    }
  }
  let _ = ui.hinted 705 (ref selectionfield) selectiontext { w = 280, padx = 8, pady = 6, color = STRIPE, keyed = KEYED, radius = 4 } INK "Type after selecting" GREY
  ui.text FONT_SAMPLE INK
}

-- Opaque grey on the white specimen page.
const TEXT_LABEL u64 = 0x3C00300030003000

global reflowed bool

-- The specimen and script samples share a row when there is room. The
-- remaining height goes to the reading panes, each with its own scroll.
fn textpage ch wchan std.scene.Msg, width int = {
  use std.ui
  let beside = width >= 650
  ui.box { w = ui.FILL, h = ui.FILL, scroll = true, gap = 16 } {
    ui.box { row = beside, w = ui.FILL, gap = 12 } {
      let samplewidth = if beside then width / 2 else width
      ui.box { w = samplewidth } { specimen.show (clone ch) samplewidth INK TEXT_LABEL }
      ui.box { w = ui.FILL, gap = 4 } {
        ui.title "Scripts" INK
        scriptline width "Latin" "Le trèfle fleurit au jardin."
        scriptline width "Japanese" "庭に花が咲く。"
        scriptline width "Korean" "정원에 꽃이 핍니다."
        scriptline width "Mixed" "Camélia · 椿 · 동백 🍃"
      }
    }
    ui.box { row = width >= 200, w = ui.FILL, gap = 12, across = (if width >= 200 then ui.Center else ui.Start) } {
      ui.title "Reading columns" INK
      if width >= 400 then ui.text "1,150 words per column" TEXT_LABEL
      if button 738 "Reflow" then {
        reflowed = !reflowed
        ui.again ()
      }
    }
    columns.show width ui.FILL reflowed
  }
}

fn scriptline width int, label str, sample str = {
  use std.ui
  ui.box { row = width >= 240, w = ui.FILL, gap = (if width >= 240 then 12 else 2) } {
    ui.box { w = ui.min 68 width } { ui.text label TEXT_LABEL }
    ui.selectable sample INK
  }
}

-- Six group pictures at a time leave room for the gallery's ancestors.
global family int

global halfink bool
global reversed bool

fn blending = {
  use std.ui
  let caption = u64 0x3C002E002E002E00
  ui.box { gap = 8 } {
    ui.title "Blending" INK
    ui.para "Compare two overlapping discs against the same eight colors. Swap layers to put the stripes in front." caption
  }
  ui.box { row = true, gap = 12, across = ui.Center } {
    ui.box { row = true, gap = 2, pad = 3, color = STRIPE, radius = 6 } {
      for i in 0..3 {
        let choice = ui.press (730 + i) { row = true, h = 28, padx = 12, across = ui.Center, color = (if family == i then CARD else 0), radius = 4 } {
          let title = if i == 0 then "Base & arithmetic" else if i == 1 then "Light & contrast" else "Difference & color"
          ui.text title (if family == i then INK else caption)
        }
        if choice.clicked then {
          family = i
          ui.again ()
        }
      }
    }
    if button 733 (if halfink then "Opacity 50%" else "Opacity 100%") then {
      halfink = !halfink
      ui.again ()
    }
    if button 734 "Swap layers" then {
      reversed = !reversed
      ui.again ()
    }
  }
  for row in 0..2 {
    ui.key (740 + row)
    ui.box { row = true, gap = 20 } {
      for col in 0..3 {
        use std.scene
        let i = family * 6 + row * 3 + col
        ui.key (750 + i)
        match i {
          0 => blendswatch scene.Normal "Normal"
          1 => blendswatch scene.Darken "Darken"
          2 => blendswatch scene.Multiply "Multiply"
          3 => blendswatch scene.ColorBurn "Color Burn"
          4 => blendswatch scene.PlusDarker "Plus Darker"
          5 => blendswatch scene.PlusLighter "Plus Lighter"
          6 => blendswatch scene.Lighten "Lighten"
          7 => blendswatch scene.Screen "Screen"
          8 => blendswatch scene.ColorDodge "Color Dodge"
          9 => blendswatch scene.Overlay "Overlay"
          10 => blendswatch scene.SoftLight "Soft Light"
          11 => blendswatch scene.HardLight "Hard Light"
          12 => blendswatch scene.Difference "Difference"
          13 => blendswatch scene.Exclusion "Exclusion"
          14 => blendswatch scene.Hue "Hue"
          15 => blendswatch scene.Saturation "Saturation"
          16 => blendswatch scene.Color "Color"
          _ => blendswatch scene.Luminosity "Luminosity"
        }
      }
    }
  }
  ui.para "Normal, Plus Darker and Plus Lighter use linear light. The other modes blend overlapping colors in encoded Display P3." caption
}

fn blendswatch mode std.scene.Blend, label str = {
  use std.ui
  let w = 288
  let h = 164
  ui.box { gap = 9 } {
    ui.box { w = w, h = h, gap = -h, clip = true, radius = 6, color = CARD } {
      for layer in 0..2 {
        ui.key layer
        let front = layer == 1
        let blend = if front then mode else std.scene.Normal
        let fade = if front && halfink then f32 0.5 else 0
        if front != reversed then {
          ui.box { row = true, w = w, h = h, along = ui.Center, across = ui.Center, gap = -38, blend = blend, fade = fade } {
            ui.rect { w = 124, h = 124, radius = 62, color = 0x3C00256F2CC03C00 }
            ui.rect { w = 92, h = 92, radius = 46, color = 0x3C00253238063C00 }
          }
        } else {
          ui.box { row = true, w = w, h = h, blend = blend, fade = fade } {
            for j in 0..8 {
              let ink = match j {
                0 => u64 0x3C002AC423C9224A
                1 => u64 0x3C0036DC2CA02A90
                2 => u64 0x3C00396135192AC4
                3 => u64 0x3C0036C638442791
                4 => u64 0x3C0037DB39C934E1
                5 => u64 0x3C0039613AE83B82
                6 => u64 0x3C0037F33794386B
                _ => u64 0x3C00309D2EB23040
              }
              ui.rect { w = w / 8, h = h, color = ink }
            }
          }
        }
      }
    }
    ui.text label INK
  }
}
