fn main = {
  let p = lib.Vec { x = 1, yy = 2 };
  exit (lib.area p lib.Rect { 3, 4 } + lib.area p lib.Dot + p.x);
};
