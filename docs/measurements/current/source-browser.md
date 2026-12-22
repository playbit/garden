# Source definition reads through the Mac CLI on the M5 Max Garden VM

Reading a definition on the same root after a history query took a
median 7.6 ms, down from 231.1 ms. After listing sessions it took 7.6 ms,
down from 223.6 ms. A cold concurrent build can still delay a read by
seconds. [2026-12-21, retaining the tree across metadata reads](../source-browser-metadata.md)
