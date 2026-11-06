/* linux/host/linux/types.h: the kernel's fixed-width type names, for its
 * UAPI <linux/elf.h> that linux/host/elf.h includes. The tree's own
 * include/uapi/linux/types.h would do, but its include chain leaves the
 * UAPI directory (linux/stddef.h wants linux/compiler_types.h) and warns
 * about unexported headers; this is all elf.h uses of it. */
#ifndef GARDEN_HOST_LINUX_TYPES_H
#define GARDEN_HOST_LINUX_TYPES_H

#include <stdint.h>

typedef uint8_t  __u8;
typedef int8_t   __s8;
typedef uint16_t __u16;
typedef int16_t  __s16;
typedef uint32_t __u32;
typedef int32_t  __s32;
typedef uint64_t __u64;
typedef int64_t  __s64;

#endif /* GARDEN_HOST_LINUX_TYPES_H */
