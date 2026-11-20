/* Private arm64 ABI shared by the Garden kernel and its supervisor. */
#ifndef GARDEN_TASK_MAP_H
#define GARDEN_TASK_MAP_H
#define GARDEN_TASK_MAP   0x40204701U /* _IOW('G', 1, struct garden_task_range) */
#define GARDEN_TASK_UNMAP 0x40204702U /* returns the number of mapped pages removed */
struct garden_task_range {
    int                pidfd;
    unsigned int       prot;
    unsigned long long addr, size, offset;
};
_Static_assert(sizeof(struct garden_task_range) == 32, "arm64 task mapping request");
#endif
