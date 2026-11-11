fn main = {
  let p = lib.Point { x = 1, y = 2 };
  exit (lib.area p lib.Box { 3, 4 } + lib.area p lib.Dot + p.x);
};
