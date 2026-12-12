/* Preprocessed with the same cell addresses as the supervisor. */
#include "cell/sys.h"
ENTRY(memcpy)
SECTIONS {
  . = SYS_RUNTIME_IPA;
  .text : { *(.text .text.*) }
  .rodata : { *(.rodata .rodata.*) }
  .mutable : { *(.data .data.* .bss .bss.* .got .got.*) *(COMMON) }
  /DISCARD/ : { *(.eh_frame) *(.note.*) *(.comment) }
  ASSERT(SIZEOF(.mutable) == 0, "cell runtime must have no mutable state")
  ASSERT(. <= SYS_RUNTIME_IPA + SYS_PAGE_SIZE, "cell runtime must fit one page")
}
