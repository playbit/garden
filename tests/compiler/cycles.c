/* The leaf arguments occupy the same registers on the cell and Darwin. */
#include <stdint.h>
#include <stdlib.h>
extern int     test_compare(const void*, const void*, size_t);
extern void*   test_copy(void*, const void*, size_t);
extern void*   test_set(void*, int, size_t);
static uint8_t x[4096], y[4096];

int main(int argc, char** argv) {
    if (argc != 3)
        return 1;
    size_t n = (size_t)atoi(argv[1]);
    if (n != 16 && n != 256 && n != sizeof x)
        return 1;
    unsigned count = (16 << 20) / n;
    switch (argv[2][0]) {
        case '0':
            for (unsigned i = 0; i < count; i++)
                if (test_compare(x, y, n))
                    return 2;
            break;
        case '1':
            for (unsigned i = 0; i < count; i++)
                if (test_copy(y, x, n) != y)
                    return 2;
            break;
        case '2':
            for (unsigned i = 0; i < count; i++)
                if (test_set(x, 0x181, n) != x)
                    return 2;
            if (x[n - 1] != 0x81)
                return 3;
            break;
        default: return 1;
    }
    return 0;
}
