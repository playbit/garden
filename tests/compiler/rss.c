/* Use the same task implementation in the measurement image. On final
 * wait only, request Linux's rusage for this specific child. The arm64
 * Linux UAPI (include/uapi/linux/resource.h) has two 16-byte timevals
 * followed by 14 signed longs starting with ru_maxrss in KiB. */
#include "bedrock/linux.h"
#include "bedrock/print.h"

static int64_t measured_call(
    int64_t nr, int64_t pid, int64_t status, int64_t options, int64_t a3, int64_t a4, int64_t a5) {
    if (nr != 260 /* wait4 */ || pid <= 0 || options != 0)
        return linux_call6(nr, pid, status, options, a3, a4, a5);
    int64_t usage[18] = { 0 };
    int64_t r = linux_call6(nr, pid, status, options, (intptr_t)usage, 0, 0);
    if (r == pid) {
        print_str(2, "reaped KiB ");
        print_u64(2, usage[4]);
        print_str(2, "\n");
        /* Include the supervisor's high water at the same boundary.
         * arm64 asm-generic/unistd.h: getrusage(RUSAGE_SELF, &usage). */
        if (linux_call6(165, 0, (intptr_t)usage, 0, 0, 0, 0) == 0) {
            print_str(2, "supervisor KiB ");
            print_u64(2, usage[4]);
            print_str(2, "\n");
        }
    }
    return r;
}

#define linux_call6 measured_call
#include "bedrock/task.c"
