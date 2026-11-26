/* Clipboard messages, shared with Garden's session clipboard and
 * garden-clipboard. A cell sends one packet per message. A port frame prefixes
 * the packet with a big-endian u16 (following bytes), then the supervisor's
 * little-endian u64 session. A frame containing only a session retires it in
 * the host. */
#ifndef GARDEN_CELL_CLIPBOARD_H
#define GARDEN_CELL_CLIPBOARD_H

#define CLIPBOARD_FRAME_MAX  4000
#define CLIPBOARD_PACKET_MAX (CLIPBOARD_FRAME_MAX - 2 - 8)
#define CLIPBOARD_HEADER     17 /* op:u8, request:u32, offer:u64, item:u16, format:u16, all LE */
enum { CLIPBOARD_CHUNK_MAX = CLIPBOARD_PACKET_MAX - CLIPBOARD_HEADER };
/* Slots 0 and 1 belong to the host and Home. */
#define CLIPBOARD_PEERS_MAX   16
#define CLIPBOARD_ITEMS_MAX   32
#define CLIPBOARD_FORMATS_MAX 32
#define CLIPBOARD_TYPE_MAX    255 /* UTF-8 bytes in an exact type identifier */
/* Limit on one representation and on all eager bytes in an offer. */
enum { CLIPBOARD_BYTES_MAX = 16 * 1024 * 1024 };
#define CLIPBOARD_REQUESTS_MAX 8 /* simultaneous promised reads on the Mac */

#define CLIPBOARD_IMPORT   1  /* body: native Paste ticket as u64 */
#define CLIPBOARD_BEGIN    2  /* body: item count as u16 */
#define CLIPBOARD_FORMAT   3  /* body: 0 eager or 1 promised, then UTF-8 type bytes */
#define CLIPBOARD_DATA     4  /* a nonempty contiguous piece of the selected representation */
#define CLIPBOARD_END_DATA 5  /* complete (including zero bytes) */
#define CLIPBOARD_PUBLISH  6  /* commit the complete staged offer */
#define CLIPBOARD_READ     7  /* select an offer, item and format */
#define CLIPBOARD_DONE     8  /* body: status as u8 */
#define CLIPBOARD_RELEASE  9  /* ownership ended, req = 0 */
#define CLIPBOARD_CANCEL   10 /* abandoned READ, same request/offer/item/format, empty body */

#define CLIPBOARD_OK        0
#define CLIPBOARD_STALE     1
#define CLIPBOARD_GONE      2
#define CLIPBOARD_TOO_LARGE 3
#define CLIPBOARD_DENIED    4
#define CLIPBOARD_INVALID   5
#endif
