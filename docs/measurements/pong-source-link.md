# 2026-11-21, M13 source sharing, two Gardens on one Mac

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB native pages. Each VM ran
Linux 7.3.3 with Garden's 4 KiB page configuration, four vCPUs, 2,048 MiB
and EL0 cells. Nested virtualization was disabled.

One run of `python3 tools/sharing/test-pong.py` used independent named stores.
The interrupted attempt passed through a byte tap after `garden link`. It
forwarded the first pack and 32 bytes of the second framed pack. The next
link connected the two Gardens directly. The recipe then dropped and collected
the original before fetching it cold, followed by the edited version.

| Attempt | Complete objects | Encoded object bytes | Wire bytes to recipient | Wire bytes to author | Recipient time |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cut in original | 4 | 462 | 908 | 63 | 17.670 ms |
| Resume original | 6 | 314 | 763 | 63 | 40.189 ms |
| Cold original | 10 | 776 | 1255 | 63 | 44.786 ms |
| Edit | 3 | 355 | 781 | 62 | 32.958 ms |

Each complete fetch took two protocol round trips, GET through the inventory
and WANT through END. Time starts when the recipient issues GET and ends
when it has committed the installed pin. On the cut, time ends after the
last accepted pack was committed. The bytes on the wire include escaped
framing, hashes, lengths and bitmap. Escaping a conversation ID can change
the wire count between runs.

The four complete payloads retained across the cut plus the six sent on
resume total the cold fetch exactly. Editing the input changed its text
and group and the main group that binds it. Both versions share the main
text, renderer, and system objects. Each offline binary was 9,144 bytes.
The recipe measures one local relay and one small closure. The elapsed
times exclude compiling and launching.
