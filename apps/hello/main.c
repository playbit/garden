/* apps/hello: the first app. idea.md section 4, "apps/hello/main.c". */
#include "cell/cell.h"

void cell_main(const struct abi_boot_info *boot) {
  (void)boot;
  cell_write("hello from cell\n", 16);
}
