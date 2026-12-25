/* tests/sim/linux.h: included before bedrock/store_device.c in the storage
 * simulator, so that Bedrock's own device loops run over a simulated
 * device. The four calls those loops make are functions of
 * tests/sim/storage.c; the rest of bedrock/linux.h is as it is, for the
 * code that opens a real device, which the simulator never calls. */
#ifndef TESTS_SIM_LINUX_H
#define TESTS_SIM_LINUX_H

#define linux_pread64 host_linux_pread64
#define linux_pwrite64 host_linux_pwrite64
#define linux_fsync host_linux_fsync
#define linux_getrandom host_linux_getrandom
#include "bedrock/linux.h"
#undef linux_pread64
#undef linux_pwrite64
#undef linux_fsync
#undef linux_getrandom

int64_t linux_pread64(int64_t fd, void *buf, uint64_t n, uint64_t offset);
int64_t linux_pwrite64(int64_t fd, const void *buf, uint64_t n,
                       uint64_t offset);
int64_t linux_fsync(int64_t fd);
int64_t linux_getrandom(void *buf, uint64_t n);

#endif
