/* Memory and display mappings are installed in this task by Bedrock. */
#include "cell/cell.h"

static struct sys_mem_info map_info;

int64_t cell_mem_create(uint64_t size) {
    return hcall(SYS_OP_MEM_CREATE, size, 0, 0, 0, 0, 0);
}

/* The supplied slice can live on a G data stack or in another mapping.
 * Only fixed cell RAM crosses the ABI. No view into this buffer escapes. */
int cell_mem_copy(int64_t h, int64_t offset, uint8_t* data, int64_t size, uint32_t right) {
    static _Alignas(SYS_MEM_COPY_MAX) uint8_t buf[SYS_MEM_COPY_MAX];
    if (offset < 0 || size < 0 || size > SYS_MEM_COPY_MAX)
        return 0;
    if (right == SYS_RIGHT_WRITE)
        memcpy(buf, data, (size_t)size);
    else
        *(volatile uint8_t*)buf = 0; /* back the aligned cell RAM before Bedrock checks it */
    int64_t r = hcall(
        SYS_OP_MEM_COPY, h, (uint64_t)offset, (uintptr_t)buf, (uint64_t)size, right, 0);
    if (r == 0 && right == SYS_RIGHT_READ)
        memcpy(data, buf, (size_t)size);
    return r == 0;
}

static void* map_memory(int64_t handle, struct sys_mem_info* info, uint64_t flags) {
    int64_t r = hcall(
        SYS_OP_MEM_MAP, (uint64_t)handle, (uint64_t)(uintptr_t)&map_info, flags, 0, 0, 0);
    if (r < 0) {
        return NULL;
    }
    if (info != NULL) {
        *info = map_info;
    }
    return (void*)(uintptr_t)r;
}

void* cell_mem_map(int64_t handle, struct sys_mem_info* info) {
    return map_memory(handle, info, 0);
}

const void* cell_mem_frozen(int64_t handle, struct sys_mem_info* info) {
    return map_memory(handle, info, SYS_MAP_FROZEN);
}

/* ---- The Display's frame buffers (docs/m4.md 2) ------------------------ */

/* Bedrock writes DISPLAY_INFO's report here: it has to be in the cell's RAM. */
static struct sys_display_info display_info;

int64_t cell_display_info(int64_t handle, struct sys_display_info* info) {
    int64_t r = hcall(
        SYS_OP_DISPLAY_INFO, (uint64_t)handle, (uint64_t)(uintptr_t)&display_info, 0, 0, 0, 0);
    if (r == 0) {
        *info = display_info;
    }
    return r;
}

/* A frame buffer is a Memory object in all but how it is asked for: the
 * same pages in the window region, installed the same way. */
void* cell_display_map(int64_t handle, uint32_t buffer, struct sys_mem_info* info) {
    int64_t r = hcall(
        SYS_OP_DISPLAY_MAP, (uint64_t)handle, buffer, (uint64_t)(uintptr_t)&map_info, 0, 0, 0);
    if (r < 0) {
        return NULL;
    }
    if (info != NULL) {
        *info = map_info;
    }
    return (void*)(uintptr_t)r;
}

int64_t cell_display_present(int64_t handle, uint32_t buffer) {
    return hcall(SYS_OP_DISPLAY_PRESENT, (uint64_t)handle, buffer, 0, 0, 0, 0);
}
