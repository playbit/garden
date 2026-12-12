/* The worker always links a flat binary. A runtime defines _start itself,
 * so --gc-sections drops the SDK entry and its dependencies. Its packed
 * descriptor immediately precedes the code, outside the mapped bytes. */
#include "cell/sys.h"
SECTIONS {
  .descriptor (SYS_RUNTIME_IPA - SYS_RUNTIME_HEADER) : { KEEP(*(.garden.descriptor)) }
  .runtime SYS_RUNTIME_IPA : { KEEP(*(.garden.runtime)) }
}
#include "cell/cell.ld"
ASSERT(!SIZEOF(.descriptor) || !SIZEOF(.text),
  "runtime cannot call memory primitives or cell code")
ASSERT(SIZEOF(.descriptor) ?
  (SIZEOF(.descriptor) == SYS_RUNTIME_HEADER &&
   SIZEOF(.runtime) <= SYS_PAGE_SIZE && SIZEOF(.runtime) > 0 &&
   SIZEOF(.rodata) + SIZEOF(.data) + SIZEOF(.bss) +
   SIZEOF(.assets) + SIZEOF(.program) == 0) :
  (SIZEOF(.runtime) == 0 && _start == SYS_CELL_ENTRY_IPA),
  "expected a standalone one-page runtime or a cell entry")
