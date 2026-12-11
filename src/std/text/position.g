-- Both pair formats in the face adjust xAdvance of the first glyph.
-- ValueFormat 0x44 adds a VariationIndex relative to its parent table.
fn pair defs str, d str, p int, cov int, gs view Positioned, index int, next int, coord int, scale f32 -> bool = {
  let format = opentype.word d (p + 4)
  assert (format == 4 || format == 68) && opentype.word d (p + 6) == 0
  let size = if format == 4 then 2 else 4
  var value = 0
  var parent = p
  if opentype.word d p == 1 then {
    let set = opentype.rel d p (10 + 2 * cov)
    let q = opentype.rangeindex d (set + 2) (opentype.word d set) (size + 2) gs[next].id 0
    if q < 0 || opentype.word d q != gs[next].id then return false
    value = q + 2
    parent = set
  } else {
    assert opentype.word d p == 2
    let c1 = opentype.classof d (opentype.rel d p 8) gs[index].id
    let c2 = opentype.classof d (opentype.rel d p 10) gs[next].id
    assert c1 < opentype.word d (p + 12) && c2 < opentype.word d (p + 14)
    value = p + 16 + size * (c1 * opentype.word d (p + 14) + c2)
  }
  let base = f32 (truetype.signed (opentype.word d value) 2)
  gs[index].advance = gs[index].advance + floorunit (base * scale + 0.5)
  if format == 68 then {
    let delta = f32 (variation.adjustment defs d parent (value + 2) coord) / f32 variation.ONE
    gs[index].advance = gs[index].advance + floorunit (delta * scale + 0.5)
  }
  true
}

-- HarfBuzz scales each anchor to single-precision font units before
-- subtracting the mark anchor from its base.
fn anchor defs str, d str, p int, coord int -> f32, f32 = {
  let format = opentype.word d p
  assert format == 1 || format == 3
  let x = f32 (variation.sword d (p + 2))
  let y = f32 (variation.sword d (p + 4))
  if format == 1 then return x, y
  let dx = f32 (variation.adjustment defs d p (p + 6) coord) / f32 variation.ONE
  let dy = f32 (variation.adjustment defs d p (p + 8) coord) / f32 variation.ONE
  x + dx, y + dy
}

-- The mark at index put on glyph base, which is what it attaches to
-- (apply), delta being the advances from base up to the mark.
fn attach defs str, d str, p int, cov int, gs view Positioned, index int, base int, delta int, coord int, scale f32 -> bool = {
  let idx = opentype.coverage d (opentype.rel d p 4) gs[base].id
  if idx < 0 then return false
  let marks = opentype.rel d p 8
  let cls = opentype.word d (marks + 2 + 4 * cov)
  let bases = opentype.rel d p 10
  let offset = opentype.word d (bases + 2 + 2 * (idx * opentype.word d (p + 6) + cls))
  if offset == 0 then return false
  let bx, by = anchor defs d (bases + offset) coord
  let mx, my = anchor defs d (opentype.rel d marks (4 + 4 * cov)) coord
  gs[index].dx = gs[base].dx + floorunit (bx * scale - mx * scale + 0.5) - delta
  gs[index].dy = gs[base].dy + floorunit (by * scale - my * scale + 0.5)
  true
}

-- What a mark attaches to is the nearest glyph before it that its
-- lookup sees and, for a mark on a base (kind 4), that is no mark
-- itself; a zero width joiner between them leaves it unattached. A
-- lookup's subtables are of one kind, so one walk over the glyphs
-- finds it for every mark of a lookup: seen is how far the walk is,
-- base the glyph found so far, -1 for none, and run the advances from
-- it up to seen. A walk back from each mark was the square of a run
-- of marks: 7.7 s for 32,767 of them on one letter.
fn apply defs str, d str, plan ref opentype.Plan, gs view Positioned, coord int, scale f32 = {
  for lookup in plan.lookups {
    var seen = 0
    var base = -1
    var run = 0
    for index in 0..gs.len {
      if gs[index].invisible != 0 || !opentype.eligible defs d lookup gs[index].id then continue
      for j in 0..opentype.word d (lookup + 4) {
        var p = opentype.rel d lookup (6 + 2 * j)
        var kind = opentype.word d lookup
        if kind == 9 then {
          kind = opentype.word d (p + 2)
          p = p + opentype.longword d (p + 4)
        }
        let cov = opentype.coverage d (opentype.rel d p 2) gs[index].id
        if cov < 0 then continue
        if kind == 2 then {
          var next = index + 1
          while next < gs.len && (gs[next].invisible != 0 || !opentype.eligible defs d lookup gs[next].id) {
            next = next + 1
          }
          if next < gs.len && pair defs d p cov gs index next coord scale then break
        } else {
          assert (kind == 4 || kind == 6) && opentype.word d p == 1
          while seen < index {
            if gs[seen].invisible == 0x200D then base = -1 else if gs[seen].invisible == 0 && opentype.eligible defs d lookup gs[seen].id && (kind == 6 || opentype.classof defs (opentype.word defs 4) gs[seen].id != 3) then {
              base = seen
              run = 0
            }
            run = run + gs[seen].advance
            seen = seen + 1
          }
          if base >= 0 && attach defs d p cov gs index base run coord scale then break
        }
      }
    }
  }
}
