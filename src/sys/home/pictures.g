-- Only requested saves are rasterized. One immutable image carries all
-- visible tiles to the display. Comparison previews have priority.
const SIDE int = 128

const WIDTH int = SIDE * 8

type Tile = rec id int, revision std.fs.Token, valid bool

global tiles arr files.LIMIT Tile
global staged arr files.LIMIT Tile
global wanted arr files.LIMIT bool
global pending bool
global sheet files.Preview
global image std.ui.image.Image
global sending bool

fn show id int, revision std.fs.Token, side int = {
  use std.ui std.fs
  let i = files.findfile id
  var visible = false
  if i >= 0 && !files.opening && !files.rows[i].conflict && programs.known files.rows[i].program && fs.same revision files.rows[i].revision then {
    let tile = tiles[i]
    if tile.id == id && fs.same tile.revision revision then {
      visible = tile.valid && image.w > 0 && std.scene.store.resourceof 0 image.name >= 0
    } else if !files.busy && !files.replaceimage && trial.phase != trial.Review && !comparing () then {
      wanted[i] = true
      if !pending then select {
        send files.requests files.Thumbnails ok => pending = ok
        default => { }
      }
    }
  }
  ui.box { w = side, h = side, color = look.colors.window, along = ui.Center, across = ui.Center, border = 0.5, bordercolor = look.colors.outline } {
    if visible then ui.image.region image (i % 8 * SIDE) (i / 8 * SIDE) SIDE SIDE (side - 2) (side - 2) else files.largeicon ui.icons.File
  }
}

fn comparing -> bool = {
  if views.previewing () then return true
  if files.inspected == 0 then return false
  for pane in files.windows {
    if pane.place.id == files.inspected && frame.index pane.window >= 0 then return true
  }
  false
}

fn collect s ref std.fs.Session -> bool = {
  if files.busy then return false
  let height = (files.split () + 7) / 8 * SIDE
  if height == 0 then return false
  let memory = if let m = memcreate (WIDTH * height * 4) then m else return false
  if let pixels = map memory then {
    if let old = files.take (ref sheet) then {
      if let previous = map old then {
        let n = std.ui.min pixels.len previous.len
        std.blit pixels[0..n] previous[0..n]
      } else {
        sheet.memory = Some old
        return false
      }
    }
    var next = tiles
    for i in 0..files.LIMIT {
      if i >= files.split () then {
        wanted[i] = false
        next[i] = Tile { }
        continue
      }
      if !wanted[i] then continue
      wanted[i] = false
      if files.busy then break
      let row = files.rows[i]
      if row.conflict || !programs.known row.program then continue
      let valid = render s row
      if files.busy then break
      next[i] = Tile { row.id, row.revision, valid }
      if valid then {
        for y in 0..SIDE {
          for x in 0..SIDE {
            let offset = ((i / 8 * SIDE + y) * WIDTH + i % 8 * SIDE + x) * 4
            store pixels offset (sample (y * 4 * sketch.drawing.SIDE + x * 4))
          }
        }
      }
    }
    staged = next
  } else return false
  sheet.memory = Some memory
  true
}

fn render s ref std.fs.Session, row files.Entry -> bool = {
  use std.fs sketch.reconcile
  let file = fs.lookup s row.id
  if file.status != fs.Ok then return false
  let n = load int file.info.descriptor 8
  let valid = file.info.file == row.id && fs.same file.info.revision row.revision && n >= std.session.SIZE && n <= reconcile.MAX
  var result = if valid then fs.maprange s file.file 0 n else fs.Reply { }
  let _ = fs.close s file.file 0 { }
  if !valid || result.status != fs.Ok || result.count != n then return false
  if let memory = result.memory then {
    use sketch.client
    let bytes = map slice byte memory
    if bytes.len < n || !reconcile.valid bytes[0..n] row.program then return false
    client.mounted = true
    for i in 0..client.BYTES { client.pixels[i] = 255 }
    for j in 0..reconcile.count bytes[0..n] {
      if j % 8 == 0 then yield ()
      if files.busy then return false
      client.paint (reconcile.segment bytes j)
    }
    return true
  }
  false
}

-- Average the whole block so a fine pen stroke survives reduction.
fn sample start int -> u32 = {
  var redblue = u32 0
  var green = u32 0
  for y in 0..4 {
    for x in 0..4 {
      let color = load u32 sketch.client.pixels ((start + y * sketch.drawing.SIDE + x) * 4)
      redblue = redblue + (color & 0x00ff00ff)
      green = green + (color & 0x0000ff00)
    }
  }
  0xff000000 | redblue >> 4 & 0x00ff00ff | green >> 4 & 0x0000ff00
}
