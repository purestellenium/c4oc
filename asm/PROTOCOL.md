# c4oc wire protocol (assembly edition)

The server (`asm/server.asm`, x86-64 Linux, no libc) and the client
(`asm/client.wat`, handwritten WebAssembly text) talk in binary. No JSON over
the socket. All integers are little-endian.

## HTTP

| Request | Answer |
|---|---|
| `GET /health` | `ok` |
| `GET /api/config` | `{"turnstile":"<site key>"}` or `{"turnstile":null}` |
| `POST /api/games`, JSON body `{"pid":"<uuid>","name":"…","clock":"none\|move30\|3+2\|5+3","captcha":"…"}` | `{"code":"abcde"}`; 400 bad request, 403 captcha failed, 413 too large (>4096), 503 too many games |
| `GET /ws?code=abcde&pid=<uuid>` with Upgrade | WebSocket (101) |
| `GET /index.html`, `/` and any other path not below | `index.html` (the app shell) |
| `GET /syscalls.js` | the JS glue |
| `GET /client.wasm` | the client, `application/wasm` |
| `GET /font.woff2` | Geist Pixel Square |
| `GET /favicon.svg` | the icon |

All of these files are `incbin`'d into the server binary.

## WebSocket frames

Binary frames only (opcode 2). Max client payload 1024 bytes.

### Client → server

| Bytes | Meaning |
|---|---|
| `'J'` then name (UTF-8, ≤ 120 bytes) | join; the server cleans the name |
| `'M'` col:u8 ply:u8 | move |
| `'R'` | rematch |
| `'C'` | claim the win |

### Server → client

`'E'` kind:u8 then message (UTF-8, rest of frame). kind: 1 not-found (server
then closes with 4404), 2 invalid, 3 full.

`'S'`: snapshot, sent to everyone in the game after every change. Times are
**relative to the moment the server sent the frame** (no serverNow): the
client notes when it arrived and counts from there.

| Offset | Type | Field |
|---|---|---|
| 0 | u8 | `'S'` (0x53) |
| 1 | u8 | your seat: 0, 1, 255 = watching |
| 2 | u8 | phase: 0 waiting, 1 playing, 2 over |
| 3 | u8 | first (seat) |
| 4 | u8 | turn (seat) |
| 5 | u8 | ticking seat, 255 = none |
| 6 | u8 | end kind: 0 none, 1 win, 2 draw, 3 timeout, 4 abandon |
| 7 | u8 | end winner (seat) |
| 8 | u8 | clock kind: 0 none, 1 move, 2 total |
| 9 | u8 | clock A: seconds (move) or minutes (total) |
| 10 | u8 | clock B: increment seconds (total) |
| 11 | u8 | number of moves |
| 12 | u16 | game number, from 1 (0 while waiting) |
| 14 | u16 | score seat 0 |
| 16 | u16 | score seat 1 |
| 18 | u16 | spectators |
| 20 | u8 | rematch seat 0 (0/1) |
| 21 | u8 | rematch seat 1 |
| 22 | u8 | player 0: 0 empty seat, 1 connected, 2 away |
| 23 | u8 | player 1: same |
| 24 | u32 | remaining ms seat 0 (0xFFFFFFFF: no clock) |
| 28 | u32 | remaining ms seat 1 |
| 32 | u32 | seat 0 absent for this many ms, 0xFFFFFFFF = present |
| 36 | u32 | seat 1 absent, same |
| 40 | u64 | winning cells, bit i = cell i (row*7+col, row 0 at top) |
| 48 | 42×u8 | board: 0 empty, 1 red, 2 yellow |
| 90 | 42×u8 | moves (columns), first `number of moves` used |
| 132 | u8 | code length (5) then the code |
| 138 | u8 | name 0 length (0 = empty seat), name 0 bytes |
| … | u8 | name 1 length, name 1 bytes |

Names are at most 20 code points (≤ 80 bytes).

Rules are the same as before: seat 0 is red (piece 1), seat 1 yellow
(piece 2), 30 s grace before claiming, coin flip for game 1, alternating
first player on rematch.
