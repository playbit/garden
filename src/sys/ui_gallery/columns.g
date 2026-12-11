-- The columns set the same essay to different measures. U+00AD marks
-- where its author allows a hyphen, visible only at the end of a line.

fn paragraph s str, width int = {
  var line = copy s
  var wrapped = buffer byte
  var start = 0
  while start < s.len {
    var i = start
    var n = 0
    var next = start
    var keep = 0
    var hyphen = false
    loop {
      let soft = i + 1 < s.len && s[i] == 0xC2 && s[i + 1] == 0xAD
      if i == s.len || s[i] == 32 || soft then {
        if soft then line[n] = 45
        let end = if soft then n + 1 else n
        if next > start && std.ui.wide line[0..end] > width then break
        keep = n
        hyphen = soft
        if i == s.len then {
          next = i
          break
        }
        next = i + (if soft then 2 else 1)
        if soft then {
          i = next
          continue
        }
      }
      line[n] = s[i]
      n = n + 1
      i = i + 1
    }
    if hyphen then {
      line[keep] = 45
      keep = keep + 1
    }
    if start > 0 then push wrapped 10
    for b in line[0..keep] { push wrapped b }
    start = next
  }
  std.ui.paraheight wrapped INK 20
}

-- A season's notes from the garden. The panes share the same source so
-- a reader can follow a passage across measures and compare its breaks.
fn notebook width int = {
  use std.ui
  paragraph "Inside the green­house, con­den­sa­tion gathers on the glass. By sun­rise the droplets have joined in little streams. The gar­den­er opens the upper vents first and watches the ther­mom­e­ter until the air begins to move." width
  ui.paraheight "A wet pane over the potting bench has left a ring on the lid of the seed tin. The paper packets inside are dry. I move them to the high shelf, wipe the lid with my sleeve and set a saucer under the drip. By breakfast a sparrow has found the water." INK 20
  ui.title "The seed drawer" INK
  ui.paraheight "Sorting the drawer takes most of a cold morning. An envelope marked blue peas holds six pale seeds. A folded scrap of a bus timetable holds a dozen more, but nobody remembers which row they came from. We give each lot a short stick and write the date in pencil. The two sticks look so much alike that a red thread goes around the one for the mystery peas." INK 20
  ui.paraheight "We fill a pair of shallow trays with fine soil and press the seeds in with the end of a spoon. The spoon makes a useful measure. Each hollow is as deep as the last, even where a lump of clay pushes back. Two trays fit on the kitchen sill. A third would get in the way of opening the window." INK 20
  ui.title "A map of the beds" INK
  ui.paraheight "From the upstairs window the paths look straight. Down among the beds, a string pulled between two stakes tells a different story. The old apple tree has lifted one edge of the path with a root. Near the tap, the wheel of a loaded cart has worn a curve into the gravel. We draw both bends on the plan and leave the paths as they are." INK 20
  ui.paraheight "On a spare sheet I draw the same map with north at the bottom. Now it matches the view from the gate. A visitor can point to the bean poles on the paper, look up and find them without having to turn around. The map goes under the porch roof with a pencil hanging from a string." INK 20
  ui.title "Moving water" INK
  ui.paraheight "The rain barrel fills from a long run of roof above the shed. At its foot sits a watering can, then a low wooden stool for anyone who needs to lift a heavy pail in two stages. A stone placed under one leg keeps the stool level. The stone is smooth and flat, and has been doing this small job for longer than any of us can recall." INK 20
  paragraph "In a dry week the res­er­voir near the or­chard empties first. We carry the water to the roots in the cool of the morning, then spread a thin layer of straw over the damp ground to slow e­vap­o­ra­tion." width
  ui.title "The long border" INK
  ui.paraheight "By the time the first iris opens, the long border needs a path of its own. We lay down three loose boards so that a visitor can see the flowers without stepping on the small plants behind them. A board that looks sound turns out to rock underfoot. A handful of sand is enough to steady it." INK 20
  ui.paraheight "The labels along this bed give the year each plant arrived. Some are older than the gardener who wrote the labels. On a warm afternoon a woman stops at the pink iris and tells us that her father carried its first rhizome here in a paper bag. We add her story to the back of the map." INK 20
  ui.title "The bean ladder" INK
  ui.paraheight "Six poles make a ladder for the climbing beans. We tie the tops loosely at first, walk to the gate, then come back and tighten the knots after checking the shape from a distance. One pole leans out more than the others. It leaves room for the narrow cart to pass, so it earns its place." INK 20
  ui.paraheight "A bean tip can pass a pencilled mark on a pole between one morning and the next. A child visits for a week and adds a mark each day. Rain washes away the lowest three. Higher up, under the new leaves, four pale lines are still there when the pods begin to swell." INK 20
  ui.title "Visitors at noon" INK
  paragraph "At noon the gar­den­er opens both doors. Pol­li­na­tion begins with a bee landing on the first open flower. A but­ter­fly waits in the shade of the frame until the sun reaches the seed­lings on the floor." width
  ui.paraheight "A striped fly holds still over a marigold. Every so often it slips sideways and takes up the same place above a second flower. The children try to draw its route. Their lines grow tangled near the centre of the page, but each one has drawn the same three stops along the sunny edge of the bed." INK 20
  ui.title "A ladder of fruit" INK
  ui.paraheight "When the pears begin to bend the branches, we bring the short ladder out of the shed. Its feet go on a pair of boards so they stay above the damp earth. The first pear comes away with a gentle lift. The next one holds fast. We leave it on the tree and tie a strip of cloth to the nearby twig as a reminder to try again tomorrow." INK 20
  ui.paraheight "The fruit goes into shallow boxes with room for a finger between each pair. A bruised pear ripens quickly and makes a good supper. The sound ones keep longer in the cool room below the stairs. One box has a crooked handle, so we mark that end with chalk and lift it from underneath." INK 20
  ui.title "After the rain" INK
  ui.paraheight "Overnight rain leaves tiny cups in the smooth soil where the drops fell from tall leaves. On the gravel the same water has carried fine sand into a neat fan. We trace its edges before sweeping the path. Along the far side of the bed the soil is nearly dry. Next time we plant there, we will give that corner its own can of water." INK 20
  ui.paraheight "A snail has crossed the dark slate by the door. Its trail is easy to follow until the slate meets the rough brick. At first we think the snail turned back. Looking across the path at a low angle shows the trail again, a thin silver line picking its way between grains of sand." INK 20
  ui.title "Packing the shed" INK
  ui.paraheight "The last job before winter is to bring in the small tools. We knock the earth off the tines and hang each tool where a hand can find it in the dark. At the back of a drawer sits the spoon we used for the first trays of peas. It still has a little soil caught in the pattern on its handle." INK 20
  ui.paraheight "After the door is shut we walk once more from the gate to the apple tree. The outline of the beds is clear again. A blackbird pulls at a fallen leaf, hears our steps and waits. We wait too. In a moment it goes back to work, and we leave it the garden for the evening." INK 20
}

fn column k int, title str, width int, inset int = {
  use std.ui
  let measure = ui.max 1 (width - 2 * inset)
  ui.memo k (u64 measure) { w = width, h = ui.FILL, minh = 128, padx = inset, pady = 12, gap = 8, scroll = true, color = STRIPE, radius = 6 } {
    if ui.widetitle title <= measure then ui.title title INK else ui.para title INK
    notebook measure
  }
}

fn show available int, height int, alternate bool = {
  use std.ui
  let stacked = available < 480
  let panes = if available >= 1520 then 4 else if available >= 1000 then 3 else 2
  let step = if alternate then 2 else 1
  let total = 2 * panes + step * panes * (panes - 1) / 2
  let usable = ui.max 1 (available - 12 * (panes - 1))
  ui.box { row = !stacked, w = ui.FILL, h = height, minh = (if stacked then 268 else 128), gap = 12 } {
    var left = usable
    for i in 0..panes {
      let rank = if i == 0 then 0 else if i == 1 then panes - 1 else i - 1
      let share = if i == panes - 1 then left else usable * (2 + rank * step) / total
      left = left - share
      let width = if stacked then ui.max 1 available else share
      let margin = ui.min 12 (width / 8)
      let inset = if stacked && i == 0 then margin + width / (if alternate then 7 else 14) else margin
      let title = match i {
        0 => "Narrow measure"
        1 => "Wide measure"
        2 => "Middle measure"
        _ => "Broad measure"
      }
      column i title width inset
    }
  }
}
