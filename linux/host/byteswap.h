/* linux/host/byteswap.h: macOS has no <byteswap.h>. The kernel's modpost
 * (scripts/mod/modpost.h) uses these three; linux/build.sh adds this
 * directory to HOSTCFLAGS. Nothing in Garden itself includes it. */
#ifndef GARDEN_HOST_BYTESWAP_H
#define GARDEN_HOST_BYTESWAP_H

#define bswap_16(x) __builtin_bswap16(x)
#define bswap_32(x) __builtin_bswap32(x)
#define bswap_64(x) __builtin_bswap64(x)

#endif /* GARDEN_HOST_BYTESWAP_H */
