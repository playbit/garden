/* Namespace aliases chosen for one short rendering. Indexed by namespace. */
#ifndef LANG_PROJECT_H
#define LANG_PROJECT_H

#include "lang/ast.h"

struct project_alias {
    uint32_t block, first, begin, end;
    uint32_t occurrences, savings;
    uint8_t  path_words; /* namespace words in the directive, or REF_KEEP_FULL */
    uint8_t  blocked, chosen, active;
};

struct projection {
    struct project_alias alias[NS_MAX];
    uint32_t             order[NS_MAX], count;
};

void project_candidates(struct projection* p, const struct unit* u, uint32_t def);

#endif
