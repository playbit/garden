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

fn column k int, title str, width int = {
  std.ui.memo k (u64 width) { w = width, h = 184, padx = 12, pady = 10, gap = 8, scroll = true, color = STRIPE, radius = 6 } {
    std.ui.title title INK
    paragraph "Inside the green­house, con­den­sa­tion gathers on the glass. By sun­rise the droplets have joined in little streams." (width - 24)
    paragraph "Outside, a wheel­bar­row stands beside the beds. Its shallow tracks run between rows of straw­ber­ries and newly planted arti­chokes." (width - 24)
    paragraph "At noon the gar­den­er opens both doors. Pol­li­na­tion begins with a bee landing on the first open flower." (width - 24)
    paragraph "In the evening we gather the last tomatoes. A hand­written label marks each variety, and the potting bench smells of basil." (width - 24)
  }
}

fn show available int = {
  use std.ui
  let beside = available >= 440
  let narrow = ui.max 1 (ui.min 228 (if beside then (available - 16) / 3 else available * 2 / 3))
  let wide = ui.max 1 (ui.min 438 (if beside then available - narrow - 16 else available))
  ui.box { row = beside, w = ui.FILL, gap = 16 } {
    column 1 "Narrow measure" narrow
    column 2 "Wide measure" wide
  }
}
