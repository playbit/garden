-- std.ui.icons: the kit's icons (docs/home.md 5, "Icons"), the design's,
-- 72 of 16 by 16 units, drawn 4 pixels to a unit so that they are
-- whole at every scale of the display up to 4: one IMAGE atlas of cells
-- of 64 by 64 pixels, 16 to a row, icon i at column i % 16 and row
-- i / 16, in black, and the same in white 5 rows down. An IMAGE node
-- draws one by its place, srcx and srcy, and its side in pixels, PX, into
-- SIZE units. tools/ui-assets/gen.swift wrote this file from
-- tools/ui-assets/icons.png, tools/ui-assets/icons.txt and the Garden
-- app mark. Run it again rather than editing it.

const SIZE int = 16
const PX int = 64
const COLS int = 16
const ROWS int = 5
const COUNT int = 72

-- Where icon i is in the atlas, in pixels: its column's x, and its row's
-- y in black or, with white, in white.
fn srcx i int -> int = i % COLS * PX

fn srcy i int, white bool -> int = (i / COLS + (if white then ROWS else 0)) * PX

-- An icon's index.

type Icon = enum#u32 Placeholder#0 | Volume#1 | DiskDrive#2 | Session#3 | Person#4 | Trash#5 | Stop#6 | Pause#7 | Play#8 | Upgrade#9 | DropDown#10 | PopUp#11 | ChevronDownInto#12 | ChevronUpFrom#13 | ChevronDown#14 | ChevronUp#15 | ChevronRight#16 | ChevronLeft#17 | Folder#18 | FolderOpen#19 | FolderFilled#20 | File#21 | Table1d#22 | Table2d#23 | TableGrid#24 | BookOpen#25 | Avatar#26 | AvatarFilled#27 | TextCursor#28 | Rename#29 | Signature#30 | Copy#31 | Fork#32 | ExitEast#33 | ExitNorth#34 | Talk#35 | TalkFilled#36 | Bot#37 | ProgressSpinner#38 | Plus#39 | Minus#40 | Checkmark#41 | Finder#42 | Cross#43 | PencilLine#44 | Globe#45 | Lock#46 | Window#47 | Things#48 | ThingsFilled#49 | Text#50 | Binary#51 | Clear#52 | Triangle#53 | TriangleFilled#54 | Square#55 | Circle#56 | CircleFilled#57 | Breadcrumb#58 | Pill#59 | PillFilled#60 | Fn#61 | CablePlug#62 | AccessPoint#63 | More#64 | ArrowNorthEast#65 | Display#66 | DisplayFilled#67 | PowerOff#68 | Branch#69 | Reload#70 | Garden#71

-- The atlas, straight RGBA8: its width and height in pixels, its
-- bytes and the whole pages of the object that holds them.

const W int = COLS * PX
const H int = 2 * ROWS * PX
const BYTES int = W * H * 4
const PAGES int = (BYTES + 4095) / 4096 * 4096

-- The icons as an IMAGE resource, sent on ch: its hash is the name image
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = sendasset ch (asset ())

fn asset -> Asset = {
  let obj = try memcreate PAGES
  let px = try map obj
  atlas px
  let hash = sha256 px[0..BYTES]
  let r = scene.Resource { kind = scene.ImageResource, format = scene.FORMAT_RGBA8, w = u32 W, h = u32 H, size = u64 BYTES, hash = hash }
  Asset { r, obj }
}

-- High nibble is alpha, low nibble is length minus one.
const RUNS str = blob "axdnPyampWaXFQURZp4zd434GpFrSFJHd1oSwpwvM3x"

fn atlas px view byte = {
  var k = 0
  for run in RUNS {
    let i = k / (PX * PX)
    let a = int run / 16
    let n = int run % 16 + 1
    if a != 0 then {
      let x0 = srcx i
      let black = srcy i false
      let white = srcy i true
      let v = byte (a * 17)
      for j in k..k + n {
        let x = x0 + j % PX
        let b = ((black + j / PX % PX) * W + x) * 4
        px[b + 3] = v
        let w = ((white + j / PX % PX) * W + x) * 4
        px[w] = 255
        px[w + 1] = 255
        px[w + 2] = 255
        px[w + 3] = v
      }
    }
    k = k + n
  }
}
