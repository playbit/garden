fn record pos ref int -> std.outline.Bounds, str = {
  let i = copy pos
  let size = int (load u32 DATA i)
  let bounds = std.outline.Bounds { load f32 DATA (i + 4), load f32 DATA (i + 8), load f32 DATA (i + 12), load f32 DATA (i + 16) }
  pos = i + 20 + size
  bounds, DATA[i + 20..copy pos]
}
