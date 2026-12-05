; =============================================================================
;  c4oc :: the game server, in x86-64 assembly, because someone asked nicely
; =============================================================================
;
;  This used to be server/index.ts and server/game.ts: about 570 lines of
;  TypeScript on Bun, with a garbage collector, a JIT and a type checker
;  looking after it. Now it's this. No libc, no runtime, no allocator, no
;  safety net. Just `syscall` and a lot of registers we promise to put back
;  where we found them.
;
;  What it does, same as before:
;    POST /api/games      make a game, answer its code (JSON in, JSON out)
;    GET  /api/config     the Turnstile site key, or null
;    GET  /ws?code&pid    a WebSocket into a game (binary frames, PROTOCOL.md)
;    GET  /health         "ok"
;    GET  anything else   the app shell and its four friends, incbin'd below
;
;  How it does it:
;    - one thread, one epoll, level-triggered, timeouts doing the timers
;    - 4096 connection slots of 32 KiB each in .bss (128 MiB of address
;      space the kernel only backs when we touch it; cursed but free)
;    - 20000 game slots of 512 bytes, found by linear scan (it's fast. it's
;      fine. a CPU can compare 20000 qwords before you finish blinking)
;    - SHA-1 and base64 by hand, for the WebSocket handshake
;    - a JSON "parser" that knows exactly four keys and dislikes the rest
;    - Turnstile checks by fork+exec of curl, its stdout on a pipe in epoll
;
;  House rules for the code below:
;    - every function preserves every register except rax (its answer), and
;      the few that say otherwise. Slow? A little. Debuggable? Yes.
;    - structs are offsets (C_* for connections, G_* for games)
;    - times are ms on CLOCK_MONOTONIC; -1 means "null" for any time field
;
;  Build: see Makefile. nasm -f elf64, ld -static. Run: PORT=5200 ./c4oc
; =============================================================================

bits 64

; ----------------------------------------------------------------- files ----
; The Makefile tells us where these are; the defaults are for running nasm
; from asm/ by hand.
%ifndef INDEX_HTML
%define INDEX_HTML "index.html"
%endif
%ifndef SYSCALLS_JS
%define SYSCALLS_JS "syscalls.js"
%endif
%ifndef CLIENT_WASM
%define CLIENT_WASM "build/client.wasm"
%endif
%ifndef FONT_WOFF2
%define FONT_WOFF2 "assets/GeistPixel-Square.woff2"
%endif
%ifndef FAVICON_SVG
%define FAVICON_SVG "assets/favicon.svg"
%endif

; -------------------------------------------------------------- syscalls ----
%define SYS_READ          0
%define SYS_WRITE         1
%define SYS_CLOSE         3
%define SYS_RT_SIGACTION  13
%define SYS_DUP2          33
%define SYS_SOCKET        41
%define SYS_SENDTO        44
%define SYS_BIND          49
%define SYS_LISTEN        50
%define SYS_GETSOCKNAME   51
%define SYS_SETSOCKOPT    54
%define SYS_FORK          57
%define SYS_EXECVE        59
%define SYS_EXIT          60
%define SYS_WAIT4         61
%define SYS_KILL          62
%define SYS_FCNTL         72
%define SYS_CLOCK_GETTIME 228
%define SYS_EPOLL_WAIT    232
%define SYS_EPOLL_CTL     233
%define SYS_ACCEPT4       288
%define SYS_EPOLL_CREATE1 291
%define SYS_PIPE2         293
%define SYS_GETRANDOM     318

%define EAGAIN 11
%define EINTR  4

%define EPOLLIN  1
%define EPOLLOUT 4
%define EPOLLERR 8
%define EPOLLHUP 0x10

%define O_NONBLOCK 0x800
%define O_CLOEXEC  0x80000

; epoll data tags (high dword of the 64-bit data; the low dword is a slot)
%define TAG_LISTEN 1
%define TAG_CONN   2
%define TAG_PIPE   3

; ---------------------------------------------------------------- limits ----
%define MAXC        4096          ; connections
%define CSHIFT      15            ; 32 KiB per connection slot
%define MAXG        20000         ; games (same as the TS server)
%define GSHIFT      9             ; 512 bytes per game
%define RBUF_CAP    8192
%define WBUF_CAP    20480
%define BODY_MAX    4096          ; POST body cap, as before
%define WS_MAX      1024          ; max client payload, as before
%define GRACE_MS    30000
%define IDLE_MS     7200000       ; 2 h
%define SWEEP_MS    60000

; ---------------------------------------------------- connection layout ----
; state: 0 free, 1 reading HTTP, 2 WebSocket, 3 waiting on Turnstile,
;        4 closing (flush whatever's queued, then hang up)
%define C_FD       0              ; dd
%define C_SLOT     4              ; dd
%define C_STATE    8              ; db
%define C_DEAD     9              ; db  on the dead stack, to be closed
%define C_INDIRTY  10             ; db  on the dirty stack, to be flushed
%define C_EPOUT    11             ; db  EPOLLOUT armed
%define C_CLOCK    12             ; db  pending game: clock id 0..3
%define C_NAMELEN  13             ; db  pending game: name length
%define C_RLEN     16             ; dd
%define C_WLEN     20             ; dd
%define C_WOFF     24             ; dd
%define C_GAME     28             ; dd  game index or -1
%define C_NEXT     32             ; dd  next slot in the game's list, -1
%define C_TPIPE    36             ; dd  curl's stdout, -1
%define C_TPID     40             ; dd  curl's pid
%define C_TLEN     44             ; dd  bytes of curl output so far
%define C_SPTR     48             ; dq  static body still to send
%define C_SLEN     56             ; dq
%define C_PID      64             ; 36 bytes, the player id
%define C_NAME     104            ; 80 bytes, pending game: cleaned name
%define C_RBUF     4096
%define C_WBUF     12288

; ---------------------------------------------------------- game layout ----
%define G_USED     0              ; db
%define G_CK       1              ; db clock kind 0 none 1 move 2 total
%define G_CA       2              ; db seconds (move) / minutes (total)
%define G_CB       3              ; db increment seconds
%define G_PHASE    4              ; db 0 waiting 1 playing 2 over
%define G_FIRST    5
%define G_TURN     6
%define G_NMOVES   7
%define G_ENDK     8              ; db 0 none 1 win 2 draw 3 timeout 4 abandon
%define G_ENDW     9
%define G_REM0     10             ; rematch flags
%define G_REM1     11
%define G_SEATU0   12             ; seat taken
%define G_SEATU1   13
%define G_NL0      14             ; name lengths
%define G_NL1      15
%define G_FLAGSEAT 16
%define G_GAMENO   18             ; dw
%define G_SC0      20             ; dw
%define G_SC1      22             ; dw
%define G_CODE     24             ; dq, 5 chars + zero padding
%define G_HEAD     32             ; dd first connection slot, -1
%define G_WIN      40             ; dq winning cells
%define G_ABS0     48             ; dq absentSince, -1 = present
%define G_ABS1     56
%define G_BANK0    64             ; dq banked ms
%define G_BANK1    72
%define G_TSTART   80             ; dq turnStart, -1 = paused
%define G_SPENT    88
%define G_FLAGAT   96             ; dq when the flag falls, -1 = never
%define G_LAST     104            ; dq lastActive
%define G_BOARD    112            ; 42 bytes
%define G_MOVES    160            ; 42 bytes
%define G_PID0     208            ; 36 bytes  (seat 1 at +48)
%define G_PID1     256
%define G_NAME0    304            ; 80 bytes  (seat 1 at +80)
%define G_NAME1    384

; A length-prefixed string: label: db len, "text"
%macro LSTR 2+
%1: db %%e - %%s
%%s: db %2
%%e:
%endmacro

; A plain one with a _len equate
%macro BSTR 2+
%1: db %2
%1_len equ $ - %1
%endmacro

; =============================================================================
section .rodata
; =============================================================================

; ------------------------------------------------------- the whole site ----
; Yes, the site is inside the server. One file to deploy. Very 1997.
f_index:   incbin INDEX_HTML
f_index_len equ $ - f_index
f_js:      incbin SYSCALLS_JS
f_js_len equ $ - f_js
f_wasm:    incbin CLIENT_WASM
f_wasm_len equ $ - f_wasm
f_font:    incbin FONT_WOFF2
f_font_len equ $ - f_font
f_svg:     incbin FAVICON_SVG
f_svg_len equ $ - f_svg

; ------------------------------------------------------------ env names ----
s_env_port:   db "PORT=", 0
s_env_host:   db "HOST=", 0
s_env_origin: db "ORIGIN=", 0
s_env_tsite:  db "TURNSTILE_SITE_KEY=", 0
s_env_tsec:   db "TURNSTILE_SECRET=", 0
s_localhost:  db "localhost", 0

env_table:
    dq s_env_port,   env_port
    dq s_env_host,   env_host
    dq s_env_origin, env_origin
    dq s_env_tsite,  env_tsite
    dq s_env_tsec,   env_tsec
    dq 0

BSTR s_banner, "c4oc game server on http://localhost:"
BSTR s_nl, 10
BSTR s_err_host, "c4oc: HOST must be a dotted quad (or localhost)", 10
BSTR s_err_listen, "c4oc: cannot listen (is the port taken?)", 10
BSTR s_err_epoll, "c4oc: epoll_create1 failed", 10

; ----------------------------------------------------------------- HTTP ----
s_http11:   db "HTTP/1.1 ", 0
s_ctype:    db 13, 10, "content-type: ", 0
s_clen:     db 13, 10, "content-length: ", 0
s_tail:     db 13, 10, "cache-control: no-cache", 13, 10, "connection: close", 13, 10, 13, 10, 0

st_200: db "200 OK", 0
st_400: db "400 Bad Request", 0
st_403: db "403 Forbidden", 0
st_404: db "404 Not Found", 0
st_405: db "405 Method Not Allowed", 0
st_413: db "413 Payload Too Large", 0
st_426: db "426 Upgrade Required", 0
st_431: db "431 Request Header Fields Too Large", 0
st_503: db "503 Service Unavailable", 0

ct_text: db "text/plain; charset=utf-8", 0
ct_json: db "application/json", 0
ct_html: db "text/html; charset=utf-8", 0
ct_js:   db "text/javascript; charset=utf-8", 0
ct_wasm: db "application/wasm", 0
ct_font: db "font/woff2", 0
ct_svg:  db "image/svg+xml", 0

BSTR b_ok,         "ok"
BSTR b_badjson,    "Bad JSON"
BSTR b_badreq,     "Bad request"
BSTR b_captcha,    "Captcha failed"
BSTR b_toolarge,   "Too large"
BSTR b_toomany,    "Too many games right now"
BSTR b_notfound,   "Not found"
BSTR b_method,     "Method not allowed"
BSTR b_forbidden,  "Forbidden"
BSTR b_expectws,   "Expected a WebSocket"

BSTR j_code_pre,   '{"code":"'
BSTR j_code_post,  '"}'
BSTR j_cfg_pre,    '{"turnstile":"'
BSTR j_cfg_null,   '{"turnstile":null}'

s_101: db "HTTP/1.1 101 Switching Protocols", 13, 10
       db "upgrade: websocket", 13, 10
       db "connection: Upgrade", 13, 10
       db "sec-websocket-accept: ", 0
s_crlf2: db 13, 10, 13, 10, 0
ws_guid: db "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

; paths and methods
p_ws:       db "/ws", 0
p_games:    db "/api/games", 0
p_config:   db "/api/config", 0
p_health:   db "/health", 0
p_api:      db "/api/", 0
p_js:       db "/syscalls.js", 0
p_wasm:     db "/client.wasm", 0
p_font:     db "/font.woff2", 0
p_svg:      db "/favicon.svg", 0
m_get:      db "GET", 0
m_head:     db "HEAD", 0
m_post:     db "POST", 0

h_n_clen:   db "content-length", 0
h_n_key:    db "sec-websocket-key", 0
h_n_origin: db "origin", 0
h_n_upg:    db "upgrade", 0
h_n_cfip:   db "cf-connecting-ip", 0
v_websocket: db "websocket", 0

; ---------------------------------------------------------- game things ----
code_alphabet: db "abcdefghjkmnpqrstuvwxyz23456789"   ; 31, look-alikes out

; clock ids, in order: none, move30, 3+2, 5+3
clk_names:  dq k_none, k_move30, k_32, k_53
k_none:     db "none", 0
k_move30:   db "move30", 0
k_32:       db "3+2", 0
k_53:       db "5+3", 0
clk_kind:   db 0, 1, 2, 2
clk_a:      db 0, 30, 3, 5
clk_b:      db 0, 0, 2, 3

; the four directions a line can run, as (drow, dcol)
dirs:       db 0, 1,  1, 0,  1, 1,  1, -1

; Refusals, word for word from game.ts
LSTR r_watch,   "You are watching this game."
LSTR r_noton,   "The game is not on."
LSTR r_paused,  "The game is paused."
LSTR r_turn,    "It isn't your turn."
LSTR r_stale,   "That move is out of date."
LSTR r_time,    "Your time ran out."
LSTR r_full,    "That column is full."
LSTR r_stillon, "The game is still on."
LSTR r_here,    "Your opponent is here."
LSTR r_longer,  "Give them a little longer."
LSTR r_two,     "This game already has two players."
LSTR r_name,    "Pick a name first."
LSTR m_notfound, "This game does not exist (or has ended and been cleared away)."
LSTR m_nf_reason, "not found"

; ----------------------------------------------------------------- JSON ----
; the four keys we care about: name, name length, destination, cap, length var
json_keys:
    dq jk_pid,     3, j_pid,     64,   j_pid_len
    dq jk_name,    4, j_name,    4096, j_name_len
    dq jk_clock,   5, j_clock,   16,   j_clock_len
    dq jk_captcha, 7, j_captcha, 4096, j_captcha_len
    dq 0
jk_pid:     db "pid"
jk_name:    db "name"
jk_clock:   db "clock"
jk_captcha: db "captcha"

; ------------------------------------------------------------ Turnstile ----
a_curl:   db "/usr/bin/curl", 0
a_s:      db "-s", 0
a_m:      db "-m", 0
a_10:     db "10", 0
a_fs:     db "--form-string", 0
a_url:    db "https://challenges.cloudflare.com/turnstile/v0/siteverify", 0
a_secret_pre: db "secret=", 0
a_resp_pre:   db "response=", 0
a_ip_pre:     db "remoteip=", 0
s_success: db '"success":true'
s_success_len equ $ - s_success

; ------------------------------------------------------------- unicode ----
; Code points cleanName strips: \p{C}, or near enough. Cc, the Cf that
; matter, surrogates, private use, and the noncharacters we can be bothered
; to list. (Unassigned code points, Cn, would need the whole Unicode
; database. We are not incbin'ing the Unicode database. Probably.)
ctrl_ranges:
    dd 0x0000, 0x001F,  0x007F, 0x009F,  0x00AD, 0x00AD,  0x0600, 0x0605
    dd 0x061C, 0x061C,  0x06DD, 0x06DD,  0x070F, 0x070F,  0x0890, 0x0891
    dd 0x08E2, 0x08E2,  0x180E, 0x180E,  0x200B, 0x200F,  0x202A, 0x202E
    dd 0x2060, 0x2064,  0x2066, 0x206F,  0xD800, 0xDFFF,  0xE000, 0xF8FF
    dd 0xFDD0, 0xFDEF,  0xFEFF, 0xFEFF,  0xFFF9, 0xFFFB,  0xFFFE, 0xFFFF
    dd 0x110BD, 0x110BD, 0x110CD, 0x110CD, 0x13430, 0x1343F, 0x1BCA0, 0x1BCA3
    dd 0x1D173, 0x1D17A, 0xE0001, 0xE0001, 0xE0020, 0xE007F, 0xF0000, 0x10FFFF
ctrl_ranges_n equ ($ - ctrl_ranges) / 8

; What JavaScript's \s still matches once the controls are gone.
space_ranges:
    dd 0x0020, 0x0020,  0x00A0, 0x00A0,  0x1680, 0x1680,  0x2000, 0x200A
    dd 0x2028, 0x2029,  0x202F, 0x202F,  0x205F, 0x205F,  0x3000, 0x3000
space_ranges_n equ ($ - space_ranges) / 8

b64_alphabet: db "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

ping_frame: db 0x89, 0

; =============================================================================
section .data
; =============================================================================

one:        dd 1
sigact_ign: dq 1, 0, 0, 0         ; SIG_IGN, no flags, no restorer, no mask
next_sweep: dq 0
gtop:       dd 0                  ; one past the highest game slot ever used
gcount:     dd 0                  ; games alive
port:       dd 5200
listen_addr: dd 0                 ; 0.0.0.0
salen:      dd 16

; =============================================================================
section .bss
; =============================================================================

alignb 64
conns:      resb MAXC << CSHIFT   ; 128 MiB of hopes and dreams
games:      resb MAXG << GSHIFT   ; 10 MiB of Connect 4

freestack:  resd MAXC
freetop:    resd 1
deadstack:  resd MAXC
deadtop:    resd 1
dirtystack: resd MAXC
dirtytop:   resd 1

events:     resb 12 * 256         ; struct epoll_event is packed: 4 + 8
ev_tmp:     resb 16
envp:       resq 1
env_port:   resq 1
env_host:   resq 1
env_origin: resq 1
env_tsite:  resq 1
env_tsec:   resq 1
lfd:        resd 1
epfd:       resd 1
sockaddr:   resb 16
timeout_ms: resd 1

; parsed request (one at a time: we're single-threaded, globals are fine)
h_hdrend:   resd 1
h_mlen:     resd 1
h_path:     resq 1
h_plen:     resd 1
h_query:    resq 1
h_qlen:     resd 1
h_clen:     resq 1
h_key:      resq 1
h_keylen:   resd 1
h_origin:   resq 1
h_originlen: resd 1
h_cfip:     resq 1
h_cfiplen:  resd 1
h_upgrade:  resb 1
h_bad:      resb 1
h_head:     resb 1
q_code:     resq 1
q_codelen:  resd 1
q_codeset:  resb 1
q_pid:      resq 1
q_pidlen:   resd 1
q_pidset:   resb 1

; JSON fields
j_pid:      resb 64
j_pid_len:  resq 1
j_name:     resb 4096
j_name_len: resq 1
j_clock:    resb 16
j_clock_len: resq 1
j_captcha:  resb 4096
j_captcha_len: resq 1
j_key:      resb 16
junkbuf:    resb 16

; scratch
numbuf:     resb 32
codetmp:    resb 8
randbyte:   resb 8
namebuf:    resb 128
errbuf:     resb 160
ctlbuf:     resb 160
snapbuf:    resb 512
jsonbuf:    resb 256
discard:    resb 4096
mask4:      resb 4
sha_in:     resb 128
sha_buf:    resb 192
sha_w:      resd 80
sha_h:      resd 5
sha_out:    resb 20
b64_out:    resb 32
pipefds:    resd 2
argv_buf:   resq 16
arg_secret: resb 600
arg_resp:   resb 2100
arg_ip:     resb 96
statusbuf:  resb 16

; =============================================================================
section .text
; =============================================================================

global _start

; -----------------------------------------------------------------------------
;  _start: read the environment, open the door, and loop forever
; -----------------------------------------------------------------------------
_start:
    mov rbx, rsp
    mov rax, [rbx]                  ; argc
    lea r12, [rbx + rax*8 + 16]     ; skip argc, argv[], NULL -> envp
    mov [envp], r12

.env:
    mov rsi, [r12]
    test rsi, rsi
    jz .env_done
    mov r13, env_table
.envt:
    mov rdi, [r13]
    test rdi, rdi
    jz .env_next
    call strip_prefix
    test rax, rax
    jz .envt_next
    cmp byte [rax], 0               ; FOO= counts as unset, like `|| null`
    je .envt_next
    mov rdx, [r13 + 8]
    mov [rdx], rax
.envt_next:
    add r13, 16
    jmp .envt
.env_next:
    add r12, 8
    jmp .env
.env_done:

    ; PORT, default 5200. PORT=0 means "kernel, you pick" (the tests like it)
    mov rsi, [env_port]
    test rsi, rsi
    jz .port_ok
    call atou
    cmp rax, 65535
    ja .port_ok                     ; nonsense: keep 5200
    mov [port], eax
.port_ok:

    ; HOST, default 0.0.0.0, so the host's proxy can reach us
    mov rsi, [env_host]
    test rsi, rsi
    jz .host_ok
    mov rdi, s_localhost
    call streq
    test eax, eax
    jz .host_quad
    mov dword [listen_addr], 0x0100007f
    jmp .host_ok
.host_quad:
    call parse_ipv4
    jc bad_host
    mov [listen_addr], eax
.host_ok:

    ; Writing to a socket whose reader left should be an error, not a death
    mov eax, SYS_RT_SIGACTION
    mov edi, 13                     ; SIGPIPE
    mov rsi, sigact_ign
    xor edx, edx
    mov r10d, 8
    syscall

    ; the listening socket
    mov eax, SYS_SOCKET
    mov edi, 2                      ; AF_INET
    mov esi, 1 | O_NONBLOCK | O_CLOEXEC
    xor edx, edx
    syscall
    test eax, eax
    js bad_listen
    mov [lfd], eax

    mov eax, SYS_SETSOCKOPT
    mov edi, [lfd]
    mov esi, 1                      ; SOL_SOCKET
    mov edx, 2                      ; SO_REUSEADDR
    mov r10, one
    mov r8d, 4
    syscall

    mov word [sockaddr], 2
    mov eax, [port]
    xchg al, ah                     ; htons, the artisanal way
    mov [sockaddr + 2], ax
    mov eax, [listen_addr]
    mov [sockaddr + 4], eax
    mov eax, SYS_BIND
    mov edi, [lfd]
    mov rsi, sockaddr
    mov edx, 16
    syscall
    test eax, eax
    js bad_listen

    mov eax, SYS_LISTEN
    mov edi, [lfd]
    mov esi, 1024
    syscall
    test eax, eax
    js bad_listen

    ; which port did we get? (matters for PORT=0)
    mov eax, SYS_GETSOCKNAME
    mov edi, [lfd]
    mov rsi, sockaddr
    mov rdx, salen
    syscall
    movzx eax, word [sockaddr + 2]
    xchg al, ah
    mov [port], eax

    mov eax, SYS_EPOLL_CREATE1
    mov edi, O_CLOEXEC
    syscall
    test eax, eax
    js bad_epoll
    mov [epfd], eax

    mov edi, 1                      ; EPOLL_CTL_ADD
    mov esi, [lfd]
    mov edx, EPOLLIN
    mov rcx, TAG_LISTEN << 32
    call ep_ctl

    ; every connection slot starts free
    xor eax, eax
.fs:
    mov edx, MAXC - 1
    sub edx, eax
    mov [freestack + rax*4], edx
    inc eax
    cmp eax, MAXC
    jb .fs
    mov dword [freetop], MAXC

    call now_ms
    add rax, SWEEP_MS
    mov [next_sweep], rax

    ; the banner, so whoever started us knows where to look
    mov rsi, s_banner
    mov edx, s_banner_len
    call write_out
    mov eax, [port]
    mov rdi, numbuf
    call utoa
    mov rdx, rax
    mov rsi, numbuf
    call write_out
    mov rsi, s_nl
    mov edx, 1
    call write_out

; -----------------------------------------------------------------------------
;  The event loop. Timers first (they may queue frames), then flush and
;  close whatever needs it, then sleep until something happens or the
;  next flag is due to fall.
; -----------------------------------------------------------------------------
main_loop:
    call timers
    mov [timeout_ms], eax
    call post

    mov eax, SYS_EPOLL_WAIT
    mov edi, [epfd]
    mov rsi, events
    mov edx, 256
    mov r10d, [timeout_ms]
    syscall
    test eax, eax
    jle main_loop                   ; timeout, or EINTR, or something weird

    mov r15d, eax
    mov r14, events
.ev:
    mov esi, [r14]                  ; what happened
    mov rdx, [r14 + 4]              ; our data: tag << 32 | slot
    mov edi, edx
    shr rdx, 32
    cmp edx, TAG_LISTEN
    jne .ev_conn
    call on_listen
    jmp .ev_next
.ev_conn:
    cmp edx, TAG_CONN
    jne .ev_pipe
    call on_conn
    jmp .ev_next
.ev_pipe:
    cmp edx, TAG_PIPE
    jne .ev_next
    call on_pipe
.ev_next:
    add r14, 12
    dec r15d
    jnz .ev
    jmp main_loop

bad_host:
    mov rsi, s_err_host
    mov edx, s_err_host_len
    jmp die
bad_listen:
    mov rsi, s_err_listen
    mov edx, s_err_listen_len
    jmp die
bad_epoll:
    mov rsi, s_err_epoll
    mov edx, s_err_epoll_len
die:
    mov eax, SYS_WRITE
    mov edi, 2
    syscall
    mov eax, SYS_EXIT
    mov edi, 1
    syscall

; =============================================================================
;  Small helpers. Strings, numbers, memory, time.
; =============================================================================

; write_out(rsi=buf, rdx=len) -> stdout
write_out:
    push rcx
    push r11
    push rdi
    mov eax, SYS_WRITE
    mov edi, 1
    syscall
    pop rdi
    pop r11
    pop rcx
    ret

; strip_prefix(rsi=string, rdi=prefix\0) -> rax = past the prefix, or 0
strip_prefix:
    push rsi
    push rdi
    push rcx
.l:
    mov cl, [rdi]
    test cl, cl
    jz .yes
    cmp cl, [rsi]
    jne .no
    inc rsi
    inc rdi
    jmp .l
.yes:
    mov rax, rsi
    jmp .out
.no:
    xor eax, eax
.out:
    pop rcx
    pop rdi
    pop rsi
    ret

; streq(rsi, rdi: both \0-terminated) -> eax 1/0
streq:
    push rsi
    push rdi
    push rcx
.l:
    mov cl, [rsi]
    cmp cl, [rdi]
    jne .no
    test cl, cl
    jz .yes
    inc rsi
    inc rdi
    jmp .l
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rcx
    pop rdi
    pop rsi
    ret

; strlen(rsi) -> rax
strlen:
    push rcx
    xor eax, eax
.l:
    cmp byte [rsi + rax], 0
    je .out
    inc rax
    jmp .l
.out:
    pop rcx
    ret

; eq_len_cstr(rdi=ptr, edx=len, rsi=cstr) -> eax 1 if exactly equal
eq_len_cstr:
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    xor ecx, ecx
.l:
    mov r8b, [rsi + rcx]
    cmp ecx, edx
    je .end
    test r8b, r8b
    jz .no
    cmp r8b, [rdi + rcx]
    jne .no
    inc ecx
    jmp .l
.end:
    test r8b, r8b
    jnz .no
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; ci_eq(rdi=ptr, edx=len, rsi=lowercase cstr) -> eax 1 if equal ignoring case
ci_eq:
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    xor ecx, ecx
.l:
    mov r8b, [rsi + rcx]
    cmp ecx, edx
    je .end
    test r8b, r8b
    jz .no
    mov r9b, [rdi + rcx]
    cmp r9b, 'A'
    jb .c
    cmp r9b, 'Z'
    ja .c
    or r9b, 0x20
.c:
    cmp r8b, r9b
    jne .no
    inc ecx
    jmp .l
.end:
    test r8b, r8b
    jnz .no
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; atou(rsi=cstr) -> rax, or -1 if it isn't all digits (or is empty)
atou:
    push rsi
    push rcx
    xor eax, eax
    cmp byte [rsi], 0
    je .bad
.l:
    movzx ecx, byte [rsi]
    test ecx, ecx
    jz .out
    sub ecx, '0'
    cmp ecx, 9
    ja .bad
    imul rax, rax, 10
    add rax, rcx
    cmp rax, 0x7FFFFFFF
    ja .bad
    inc rsi
    jmp .l
.bad:
    mov rax, -1
.out:
    pop rcx
    pop rsi
    ret

; parse_ipv4(rsi=cstr) -> eax in network order; CF set if it isn't a.b.c.d
parse_ipv4:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    xor ebx, ebx                    ; the address
    xor edi, edi                    ; which octet
.oct:
    xor eax, eax
    xor ecx, ecx                    ; digits in this octet
.dig:
    movzx edx, byte [rsi]
    sub edx, '0'
    cmp edx, 9
    ja .sep
    imul eax, eax, 10
    add eax, edx
    inc ecx
    inc rsi
    cmp eax, 255
    ja .bad
    jmp .dig
.sep:
    test ecx, ecx
    jz .bad
    push rcx
    mov ecx, edi
    shl ecx, 3
    shl eax, cl
    pop rcx
    or ebx, eax
    inc edi
    movzx edx, byte [rsi]
    cmp edi, 4
    je .last
    cmp dl, '.'
    jne .bad
    inc rsi
    jmp .oct
.last:
    test dl, dl
    jnz .bad
    mov eax, ebx
    clc
    jmp .out
.bad:
    stc
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; utoa(rax=n, rdi=buf) -> rax = length
utoa:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rbx, 10
    xor ecx, ecx
.l:
    xor edx, edx
    div rbx
    add dl, '0'
    push rdx
    inc ecx
    test rax, rax
    jnz .l
    mov eax, ecx
.p:
    pop rdx
    mov [rdi], dl
    inc rdi
    dec ecx
    jnz .p
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; memcpy(rdi=dst, rsi=src, rdx=n)
memcpy:
    push rcx
    push rsi
    push rdi
    mov rcx, rdx
    rep movsb
    pop rdi
    pop rsi
    pop rcx
    ret

; memzero(rdi=dst, rdx=n)
memzero:
    push rcx
    push rdi
    push rax
    mov rcx, rdx
    xor eax, eax
    rep stosb
    pop rax
    pop rdi
    pop rcx
    ret

; memmem(rdi=hay, rsi=hay len, rdx=needle, rcx=needle len) -> eax 1/0
memmem:
    push rbx
    push r8
    push r9
    xor r8d, r8d                    ; start
.o:
    lea rax, [r8 + rcx]
    cmp rax, rsi
    ja .no
    xor r9d, r9d
.i:
    cmp r9, rcx
    je .yes
    lea rax, [r8 + r9]
    mov bl, [rdi + rax]
    cmp bl, [rdx + r9]
    jne .n
    inc r9
    jmp .i
.n:
    inc r8
    jmp .o
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r9
    pop r8
    pop rbx
    ret

; now_ms() -> rax, milliseconds on the monotonic clock
now_ms:
    push rcx
    push rdx
    push rsi
    push rdi
    push r11
    sub rsp, 16
    mov eax, SYS_CLOCK_GETTIME
    mov edi, 1                      ; CLOCK_MONOTONIC
    mov rsi, rsp
    syscall
    mov rax, [rsp + 8]              ; nanoseconds
    xor edx, edx
    mov ecx, 1000000
    div rcx
    mov rcx, [rsp]                  ; seconds
    imul rcx, rcx, 1000
    add rax, rcx
    add rsp, 16
    pop r11
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; random_bytes(rdi=buf, esi=n): getrandom, which never fails for small n
random_bytes:
    push rcx
    push rdx
    push rsi
    push rdi
    push r11
    mov eax, SYS_GETRANDOM
    mov edx, esi
    mov esi, edx
    xor edx, edx
    syscall
    pop r11
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; ep_ctl(edi=op, esi=fd, edx=events, rcx=data)
ep_ctl:
    push rcx
    push rdx
    push rsi
    push rdi
    push r10
    push r11
    mov [ev_tmp], edx
    mov [ev_tmp + 4], rcx
    mov eax, SYS_EPOLL_CTL
    mov edx, esi
    mov esi, edi
    mov edi, [epfd]
    mov r10, ev_tmp
    syscall
    pop r11
    pop r10
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; close_fd(edi=fd)
close_fd:
    push rcx
    push r11
    mov eax, SYS_CLOSE
    syscall
    pop r11
    pop rcx
    ret

; =============================================================================
;  SHA-1 and base64, for one header. Sixty lines of bit soup so a browser
;  believes we read RFC 6455.
; =============================================================================

; sha1(rsi=msg, rdx=len <= 119, rdi=out 20 bytes)
sha1:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push rdi
    ; message, 0x80, zeros, 64-bit big-endian bit length
    push rdi
    push rdx
    mov rdi, sha_buf
    mov edx, 128
    call memzero
    pop rdx
    mov rdi, sha_buf
    call memcpy
    pop rdi
    mov byte [sha_buf + rdx], 0x80
    lea rbx, [rdx + 8 + 64]         ; blocks = (len + 9 + 63) / 64
    shr rbx, 6
    mov rax, rdx
    shl rax, 3
    bswap rax
    mov rcx, rbx
    shl rcx, 6
    mov [sha_buf + rcx - 8], rax
    mov dword [sha_h],      0x67452301
    mov dword [sha_h + 4],  0xEFCDAB89
    mov dword [sha_h + 8],  0x98BADCFE
    mov dword [sha_h + 12], 0x10325476
    mov dword [sha_h + 16], 0xC3D2E1F0
    mov rsi, sha_buf
.block:
    ; W[0..15] big-endian, W[16..79] the xor-rotate dance
    xor ecx, ecx
.w16:
    mov eax, [rsi + rcx*4]
    bswap eax
    mov [sha_w + rcx*4], eax
    inc ecx
    cmp ecx, 16
    jb .w16
.w80:
    mov eax, [sha_w + rcx*4 - 12]
    xor eax, [sha_w + rcx*4 - 32]
    xor eax, [sha_w + rcx*4 - 56]
    xor eax, [sha_w + rcx*4 - 64]
    rol eax, 1
    mov [sha_w + rcx*4], eax
    inc ecx
    cmp ecx, 80
    jb .w80
    mov r8d,  [sha_h]               ; a
    mov r9d,  [sha_h + 4]           ; b
    mov r10d, [sha_h + 8]           ; c
    mov r11d, [sha_h + 12]          ; d
    mov r12d, [sha_h + 16]          ; e
    xor ecx, ecx
.round:
    cmp ecx, 20
    jae .r2
    mov eax, r9d                    ; (b & c) | (~b & d)
    and eax, r10d
    mov edx, r9d
    not edx
    and edx, r11d
    or eax, edx
    mov r13d, 0x5A827999
    jmp .mix
.r2:
    cmp ecx, 40
    jae .r3
    mov eax, r9d
    xor eax, r10d
    xor eax, r11d
    mov r13d, 0x6ED9EBA1
    jmp .mix
.r3:
    cmp ecx, 60
    jae .r4
    mov eax, r9d                    ; majority
    and eax, r10d
    mov edx, r9d
    and edx, r11d
    or eax, edx
    mov edx, r10d
    and edx, r11d
    or eax, edx
    mov r13d, 0x8F1BBCDC
    jmp .mix
.r4:
    mov eax, r9d
    xor eax, r10d
    xor eax, r11d
    mov r13d, 0xCA62C1D6
.mix:
    mov edx, r8d
    rol edx, 5
    add edx, eax
    add edx, r12d
    add edx, r13d
    add edx, [sha_w + rcx*4]
    mov r12d, r11d
    mov r11d, r10d
    mov r10d, r9d
    rol r10d, 30
    mov r9d, r8d
    mov r8d, edx
    inc ecx
    cmp ecx, 80
    jb .round
    add [sha_h], r8d
    add [sha_h + 4], r9d
    add [sha_h + 8], r10d
    add [sha_h + 12], r11d
    add [sha_h + 16], r12d
    add rsi, 64
    dec rbx
    jnz .block
    pop rdi
    xor ecx, ecx
.outl:
    mov eax, [sha_h + rcx*4]
    bswap eax
    mov [rdi + rcx*4], eax
    inc ecx
    cmp ecx, 5
    jb .outl
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; base64(rsi=src, rdx=len, rdi=dst) -> rax = output length
base64:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    mov r8, rdi
.l:
    cmp rdx, 3
    jb .tail
    movzx eax, byte [rsi]
    shl eax, 16
    movzx ebx, byte [rsi + 1]
    shl ebx, 8
    or eax, ebx
    movzx ebx, byte [rsi + 2]
    or eax, ebx
    mov ecx, 4
.q:
    mov ebx, eax
    shr ebx, 18
    and ebx, 63
    mov bl, [b64_alphabet + rbx]
    mov [rdi], bl
    inc rdi
    shl eax, 6
    dec ecx
    jnz .q
    add rsi, 3
    sub rdx, 3
    jmp .l
.tail:
    test rdx, rdx
    jz .done
    movzx eax, byte [rsi]
    shl eax, 16
    cmp rdx, 2
    jb .t1
    movzx ebx, byte [rsi + 1]
    shl ebx, 8
    or eax, ebx
.t1:
    mov ebx, eax
    shr ebx, 18
    and ebx, 63
    mov bl, [b64_alphabet + rbx]
    mov [rdi], bl
    mov ebx, eax
    shr ebx, 12
    and ebx, 63
    mov bl, [b64_alphabet + rbx]
    mov [rdi + 1], bl
    mov byte [rdi + 3], '='
    mov byte [rdi + 2], '='
    cmp rdx, 2
    jb .t2
    mov ebx, eax
    shr ebx, 6
    and ebx, 63
    mov bl, [b64_alphabet + rbx]
    mov [rdi + 2], bl
.t2:
    add rdi, 4
.done:
    mov rax, rdi
    sub rax, r8
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; =============================================================================
;  UTF-8 and cleanName. JavaScript gets to say [...s].slice(0, 20); we get
;  to decode it by hand and pretend that's the same thing. It mostly is.
; =============================================================================

; utf8_next: decode one code point at r12 (end r13), advance r12 -> eax.
; Anything malformed comes out as U+FFFD and costs one byte.
utf8_next:
    push rcx
    push rdx
    push rsi
    push r8
    push r9
    movzx eax, byte [r12]
    cmp eax, 0x80
    jb .one
    cmp eax, 0xC2
    jb .bad
    cmp eax, 0xE0
    jb .two
    cmp eax, 0xF0
    jb .three
    cmp eax, 0xF5
    jb .four
    jmp .bad
.one:
    inc r12
    jmp .out
.two:
    mov ecx, 1
    and eax, 0x1F
    mov esi, 0x80
    jmp .cont
.three:
    mov ecx, 2
    and eax, 0x0F
    mov esi, 0x800
    jmp .cont
.four:
    mov ecx, 3
    and eax, 0x07
    mov esi, 0x10000
.cont:
    lea rdx, [r12 + rcx]
    cmp rdx, r13
    jae .bad
    lea rdx, [r12 + 1]
.cl:
    movzx r8d, byte [rdx]
    mov r9d, r8d
    and r9d, 0xC0
    cmp r9d, 0x80
    jne .bad
    shl eax, 6
    and r8d, 0x3F
    or eax, r8d
    inc rdx
    dec ecx
    jnz .cl
    cmp eax, esi
    jb .bad                         ; overlong
    cmp eax, 0x10FFFF
    ja .bad
    mov r8d, eax
    and r8d, 0xFFFFF800
    cmp r8d, 0xD800
    je .bad                         ; a surrogate, in UTF-8, how rude
    mov r12, rdx
    jmp .out
.bad:
    inc r12
    mov eax, 0xFFFD
.out:
    pop r9
    pop r8
    pop rsi
    pop rdx
    pop rcx
    ret

; utf8_put(eax=code point) at r15, advancing r15
utf8_put:
    push rax
    push rcx
    cmp eax, 0x80
    jae .m2
    mov [r15], al
    inc r15
    jmp .out
.m2:
    cmp eax, 0x800
    jae .m3
    mov ecx, eax
    shr ecx, 6
    or cl, 0xC0
    mov [r15], cl
    and al, 0x3F
    or al, 0x80
    mov [r15 + 1], al
    add r15, 2
    jmp .out
.m3:
    cmp eax, 0x10000
    jae .m4
    mov ecx, eax
    shr ecx, 12
    or cl, 0xE0
    mov [r15], cl
    mov ecx, eax
    shr ecx, 6
    and cl, 0x3F
    or cl, 0x80
    mov [r15 + 1], cl
    and al, 0x3F
    or al, 0x80
    mov [r15 + 2], al
    add r15, 3
    jmp .out
.m4:
    mov ecx, eax
    shr ecx, 18
    or cl, 0xF0
    mov [r15], cl
    mov ecx, eax
    shr ecx, 12
    and cl, 0x3F
    or cl, 0x80
    mov [r15 + 1], cl
    mov ecx, eax
    shr ecx, 6
    and cl, 0x3F
    or cl, 0x80
    mov [r15 + 2], cl
    and al, 0x3F
    or al, 0x80
    mov [r15 + 3], al
    add r15, 4
.out:
    pop rcx
    pop rax
    ret

; in_ranges(edi=cp, rsi=table, ecx=count) -> eax 1/0
in_ranges:
    push rcx
    push rsi
.l:
    test ecx, ecx
    jz .no
    cmp edi, [rsi]
    jb .n
    cmp edi, [rsi + 4]
    jbe .yes
.n:
    add rsi, 8
    dec ecx
    jmp .l
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rsi
    pop rcx
    ret

; clean_name(rsi=src, rdx=len, rdi=dst) -> rax = bytes written (<= 80)
; strip controls, squash whitespace runs to one space, trim, keep 20 code
; points, trim again. Same as protocol.ts cleanName.
clean_name:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r10
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov r14, rdi
    mov r15, rdi
    xor ebx, ebx                    ; code points kept
    xor r10d, r10d                  ; a space is owed
.loop:
    cmp r12, r13
    jae .end
    call utf8_next
    mov edi, eax
    mov rsi, ctrl_ranges
    mov ecx, ctrl_ranges_n
    call in_ranges
    test eax, eax
    jnz .loop
    mov rsi, space_ranges
    mov ecx, space_ranges_n
    call in_ranges
    test eax, eax
    jz .solid
    test ebx, ebx
    jz .loop                        ; leading space: trimmed
    mov r10d, 1
    jmp .loop
.solid:
    test r10d, r10d
    jz .emit
    xor r10d, r10d
    cmp ebx, 20
    jae .end
    mov byte [r15], ' '
    inc r15
    inc ebx
.emit:
    cmp ebx, 20
    jae .end
    mov eax, edi
    call utf8_put
    inc ebx
    jmp .loop
.end:
    cmp r15, r14                    ; a space as the 20th: trimmed too
    je .done
    cmp byte [r15 - 1], ' '
    jne .done
    dec r15
.done:
    mov rax, r15
    sub rax, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop r10
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; =============================================================================
;  JSON, the bare minimum: one object, string values for the keys we know,
;  anything else skipped (loosely; we are a parser of low standards).
;  Cursor in r12, end in r13.
; =============================================================================

skip_ws:
.l:
    cmp r12, r13
    jae .out
    cmp byte [r12], ' '
    je .s
    cmp byte [r12], 9
    je .s
    cmp byte [r12], 10
    je .s
    cmp byte [r12], 13
    je .s
.out:
    ret
.s:
    inc r12
    jmp .l

; json_str: r12 just past the opening quote. rdi=dst, rdx=cap.
; -> rax = decoded length (may exceed cap; only cap bytes stored), or -1.
; r12 ends just past the closing quote. Lone surrogates vanish, the way
; cleanName would have removed them anyway.
json_str:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r15
    mov r9, rdi
    mov r10, rdx
    xor ebx, ebx
.l:
    cmp r12, r13
    jae .err
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .done
    cmp al, '\'
    je .esc
    cmp al, 0x20
    jb .err
.put:
    call .emit
    jmp .l
.esc:
    cmp r12, r13
    jae .err
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .put
    cmp al, '\'
    je .put
    cmp al, '/'
    je .put
    mov ecx, 8
    cmp al, 'b'
    je .putc
    mov ecx, 12
    cmp al, 'f'
    je .putc
    mov ecx, 10
    cmp al, 'n'
    je .putc
    mov ecx, 13
    cmp al, 'r'
    je .putc
    mov ecx, 9
    cmp al, 't'
    je .putc
    cmp al, 'u'
    jne .err
    call .hex4
    jc .err
    cmp eax, 0xD800
    jb .cp
    cmp eax, 0xDFFF
    ja .cp
    cmp eax, 0xDC00
    jae .l                          ; lone low surrogate: gone
    ; a high surrogate; is a low one next?
    lea rcx, [r12 + 6]
    cmp rcx, r13
    ja .l
    cmp byte [r12], '\'
    jne .l
    cmp byte [r12 + 1], 'u'
    jne .l
    mov r8d, eax
    add r12, 2
    call .hex4
    jc .err
    cmp eax, 0xDC00
    jb .unpaired
    cmp eax, 0xDFFF
    ja .unpaired
    sub r8d, 0xD800
    shl r8d, 10
    sub eax, 0xDC00
    add eax, r8d
    add eax, 0x10000
    jmp .cp
.unpaired:                          ; drop the high one, keep this one
    cmp eax, 0xD800
    jb .cp
    cmp eax, 0xDFFF
    ja .cp
    jmp .l
.putc:
    mov eax, ecx
    jmp .put
.cp:
    ; encode into numbuf, then emit byte by byte (the cap check lives there)
    mov r15, numbuf
    call utf8_put
    mov rsi, numbuf
.cpl:
    cmp rsi, r15
    jae .l
    movzx eax, byte [rsi]
    call .emit
    inc rsi
    jmp .cpl
.done:
    mov rax, rbx
    jmp .out
.err:
    mov rax, -1
.out:
    pop r15
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret
.emit:                              ; al -> dst, if there's room
    cmp rbx, r10
    jae .e1
    mov [r9 + rbx], al
.e1:
    inc rbx
    ret
.hex4:                              ; 4 hex digits at r12 -> eax, CF on junk
    lea rcx, [r12 + 4]
    cmp rcx, r13
    ja .hbad
    xor eax, eax
    mov ecx, 4
.hl:
    movzx edx, byte [r12]
    sub edx, '0'
    cmp edx, 9
    jbe .hd
    movzx edx, byte [r12]
    or edx, 0x20
    sub edx, 'a'
    cmp edx, 5
    ja .hbad
    add edx, 10
.hd:
    shl eax, 4
    or eax, edx
    inc r12
    dec ecx
    jnz .hl
    clc
    ret
.hbad:
    stc
    ret

; skip_value: anything that isn't a string, at r12. CF on nonsense.
skip_value:
    push rcx
    push rdx
    push rdi
    xor ecx, ecx
    mov rdx, r12
.l:
    cmp r12, r13
    jae .end
    mov al, [r12]
    cmp al, '"'
    je .str
    cmp al, '{'
    je .open
    cmp al, '['
    je .open
    cmp al, '}'
    je .close
    cmp al, ']'
    je .close
    cmp al, ','
    je .comma
    inc r12
    jmp .l
.open:
    inc ecx
    inc r12
    jmp .l
.close:
    test ecx, ecx
    jz .end
    dec ecx
    inc r12
    jmp .l
.comma:
    test ecx, ecx
    jz .end
    inc r12
    jmp .l
.str:
    inc r12
    push rdx
    mov rdi, junkbuf
    xor edx, edx
    call json_str
    pop rdx
    cmp rax, -1
    je .bad
    jmp .l
.end:
    cmp r12, rdx
    je .bad
    test ecx, ecx
    jnz .bad
    clc
    jmp .out
.bad:
    stc
.out:
    pop rdi
    pop rdx
    pop rcx
    ret

; json_body(rsi=body, rdx=len) -> eax 1 if it was an object we could read
json_body:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov qword [j_pid_len], -1
    mov qword [j_name_len], -1
    mov qword [j_clock_len], -1
    mov qword [j_captcha_len], -1
    call skip_ws
    cmp r12, r13
    jae .bad
    cmp byte [r12], '{'
    jne .bad
    inc r12
    call skip_ws
    cmp r12, r13
    jae .bad
    cmp byte [r12], '}'
    je .empty
.member:
    cmp r12, r13
    jae .bad
    cmp byte [r12], '"'
    jne .bad
    inc r12
    mov rdi, j_key
    mov edx, 16
    call json_str
    cmp rax, -1
    je .bad
    mov r14, rax
    call skip_ws
    cmp r12, r13
    jae .bad
    cmp byte [r12], ':'
    jne .bad
    inc r12
    call skip_ws
    ; which key is it?
    mov rbx, json_keys
.k:
    cmp qword [rbx], 0
    je .nokey
    cmp r14, [rbx + 8]
    jne .kn
    mov rsi, [rbx]
    mov rdi, j_key
    mov rcx, r14
    push rsi
    push rdi
    repe cmpsb
    pop rdi
    pop rsi
    je .gotkey
.kn:
    add rbx, 40
    jmp .k
.nokey:
    xor ebx, ebx
.gotkey:
    cmp r12, r13
    jae .bad
    cmp byte [r12], '"'
    jne .nonstr
    inc r12
    test rbx, rbx
    jz .junk
    mov rdi, [rbx + 16]
    mov rdx, [rbx + 24]
    call json_str
    cmp rax, -1
    je .bad
    mov rcx, [rbx + 32]
    mov [rcx], rax
    jmp .after
.junk:
    mov rdi, junkbuf
    xor edx, edx
    call json_str
    cmp rax, -1
    je .bad
    jmp .after
.nonstr:
    call skip_value
    jc .bad
    test rbx, rbx
    jz .after
    mov rcx, [rbx + 32]
    mov qword [rcx], -1
.after:
    call skip_ws
    cmp r12, r13
    jae .bad
    mov al, [r12]
    inc r12
    cmp al, ','
    je .comma
    cmp al, '}'
    je .closed
    jmp .bad
.comma:
    call skip_ws
    jmp .member
.empty:
    inc r12
.closed:
    call skip_ws
    cmp r12, r13
    jne .bad
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; is_pid(rsi=ptr, edx=len) -> eax: /^[0-9a-f-]{36}$/i
is_pid:
    push rcx
    push rdx
    cmp edx, 36
    jne .no
    xor ecx, ecx
.l:
    movzx edx, byte [rsi + rcx]
    cmp dl, '-'
    je .ok
    cmp dl, '0'
    jb .no
    cmp dl, '9'
    jbe .ok
    or dl, 0x20
    cmp dl, 'a'
    jb .no
    cmp dl, 'f'
    ja .no
.ok:
    inc ecx
    cmp ecx, 36
    jb .l
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdx
    pop rcx
    ret

; is_code(rsi=ptr, edx=len) -> eax: five letters of the alphabet
is_code:
    push rcx
    push rdx
    push rdi
    cmp edx, 5
    jne .no
    xor ecx, ecx
.l:
    mov dl, [rsi + rcx]
    xor edi, edi
.a:
    cmp dl, [code_alphabet + rdi]
    je .ok
    inc edi
    cmp edi, 31
    jb .a
    jmp .no
.ok:
    inc ecx
    cmp ecx, 5
    jb .l
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop rdi
    pop rdx
    pop rcx
    ret

; =============================================================================
;  Connection plumbing: queues, stacks, flushing, closing.
;  Nothing closes a socket in the middle of things. Doomed connections go on
;  the dead stack, connections with bytes to send go on the dirty stack, and
;  `post` deals with both between events. This is what keeps a broadcast
;  from closing the list it's walking.
; =============================================================================

; conn pointer from slot: rax = conns + slot << 15
%macro CONN 2
    mov %1, %2
    shl %1, CSHIFT
    add %1, conns
%endmacro

; mark_dead(rdi=c)
mark_dead:
    push rcx
    push rax
    cmp byte [rdi + C_DEAD], 0
    jne .out
    mov byte [rdi + C_DEAD], 1
    mov ecx, [deadtop]
    mov eax, [rdi + C_SLOT]
    mov [deadstack + rcx*4], eax
    inc dword [deadtop]
.out:
    pop rax
    pop rcx
    ret

; mark_dirty(rdi=c)
mark_dirty:
    push rcx
    push rax
    cmp byte [rdi + C_INDIRTY], 0
    jne .out
    mov byte [rdi + C_INDIRTY], 1
    mov ecx, [dirtytop]
    mov eax, [rdi + C_SLOT]
    mov [dirtystack + rcx*4], eax
    inc dword [dirtytop]
.out:
    pop rax
    pop rcx
    ret

; wappend(rdi=c, rsi=src, rdx=len). A client too slow to keep up gets cut off.
wappend:
    push rax
    push rcx
    push rsi
    push rdi
    cmp byte [rdi + C_STATE], 0
    je .out
    cmp byte [rdi + C_DEAD], 0
    jne .out
    mov eax, [rdi + C_WLEN]
    lea ecx, [eax + edx]
    cmp ecx, WBUF_CAP
    ja .over
    mov [rdi + C_WLEN], ecx
    push rdi
    lea rdi, [rdi + C_WBUF + rax]
    mov rcx, rdx
    rep movsb
    pop rdi
    call mark_dirty
    jmp .out
.over:
    call mark_dead
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rax
    ret

; wcstr(rdi=c, rsi=cstr)
wcstr:
    push rdx
    push rax
    call strlen
    mov rdx, rax
    call wappend
    pop rax
    pop rdx
    ret

; wnum(rdi=c, rax=n)
wnum:
    push rdx
    push rsi
    push rdi
    push rax
    mov rdi, numbuf
    call utoa
    mov rdx, rax
    pop rax
    pop rdi
    mov rsi, numbuf
    call wappend
    pop rsi
    pop rdx
    ret

; sendit(rbx=c, rsi=buf, rdx=len) -> rax
sendit:
    push rcx
    push rdi
    push r8
    push r9
    push r10
    push r11
    mov eax, SYS_SENDTO
    mov edi, [rbx + C_FD]
    mov r10d, 0x4000                ; MSG_NOSIGNAL, belt and braces
    xor r8d, r8d
    xor r9d, r9d
    syscall
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rcx
    ret

; flush(rdi=c): send what we can; arm EPOLLOUT for the rest
flush:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    mov rbx, rdi
    cmp byte [rbx + C_STATE], 0
    je .out
    cmp byte [rbx + C_DEAD], 0
    jne .out
.w:
    mov edx, [rbx + C_WLEN]
    mov eax, [rbx + C_WOFF]
    sub edx, eax
    jz .wdone
    lea rsi, [rbx + C_WBUF + rax]
    call sendit
    cmp rax, -EAGAIN
    je .block
    cmp rax, -EINTR
    je .w
    test rax, rax
    js .dead
    add [rbx + C_WOFF], eax
    jmp .w
.wdone:
    mov dword [rbx + C_WOFF], 0
    mov dword [rbx + C_WLEN], 0
.s:
    mov rdx, [rbx + C_SLEN]
    test rdx, rdx
    jz .sdone
    mov rsi, [rbx + C_SPTR]
    call sendit
    cmp rax, -EAGAIN
    je .block
    cmp rax, -EINTR
    je .s
    test rax, rax
    js .dead
    add [rbx + C_SPTR], rax
    sub [rbx + C_SLEN], rax
    jmp .s
.sdone:
    cmp byte [rbx + C_EPOUT], 0
    je .nd
    mov byte [rbx + C_EPOUT], 0
    mov edi, 3                      ; EPOLL_CTL_MOD
    mov esi, [rbx + C_FD]
    mov edx, EPOLLIN
    mov ecx, [rbx + C_SLOT]
    mov rax, TAG_CONN << 32
    or rcx, rax
    call ep_ctl
.nd:
    cmp byte [rbx + C_STATE], 4
    jne .out
    mov rdi, rbx
    call mark_dead                  ; said our piece, hang up
    jmp .out
.block:
    cmp byte [rbx + C_EPOUT], 0
    jne .out
    mov byte [rbx + C_EPOUT], 1
    mov edi, 3
    mov esi, [rbx + C_FD]
    mov edx, EPOLLIN | EPOLLOUT
    mov ecx, [rbx + C_SLOT]
    mov rax, TAG_CONN << 32
    or rcx, rax
    call ep_ctl
    jmp .out
.dead:
    mov rdi, rbx
    call mark_dead
.out:
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; close_conn(rdi=c): leave the game, kill any curl, hang up, free the slot
close_conn:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r10
    push r11
    mov rbx, rdi
    cmp byte [rbx + C_STATE], 0
    je .out
    call ws_detach
    mov edi, [rbx + C_TPIPE]
    cmp edi, -1
    je .nopipe
    call close_fd
    mov dword [rbx + C_TPIPE], -1
    mov eax, SYS_KILL
    mov edi, [rbx + C_TPID]
    mov esi, 9
    syscall
    mov eax, SYS_WAIT4
    mov edi, [rbx + C_TPID]
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    syscall
.nopipe:
    mov edi, [rbx + C_FD]
    call close_fd
    mov byte [rbx + C_STATE], 0
    mov ecx, [freetop]
    mov eax, [rbx + C_SLOT]
    mov [freestack + rcx*4], eax
    inc dword [freetop]
.out:
    pop r11
    pop r10
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; post: reap the dead, flush the dirty, until neither stack has anything
post:
    push rax
    push rcx
    push rdi
.again:
    mov ecx, [deadtop]
    test ecx, ecx
    jz .dirty
    dec ecx
    mov [deadtop], ecx
    mov eax, [deadstack + rcx*4]
    CONN rdi, rax
    call close_conn
    jmp .again
.dirty:
    mov ecx, [dirtytop]
    test ecx, ecx
    jz .out
    dec ecx
    mov [dirtytop], ecx
    mov eax, [dirtystack + rcx*4]
    CONN rdi, rax
    mov byte [rdi + C_INDIRTY], 0
    call flush
    jmp .again
.out:
    pop rdi
    pop rcx
    pop rax
    ret

; =============================================================================
;  Events
; =============================================================================

; on_listen: take everyone waiting at the door
on_listen:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r10
    push r11
    push r12
    push r13
.acc:
    mov eax, SYS_ACCEPT4
    mov edi, [lfd]
    xor esi, esi
    xor edx, edx
    mov r10d, O_NONBLOCK | O_CLOEXEC
    syscall
    test eax, eax
    js .done
    mov ebx, eax
    cmp dword [freetop], 0
    je .reject
    dec dword [freetop]
    mov ecx, [freetop]
    mov r12d, [freestack + rcx*4]
    CONN r13, r12
    mov rdi, r13
    mov edx, 512
    call memzero
    mov [r13 + C_FD], ebx
    mov [r13 + C_SLOT], r12d
    mov byte [r13 + C_STATE], 1
    mov dword [r13 + C_GAME], -1
    mov dword [r13 + C_NEXT], -1
    mov dword [r13 + C_TPIPE], -1
    mov eax, SYS_SETSOCKOPT         ; TCP_NODELAY: moves are tiny, send now
    mov edi, ebx
    mov esi, 6
    mov edx, 1
    mov r10, one
    mov r8d, 4
    syscall
    mov edi, 1
    mov esi, ebx
    mov edx, EPOLLIN
    mov rcx, TAG_CONN << 32
    or rcx, r12
    call ep_ctl
    jmp .acc
.reject:                            ; 4096 people at once? sorry, full
    mov edi, ebx
    call close_fd
    jmp .acc
.done:
    pop r13
    pop r12
    pop r11
    pop r10
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; on_conn(edi=slot, esi=events)
on_conn:
    push rbx
    push rdi
    mov ebx, edi
    CONN rbx, rbx
    cmp byte [rbx + C_STATE], 0
    je .out
    cmp byte [rbx + C_DEAD], 0
    jne .out
    test esi, EPOLLERR | EPOLLHUP
    jnz .kill
    test esi, EPOLLOUT
    jz .noout
    mov rdi, rbx
    call flush
    cmp byte [rbx + C_DEAD], 0
    jne .out
.noout:
    test esi, EPOLLIN
    jz .out
    mov rdi, rbx
    call on_readable
    jmp .out
.kill:
    mov rdi, rbx
    call mark_dead
.out:
    pop rdi
    pop rbx
    ret

; on_readable(rdi=c)
on_readable:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r11
    mov rbx, rdi
    cmp byte [rbx + C_STATE], 3
    jae .discard
    mov edx, RBUF_CAP
    sub edx, [rbx + C_RLEN]
    jz .process
    mov eax, [rbx + C_RLEN]
    lea rsi, [rbx + C_RBUF + rax]
    mov edi, [rbx + C_FD]
    mov eax, SYS_READ
    syscall
    cmp rax, -EAGAIN
    je .out
    cmp rax, -EINTR
    je .out
    test rax, rax
    jle .dead
    add [rbx + C_RLEN], eax
.process:
    mov rdi, rbx
    cmp byte [rbx + C_STATE], 1
    jne .ws
    call http_process
    jmp .out
.ws:
    call ws_process
    jmp .out
.discard:                           ; nothing more to hear from them
    mov eax, SYS_READ
    mov edi, [rbx + C_FD]
    mov rsi, discard
    mov edx, 4096
    syscall
    cmp rax, -EAGAIN
    je .out
    cmp rax, -EINTR
    je .out
    test rax, rax
    jg .out
.dead:
    mov rdi, rbx
    call mark_dead
.out:
    pop r11
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; on_pipe(edi=slot, esi=events): curl said something, or finished
on_pipe:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r10
    push r11
    mov ebx, edi
    CONN rbx, rbx
    cmp byte [rbx + C_STATE], 3
    jne .out
    cmp dword [rbx + C_TPIPE], -1
    je .out
    mov edx, RBUF_CAP - 1
    sub edx, [rbx + C_TLEN]
    jz .skip
    mov eax, [rbx + C_TLEN]
    lea rsi, [rbx + C_RBUF + rax]
    jmp .rd
.skip:
    mov rsi, discard
    mov edx, 4096
.rd:
    mov eax, SYS_READ
    mov edi, [rbx + C_TPIPE]
    syscall
    cmp rax, -EAGAIN
    je .out
    cmp rax, -EINTR
    je .out
    test rax, rax
    jle .eof
    cmp rsi, discard
    je .out
    add [rbx + C_TLEN], eax
    jmp .out
.eof:
    mov edi, [rbx + C_TPIPE]
    call close_fd
    mov dword [rbx + C_TPIPE], -1
    mov eax, SYS_WAIT4
    mov edi, [rbx + C_TPID]
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    syscall
    mov byte [h_head], 0
    lea rdi, [rbx + C_RBUF]
    mov esi, [rbx + C_TLEN]
    mov rdx, s_success
    mov ecx, s_success_len
    call memmem
    test eax, eax
    jz .nope
    mov rdi, rbx
    call make_game
    jmp .out
.nope:
    mov rdi, rbx
    mov rsi, st_403
    mov rdx, ct_text
    mov rcx, b_captcha
    mov r8d, b_captcha_len
    call respond
.out:
    pop r11
    pop r10
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; =============================================================================
;  Timers: flags falling, and the once-a-minute sweep
; =============================================================================

; timers() -> eax = ms until we next need to wake up
timers:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    push rbp
    call now_ms
    mov rbp, rax
    cmp rbp, [next_sweep]
    jl .nosweep
    mov rdi, rbp
    call sweep
    lea rax, [rbp + SWEEP_MS]
    mov [next_sweep], rax
.nosweep:
    mov r13, [next_sweep]
    sub r13, rbp
    xor ebx, ebx
.g:
    cmp ebx, [gtop]
    jae .done
    mov r12, rbx
    shl r12, GSHIFT
    add r12, games
    cmp byte [r12 + G_USED], 0
    je .n
    mov rax, [r12 + G_FLAGAT]
    cmp rax, -1
    je .n
    cmp rax, rbp
    jg .later
    ; the flag falls
    mov qword [r12 + G_FLAGAT], -1
    cmp byte [r12 + G_PHASE], 1
    jne .n
    movzx esi, byte [r12 + G_FLAGSEAT]
    cmp sil, [r12 + G_TURN]
    jne .n
    cmp qword [r12 + G_TSTART], -1
    je .n
    mov rdi, r12
    call time_out
    call broadcast
    jmp .n
.later:
    sub rax, rbp
    cmp rax, r13
    jge .n
    mov r13, rax
.n:
    inc ebx
    jmp .g
.done:
    mov rax, r13
    test rax, rax
    jns .pos
    xor eax, eax
.pos:
    pop rbp
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; sweep(rdi=now): forget games nobody's been in for two hours, and ping
; every WebSocket so proxies remember we exist
sweep:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov rdx, rdi
    xor ebx, ebx
.g:
    cmp ebx, [gtop]
    jae .pings
    mov r12, rbx
    shl r12, GSHIFT
    add r12, games
    cmp byte [r12 + G_USED], 0
    je .n
    cmp dword [r12 + G_HEAD], -1
    jne .n
    mov rax, rdx
    sub rax, [r12 + G_LAST]
    cmp rax, IDLE_MS
    jle .n
    mov byte [r12 + G_USED], 0
    dec dword [gcount]
.n:
    inc ebx
    jmp .g
.pings:
    xor ebx, ebx
.p:
    cmp ebx, MAXC
    jae .out
    CONN rdi, rbx
    cmp byte [rdi + C_STATE], 2
    jne .pn
    mov rsi, ping_frame
    mov edx, 2
    call wappend
.pn:
    inc ebx
    jmp .p
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; =============================================================================
;  HTTP
; =============================================================================

; respond(rdi=c, rsi=status, rdx=content type, rcx=body, r8=body len)
; Queues a whole response and sets the connection to close after it.
respond:
    push rax
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    push rdx
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov rsi, s_http11
    call wcstr
    mov rsi, r12
    call wcstr
    mov rsi, s_ctype
    call wcstr
    mov rsi, r13
    call wcstr
    mov rsi, s_clen
    call wcstr
    mov rax, r15
    call wnum
    mov rsi, s_tail
    call wcstr
    cmp byte [h_head], 0
    jne .nobody
    cmp r15, 4096
    ja .static
    mov rsi, r14
    mov rdx, r15
    call wappend
    jmp .nobody
.static:                            ; big files go straight from .rodata
    mov [rbx + C_SPTR], r14
    mov [rbx + C_SLEN], r15
.nobody:
    mov byte [rbx + C_STATE], 4
    mov dword [rbx + C_RLEN], 0
    call mark_dirty
    pop rdx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    pop rax
    ret

; consume(rdi=c, edx=n): drop n bytes from the front of the read buffer
consume:
    push rcx
    push rsi
    push rdi
    push rdx
    mov ecx, [rdi + C_RLEN]
    sub ecx, edx
    mov [rdi + C_RLEN], ecx
    lea rsi, [rdi + C_RBUF + rdx]
    lea rdi, [rdi + C_RBUF]
    rep movsb
    pop rdx
    pop rdi
    pop rsi
    pop rcx
    ret

; path_is(rsi=cstr) -> eax: the request path is exactly this
path_is:
    push rdi
    push rdx
    mov rdi, [h_path]
    mov edx, [h_plen]
    call eq_len_cstr
    pop rdx
    pop rdi
    ret

; method_is(rsi=cstr) -> eax (reads the method straight out of rbx's buffer)
method_is:
    push rdi
    push rdx
    lea rdi, [rbx + C_RBUF]
    mov edx, [h_mlen]
    call eq_len_cstr
    pop rdx
    pop rdi
    ret

; http_process(rdi=c): if a whole request has arrived, answer it
http_process:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r12
    push r13
    push r14
    mov rbx, rdi
    lea r12, [rbx + C_RBUF]
    mov r13d, [rbx + C_RLEN]
    xor ecx, ecx
.f:
    lea eax, [rcx + 4]
    cmp eax, r13d
    ja .nohdr
    cmp dword [r12 + rcx], 0x0a0d0a0d
    je .found
    inc ecx
    jmp .f
.nohdr:
    cmp r13d, RBUF_CAP
    jb .out
    mov rsi, st_431
    mov rcx, b_toolarge
    mov r8d, b_toolarge_len
    jmp .text
.found:
    lea eax, [rcx + 4]
    mov [h_hdrend], eax
    lea r14, [r12 + rcx + 2]        ; the blank line; header lines end before it
    xor eax, eax
    mov [h_clen], rax
    mov [h_keylen], eax
    mov [h_origin], rax
    mov [h_cfiplen], eax
    mov [h_upgrade], al
    mov [h_bad], al
    mov [h_head], al
    ; the method
    mov rsi, r12
.m:
    cmp rsi, r14
    jae .bad
    cmp byte [rsi], ' '
    je .me
    cmp byte [rsi], 13
    je .bad
    inc rsi
    jmp .m
.me:
    mov rax, rsi
    sub rax, r12
    mov [h_mlen], eax
    inc rsi
    mov rdi, rsi
    mov [h_path], rsi
.t:
    cmp rsi, r14
    jae .bad
    mov al, [rsi]
    cmp al, ' '
    je .te
    cmp al, 13
    je .bad
    inc rsi
    jmp .t
.te:
    mov r8, rdi
.q:
    cmp r8, rsi
    jae .noq
    cmp byte [r8], '?'
    je .hasq
    inc r8
    jmp .q
.noq:
    mov rax, rsi
    sub rax, rdi
    mov [h_plen], eax
    mov [h_query], rsi
    mov dword [h_qlen], 0
    jmp .eol
.hasq:
    mov rax, r8
    sub rax, rdi
    mov [h_plen], eax
    lea rax, [r8 + 1]
    mov [h_query], rax
    mov rcx, rsi
    sub rcx, rax
    mov [h_qlen], ecx
.eol:
    cmp byte [rsi], 13
    je .eol2
    inc rsi
    jmp .eol
.eol2:
    add rsi, 2
    ; header lines
.hl:
    cmp rsi, r14
    jae .hdone
    mov rdi, rsi
.le:
    cmp byte [rdi], 13
    je .lf
    inc rdi
    jmp .le
.lf:
    ; [rsi, rdi) is one line; find the colon
    mov r8, rsi
.c:
    cmp r8, rdi
    jae .hnext
    cmp byte [r8], ':'
    je .colon
    inc r8
    jmp .c
.colon:
    ; name [rsi, r8), value trimmed in [r8+1, rdi)
    lea r9, [r8 + 1]
.vt:
    cmp r9, rdi
    jae .vte
    cmp byte [r9], ' '
    je .vt1
    cmp byte [r9], 9
    jne .vte
.vt1:
    inc r9
    jmp .vt
.vte:
    mov rcx, rdi
.vr:
    cmp rcx, r9
    jbe .vre
    cmp byte [rcx - 1], ' '
    je .vr1
    cmp byte [rcx - 1], 9
    jne .vre
.vr1:
    dec rcx
    jmp .vr
.vre:
    sub rcx, r9                     ; value length
    push rdi
    mov rdi, rsi
    mov rdx, r8
    sub rdx, rsi                    ; name length
    mov rsi, h_n_clen
    call ci_eq
    test eax, eax
    jnz .h_clen
    mov rsi, h_n_key
    call ci_eq
    test eax, eax
    jnz .h_key
    mov rsi, h_n_origin
    call ci_eq
    test eax, eax
    jnz .h_origin
    mov rsi, h_n_upg
    call ci_eq
    test eax, eax
    jnz .h_upg
    mov rsi, h_n_cfip
    call ci_eq
    test eax, eax
    jnz .h_cfip
    jmp .hdn
.h_clen:
    xor eax, eax
    xor edx, edx
    test ecx, ecx
    jz .clbad
.cl:
    cmp edx, ecx
    jae .clok
    movzx esi, byte [r9 + rdx]
    sub esi, '0'
    cmp esi, 9
    ja .clbad
    cmp rax, 100000000
    ja .clhuge
    imul rax, rax, 10
    add rax, rsi
.clhuge:
    inc edx
    jmp .cl
.clbad:
    mov byte [h_bad], 1
.clok:
    mov [h_clen], rax
    jmp .hdn
.h_key:
    mov [h_key], r9
    mov [h_keylen], ecx
    jmp .hdn
.h_origin:
    mov [h_origin], r9
    mov [h_originlen], ecx
    jmp .hdn
.h_upg:
    mov rdi, r9
    mov edx, ecx
    mov rsi, v_websocket
    call ci_eq
    or [h_upgrade], al
    jmp .hdn
.h_cfip:
    mov [h_cfip], r9
    mov [h_cfiplen], ecx
.hdn:
    pop rdi
.hnext:
    lea rsi, [rdi + 2]
    jmp .hl
.hdone:
    cmp byte [h_bad], 0
    jne .bad
    ; the body, if any. Over 4 KiB is too large, like before.
    mov rax, [h_clen]
    cmp rax, BODY_MAX
    ja .toolarge
    mov ecx, [h_hdrend]
    add rax, rcx
    cmp rax, RBUF_CAP
    ja .toolarge
    cmp eax, r13d
    ja .out                         ; the rest is still on its way

    ; ---- routing ----
    mov rsi, m_head
    call method_is
    mov [h_head], al
    mov rsi, p_ws
    call path_is
    test eax, eax
    jz .r_games
    mov rdi, rbx
    call ws_upgrade
    jmp .out
.r_games:
    mov rsi, p_games
    call path_is
    test eax, eax
    jz .r_config
    mov rsi, m_post
    call method_is
    test eax, eax
    jz .r_config
    mov rdi, rbx
    call create
    jmp .out
.r_config:
    mov rsi, p_config
    call path_is
    test eax, eax
    jz .r_health
    mov rdi, rbx
    call config
    jmp .out
.r_health:
    mov rsi, p_health
    call path_is
    test eax, eax
    jz .r_api
    mov rsi, st_200
    mov rcx, b_ok
    mov r8d, b_ok_len
    jmp .text
.r_api:
    mov rdi, [h_path]
    mov rsi, p_api
    xor ecx, ecx
.ap:
    mov al, [rsi + rcx]
    test al, al
    jz .r_404
    cmp ecx, [h_plen]
    jae .r_static
    cmp al, [rdi + rcx]
    jne .r_static
    inc ecx
    jmp .ap
.r_404:
    mov rsi, st_404
    mov rcx, b_notfound
    mov r8d, b_notfound_len
    jmp .text
.r_static:
    mov rsi, m_get
    call method_is
    test eax, eax
    jnz .static
    cmp byte [h_head], 0
    jne .static
    mov rsi, st_405
    mov rcx, b_method
    mov r8d, b_method_len
    jmp .text
.static:
    mov rsi, p_js
    call path_is
    test eax, eax
    jz .s2
    mov rdx, ct_js
    mov rcx, f_js
    mov r8d, f_js_len
    jmp .file
.s2:
    mov rsi, p_wasm
    call path_is
    test eax, eax
    jz .s3
    mov rdx, ct_wasm
    mov rcx, f_wasm
    mov r8d, f_wasm_len
    jmp .file
.s3:
    mov rsi, p_font
    call path_is
    test eax, eax
    jz .s4
    mov rdx, ct_font
    mov rcx, f_font
    mov r8d, f_font_len
    jmp .file
.s4:
    mov rsi, p_svg
    call path_is
    test eax, eax
    jz .s5
    mov rdx, ct_svg
    mov rcx, f_svg
    mov r8d, f_svg_len
    jmp .file
.s5:                                ; everything else is the app shell
    mov rdx, ct_html
    mov rcx, f_index
    mov r8d, f_index_len
.file:
    mov rdi, rbx
    mov rsi, st_200
    call respond
    jmp .out
.toolarge:
    mov rsi, st_413
    mov rcx, b_toolarge
    mov r8d, b_toolarge_len
    jmp .text
.bad:
    mov rsi, st_400
    mov rcx, b_badreq
    mov r8d, b_badreq_len
.text:
    mov rdi, rbx
    mov rdx, ct_text
    call respond
.out:
    pop r14
    pop r13
    pop r12
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; config(rdi=c): the captcha's site key, when the captcha is on
config:
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r15
    cmp qword [env_tsec], 0
    je .null
    mov rsi, [env_tsite]
    test rsi, rsi
    jz .null
    mov r15, rdi
    mov rdi, jsonbuf
    mov rsi, j_cfg_pre
    mov edx, j_cfg_pre_len
    call memcpy
    add rdi, rdx
    mov rsi, [env_tsite]
    call strlen
    cmp rax, 200
    jbe .k
    mov eax, 200
.k:
    mov rdx, rax
    call memcpy
    add rdi, rdx
    mov rsi, j_code_post
    mov edx, j_code_post_len
    call memcpy
    add rdi, rdx
    mov r8, rdi
    sub r8, jsonbuf
    mov rdi, r15
    mov rcx, jsonbuf
    jmp .send
.null:
    mov rcx, j_cfg_null
    mov r8d, j_cfg_null_len
.send:
    mov rsi, st_200
    mov rdx, ct_json
    call respond
    pop r15
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; create(rdi=c): POST /api/games
create:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    mov rbx, rdi
    cmp dword [gcount], MAXG
    jae .toomany
    mov eax, [h_hdrend]
    lea rsi, [rbx + C_RBUF + rax]
    mov rdx, [h_clen]
    call json_body
    test eax, eax
    jz .badjson
    ; the name, cleaned
    mov rdx, [j_name_len]
    cmp rdx, 4096
    ja .badreq                      ; also catches -1: not a string
    mov rsi, j_name
    lea rdi, [rbx + C_NAME]
    call clean_name
    test eax, eax
    jz .badreq
    mov [rbx + C_NAMELEN], al
    ; the pid
    mov rdx, [j_pid_len]
    cmp rdx, 36
    jne .badreq
    mov rsi, j_pid
    call is_pid
    test eax, eax
    jz .badreq
    lea rdi, [rbx + C_PID]
    mov edx, 36
    call memcpy
    ; the clock
    mov rdx, [j_clock_len]
    cmp rdx, 16
    ja .badreq
    xor ecx, ecx
.ck:
    mov rdi, j_clock
    mov rsi, [clk_names + rcx*8]
    call eq_len_cstr
    test eax, eax
    jnz .ckok
    inc ecx
    cmp ecx, 4
    jb .ck
    jmp .badreq
.ckok:
    mov [rbx + C_CLOCK], cl
    ; a human?
    cmp qword [env_tsec], 0
    je .make
    mov rax, [j_captcha_len]
    test rax, rax
    jle .captcha                    ; missing, empty or not a string
    cmp rax, 2048
    ja .captcha
    mov rdi, rbx
    call spawn_curl
    test eax, eax
    jnz .captcha
    mov byte [rbx + C_STATE], 3     ; wait for curl, see on_pipe
    mov dword [rbx + C_RLEN], 0
    jmp .out
.make:
    mov rdi, rbx
    call make_game
    jmp .out
.toomany:
    mov rsi, st_503
    mov rcx, b_toomany
    mov r8d, b_toomany_len
    jmp .text
.badjson:
    mov rsi, st_400
    mov rcx, b_badjson
    mov r8d, b_badjson_len
    jmp .text
.badreq:
    mov rsi, st_400
    mov rcx, b_badreq
    mov r8d, b_badreq_len
    jmp .text
.captcha:
    mov rsi, st_403
    mov rcx, b_captcha
    mov r8d, b_captcha_len
.text:
    mov rdi, rbx
    mov rdx, ct_text
    call respond
.out:
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; spawn_curl(rdi=c) -> eax 0 if curl is on its way, else nonzero
; Ask Cloudflare whether this was a person. Through curl. From assembly.
; The token goes in argv via --form-string, so no shell ever sees it.
spawn_curl:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r10
    push r11
    push r12
    mov rbx, rdi
    ; "secret=..."
    mov rdi, arg_secret
    mov rsi, a_secret_pre
    mov edx, 7
    call memcpy
    add rdi, rdx
    mov rsi, [env_tsec]
    call strlen
    cmp rax, 512
    jbe .s1
    mov eax, 512
.s1:
    mov rdx, rax
    call memcpy
    mov byte [rdi + rdx], 0
    ; "response=..."
    mov rdi, arg_resp
    mov rsi, a_resp_pre
    mov edx, 9
    call memcpy
    add rdi, rdx
    mov rsi, j_captcha
    mov rdx, [j_captcha_len]
    call memcpy
    mov byte [rdi + rdx], 0
    ; argv
    mov r12, argv_buf
    mov qword [r12], a_curl
    mov qword [r12 + 8], a_s
    mov qword [r12 + 16], a_m
    mov qword [r12 + 24], a_10
    mov qword [r12 + 32], a_fs
    mov qword [r12 + 40], arg_secret
    mov qword [r12 + 48], a_fs
    mov qword [r12 + 56], arg_resp
    add r12, 64
    ; "remoteip=..." if Cloudflare told us who it is, and it looks like an IP
    mov ecx, [h_cfiplen]
    test ecx, ecx
    jz .noip
    cmp ecx, 64
    ja .noip
    mov rsi, [h_cfip]
    xor edx, edx
.ipc:
    mov al, [rsi + rdx]
    cmp al, '.'
    je .ipok
    cmp al, ':'
    je .ipok
    cmp al, '0'
    jb .noip
    cmp al, '9'
    jbe .ipok
    or al, 0x20
    cmp al, 'a'
    jb .noip
    cmp al, 'f'
    ja .noip
.ipok:
    inc edx
    cmp edx, ecx
    jb .ipc
    mov rdi, arg_ip
    mov rsi, a_ip_pre
    mov edx, 9
    call memcpy
    add rdi, rdx
    mov rsi, [h_cfip]
    mov edx, ecx
    call memcpy
    mov byte [rdi + rdx], 0
    mov qword [r12], a_fs
    mov qword [r12 + 8], arg_ip
    add r12, 16
.noip:
    mov qword [r12], a_url
    mov qword [r12 + 8], 0
    ; the pipe
    mov eax, SYS_PIPE2
    mov rdi, pipefds
    mov esi, O_CLOEXEC
    syscall
    test eax, eax
    jnz .fail
    mov eax, SYS_FORK
    syscall
    test rax, rax
    js .forkfail
    jz .child
    mov [rbx + C_TPID], eax
    mov edi, [pipefds + 4]
    call close_fd
    mov eax, SYS_FCNTL
    mov edi, [pipefds]
    mov esi, 4                      ; F_SETFL
    mov edx, O_NONBLOCK
    syscall
    mov eax, [pipefds]
    mov [rbx + C_TPIPE], eax
    mov dword [rbx + C_TLEN], 0
    mov edi, 1
    mov esi, eax
    mov edx, EPOLLIN
    mov ecx, [rbx + C_SLOT]
    mov rax, TAG_PIPE << 32
    or rcx, rax
    call ep_ctl
    xor eax, eax
    jmp .out
.child:                             ; hello, I am curl now
    mov eax, SYS_DUP2
    mov edi, [pipefds + 4]
    mov esi, 1
    syscall
    mov eax, SYS_EXECVE
    mov rdi, a_curl
    mov rsi, argv_buf
    mov rdx, [envp]
    syscall
    mov eax, SYS_EXIT
    mov edi, 127
    syscall
.forkfail:
    mov edi, [pipefds]
    call close_fd
    mov edi, [pipefds + 4]
    call close_fd
.fail:
    mov eax, 1
.out:
    pop r12
    pop r11
    pop r10
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; =============================================================================
;  Games: finding, making
; =============================================================================

; find_game(rsi=5-char code) -> rax = game or 0, edx = its index
find_game:
    push rbx
    push rcx
    push r8
    mov eax, [rsi]
    movzx ecx, byte [rsi + 4]
    shl rcx, 32
    or rax, rcx
    mov r8, rax
    xor edx, edx
.l:
    cmp edx, [gtop]
    jae .no
    mov rbx, rdx
    shl rbx, GSHIFT
    add rbx, games
    cmp byte [rbx + G_USED], 0
    je .n
    cmp [rbx + G_CODE], r8
    je .yes
.n:
    inc edx
    jmp .l
.yes:
    mov rax, rbx
    jmp .out
.no:
    xor eax, eax
.out:
    pop r8
    pop rcx
    pop rbx
    ret

; full_time(rdi=g) -> rax: each player's time at the start of a game
full_time:
    push rcx
    movzx eax, byte [rdi + G_CA]
    cmp byte [rdi + G_CK], 2
    je .total
    cmp byte [rdi + G_CK], 1
    je .move
    xor eax, eax
    jmp .out
.total:
    imul rax, rax, 60000
    jmp .out
.move:
    imul rax, rax, 1000
.out:
    pop rcx
    ret

; make_game(rdi=c): a new game from the connection's pending pid/name/clock,
; and the answer {"code":"....."}
make_game:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r12
    mov rbx, rdi
    cmp dword [gcount], MAXG
    jae .full
    xor ecx, ecx
.free:
    cmp ecx, MAXG
    jae .full
    mov r12, rcx
    shl r12, GSHIFT
    add r12, games
    cmp byte [r12 + G_USED], 0
    je .got
    inc ecx
    jmp .free
.got:
    lea eax, [ecx + 1]
    cmp eax, [gtop]
    jbe .t
    mov [gtop], eax
.t:
    mov rdi, r12
    mov edx, 1 << GSHIFT
    call memzero
.code:
    mov rdi, codetmp
    mov esi, 5
    call random_bytes
    xor ecx, ecx
.cc:
    movzx eax, byte [codetmp + rcx]
    xor edx, edx
    mov r8d, 31
    div r8d
    mov al, [code_alphabet + rdx]
    mov [codetmp + rcx], al
    inc ecx
    cmp ecx, 5
    jb .cc
    mov rsi, codetmp
    call find_game
    test rax, rax
    jnz .code                       ; taken: roll again
    mov eax, [codetmp]
    mov [r12 + G_CODE], eax
    mov al, [codetmp + 4]
    mov [r12 + G_CODE + 4], al
    mov byte [r12 + G_USED], 1
    inc dword [gcount]
    movzx ecx, byte [rbx + C_CLOCK]
    mov al, [clk_kind + rcx]
    mov [r12 + G_CK], al
    mov al, [clk_a + rcx]
    mov [r12 + G_CA], al
    mov al, [clk_b + rcx]
    mov [r12 + G_CB], al
    mov byte [r12 + G_SEATU0], 1
    lea rdi, [r12 + G_PID0]
    lea rsi, [rbx + C_PID]
    mov edx, 36
    call memcpy
    movzx edx, byte [rbx + C_NAMELEN]
    mov [r12 + G_NL0], dl
    lea rdi, [r12 + G_NAME0]
    lea rsi, [rbx + C_NAME]
    call memcpy
    mov rax, -1
    mov [r12 + G_ABS0], rax
    mov [r12 + G_ABS1], rax
    mov [r12 + G_TSTART], rax
    mov [r12 + G_FLAGAT], rax
    mov dword [r12 + G_HEAD], -1
    mov rdi, r12
    call full_time
    mov [r12 + G_BANK0], rax
    mov [r12 + G_BANK1], rax
    call now_ms
    mov [r12 + G_LAST], rax
    ; {"code":"abcde"}
    mov rdi, jsonbuf
    mov rsi, j_code_pre
    mov edx, j_code_pre_len
    call memcpy
    add rdi, rdx
    mov eax, [codetmp]
    mov [rdi], eax
    mov al, [codetmp + 4]
    mov [rdi + 4], al
    add rdi, 5
    mov rsi, j_code_post
    mov edx, j_code_post_len
    call memcpy
    add rdi, rdx
    mov r8, rdi
    sub r8, jsonbuf
    mov rdi, rbx
    mov rsi, st_200
    mov rdx, ct_json
    mov rcx, jsonbuf
    call respond
    jmp .out
.full:
    mov rdi, rbx
    mov rsi, st_503
    mov rdx, ct_text
    mov rcx, b_toomany
    mov r8d, b_toomany_len
    call respond
.out:
    pop r12
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; =============================================================================
;  WebSocket
; =============================================================================

; parse_ws_query: code= and pid= out of h_query (first of each wins)
parse_ws_query:
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    xor eax, eax
    mov [q_codeset], al
    mov [q_pidset], al
    mov rsi, [h_query]
    mov edx, [h_qlen]
    lea rcx, [rsi + rdx]
.seg:
    cmp rsi, rcx
    jae .done
    mov rdi, rsi
.se:
    cmp rdi, rcx
    jae .sd
    cmp byte [rdi], '&'
    je .sd
    inc rdi
    jmp .se
.sd:
    mov r8, rsi
.eq:
    cmp r8, rdi
    jae .noeq
    cmp byte [r8], '='
    je .haseq
    inc r8
    jmp .eq
.noeq:
    mov rdx, rdi                    ; value: empty, at the end
    jmp .val
.haseq:
    lea rdx, [r8 + 1]
.val:
    ; key [rsi, r8), value [rdx, rdi)
    mov rax, r8
    sub rax, rsi
    cmp rax, 4
    jne .notcode
    cmp dword [rsi], 'code'
    jne .next
    cmp byte [q_codeset], 0
    jne .next
    mov byte [q_codeset], 1
    mov [q_code], rdx
    mov rax, rdi
    sub rax, rdx
    mov [q_codelen], eax
    jmp .next
.notcode:
    cmp rax, 3
    jne .next
    cmp word [rsi], 'pi'
    jne .next
    cmp byte [rsi + 2], 'd'
    jne .next
    cmp byte [q_pidset], 0
    jne .next
    mov byte [q_pidset], 1
    mov [q_pid], rdx
    mov rax, rdi
    sub rax, rdx
    mov [q_pidlen], eax
.next:
    lea rsi, [rdi + 1]
    jmp .seg
.done:
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; ws_upgrade(rdi=c): GET /ws?code&pid
ws_upgrade:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r12
    mov rbx, rdi
    ; ORIGIN, if set, must match exactly
    mov rsi, [env_origin]
    test rsi, rsi
    jz .origin_ok
    mov rdi, [h_origin]
    test rdi, rdi
    jz .forbid
    mov edx, [h_originlen]
    call eq_len_cstr
    test eax, eax
    jz .forbid
.origin_ok:
    call parse_ws_query
    cmp byte [q_codeset], 0
    je .bad
    cmp byte [q_pidset], 0
    je .bad
    mov rsi, [q_code]
    mov edx, [q_codelen]
    call is_code
    test eax, eax
    jz .bad
    mov rsi, [q_pid]
    mov edx, [q_pidlen]
    call is_pid
    test eax, eax
    jz .bad
    cmp byte [h_upgrade], 0
    je .need
    mov edx, [h_keylen]
    test edx, edx
    jz .need
    cmp edx, 80
    ja .bad
    ; Sec-WebSocket-Accept = base64(sha1(key + magic GUID))
    mov rdi, sha_in
    mov rsi, [h_key]
    call memcpy
    add rdi, rdx
    mov rsi, ws_guid
    push rdx
    mov edx, 36
    call memcpy
    pop rdx
    add edx, 36
    mov rsi, sha_in
    mov rdi, sha_out
    call sha1
    mov rsi, sha_out
    mov edx, 20
    mov rdi, b64_out
    call base64
    mov rdi, rbx
    mov rsi, s_101
    call wcstr
    mov rsi, b64_out
    mov edx, 28
    call wappend
    mov rsi, s_crlf2
    call wcstr
    mov byte [rbx + C_STATE], 2
    lea rdi, [rbx + C_PID]
    mov rsi, [q_pid]
    mov edx, 36
    call memcpy
    ; the code, before consume() moves the buffer under it
    mov rsi, [q_code]
    mov eax, [rsi]
    mov [codetmp], eax
    mov al, [rsi + 4]
    mov [codetmp + 4], al
    mov edx, [h_hdrend]
    add rdx, [h_clen]
    mov rdi, rbx
    call consume
    mov rsi, codetmp
    call find_game
    test rax, rax
    jz .notfound
    mov r12, rax
    mov [rbx + C_GAME], edx
    mov eax, [r12 + G_HEAD]
    mov [rbx + C_NEXT], eax
    mov eax, [rbx + C_SLOT]
    mov [r12 + G_HEAD], eax
    mov rdi, r12
    mov rsi, rbx
    call game_connect
    cmp dword [rbx + C_RLEN], 0
    je .out
    mov rdi, rbx
    call ws_process
    jmp .out
.notfound:
    mov rdi, rbx
    mov esi, 1
    mov rdx, m_notfound
    call send_error
    mov esi, 4404
    mov rdx, m_nf_reason
    call send_close
    mov byte [rbx + C_STATE], 4
    mov dword [rbx + C_RLEN], 0
    jmp .out
.forbid:
    mov rsi, st_403
    mov rcx, b_forbidden
    mov r8d, b_forbidden_len
    jmp .text
.need:
    mov rsi, st_426
    mov rcx, b_expectws
    mov r8d, b_expectws_len
    jmp .text
.bad:
    mov rsi, st_400
    mov rcx, b_badreq
    mov r8d, b_badreq_len
.text:
    mov rdi, rbx
    mov rdx, ct_text
    call respond
.out:
    pop r12
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; send_error(rdi=c, esi=kind, rdx=length-prefixed message): 'E' kind text
send_error:
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    movzx ecx, byte [rdx]
    mov byte [errbuf], 0x82
    lea eax, [ecx + 2]
    mov [errbuf + 1], al
    mov byte [errbuf + 2], 'E'
    mov [errbuf + 3], sil
    push rdi
    lea rsi, [rdx + 1]
    mov rdi, errbuf + 4
    mov edx, ecx
    call memcpy
    pop rdi
    mov rsi, errbuf
    lea edx, [ecx + 4]
    call wappend
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; send_close(rdi=c, esi=code, rdx=length-prefixed reason or 0)
send_close:
    push rax
    push rcx
    push rdx
    push rsi
    push rdi
    xor ecx, ecx
    test rdx, rdx
    jz .nr
    movzx ecx, byte [rdx]
.nr:
    mov byte [ctlbuf], 0x88
    lea eax, [ecx + 2]
    mov [ctlbuf + 1], al
    mov eax, esi
    mov [ctlbuf + 3], al
    mov [ctlbuf + 2], ah
    test ecx, ecx
    jz .send
    push rdi
    lea rsi, [rdx + 1]
    mov rdi, ctlbuf + 4
    mov edx, ecx
    call memcpy
    pop rdi
.send:
    mov rsi, ctlbuf
    lea edx, [ecx + 4]
    call wappend
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; ws_detach(rdi=c): out of its game's list, and tell the game it left
ws_detach:
    push rax
    push rcx
    push rdx
    push rsi
    push r8
    push r9
    push r12
    mov edx, [rdi + C_GAME]
    cmp edx, -1
    je .out
    mov r12, rdx
    shl r12, GSHIFT
    add r12, games
    mov eax, [rdi + C_SLOT]
    lea r8, [r12 + G_HEAD]
.l:
    mov ecx, [r8]
    cmp ecx, -1
    je .gone
    cmp ecx, eax
    je .found
    mov r9, rcx
    shl r9, CSHIFT
    lea r8, [conns + r9 + C_NEXT]
    jmp .l
.found:
    mov ecx, [rdi + C_NEXT]
    mov [r8], ecx
.gone:
    mov dword [rdi + C_GAME], -1
    mov dword [rdi + C_NEXT], -1
    push rdi
    mov rsi, rdi
    mov rdi, r12
    call game_disconnect
    pop rdi
.out:
    pop r12
    pop r9
    pop r8
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

; ws_fail(rdi=c, esi=close code)
ws_fail:
    push rdx
    xor edx, edx
    call send_close
    call ws_detach
    mov byte [rdi + C_STATE], 4
    mov dword [rdi + C_RLEN], 0
    pop rdx
    ret

; ws_process(rdi=c): every whole frame in the read buffer
ws_process:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r12
    push r13
    push r14
    push r15
    push rbp
    mov rbx, rdi
.next:
    cmp byte [rbx + C_STATE], 2
    jne .out
    cmp byte [rbx + C_DEAD], 0
    jne .out
    mov ecx, [rbx + C_RLEN]
    cmp ecx, 2
    jb .out
    lea r12, [rbx + C_RBUF]
    movzx r13d, byte [r12]
    movzx eax, byte [r12 + 1]
    test al, 0x80
    jz .proto                       ; clients must mask. RFC says so.
    and eax, 0x7f
    mov r14d, 2
    cmp eax, 126
    jb .lenok
    ja .toobig                      ; 64-bit lengths: no thank you
    cmp ecx, 4
    jb .out
    movzx eax, word [r12 + 2]
    xchg al, ah
    mov r14d, 4
.lenok:
    cmp eax, WS_MAX
    ja .toobig
    mov r15d, eax
    lea ebp, [r14d + 4]
    add ebp, eax                    ; whole frame
    cmp ecx, ebp
    jb .out
    mov eax, [r12 + r14]
    mov [mask4], eax
    lea rsi, [r12 + r14 + 4]
    xor ecx, ecx
.um:
    cmp ecx, r15d
    jae .umd
    mov eax, ecx
    and eax, 3
    mov al, [mask4 + rax]
    xor [rsi + rcx], al
    inc ecx
    jmp .um
.umd:
    mov eax, r13d
    and eax, 0x0f
    cmp eax, 2
    je .bin
    cmp eax, 8
    je .close
    cmp eax, 9
    je .ping
    cmp eax, 10
    je .consume
    mov esi, 1003                   ; text, fragments: we only speak binary
    jmp .fail
.bin:
    test r13d, 0x80
    jz .unsup
    test r15d, r15d
    jz .consume
    mov rdi, rbx
    mov edx, r15d
    call ws_message
    jmp .consume
.unsup:
    mov esi, 1003
    jmp .fail
.ping:
    cmp r15d, 125
    ja .proto
    mov byte [ctlbuf], 0x8A
    mov [ctlbuf + 1], r15b
    mov rdi, ctlbuf + 2
    mov edx, r15d
    call memcpy
    mov rdi, rbx
    mov rsi, ctlbuf
    add edx, 2
    call wappend
    jmp .consume
.close:
    mov rdi, rbx
    cmp r15d, 2
    jb .close0
    movzx esi, word [rsi]
    xchg sil, sil
    rol si, 8
    xor edx, edx
    call send_close
    jmp .closed
.close0:
    mov byte [ctlbuf], 0x88
    mov byte [ctlbuf + 1], 0
    mov rsi, ctlbuf
    mov edx, 2
    call wappend
.closed:
    call ws_detach
    mov byte [rbx + C_STATE], 4
    mov dword [rbx + C_RLEN], 0
    jmp .out
.consume:
    mov rdi, rbx
    mov edx, ebp
    call consume
    jmp .next
.toobig:
    mov esi, 1009
    jmp .fail
.proto:
    mov esi, 1002
.fail:
    mov rdi, rbx
    call ws_fail
.out:
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; ws_message(rdi=c, rsi=payload, edx=len >= 1): J, M, R or C
ws_message:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov rbx, rdi
    mov eax, [rbx + C_GAME]
    cmp eax, -1
    je .out
    mov r12, rax
    shl r12, GSHIFT
    add r12, games
    movzx eax, byte [rsi]
    cmp al, 'J'
    je .join
    cmp al, 'M'
    je .move
    cmp al, 'R'
    je .rematch
    cmp al, 'C'
    je .claim
    jmp .out                        ; we didn't understand; neither did TS
.join:
    inc rsi
    dec edx
    mov rdi, namebuf
    call clean_name
    mov rcx, rax
    mov rdi, r12
    mov rsi, rbx
    mov rdx, namebuf
    call game_join
    jmp .answer
.move:
    cmp edx, 3
    jne .out
    movzx ecx, byte [rsi + 2]
    movzx edx, byte [rsi + 1]
    mov rdi, r12
    mov rsi, rbx
    call game_move
    jmp .answer
.rematch:
    mov rdi, r12
    mov rsi, rbx
    call game_rematch
    jmp .answer
.claim:
    mov rdi, r12
    mov rsi, rbx
    call game_claim
.answer:
    test rax, rax
    jz .out
    ; refused: say why, and put them right in case they acted on a stale view
    mov rdi, rbx
    mov esi, 2
    mov rdx, rax
    call send_error
    mov rsi, r12
    call send_snapshot
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret

; =============================================================================
;  The game itself. A port of server/game.ts, method by method. Times are
;  monotonic ms; -1 stands in for null. g lives in r12 almost everywhere.
; =============================================================================

; pid_eq(rdi, rsi) -> eax 1 if the 36 bytes match
pid_eq:
    push rcx
    push rsi
    push rdi
    mov ecx, 36
    repe cmpsb
    sete al
    movzx eax, al
    pop rdi
    pop rsi
    pop rcx
    ret

; seat_of(rdi=g, rsi=pid) -> eax 0, 1 or -1
seat_of:
    push rdi
    push rdx
    mov rdx, rdi
    cmp byte [rdx + G_SEATU0], 0
    je .s1
    lea rdi, [rdx + G_PID0]
    call pid_eq
    test eax, eax
    jz .s1
    xor eax, eax
    jmp .out
.s1:
    cmp byte [rdx + G_SEATU1], 0
    je .none
    lea rdi, [rdx + G_PID1]
    call pid_eq
    test eax, eax
    jz .none
    mov eax, 1
    jmp .out
.none:
    mov eax, -1
.out:
    pop rdx
    pop rdi
    ret

; count_pid(rdi=g, rsi=pid) -> eax = open sockets with that pid
count_pid:
    push rbx
    push rcx
    push rdx
    push rdi
    xor edx, edx
    mov ecx, [rdi + G_HEAD]
.l:
    cmp ecx, -1
    je .out
    CONN rbx, rcx
    lea rdi, [rbx + C_PID]
    call pid_eq
    add edx, eax
    mov ecx, [rbx + C_NEXT]
    jmp .l
.out:
    mov eax, edx
    pop rdi
    pop rdx
    pop rcx
    pop rbx
    ret

; count_all(rdi=g) -> eax = open sockets
count_all:
    push rbx
    push rcx
    xor eax, eax
    mov ecx, [rdi + G_HEAD]
.l:
    cmp ecx, -1
    je .out
    inc eax
    CONN rbx, rcx
    mov ecx, [rbx + C_NEXT]
    jmp .l
.out:
    pop rcx
    pop rbx
    ret

; here(rdi=g, esi=seat) -> eax: seated and connected
here:
    push rsi
    push rcx
    mov ecx, esi
    cmp byte [rdi + G_SEATU0 + rcx], 0
    je .no
    imul ecx, ecx, 48
    lea rsi, [rdi + G_PID0 + rcx]
    call count_pid
    test eax, eax
    setnz al
    movzx eax, al
    jmp .out
.no:
    xor eax, eax
.out:
    pop rcx
    pop rsi
    ret

; broadcast(rdi=g): everyone in the game gets the new state
broadcast:
    push rbx
    push rcx
    push rsi
    push rdi
    mov rsi, rdi
    mov ecx, [rsi + G_HEAD]
.l:
    cmp ecx, -1
    je .out
    CONN rbx, rcx
    mov rdi, rbx
    call send_snapshot
    mov ecx, [rbx + C_NEXT]
    jmp .l
.out:
    pop rdi
    pop rsi
    pop rcx
    pop rbx
    ret

; ---------------------------------------------------------- presence ----

; game_connect(rdi=g, rsi=c): already linked into the list
game_connect:
    push rax
    push rsi
    push rdi
    push r12
    mov r12, rdi
    call now_ms
    mov [r12 + G_LAST], rax
    lea rsi, [rsi + C_PID]
    call seat_of
    cmp eax, -1
    je .b
    cmp qword [r12 + G_ABS0 + rax*8], -1
    je .b
    mov qword [r12 + G_ABS0 + rax*8], -1
    call resume_if_present
.b:
    call broadcast
    pop r12
    pop rdi
    pop rsi
    pop rax
    ret

; game_disconnect(rdi=g, rsi=c): already unlinked from the list
game_disconnect:
    push rax
    push rbx
    push rsi
    push rdi
    push r12
    mov r12, rdi
    call now_ms
    mov [r12 + G_LAST], rax
    lea rsi, [rsi + C_PID]
    call count_pid
    mov ebx, eax                    ; tabs this pid still has open
    call seat_of
    cmp eax, -1
    je .b
    test ebx, ebx
    jnz .b
    cmp byte [r12 + G_PHASE], 1
    jne .b
    mov ebx, eax
    call now_ms
    mov [r12 + G_ABS0 + rbx*8], rax
    call pause_clock
.b:
    call broadcast
    pop r12
    pop rdi
    pop rsi
    pop rbx
    pop rax
    ret

; ----------------------------------------------------------- actions ----
; Each returns rax = 0, or a length-prefixed refusal.

; game_join(rdi=g, rsi=c, rdx=name, rcx=name length)
game_join:
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    lea rsi, [r13 + C_PID]
    call seat_of
    cmp eax, -1
    jne .null
    mov rax, r_two
    cmp byte [r12 + G_SEATU1], 0
    jne .out
    mov rax, r_name
    test rcx, rcx
    jz .out
    mov byte [r12 + G_SEATU1], 1
    mov [r12 + G_NL1], cl
    lea rdi, [r12 + G_NAME1]
    mov rsi, rdx
    mov rdx, rcx
    call memcpy
    lea rdi, [r12 + G_PID1]
    lea rsi, [r13 + C_PID]
    mov edx, 36
    call memcpy
    mov rdi, randbyte               ; the coin flip
    mov esi, 1
    call random_bytes
    mov al, [randbyte]
    and al, 1
    mov [r12 + G_FIRST], al
    mov rdi, r12
    call start_game
    call broadcast
.null:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; game_move(rdi=g, rsi=c, edx=col, ecx=ply)
game_move:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r12
    push r13
    push r14
    push r15
    push rbp
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov r15d, ecx
    lea rsi, [r13 + C_PID]
    call seat_of
    cmp eax, -1
    je .watch
    mov ebx, eax
    mov rax, r_noton
    cmp byte [r12 + G_PHASE], 1
    jne .out
    mov rax, r_paused
    cmp qword [r12 + G_TSTART], -1
    je .out
    mov rax, r_turn
    cmp bl, [r12 + G_TURN]
    jne .out
    mov rax, r_stale
    movzx ecx, byte [r12 + G_NMOVES]
    cmp r15d, ecx
    jne .out
    call now_ms
    mov rbp, rax
    mov r8, rax
    sub r8, [r12 + G_TSTART]        ; used
    cmp byte [r12 + G_CK], 0
    je .ontime
    cmp r8, [r12 + G_BANK0 + rbx*8]
    jl .ontime
    ; out of time (the flag should have caught this; tell everyone anyway)
    mov rdi, r12
    mov esi, ebx
    call time_out
    call broadcast
    mov rax, r_time
    jmp .out
.ontime:
    mov rax, r_full
    cmp r14d, 7
    jae .out
    mov ecx, 5
.lr:
    imul edx, ecx, 7
    add edx, r14d
    cmp byte [r12 + G_BOARD + rdx], 0
    je .land
    dec ecx
    jns .lr
    jmp .out
.land:
    lea eax, [ebx + 1]
    mov [r12 + G_BOARD + rdx], al
    movzx eax, byte [r12 + G_NMOVES]
    mov [r12 + G_MOVES + rax], r14b
    inc byte [r12 + G_NMOVES]
    mov [r12 + G_LAST], rbp
    cmp byte [r12 + G_CK], 2
    jne .noinc
    movzx eax, byte [r12 + G_CB]
    imul rax, rax, 1000
    sub rax, r8
    add [r12 + G_BANK0 + rbx*8], rax
.noinc:
    mov rdi, r12
    mov esi, ecx
    mov edx, r14d
    call win_cells
    test rax, rax
    jz .nowin
    mov rcx, rax
    mov esi, 1
    mov edx, ebx
    call finish
    jmp .bc
.nowin:
    cmp byte [r12 + G_NMOVES], 42
    jne .next
    mov esi, 2
    xor edx, edx
    xor ecx, ecx
    call finish
    jmp .bc
.next:
    mov eax, ebx
    xor eax, 1
    mov [r12 + G_TURN], al
    call start_turn
.bc:
    mov rdi, r12
    call broadcast
    xor eax, eax
    jmp .out
.watch:
    mov rax, r_watch
.out:
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; game_rematch(rdi=g, rsi=c)
game_rematch:
    push rsi
    push rdi
    push r12
    mov r12, rdi
    lea rsi, [rsi + C_PID]
    call seat_of
    cmp eax, -1
    je .watch
    mov rsi, rax
    mov rax, r_stillon
    cmp byte [r12 + G_PHASE], 2
    jne .out
    mov byte [r12 + G_REM0 + rsi], 1
    cmp byte [r12 + G_REM0], 0
    je .bc
    cmp byte [r12 + G_REM1], 0
    je .bc
    xor byte [r12 + G_FIRST], 1     ; the other one goes first this time
    call start_game
.bc:
    call broadcast
    xor eax, eax
    jmp .out
.watch:
    mov rax, r_watch
.out:
    pop r12
    pop rdi
    pop rsi
    ret

; game_claim(rdi=g, rsi=c): take the win from someone gone past the grace
game_claim:
    push rcx
    push rdx
    push rsi
    push rdi
    push r12
    mov r12, rdi
    lea rsi, [rsi + C_PID]
    call seat_of
    cmp eax, -1
    je .watch
    mov edx, eax
    mov rax, r_noton
    cmp byte [r12 + G_PHASE], 1
    jne .out
    mov ecx, edx
    xor ecx, 1
    mov rcx, [r12 + G_ABS0 + rcx*8]
    mov rax, r_here
    cmp rcx, -1
    je .out
    call now_ms
    sub rax, rcx
    cmp rax, GRACE_MS
    mov rax, r_longer
    jl .out
    mov esi, 4
    xor ecx, ecx
    call finish
    call broadcast
    xor eax, eax
    jmp .out
.watch:
    mov rax, r_watch
.out:
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    ret

; --------------------------------------------------------- internals ----

; start_game(rdi=g)
start_game:
    push rax
    push rdx
    push rsi
    push rdi
    push r12
    push rbp
    mov r12, rdi
    mov byte [r12 + G_PHASE], 1
    inc word [r12 + G_GAMENO]
    lea rdi, [r12 + G_BOARD]
    mov edx, 42
    call memzero
    lea rdi, [r12 + G_MOVES]
    call memzero
    xor eax, eax
    mov [r12 + G_NMOVES], al
    mov [r12 + G_ENDK], al
    mov [r12 + G_ENDW], al
    mov [r12 + G_REM0], al
    mov [r12 + G_REM1], al
    mov [r12 + G_WIN], rax
    mov al, [r12 + G_FIRST]
    mov [r12 + G_TURN], al
    mov rdi, r12
    call full_time
    mov [r12 + G_BANK0], rax
    mov [r12 + G_BANK1], rax
    call now_ms
    mov rbp, rax
    xor esi, esi
    call here
    mov rdx, -1
    test eax, eax
    cmovz rdx, rbp
    mov [r12 + G_ABS0], rdx
    mov esi, 1
    call here
    mov rdx, -1
    test eax, eax
    cmovz rdx, rbp
    mov [r12 + G_ABS1], rdx
    mov qword [r12 + G_SPENT], 0
    mov qword [r12 + G_TSTART], -1
    call resume_if_present
    pop rbp
    pop r12
    pop rdi
    pop rsi
    pop rdx
    pop rax
    ret

; start_turn(rdi=g): the turn's clock afresh, after a move
start_turn:
    push rax
    push rcx
    cmp byte [rdi + G_CK], 1
    jne .r
    movzx eax, byte [rdi + G_CA]
    imul rax, rax, 1000
    movzx ecx, byte [rdi + G_TURN]
    mov [rdi + G_BANK0 + rcx*8], rax
.r:
    mov qword [rdi + G_SPENT], 0
    mov qword [rdi + G_TSTART], -1
    call resume_if_present
    pop rcx
    pop rax
    ret

; pause_clock(rdi=g)
pause_clock:
    push rax
    mov rax, [rdi + G_TSTART]
    cmp rax, -1
    je .out
    call now_ms
    sub rax, [rdi + G_TSTART]
    mov [rdi + G_SPENT], rax
    mov qword [rdi + G_TSTART], -1
    mov qword [rdi + G_FLAGAT], -1
.out:
    pop rax
    ret

; resume_if_present(rdi=g): run the clock, unless someone is missing
resume_if_present:
    push rax
    cmp byte [rdi + G_PHASE], 1
    jne .out
    cmp qword [rdi + G_TSTART], -1
    jne .out
    cmp qword [rdi + G_ABS0], -1
    jne .out
    cmp qword [rdi + G_ABS1], -1
    jne .out
    call now_ms
    sub rax, [rdi + G_SPENT]
    mov [rdi + G_TSTART], rax
    call arm_flag
.out:
    pop rax
    ret

; arm_flag(rdi=g): note when the mover's flag will fall
arm_flag:
    push rax
    push rcx
    push rdx
    mov qword [rdi + G_FLAGAT], -1
    cmp byte [rdi + G_CK], 0
    je .out
    cmp qword [rdi + G_TSTART], -1
    je .out
    call now_ms
    mov rdx, rax
    sub rax, [rdi + G_TSTART]
    movzx ecx, byte [rdi + G_TURN]
    mov [rdi + G_FLAGSEAT], cl
    mov rcx, [rdi + G_BANK0 + rcx*8]
    sub rcx, rax                    ; left
    jns .pos
    xor ecx, ecx
.pos:
    add rcx, rdx
    mov [rdi + G_FLAGAT], rcx
.out:
    pop rdx
    pop rcx
    pop rax
    ret

; time_out(rdi=g, esi=seat)
time_out:
    push rcx
    push rdx
    push rsi
    mov ecx, esi
    mov qword [rdi + G_BANK0 + rcx*8], 0
    mov edx, esi
    xor edx, 1
    mov esi, 3
    xor ecx, ecx
    call finish
    pop rsi
    pop rdx
    pop rcx
    ret

; finish(rdi=g, esi=kind, edx=winner, rcx=winning cells)
finish:
    push rax
    push rbx
    push r8
    push r9
    push r12
    mov r12, rdi
    mov rax, [r12 + G_TSTART]
    cmp rax, -1
    je .a
    mov rbx, rax
    call now_ms
    sub rax, rbx
    mov [r12 + G_SPENT], rax
.a:
    cmp byte [r12 + G_CK], 0
    je .b
    cmp esi, 3
    je .b
    ; freeze the mover's clock where it stood
    xor r8d, r8d
    cmp esi, 2
    jbe .sub
    mov r8, [r12 + G_SPENT]
.sub:
    movzx eax, byte [r12 + G_TURN]
    mov r9, [r12 + G_BANK0 + rax*8]
    sub r9, r8
    jns .st
    xor r9d, r9d
.st:
    mov [r12 + G_BANK0 + rax*8], r9
.b:
    mov rax, -1
    mov [r12 + G_TSTART], rax
    mov [r12 + G_FLAGAT], rax
    mov [r12 + G_ABS0], rax
    mov [r12 + G_ABS1], rax
    mov qword [r12 + G_SPENT], 0
    mov byte [r12 + G_PHASE], 2
    mov [r12 + G_ENDK], sil
    mov [r12 + G_ENDW], dl
    mov [r12 + G_WIN], rcx
    cmp esi, 2
    je .out
    movzx eax, dl
    inc word [r12 + G_SC0 + rax*2]
.out:
    pop r12
    pop r9
    pop r8
    pop rbx
    pop rax
    ret

; win_cells(rdi=g, esi=row, edx=col) -> rax: every line of 4+ through it
win_cells:
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push r14
    push r15
    mov r15, rdi
    imul eax, esi, 7
    add eax, edx
    movzx r14d, byte [r15 + G_BOARD + rax]
    xor r13d, r13d
    xor r12d, r12d
.dir:
    cmp r12d, 4
    jae .done
    imul ecx, esi, 7
    add ecx, edx
    mov r11d, 1
    shl r11, cl
    mov r10d, 1
    movsx r8d, byte [dirs + r12*2]
    movsx r9d, byte [dirs + r12*2 + 1]
    call .ray
    neg r8d
    neg r9d
    call .ray
    cmp r10d, 4
    jb .nd
    or r13, r11
.nd:
    inc r12d
    jmp .dir
.ray:
    mov ebx, esi
    mov edi, edx
.rl:
    add ebx, r8d
    add edi, r9d
    cmp ebx, 0
    jl .rd
    cmp ebx, 6
    jge .rd
    cmp edi, 0
    jl .rd
    cmp edi, 7
    jge .rd
    imul eax, ebx, 7
    add eax, edi
    cmp [r15 + G_BOARD + rax], r14b
    jne .rd
    mov ecx, eax
    mov eax, 1
    shl rax, cl
    or r11, rax
    inc r10d
    jmp .rl
.rd:
    ret
.done:
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    ret

; ---------------------------------------------------------- snapshot ----

; send_snapshot(rdi=c, rsi=g): the whole game, as this connection sees it.
; Layout in PROTOCOL.md; times relative to right now.
send_snapshot:
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push r8
    push r12
    push r13
    push rbp
    mov r13, rdi
    mov r12, rsi
    call now_ms
    mov rbp, rax
    mov rbx, snapbuf + 4
    mov byte [rbx], 'S'
    mov rdi, r12
    lea rsi, [r13 + C_PID]
    call seat_of
    mov [rbx + 1], al               ; -1 is 255. how convenient
    mov al, [r12 + G_PHASE]
    mov [rbx + 2], al
    mov al, [r12 + G_FIRST]
    mov [rbx + 3], al
    mov al, [r12 + G_TURN]
    mov [rbx + 4], al
    mov byte [rbx + 5], 255
    cmp byte [r12 + G_PHASE], 1
    jne .tk
    cmp qword [r12 + G_TSTART], -1
    je .tk
    mov [rbx + 5], al
.tk:
    mov eax, [r12 + G_ENDK]         ; endk, endw: bytes 8, 9
    mov [rbx + 6], ax
    mov eax, [r12 + G_CK]           ; ck, ca, cb at 1..3
    shr eax, 0
    mov [rbx + 8], al
    mov [rbx + 9], ah
    mov al, [r12 + G_CB]
    mov [rbx + 10], al
    mov al, [r12 + G_NMOVES]
    mov [rbx + 11], al
    mov ax, [r12 + G_GAMENO]
    mov [rbx + 12], ax
    mov ax, [r12 + G_SC0]
    mov [rbx + 14], ax
    mov ax, [r12 + G_SC1]
    mov [rbx + 16], ax
    ; spectators: sockets that aren't either player's
    call count_all
    mov ecx, eax
    cmp byte [r12 + G_SEATU0], 0
    je .sp1
    lea rsi, [r12 + G_PID0]
    call count_pid
    sub ecx, eax
.sp1:
    cmp byte [r12 + G_SEATU1], 0
    je .sp2
    lea rsi, [r12 + G_PID1]
    call count_pid
    sub ecx, eax
.sp2:
    mov [rbx + 18], cx
    mov al, [r12 + G_REM0]
    mov [rbx + 20], al
    mov al, [r12 + G_REM1]
    mov [rbx + 21], al
    ; players: 0 empty, 1 here, 2 away
    xor esi, esi
.pl:
    xor eax, eax
    cmp byte [r12 + G_SEATU0 + rsi], 0
    je .pls
    call here
    mov ecx, 2
    sub ecx, eax
    mov eax, ecx
.pls:
    mov [rbx + 22 + rsi], al
    inc esi
    cmp esi, 2
    jb .pl
    ; remaining
    cmp byte [r12 + G_CK], 0
    jne .clk
    mov dword [rbx + 24], -1
    mov dword [rbx + 28], -1
    jmp .abs
.clk:
    mov rax, [r12 + G_BANK0]
    mov rdx, [r12 + G_BANK1]
    cmp byte [r12 + G_PHASE], 1
    jne .rst
    mov rcx, [r12 + G_TSTART]
    cmp rcx, -1
    jne .live
    mov rcx, [r12 + G_SPENT]
    jmp .used
.live:
    mov r8, rbp
    sub r8, rcx
    mov rcx, r8
.used:
    cmp byte [r12 + G_TURN], 0
    jne .u1
    sub rax, rcx
    jns .rst
    xor eax, eax
    jmp .rst
.u1:
    sub rdx, rcx
    jns .rst
    xor edx, edx
.rst:
    mov [rbx + 24], eax
    mov [rbx + 28], edx
.abs:
    xor esi, esi
.ab:
    mov rax, [r12 + G_ABS0 + rsi*8]
    cmp rax, -1
    je .abn
    mov rcx, rbp
    sub rcx, rax
    mov eax, ecx
.abn:
    mov [rbx + 32 + rsi*4], eax
    inc esi
    cmp esi, 2
    jb .ab
    mov rax, [r12 + G_WIN]
    mov [rbx + 40], rax
    lea rdi, [rbx + 48]
    lea rsi, [r12 + G_BOARD]
    mov edx, 42
    call memcpy
    lea rdi, [rbx + 90]
    lea rsi, [r12 + G_MOVES]
    call memcpy
    mov byte [rbx + 132], 5
    mov eax, [r12 + G_CODE]
    mov [rbx + 133], eax
    mov al, [r12 + G_CODE + 4]
    mov [rbx + 137], al
    lea rdi, [rbx + 138]
    xor ecx, ecx
.nm:
    xor edx, edx
    cmp byte [r12 + G_SEATU0 + rcx], 0
    je .nms
    movzx edx, byte [r12 + G_NL0 + rcx]
.nms:
    mov [rdi], dl
    inc rdi
    mov eax, ecx
    imul eax, eax, 80
    lea rsi, [r12 + G_NAME0 + rax]
    call memcpy
    add rdi, rdx
    inc ecx
    cmp ecx, 2
    jb .nm
    ; frame header: always >= 126 bytes, so the 16-bit length form
    mov rdx, rdi
    sub rdx, rbx
    mov byte [rbx - 4], 0x82
    mov byte [rbx - 3], 126
    mov [rbx - 1], dl
    mov [rbx - 2], dh
    add edx, 4
    lea rsi, [rbx - 4]
    mov rdi, r13
    call wappend
    pop rbp
    pop r13
    pop r12
    pop r8
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    ret
