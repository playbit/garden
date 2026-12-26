type Point = rec x int, y int

type Rect = rec
  x int,
  y int,
  w int,
  h int

-- What the window shows: the page's point at its top left corner, and the zoom in percent.
type View = rec origin Point, zoom int

-- Where a point of the page is in the window.
fn inwindow v View, p Point -> Point = Point { (p.x - v.origin.x) * v.zoom / 100, (p.y - v.origin.y) * v.zoom / 100 }

-- Where a point of the window is on the page.
fn onpage v View, p Point -> Point = Point { v.origin.x + p.x * 100 / v.zoom, v.origin.y + p.y * 100 / v.zoom }

-- The rectangle with a and b at opposite corners, whichever is first.
fn span a Point, b Point -> Rect = {
  let x = if a.x < b.x then a.x else b.x
  let y = if a.y < b.y then a.y else b.y
  Rect { x, y, a.x + b.x - 2 * x, a.y + b.y - 2 * y }
}

-- The part of the page a drag in the window selects.
fn selection v View, press Point, release Point -> Rect = Rect { 0, 0, 0, 0 }

-- Whether p is in r.
fn holds r Rect, p Point -> bool = false
