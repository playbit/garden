#pragma once
#include <stddef.h>

/* Live bytes include alignment and extent headers. Peak is since cell start. */
size_t quic_heap_used(void);
size_t quic_heap_peak(void);
