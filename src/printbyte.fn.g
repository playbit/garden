-- A text longer than the buffer is written a page at a time as the buffer
-- fills, a loop bounded by the text's length: nothing is lost or cut.
fn printbyte c byte = {
  if printlen == PRINT_PAGE then printflush ();
  printbuf[printlen] = c;
  printlen = printlen + 1;
};
