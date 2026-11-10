fn glyph px view byte, g int, s view byte = {
  for r in 0..9 {
    for c in 0..5 {
      if s[r * 6 + c] == 35 then {
        let o = ((3 + r) * 760 + g * 8 + 1 + c) * 4;
        px[o] = 255;
        px[o + 1] = 255;
        px[o + 2] = 255;
        px[o + 3] = 255;
      };
    };
  };
};
