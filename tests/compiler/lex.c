/* Host control for the raw lexer fixtures. Preserve the cumulative offsets
 * and quote count of lang/tree.c across files in the same unit. */
#include "lang/ast.h"
#include <stdio.h>

static struct tok tokens[LEX_TOKENS_MAX];
static char       source[EDIT_BYTES_MAX];

int main(void) {
    uint32_t size = 0, count = 0, quotes = 0, length;
    for (;;) {
        size_t header = fread(&length, 1, sizeof length, stdin);
        if (!header)
            break;
        if (header != sizeof length)
            return 1;
        if (length > sizeof source - size || fread(source, 1, length, stdin) != length)
            return 1;
        uint32_t n = lex(source, length, size, tokens + count, LEX_TOKENS_MAX - count, &quotes);
        if (!n || size + length - quotes > SRC_MAX)
            return 1;
        count += n;
        size += length;
    }
    if (ferror(stdin) || fwrite(&quotes, sizeof quotes, 1, stdout) != 1
        || fwrite(tokens, sizeof *tokens, count, stdout) != count)
        return 2;
    return fclose(stdout) != 0;
}
