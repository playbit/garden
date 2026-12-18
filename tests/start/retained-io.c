/* Count at Garden's block-device boundary, including metadata, attempts
 * and Space faults. This includes reads satisfied by Linux's page cache. */
#include "bedrock/host.h"

static uint64_t reads, writes;
void            __real_ostore_host_read(void*, uint64_t, void*, uint64_t);
void            __real_ostore_host_write(void*, uint64_t, const void*, uint64_t);
void            __real_store_report(void);

void __wrap_ostore_host_read(void* dev, uint64_t page, void* dst, uint64_t pages) {
    __real_ostore_host_read(dev, page, dst, pages);
    __atomic_fetch_add(&reads, pages, __ATOMIC_RELAXED);
}

void __wrap_ostore_host_write(void* dev, uint64_t page, const void* src, uint64_t pages) {
    __real_ostore_host_write(dev, page, src, pages);
    __atomic_fetch_add(&writes, pages, __ATOMIC_RELAXED);
}

void __wrap_store_report(void) {
    print_str(BEDROCK_STDERR, "store pages read ");
    print_u64(BEDROCK_STDERR, __atomic_load_n(&reads, __ATOMIC_RELAXED));
    print_str(BEDROCK_STDERR, " written ");
    print_u64(BEDROCK_STDERR, __atomic_load_n(&writes, __ATOMIC_RELAXED));
    print_str(BEDROCK_STDERR, "\n");
    __real_store_report();
}
