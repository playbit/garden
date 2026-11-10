fn pointer ring view byte, p Pointer = {
  if pointers == 0 then first = p.time;
  pointers = pointers + 1;
  print CLICKER "pointer " (what p.what) " node " p.node " at " p.x "," p.y;
  if p.what == POINTER_DOWN || p.what == POINTER_UP then print " button " p.button;
  if p.what == POINTER_WHEEL then print " steps " p.value;
  print ", t " (p.time / 1000000) " ms\n";
  if p.what == POINTER_DOWN && p.button == BUTTON_LEFT && p.node >= FIRST_RECT && p.node < FIRST_RECT + u32 RECTS then {
    let i = int (p.node - FIRST_RECT);
    on[i] = !on[i];
    rect ring i;
    line ring p.node ((p.time - first + 5000000) / 10000000 * 10);
  };
};
