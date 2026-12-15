/* Measure successful writes into Memory in the test first cell.
 * Both the cache reader and init's object_copy write from offset zero. */
#include "cell/cell.h"

int __real_cell_mem_copy(int64_t h, int64_t offset, uint8_t* data, int64_t size, uint32_t right);

int __wrap_cell_mem_copy(int64_t h, int64_t offset, uint8_t* data, int64_t size, uint32_t right) {
    int ok = __real_cell_mem_copy(h, offset, data, size, right);
    if (ok && right == SYS_RIGHT_WRITE && size) {
        char line[] = "copy +00000\n";
        if (!offset)
            line[5] = '=';
        for (int i = 10; i >= 6; i--) {
            line[i] = (char)('0' + size % 10);
            size /= 10;
        }
        cell_write(line, sizeof line - 1);
    }
    return ok;
}
