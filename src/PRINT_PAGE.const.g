-- The size of print's buffer. Decision: a page, SYS_PAGE_SIZE of
-- cell/sys.h, since one WRITE carries up to a page from RAM and cell_write
-- bounces more through a page anyway.
const PRINT_PAGE int = 4096;
