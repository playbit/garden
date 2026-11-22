#pragma once
/* The guest and the network use little and big endian respectively. */
#define htonl __builtin_bswap32
#define ntohl __builtin_bswap32
#define htons __builtin_bswap16
#define ntohs __builtin_bswap16
