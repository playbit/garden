/* linux/host/endian.h: macOS has no <endian.h>. The kernel's gen-hyprel
 * (arch/arm64/kvm/hyp/nvhe) uses these six; linux/build.sh adds this
 * directory to HOSTCFLAGS. Nothing in Garden itself includes it. */
#ifndef GARDEN_HOST_ENDIAN_H
#define GARDEN_HOST_ENDIAN_H

#include <stdint.h>

#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    #define le16toh(x) ((uint16_t)(x))
    #define le32toh(x) ((uint32_t)(x))
    #define le64toh(x) ((uint64_t)(x))
    #define be16toh(x) __builtin_bswap16((uint16_t)(x))
    #define be32toh(x) __builtin_bswap32((uint32_t)(x))
    #define be64toh(x) __builtin_bswap64((uint64_t)(x))
#else
    #define le16toh(x) __builtin_bswap16((uint16_t)(x))
    #define le32toh(x) __builtin_bswap32((uint32_t)(x))
    #define le64toh(x) __builtin_bswap64((uint64_t)(x))
    #define be16toh(x) ((uint16_t)(x))
    #define be32toh(x) ((uint32_t)(x))
    #define be64toh(x) ((uint64_t)(x))
#endif

#endif /* GARDEN_HOST_ENDIAN_H */
