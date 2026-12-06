;; client.wat - c4oc, the browser half, as WebAssembly text typed by hand.
;;
;; Everything that decides anything lives here: the rules, the snapshot
;; decoder, the pages (home, a game at a link, hot-seat practice), the HTML
;; for the panels, the clocks, name cleaning, the board's physics and a
;; software rasterizer that prints the old WebGL fragment shader pixel for
;; pixel into a framebuffer in linear memory. JavaScript (inline in the page, page.inc) is
;; the kernel: it moves bytes between this module and the browser and
;; decides nothing.
;;
;; Memory map (one page is 64 KiB):
;;   0x0300  Bayer 4x4, as bytes              0x0400  UI strings (data)
;;   0x7000  string index: (ptr, len) x 256   0x7800  current ramps, 32 x RGBA
;;   0x78c0  Bayer thresholds, 16 x f32       0x7940  the board as shown (42)
;;   0x79c0  hot-seat board (42)              0x7a00  your move, played early (42)
;;   0x7a40  the home page's demo board       0x7a80  name field (128)
;;   0x7b00  join field (128)                 0x7b80  saved name (128)
;;   0x7c00  cleaned name (128)               0x7c80  player id (40)
;;   0x7cc0  game code (8)                    0x7cd0  Turnstile site key (128)
;;   0x7e00  start-of-game toast (128)        0x7e80  server notice (256)
;;   0x7f80  this frame's cells, +4 when part of the win (42)
;;   0x8000  IO: bytes in from the kernel (16 KiB)
;;   0xc000  Turnstile token (4 KiB)          0xd000  last snapshot (1 KiB)
;;   0xd400  announcement (512)               0xd600  location.origin (256)
;;   0xd700  this frame's draw parameters     0xd780  last frame's (128 each)
;;   0xe000  scratch (8 KiB)                  0x10000 HTML out (64 KiB)
;;   0x20000 \p{C} ranges, 741 x (first, last) u32: the Unicode bit
;;   0x22000 framebuffer, RGBA, grows with the window
(module
  ;; ---- the syscall table: numbered, as a kernel's are ----
  (import "k" "0" (func $blit (param i32 i32 i32 i32 i32 i32 i32)))   ;; fb w h x y rw rh
  (import "k" "1" (func $put (param i32 i32 i32)))                    ;; slot ptr len
  (import "k" "2" (func $lsget (param i32 i32 i32 i32) (result i32))) ;; key len out max
  (import "k" "3" (func $lsset (param i32 i32 i32 i32)))              ;; key len val len
  (import "k" "4" (func $wsopen (param i32 i32)))                     ;; path len
  (import "k" "5" (func $wssend (param i32 i32)))
  (import "k" "6" (func $wsclose))
  (import "k" "7" (func $fetch (param i32 i32 i32 i32 i32 i32)))      ;; tag post url len body len
  (import "k" "8" (func $clip (param i32 i32)))
  (import "k" "9" (func $share (param i32 i32 i32 i32)))              ;; title len url len
  (import "k" "10" (func $nav (param i32 i32)))                       ;; pushState
  (import "k" "11" (func $loc (param i32 i32 i32) (result i32)))      ;; 0 path 1 search 2 origin
  (import "k" "12" (func $now (result f64)))
  (import "k" "13" (func $date (result f64)))
  (import "k" "14" (func $rand (param i32 i32)))
  (import "k" "15" (func $ts (param i32 i32 i32 i32)))                ;; op key len light
  (import "k" "16" (func $log (param i32 i32)))
  (import "k" "17" (func $focus (param i32 i32)))                     ;; data-a, select all
  (import "k" "18" (func $q (param i32) (result i32)))                ;; ask the browser a number

  (memory (export "m") 40)

  ;; ---- state ----
  (global $o (mut i32) (i32.const 0))            ;; where the next output byte goes
  (global $cssw (mut i32) (i32.const 0))
  (global $cssh (mut i32) (i32.const 0))
  (global $W (mut i32) (i32.const 1))            ;; canvas, in cells (2 CSS px)
  (global $H (mut i32) (i32.const 1))
  (global $Lx (mut i32) (i32.const 0))           ;; the board's top left, and a column, in cells
  (global $Ly (mut i32) (i32.const 0))
  (global $Lc (mut i32) (i32.const 14))
  (global $hd (mut i32) (i32.const 72))          ;; header height, CSS px
  (global $hero (mut i32) (i32.const 240))
  (global $chosen (mut i32) (i32.const -1))      ;; -1 follow the system, 0 night, 1 paper
  (global $syslight (mut i32) (i32.const 0))
  (global $theme (mut i32) (i32.const 0))
  (global $symbols (mut i32) (i32.const 0))
  (global $reduced (mut i32) (i32.const 0))
  (global $switched (mut i32) (i32.const 0))
  (global $canshare (mut i32) (i32.const 0))
  (global $pl (mut f32) (f32.const 0.22))        ;; page light, its fall, shadow, edge, wave sign
  (global $pf (mut f32) (f32.const 0))
  (global $shd (mut f32) (f32.const 0.7))
  (global $edge (mut f32) (f32.const 0.85))
  (global $wsign (mut f32) (f32.const 1))
  (global $route (mut i32) (i32.const -1))       ;; 0 home, 1 local, 2 game
  (global $tnow (mut f64) (f64.const 0))
  (global $last (mut f64) (f64.const 0))
  (global $originLen (mut i32) (i32.const 0))
  (global $uiHash (mut i32) (i32.const 0))
  (global $focusReq (mut i32) (i32.const 0))
  (global $tsReq (mut i32) (i32.const 0))

  ;; the board widget
  (global $aim (mut i32) (i32.const -1))
  (global $hoverX (mut f64) (f64.const 0))
  (global $fallOn (mut i32) (i32.const 0))
  (global $fallIdx (mut i32) (i32.const 0))
  (global $fallCol (mut i32) (i32.const 0))
  (global $fallRow (mut i32) (i32.const 0))
  (global $fallP (mut i32) (i32.const 0))
  (global $fallY (mut f64) (f64.const 0))
  (global $fallVy (mut f64) (f64.const 0))
  (global $winStart (mut f64) (f64.const -1))
  (global $fresh (mut i32) (i32.const 1))
  (global $full (mut i32) (i32.const 1))
  (global $bPtr (mut i32) (i32.const 0x7a40))
  (global $bTurn (mut i32) (i32.const 1))
  (global $bWin (mut i64) (i64.const 0))
  (global $bHasWin (mut i32) (i32.const 0))
  (global $bInter (mut i32) (i32.const 0))
  (global $bNone (mut i32) (i32.const 0))

  ;; the rasterizer's uniforms
  (global $rOx (mut f32) (f32.const 0))
  (global $rOy (mut f32) (f32.const 0))
  (global $rC (mut f32) (f32.const 14))
  (global $fx (mut f32) (f32.const 0))
  (global $fy (mut f32) (f32.const 0))
  (global $fpl (mut i32) (i32.const 0))
  (global $hx (mut f32) (f32.const 0))
  (global $hy (mut f32) (f32.const 0))
  (global $hpl (mut i32) (i32.const 0))
  (global $gc (mut f32) (f32.const 0))
  (global $gr (mut f32) (f32.const 0))
  (global $gpl (mut i32) (i32.const 0))
  (global $glow (mut f32) (f32.const 0))
  (global $dim (mut f32) (f32.const 0))
  (global $wave (mut f32) (f32.const 0))
  (global $wl (mut f32) (f32.const 0))
  (global $R (mut f32) (f32.const 0))
  (global $RP (mut f32) (f32.const 0))
  (global $E (mut f32) (f32.const 0))
  (global $CB (mut f32) (f32.const 0))
  (global $CP (mut f32) (f32.const 0))
  (global $c7 (mut f32) (f32.const 0))
  (global $c6 (mut f32) (f32.const 0))
  (global $hc (mut f32) (f32.const 0))

  ;; practice (hot-seat)
  (global $lFirst (mut i32) (i32.const 1))
  (global $lTurn (mut i32) (i32.const 1))
  (global $lOut (mut i32) (i32.const 0))         ;; 0 playing, 1 win, 2 draw
  (global $lWinner (mut i32) (i32.const 0))
  (global $lWin (mut i64) (i64.const 0))
  (global $lShow (mut i32) (i32.const 0))
  (global $lShowAt (mut f64) (f64.const -1))
  (global $lScore0 (mut i32) (i32.const 0))
  (global $lScore1 (mut i32) (i32.const 0))

  ;; home
  (global $nameLen (mut i32) (i32.const 0))
  (global $snameLen (mut i32) (i32.const 0))
  (global $askName (mut i32) (i32.const 0))
  (global $clock (mut i32) (i32.const 2))
  (global $settings (mut i32) (i32.const 0))
  (global $busy (mut i32) (i32.const 0))
  (global $err (mut i32) (i32.const -1))
  (global $cfg (mut i32) (i32.const 0))          ;; 0 asking, 1 no captcha, 2 Turnstile
  (global $skLen (mut i32) (i32.const 0))
  (global $tokLen (mut i32) (i32.const 0))
  (global $wantPlay (mut i32) (i32.const 0))
  (global $wantUntil (mut f64) (f64.const 0))

  ;; a game at a link
  (global $status (mut i32) (i32.const 0))       ;; 0 connecting, 1 open, 2 reconnecting, 3 not found
  (global $wsOn (mut i32) (i32.const 0))
  (global $retry (mut i32) (i32.const 0))
  (global $retryAt (mut f64) (f64.const 0))
  (global $hasSnap (mut i32) (i32.const 0))
  (global $snapAt (mut f64) (f64.const 0))
  (global $n0p (mut i32) (i32.const 0))
  (global $n0l (mut i32) (i32.const 0))
  (global $n1p (mut i32) (i32.const 0))
  (global $n1l (mut i32) (i32.const 0))
  (global $pend (mut i32) (i32.const 0))
  (global $pendPly (mut i32) (i32.const 0))
  (global $landed (mut i32) (i32.const 0))
  (global $seenGame (mut i32) (i32.const 0))
  (global $overAt (mut f64) (f64.const -1))
  (global $showOver (mut i32) (i32.const 0))
  (global $toastFor (mut i32) (i32.const 0))
  (global $toastUntil (mut f64) (f64.const 0))
  (global $toastLen (mut i32) (i32.const 0))
  (global $lastMoves (mut i32) (i32.const -1))
  (global $noticeLen (mut i32) (i32.const 0))
  (global $noticeUntil (mut f64) (f64.const 0))
  (global $copiedUntil (mut f64) (f64.const 0))
  (global $jnameLen (mut i32) (i32.const 0))

  ;; ---- data ----
  ;; Code points that cleanName strips: Unicode general category C (Cc, Cf,
  ;; Cs, Co, Cn), as JavaScript's /\p{C}/u matches them in Unicode 17.0.
  ;; 741 inclusive [first, last] ranges, sorted, so a binary search finds one.
  ;; Derived once from Node 24's regex engine; regenerate when Unicode moves.
  (data (i32.const 0x20000)
    "\00\00\00\00\1f\00\00\00\7f\00\00\00\9f\00\00\00\ad\00\00\00\ad\00\00\00\78\03\00\00\79\03\00\00"
    "\80\03\00\00\83\03\00\00\8b\03\00\00\8b\03\00\00\8d\03\00\00\8d\03\00\00\a2\03\00\00\a2\03\00\00"
    "\30\05\00\00\30\05\00\00\57\05\00\00\58\05\00\00\8b\05\00\00\8c\05\00\00\90\05\00\00\90\05\00\00"
    "\c8\05\00\00\cf\05\00\00\eb\05\00\00\ee\05\00\00\f5\05\00\00\05\06\00\00\1c\06\00\00\1c\06\00\00"
    "\dd\06\00\00\dd\06\00\00\0e\07\00\00\0f\07\00\00\4b\07\00\00\4c\07\00\00\b2\07\00\00\bf\07\00\00"
    "\fb\07\00\00\fc\07\00\00\2e\08\00\00\2f\08\00\00\3f\08\00\00\3f\08\00\00\5c\08\00\00\5d\08\00\00"
    "\5f\08\00\00\5f\08\00\00\6b\08\00\00\6f\08\00\00\90\08\00\00\96\08\00\00\e2\08\00\00\e2\08\00\00"
    "\84\09\00\00\84\09\00\00\8d\09\00\00\8e\09\00\00\91\09\00\00\92\09\00\00\a9\09\00\00\a9\09\00\00"
    "\b1\09\00\00\b1\09\00\00\b3\09\00\00\b5\09\00\00\ba\09\00\00\bb\09\00\00\c5\09\00\00\c6\09\00\00"
    "\c9\09\00\00\ca\09\00\00\cf\09\00\00\d6\09\00\00\d8\09\00\00\db\09\00\00\de\09\00\00\de\09\00\00"
    "\e4\09\00\00\e5\09\00\00\ff\09\00\00\00\0a\00\00\04\0a\00\00\04\0a\00\00\0b\0a\00\00\0e\0a\00\00"
    "\11\0a\00\00\12\0a\00\00\29\0a\00\00\29\0a\00\00\31\0a\00\00\31\0a\00\00\34\0a\00\00\34\0a\00\00"
    "\37\0a\00\00\37\0a\00\00\3a\0a\00\00\3b\0a\00\00\3d\0a\00\00\3d\0a\00\00\43\0a\00\00\46\0a\00\00"
    "\49\0a\00\00\4a\0a\00\00\4e\0a\00\00\50\0a\00\00\52\0a\00\00\58\0a\00\00\5d\0a\00\00\5d\0a\00\00"
    "\5f\0a\00\00\65\0a\00\00\77\0a\00\00\80\0a\00\00\84\0a\00\00\84\0a\00\00\8e\0a\00\00\8e\0a\00\00"
    "\92\0a\00\00\92\0a\00\00\a9\0a\00\00\a9\0a\00\00\b1\0a\00\00\b1\0a\00\00\b4\0a\00\00\b4\0a\00\00"
    "\ba\0a\00\00\bb\0a\00\00\c6\0a\00\00\c6\0a\00\00\ca\0a\00\00\ca\0a\00\00\ce\0a\00\00\cf\0a\00\00"
    "\d1\0a\00\00\df\0a\00\00\e4\0a\00\00\e5\0a\00\00\f2\0a\00\00\f8\0a\00\00\00\0b\00\00\00\0b\00\00"
    "\04\0b\00\00\04\0b\00\00\0d\0b\00\00\0e\0b\00\00\11\0b\00\00\12\0b\00\00\29\0b\00\00\29\0b\00\00"
    "\31\0b\00\00\31\0b\00\00\34\0b\00\00\34\0b\00\00\3a\0b\00\00\3b\0b\00\00\45\0b\00\00\46\0b\00\00"
    "\49\0b\00\00\4a\0b\00\00\4e\0b\00\00\54\0b\00\00\58\0b\00\00\5b\0b\00\00\5e\0b\00\00\5e\0b\00\00"
    "\64\0b\00\00\65\0b\00\00\78\0b\00\00\81\0b\00\00\84\0b\00\00\84\0b\00\00\8b\0b\00\00\8d\0b\00\00"
    "\91\0b\00\00\91\0b\00\00\96\0b\00\00\98\0b\00\00\9b\0b\00\00\9b\0b\00\00\9d\0b\00\00\9d\0b\00\00"
    "\a0\0b\00\00\a2\0b\00\00\a5\0b\00\00\a7\0b\00\00\ab\0b\00\00\ad\0b\00\00\ba\0b\00\00\bd\0b\00\00"
    "\c3\0b\00\00\c5\0b\00\00\c9\0b\00\00\c9\0b\00\00\ce\0b\00\00\cf\0b\00\00\d1\0b\00\00\d6\0b\00\00"
    "\d8\0b\00\00\e5\0b\00\00\fb\0b\00\00\ff\0b\00\00\0d\0c\00\00\0d\0c\00\00\11\0c\00\00\11\0c\00\00"
    "\29\0c\00\00\29\0c\00\00\3a\0c\00\00\3b\0c\00\00\45\0c\00\00\45\0c\00\00\49\0c\00\00\49\0c\00\00"
    "\4e\0c\00\00\54\0c\00\00\57\0c\00\00\57\0c\00\00\5b\0c\00\00\5b\0c\00\00\5e\0c\00\00\5f\0c\00\00"
    "\64\0c\00\00\65\0c\00\00\70\0c\00\00\76\0c\00\00\8d\0c\00\00\8d\0c\00\00\91\0c\00\00\91\0c\00\00"
    "\a9\0c\00\00\a9\0c\00\00\b4\0c\00\00\b4\0c\00\00\ba\0c\00\00\bb\0c\00\00\c5\0c\00\00\c5\0c\00\00"
    "\c9\0c\00\00\c9\0c\00\00\ce\0c\00\00\d4\0c\00\00\d7\0c\00\00\db\0c\00\00\df\0c\00\00\df\0c\00\00"
    "\e4\0c\00\00\e5\0c\00\00\f0\0c\00\00\f0\0c\00\00\f4\0c\00\00\ff\0c\00\00\0d\0d\00\00\0d\0d\00\00"
    "\11\0d\00\00\11\0d\00\00\45\0d\00\00\45\0d\00\00\49\0d\00\00\49\0d\00\00\50\0d\00\00\53\0d\00\00"
    "\64\0d\00\00\65\0d\00\00\80\0d\00\00\80\0d\00\00\84\0d\00\00\84\0d\00\00\97\0d\00\00\99\0d\00\00"
    "\b2\0d\00\00\b2\0d\00\00\bc\0d\00\00\bc\0d\00\00\be\0d\00\00\bf\0d\00\00\c7\0d\00\00\c9\0d\00\00"
    "\cb\0d\00\00\ce\0d\00\00\d5\0d\00\00\d5\0d\00\00\d7\0d\00\00\d7\0d\00\00\e0\0d\00\00\e5\0d\00\00"
    "\f0\0d\00\00\f1\0d\00\00\f5\0d\00\00\00\0e\00\00\3b\0e\00\00\3e\0e\00\00\5c\0e\00\00\80\0e\00\00"
    "\83\0e\00\00\83\0e\00\00\85\0e\00\00\85\0e\00\00\8b\0e\00\00\8b\0e\00\00\a4\0e\00\00\a4\0e\00\00"
    "\a6\0e\00\00\a6\0e\00\00\be\0e\00\00\bf\0e\00\00\c5\0e\00\00\c5\0e\00\00\c7\0e\00\00\c7\0e\00\00"
    "\cf\0e\00\00\cf\0e\00\00\da\0e\00\00\db\0e\00\00\e0\0e\00\00\ff\0e\00\00\48\0f\00\00\48\0f\00\00"
    "\6d\0f\00\00\70\0f\00\00\98\0f\00\00\98\0f\00\00\bd\0f\00\00\bd\0f\00\00\cd\0f\00\00\cd\0f\00\00"
    "\db\0f\00\00\ff\0f\00\00\c6\10\00\00\c6\10\00\00\c8\10\00\00\cc\10\00\00\ce\10\00\00\cf\10\00\00"
    "\49\12\00\00\49\12\00\00\4e\12\00\00\4f\12\00\00\57\12\00\00\57\12\00\00\59\12\00\00\59\12\00\00"
    "\5e\12\00\00\5f\12\00\00\89\12\00\00\89\12\00\00\8e\12\00\00\8f\12\00\00\b1\12\00\00\b1\12\00\00"
    "\b6\12\00\00\b7\12\00\00\bf\12\00\00\bf\12\00\00\c1\12\00\00\c1\12\00\00\c6\12\00\00\c7\12\00\00"
    "\d7\12\00\00\d7\12\00\00\11\13\00\00\11\13\00\00\16\13\00\00\17\13\00\00\5b\13\00\00\5c\13\00\00"
    "\7d\13\00\00\7f\13\00\00\9a\13\00\00\9f\13\00\00\f6\13\00\00\f7\13\00\00\fe\13\00\00\ff\13\00\00"
    "\9d\16\00\00\9f\16\00\00\f9\16\00\00\ff\16\00\00\16\17\00\00\1e\17\00\00\37\17\00\00\3f\17\00\00"
    "\54\17\00\00\5f\17\00\00\6d\17\00\00\6d\17\00\00\71\17\00\00\71\17\00\00\74\17\00\00\7f\17\00\00"
    "\de\17\00\00\df\17\00\00\ea\17\00\00\ef\17\00\00\fa\17\00\00\ff\17\00\00\0e\18\00\00\0e\18\00\00"
    "\1a\18\00\00\1f\18\00\00\79\18\00\00\7f\18\00\00\ab\18\00\00\af\18\00\00\f6\18\00\00\ff\18\00\00"
    "\1f\19\00\00\1f\19\00\00\2c\19\00\00\2f\19\00\00\3c\19\00\00\3f\19\00\00\41\19\00\00\43\19\00\00"
    "\6e\19\00\00\6f\19\00\00\75\19\00\00\7f\19\00\00\ac\19\00\00\af\19\00\00\ca\19\00\00\cf\19\00\00"
    "\db\19\00\00\dd\19\00\00\1c\1a\00\00\1d\1a\00\00\5f\1a\00\00\5f\1a\00\00\7d\1a\00\00\7e\1a\00\00"
    "\8a\1a\00\00\8f\1a\00\00\9a\1a\00\00\9f\1a\00\00\ae\1a\00\00\af\1a\00\00\de\1a\00\00\df\1a\00\00"
    "\ec\1a\00\00\ff\1a\00\00\4d\1b\00\00\4d\1b\00\00\f4\1b\00\00\fb\1b\00\00\38\1c\00\00\3a\1c\00\00"
    "\4a\1c\00\00\4c\1c\00\00\8b\1c\00\00\8f\1c\00\00\bb\1c\00\00\bc\1c\00\00\c8\1c\00\00\cf\1c\00\00"
    "\fb\1c\00\00\ff\1c\00\00\16\1f\00\00\17\1f\00\00\1e\1f\00\00\1f\1f\00\00\46\1f\00\00\47\1f\00\00"
    "\4e\1f\00\00\4f\1f\00\00\58\1f\00\00\58\1f\00\00\5a\1f\00\00\5a\1f\00\00\5c\1f\00\00\5c\1f\00\00"
    "\5e\1f\00\00\5e\1f\00\00\7e\1f\00\00\7f\1f\00\00\b5\1f\00\00\b5\1f\00\00\c5\1f\00\00\c5\1f\00\00"
    "\d4\1f\00\00\d5\1f\00\00\dc\1f\00\00\dc\1f\00\00\f0\1f\00\00\f1\1f\00\00\f5\1f\00\00\f5\1f\00\00"
    "\ff\1f\00\00\ff\1f\00\00\0b\20\00\00\0f\20\00\00\2a\20\00\00\2e\20\00\00\60\20\00\00\6f\20\00\00"
    "\72\20\00\00\73\20\00\00\8f\20\00\00\8f\20\00\00\9d\20\00\00\9f\20\00\00\c2\20\00\00\cf\20\00\00"
    "\f1\20\00\00\ff\20\00\00\8c\21\00\00\8f\21\00\00\2a\24\00\00\3f\24\00\00\4b\24\00\00\5f\24\00\00"
    "\74\2b\00\00\75\2b\00\00\f4\2c\00\00\f8\2c\00\00\26\2d\00\00\26\2d\00\00\28\2d\00\00\2c\2d\00\00"
    "\2e\2d\00\00\2f\2d\00\00\68\2d\00\00\6e\2d\00\00\71\2d\00\00\7e\2d\00\00\97\2d\00\00\9f\2d\00\00"
    "\a7\2d\00\00\a7\2d\00\00\af\2d\00\00\af\2d\00\00\b7\2d\00\00\b7\2d\00\00\bf\2d\00\00\bf\2d\00\00"
    "\c7\2d\00\00\c7\2d\00\00\cf\2d\00\00\cf\2d\00\00\d7\2d\00\00\d7\2d\00\00\df\2d\00\00\df\2d\00\00"
    "\5e\2e\00\00\7f\2e\00\00\9a\2e\00\00\9a\2e\00\00\f4\2e\00\00\ff\2e\00\00\d6\2f\00\00\ef\2f\00\00"
    "\40\30\00\00\40\30\00\00\97\30\00\00\98\30\00\00\00\31\00\00\04\31\00\00\30\31\00\00\30\31\00\00"
    "\8f\31\00\00\8f\31\00\00\e6\31\00\00\ee\31\00\00\1f\32\00\00\1f\32\00\00\8d\a4\00\00\8f\a4\00\00"
    "\c7\a4\00\00\cf\a4\00\00\2c\a6\00\00\3f\a6\00\00\f8\a6\00\00\ff\a6\00\00\dd\a7\00\00\f0\a7\00\00"
    "\2d\a8\00\00\2f\a8\00\00\3a\a8\00\00\3f\a8\00\00\78\a8\00\00\7f\a8\00\00\c6\a8\00\00\cd\a8\00\00"
    "\da\a8\00\00\df\a8\00\00\54\a9\00\00\5e\a9\00\00\7d\a9\00\00\7f\a9\00\00\ce\a9\00\00\ce\a9\00\00"
    "\da\a9\00\00\dd\a9\00\00\ff\a9\00\00\ff\a9\00\00\37\aa\00\00\3f\aa\00\00\4e\aa\00\00\4f\aa\00\00"
    "\5a\aa\00\00\5b\aa\00\00\c3\aa\00\00\da\aa\00\00\f7\aa\00\00\00\ab\00\00\07\ab\00\00\08\ab\00\00"
    "\0f\ab\00\00\10\ab\00\00\17\ab\00\00\1f\ab\00\00\27\ab\00\00\27\ab\00\00\2f\ab\00\00\2f\ab\00\00"
    "\6c\ab\00\00\6f\ab\00\00\ee\ab\00\00\ef\ab\00\00\fa\ab\00\00\ff\ab\00\00\a4\d7\00\00\af\d7\00\00"
    "\c7\d7\00\00\ca\d7\00\00\fc\d7\00\00\ff\f8\00\00\6e\fa\00\00\6f\fa\00\00\da\fa\00\00\ff\fa\00\00"
    "\07\fb\00\00\12\fb\00\00\18\fb\00\00\1c\fb\00\00\37\fb\00\00\37\fb\00\00\3d\fb\00\00\3d\fb\00\00"
    "\3f\fb\00\00\3f\fb\00\00\42\fb\00\00\42\fb\00\00\45\fb\00\00\45\fb\00\00\d0\fd\00\00\ef\fd\00\00"
    "\1a\fe\00\00\1f\fe\00\00\53\fe\00\00\53\fe\00\00\67\fe\00\00\67\fe\00\00\6c\fe\00\00\6f\fe\00\00"
    "\75\fe\00\00\75\fe\00\00\fd\fe\00\00\00\ff\00\00\bf\ff\00\00\c1\ff\00\00\c8\ff\00\00\c9\ff\00\00"
    "\d0\ff\00\00\d1\ff\00\00\d8\ff\00\00\d9\ff\00\00\dd\ff\00\00\df\ff\00\00\e7\ff\00\00\e7\ff\00\00"
    "\ef\ff\00\00\fb\ff\00\00\fe\ff\00\00\ff\ff\00\00\0c\00\01\00\0c\00\01\00\27\00\01\00\27\00\01\00"
    "\3b\00\01\00\3b\00\01\00\3e\00\01\00\3e\00\01\00\4e\00\01\00\4f\00\01\00\5e\00\01\00\7f\00\01\00"
    "\fb\00\01\00\ff\00\01\00\03\01\01\00\06\01\01\00\34\01\01\00\36\01\01\00\8f\01\01\00\8f\01\01\00"
    "\9d\01\01\00\9f\01\01\00\a1\01\01\00\cf\01\01\00\fe\01\01\00\7f\02\01\00\9d\02\01\00\9f\02\01\00"
    "\d1\02\01\00\df\02\01\00\fc\02\01\00\ff\02\01\00\24\03\01\00\2c\03\01\00\4b\03\01\00\4f\03\01\00"
    "\7b\03\01\00\7f\03\01\00\9e\03\01\00\9e\03\01\00\c4\03\01\00\c7\03\01\00\d6\03\01\00\ff\03\01\00"
    "\9e\04\01\00\9f\04\01\00\aa\04\01\00\af\04\01\00\d4\04\01\00\d7\04\01\00\fc\04\01\00\ff\04\01\00"
    "\28\05\01\00\2f\05\01\00\64\05\01\00\6e\05\01\00\7b\05\01\00\7b\05\01\00\8b\05\01\00\8b\05\01\00"
    "\93\05\01\00\93\05\01\00\96\05\01\00\96\05\01\00\a2\05\01\00\a2\05\01\00\b2\05\01\00\b2\05\01\00"
    "\ba\05\01\00\ba\05\01\00\bd\05\01\00\bf\05\01\00\f4\05\01\00\ff\05\01\00\37\07\01\00\3f\07\01\00"
    "\56\07\01\00\5f\07\01\00\68\07\01\00\7f\07\01\00\86\07\01\00\86\07\01\00\b1\07\01\00\b1\07\01\00"
    "\bb\07\01\00\ff\07\01\00\06\08\01\00\07\08\01\00\09\08\01\00\09\08\01\00\36\08\01\00\36\08\01\00"
    "\39\08\01\00\3b\08\01\00\3d\08\01\00\3e\08\01\00\56\08\01\00\56\08\01\00\9f\08\01\00\a6\08\01\00"
    "\b0\08\01\00\df\08\01\00\f3\08\01\00\f3\08\01\00\f6\08\01\00\fa\08\01\00\1c\09\01\00\1e\09\01\00"
    "\3a\09\01\00\3e\09\01\00\5a\09\01\00\7f\09\01\00\b8\09\01\00\bb\09\01\00\d0\09\01\00\d1\09\01\00"
    "\04\0a\01\00\04\0a\01\00\07\0a\01\00\0b\0a\01\00\14\0a\01\00\14\0a\01\00\18\0a\01\00\18\0a\01\00"
    "\36\0a\01\00\37\0a\01\00\3b\0a\01\00\3e\0a\01\00\49\0a\01\00\4f\0a\01\00\59\0a\01\00\5f\0a\01\00"
    "\a0\0a\01\00\bf\0a\01\00\e7\0a\01\00\ea\0a\01\00\f7\0a\01\00\ff\0a\01\00\36\0b\01\00\38\0b\01\00"
    "\56\0b\01\00\57\0b\01\00\73\0b\01\00\77\0b\01\00\92\0b\01\00\98\0b\01\00\9d\0b\01\00\a8\0b\01\00"
    "\b0\0b\01\00\ff\0b\01\00\49\0c\01\00\7f\0c\01\00\b3\0c\01\00\bf\0c\01\00\f3\0c\01\00\f9\0c\01\00"
    "\28\0d\01\00\2f\0d\01\00\3a\0d\01\00\3f\0d\01\00\66\0d\01\00\68\0d\01\00\86\0d\01\00\8d\0d\01\00"
    "\90\0d\01\00\5f\0e\01\00\7f\0e\01\00\7f\0e\01\00\aa\0e\01\00\aa\0e\01\00\ae\0e\01\00\af\0e\01\00"
    "\b2\0e\01\00\c1\0e\01\00\c8\0e\01\00\cf\0e\01\00\d9\0e\01\00\f9\0e\01\00\28\0f\01\00\2f\0f\01\00"
    "\5a\0f\01\00\6f\0f\01\00\8a\0f\01\00\af\0f\01\00\cc\0f\01\00\df\0f\01\00\f7\0f\01\00\ff\0f\01\00"
    "\4e\10\01\00\51\10\01\00\76\10\01\00\7e\10\01\00\bd\10\01\00\bd\10\01\00\c3\10\01\00\cf\10\01\00"
    "\e9\10\01\00\ef\10\01\00\fa\10\01\00\ff\10\01\00\35\11\01\00\35\11\01\00\48\11\01\00\4f\11\01\00"
    "\77\11\01\00\7f\11\01\00\e0\11\01\00\e0\11\01\00\f5\11\01\00\ff\11\01\00\12\12\01\00\12\12\01\00"
    "\42\12\01\00\7f\12\01\00\87\12\01\00\87\12\01\00\89\12\01\00\89\12\01\00\8e\12\01\00\8e\12\01\00"
    "\9e\12\01\00\9e\12\01\00\aa\12\01\00\af\12\01\00\eb\12\01\00\ef\12\01\00\fa\12\01\00\ff\12\01\00"
    "\04\13\01\00\04\13\01\00\0d\13\01\00\0e\13\01\00\11\13\01\00\12\13\01\00\29\13\01\00\29\13\01\00"
    "\31\13\01\00\31\13\01\00\34\13\01\00\34\13\01\00\3a\13\01\00\3a\13\01\00\45\13\01\00\46\13\01\00"
    "\49\13\01\00\4a\13\01\00\4e\13\01\00\4f\13\01\00\51\13\01\00\56\13\01\00\58\13\01\00\5c\13\01\00"
    "\64\13\01\00\65\13\01\00\6d\13\01\00\6f\13\01\00\75\13\01\00\7f\13\01\00\8a\13\01\00\8a\13\01\00"
    "\8c\13\01\00\8d\13\01\00\8f\13\01\00\8f\13\01\00\b6\13\01\00\b6\13\01\00\c1\13\01\00\c1\13\01\00"
    "\c3\13\01\00\c4\13\01\00\c6\13\01\00\c6\13\01\00\cb\13\01\00\cb\13\01\00\d6\13\01\00\d6\13\01\00"
    "\d9\13\01\00\e0\13\01\00\e3\13\01\00\ff\13\01\00\5c\14\01\00\5c\14\01\00\62\14\01\00\7f\14\01\00"
    "\c8\14\01\00\cf\14\01\00\da\14\01\00\7f\15\01\00\b6\15\01\00\b7\15\01\00\de\15\01\00\ff\15\01\00"
    "\45\16\01\00\4f\16\01\00\5a\16\01\00\5f\16\01\00\6d\16\01\00\7f\16\01\00\ba\16\01\00\bf\16\01\00"
    "\ca\16\01\00\cf\16\01\00\e4\16\01\00\ff\16\01\00\1b\17\01\00\1c\17\01\00\2c\17\01\00\2f\17\01\00"
    "\47\17\01\00\ff\17\01\00\3c\18\01\00\9f\18\01\00\f3\18\01\00\fe\18\01\00\07\19\01\00\08\19\01\00"
    "\0a\19\01\00\0b\19\01\00\14\19\01\00\14\19\01\00\17\19\01\00\17\19\01\00\36\19\01\00\36\19\01\00"
    "\39\19\01\00\3a\19\01\00\47\19\01\00\4f\19\01\00\5a\19\01\00\9f\19\01\00\a8\19\01\00\a9\19\01\00"
    "\d8\19\01\00\d9\19\01\00\e5\19\01\00\ff\19\01\00\48\1a\01\00\4f\1a\01\00\a3\1a\01\00\af\1a\01\00"
    "\f9\1a\01\00\ff\1a\01\00\0a\1b\01\00\5f\1b\01\00\68\1b\01\00\bf\1b\01\00\e2\1b\01\00\ef\1b\01\00"
    "\fa\1b\01\00\ff\1b\01\00\09\1c\01\00\09\1c\01\00\37\1c\01\00\37\1c\01\00\46\1c\01\00\4f\1c\01\00"
    "\6d\1c\01\00\6f\1c\01\00\90\1c\01\00\91\1c\01\00\a8\1c\01\00\a8\1c\01\00\b7\1c\01\00\ff\1c\01\00"
    "\07\1d\01\00\07\1d\01\00\0a\1d\01\00\0a\1d\01\00\37\1d\01\00\39\1d\01\00\3b\1d\01\00\3b\1d\01\00"
    "\3e\1d\01\00\3e\1d\01\00\48\1d\01\00\4f\1d\01\00\5a\1d\01\00\5f\1d\01\00\66\1d\01\00\66\1d\01\00"
    "\69\1d\01\00\69\1d\01\00\8f\1d\01\00\8f\1d\01\00\92\1d\01\00\92\1d\01\00\99\1d\01\00\9f\1d\01\00"
    "\aa\1d\01\00\af\1d\01\00\dc\1d\01\00\df\1d\01\00\ea\1d\01\00\df\1e\01\00\f9\1e\01\00\ff\1e\01\00"
    "\11\1f\01\00\11\1f\01\00\3b\1f\01\00\3d\1f\01\00\5b\1f\01\00\af\1f\01\00\b1\1f\01\00\bf\1f\01\00"
    "\f2\1f\01\00\fe\1f\01\00\9a\23\01\00\ff\23\01\00\6f\24\01\00\6f\24\01\00\75\24\01\00\7f\24\01\00"
    "\44\25\01\00\8f\2f\01\00\f3\2f\01\00\ff\2f\01\00\30\34\01\00\3f\34\01\00\56\34\01\00\5f\34\01\00"
    "\fb\43\01\00\ff\43\01\00\47\46\01\00\ff\60\01\00\3a\61\01\00\ff\67\01\00\39\6a\01\00\3f\6a\01\00"
    "\5f\6a\01\00\5f\6a\01\00\6a\6a\01\00\6d\6a\01\00\bf\6a\01\00\bf\6a\01\00\ca\6a\01\00\cf\6a\01\00"
    "\ee\6a\01\00\ef\6a\01\00\f6\6a\01\00\ff\6a\01\00\46\6b\01\00\4f\6b\01\00\5a\6b\01\00\5a\6b\01\00"
    "\62\6b\01\00\62\6b\01\00\78\6b\01\00\7c\6b\01\00\90\6b\01\00\3f\6d\01\00\7a\6d\01\00\3f\6e\01\00"
    "\9b\6e\01\00\9f\6e\01\00\b9\6e\01\00\ba\6e\01\00\d4\6e\01\00\ff\6e\01\00\4b\6f\01\00\4e\6f\01\00"
    "\88\6f\01\00\8e\6f\01\00\a0\6f\01\00\df\6f\01\00\e5\6f\01\00\ef\6f\01\00\f7\6f\01\00\ff\6f\01\00"
    "\d6\8c\01\00\fe\8c\01\00\1f\8d\01\00\7f\8d\01\00\f3\8d\01\00\ef\af\01\00\f4\af\01\00\f4\af\01\00"
    "\fc\af\01\00\fc\af\01\00\ff\af\01\00\ff\af\01\00\23\b1\01\00\31\b1\01\00\33\b1\01\00\4f\b1\01\00"
    "\53\b1\01\00\54\b1\01\00\56\b1\01\00\63\b1\01\00\68\b1\01\00\6f\b1\01\00\fc\b2\01\00\ff\bb\01\00"
    "\6b\bc\01\00\6f\bc\01\00\7d\bc\01\00\7f\bc\01\00\89\bc\01\00\8f\bc\01\00\9a\bc\01\00\9b\bc\01\00"
    "\a0\bc\01\00\ff\cb\01\00\fd\cc\01\00\ff\cc\01\00\b4\ce\01\00\b9\ce\01\00\d1\ce\01\00\df\ce\01\00"
    "\f1\ce\01\00\ff\ce\01\00\2e\cf\01\00\2f\cf\01\00\47\cf\01\00\4f\cf\01\00\c4\cf\01\00\ff\cf\01\00"
    "\f6\d0\01\00\ff\d0\01\00\27\d1\01\00\28\d1\01\00\73\d1\01\00\7a\d1\01\00\eb\d1\01\00\ff\d1\01\00"
    "\46\d2\01\00\bf\d2\01\00\d4\d2\01\00\df\d2\01\00\f4\d2\01\00\ff\d2\01\00\57\d3\01\00\5f\d3\01\00"
    "\79\d3\01\00\ff\d3\01\00\55\d4\01\00\55\d4\01\00\9d\d4\01\00\9d\d4\01\00\a0\d4\01\00\a1\d4\01\00"
    "\a3\d4\01\00\a4\d4\01\00\a7\d4\01\00\a8\d4\01\00\ad\d4\01\00\ad\d4\01\00\ba\d4\01\00\ba\d4\01\00"
    "\bc\d4\01\00\bc\d4\01\00\c4\d4\01\00\c4\d4\01\00\06\d5\01\00\06\d5\01\00\0b\d5\01\00\0c\d5\01\00"
    "\15\d5\01\00\15\d5\01\00\1d\d5\01\00\1d\d5\01\00\3a\d5\01\00\3a\d5\01\00\3f\d5\01\00\3f\d5\01\00"
    "\45\d5\01\00\45\d5\01\00\47\d5\01\00\49\d5\01\00\51\d5\01\00\51\d5\01\00\a6\d6\01\00\a7\d6\01\00"
    "\cc\d7\01\00\cd\d7\01\00\8c\da\01\00\9a\da\01\00\a0\da\01\00\a0\da\01\00\b0\da\01\00\ff\de\01\00"
    "\1f\df\01\00\24\df\01\00\2b\df\01\00\ff\df\01\00\07\e0\01\00\07\e0\01\00\19\e0\01\00\1a\e0\01\00"
    "\22\e0\01\00\22\e0\01\00\25\e0\01\00\25\e0\01\00\2b\e0\01\00\2f\e0\01\00\6e\e0\01\00\8e\e0\01\00"
    "\90\e0\01\00\ff\e0\01\00\2d\e1\01\00\2f\e1\01\00\3e\e1\01\00\3f\e1\01\00\4a\e1\01\00\4d\e1\01\00"
    "\50\e1\01\00\8f\e2\01\00\af\e2\01\00\bf\e2\01\00\fa\e2\01\00\fe\e2\01\00\00\e3\01\00\cf\e4\01\00"
    "\fa\e4\01\00\cf\e5\01\00\fb\e5\01\00\fe\e5\01\00\00\e6\01\00\bf\e6\01\00\df\e6\01\00\df\e6\01\00"
    "\f6\e6\01\00\fd\e6\01\00\00\e7\01\00\df\e7\01\00\e7\e7\01\00\e7\e7\01\00\ec\e7\01\00\ec\e7\01\00"
    "\ef\e7\01\00\ef\e7\01\00\ff\e7\01\00\ff\e7\01\00\c5\e8\01\00\c6\e8\01\00\d7\e8\01\00\ff\e8\01\00"
    "\4c\e9\01\00\4f\e9\01\00\5a\e9\01\00\5d\e9\01\00\60\e9\01\00\70\ec\01\00\b5\ec\01\00\00\ed\01\00"
    "\3e\ed\01\00\ff\ed\01\00\04\ee\01\00\04\ee\01\00\20\ee\01\00\20\ee\01\00\23\ee\01\00\23\ee\01\00"
    "\25\ee\01\00\26\ee\01\00\28\ee\01\00\28\ee\01\00\33\ee\01\00\33\ee\01\00\38\ee\01\00\38\ee\01\00"
    "\3a\ee\01\00\3a\ee\01\00\3c\ee\01\00\41\ee\01\00\43\ee\01\00\46\ee\01\00\48\ee\01\00\48\ee\01\00"
    "\4a\ee\01\00\4a\ee\01\00\4c\ee\01\00\4c\ee\01\00\50\ee\01\00\50\ee\01\00\53\ee\01\00\53\ee\01\00"
    "\55\ee\01\00\56\ee\01\00\58\ee\01\00\58\ee\01\00\5a\ee\01\00\5a\ee\01\00\5c\ee\01\00\5c\ee\01\00"
    "\5e\ee\01\00\5e\ee\01\00\60\ee\01\00\60\ee\01\00\63\ee\01\00\63\ee\01\00\65\ee\01\00\66\ee\01\00"
    "\6b\ee\01\00\6b\ee\01\00\73\ee\01\00\73\ee\01\00\78\ee\01\00\78\ee\01\00\7d\ee\01\00\7d\ee\01\00"
    "\7f\ee\01\00\7f\ee\01\00\8a\ee\01\00\8a\ee\01\00\9c\ee\01\00\a0\ee\01\00\a4\ee\01\00\a4\ee\01\00"
    "\aa\ee\01\00\aa\ee\01\00\bc\ee\01\00\ef\ee\01\00\f2\ee\01\00\ff\ef\01\00\2c\f0\01\00\2f\f0\01\00"
    "\94\f0\01\00\9f\f0\01\00\af\f0\01\00\b0\f0\01\00\c0\f0\01\00\c0\f0\01\00\d0\f0\01\00\d0\f0\01\00"
    "\f6\f0\01\00\ff\f0\01\00\ae\f1\01\00\e5\f1\01\00\03\f2\01\00\0f\f2\01\00\3c\f2\01\00\3f\f2\01\00"
    "\49\f2\01\00\4f\f2\01\00\52\f2\01\00\5f\f2\01\00\66\f2\01\00\ff\f2\01\00\d9\f6\01\00\db\f6\01\00"
    "\ed\f6\01\00\ef\f6\01\00\fd\f6\01\00\ff\f6\01\00\da\f7\01\00\df\f7\01\00\ec\f7\01\00\ef\f7\01\00"
    "\f1\f7\01\00\ff\f7\01\00\0c\f8\01\00\0f\f8\01\00\48\f8\01\00\4f\f8\01\00\5a\f8\01\00\5f\f8\01\00"
    "\88\f8\01\00\8f\f8\01\00\ae\f8\01\00\af\f8\01\00\bc\f8\01\00\bf\f8\01\00\c2\f8\01\00\cf\f8\01\00"
    "\d9\f8\01\00\ff\f8\01\00\58\fa\01\00\5f\fa\01\00\6e\fa\01\00\6f\fa\01\00\7d\fa\01\00\7f\fa\01\00"
    "\8b\fa\01\00\8d\fa\01\00\c7\fa\01\00\c7\fa\01\00\c9\fa\01\00\cc\fa\01\00\dd\fa\01\00\de\fa\01\00"
    "\eb\fa\01\00\ee\fa\01\00\f9\fa\01\00\ff\fa\01\00\93\fb\01\00\93\fb\01\00\fb\fb\01\00\ff\ff\01\00"
    "\e0\a6\02\00\ff\a6\02\00\1e\b8\02\00\1f\b8\02\00\ae\ce\02\00\af\ce\02\00\e1\eb\02\00\ef\eb\02\00"
    "\5e\ee\02\00\ff\f7\02\00\1e\fa\02\00\ff\ff\02\00\4b\13\03\00\4f\13\03\00\7a\34\03\00\ff\00\0e\00"
    "\f0\01\0e\00\ff\ff\10\00")

  (data (i32.const 0x300) "\00\08\02\0a\0c\04\0e\06\03\0b\01\09\0f\07\0d\05")

  ;; The strings, NUL-separated, numbered by position. $S(n) prints one.
  (data (i32.const 0x400)
    "#3a3142\00"                                             ;; 0 the plum, never black
    "#f6efe3\00"                                             ;; 1 cream
    "#6f6872\00"                                             ;; 2 Warm Night's page ink
    "#b9a9b4\00"                                             ;; 3 Paper's page ink
    "#2f6fd8\00"                                             ;; 4 board blue
    "#e2493f\00"                                             ;; 5 red
    "#f2c33a\00"                                             ;; 6 yellow
    "page\00"                                                ;; 7
    "blue\00"                                                ;; 8
    "red\00"                                                 ;; 9
    "yellow\00"                                              ;; 10
    "night\00"                                               ;; 11
    "paper\00"                                               ;; 12
    "html[data-theme='\00"                                   ;; 13
    "']{\00"                                                 ;; 14
    "--ground:\00"                                           ;; 15
    "c4oc:theme\00"                                          ;; 16
    "c4oc:symbols\00"                                        ;; 17
    "c4oc:name\00"                                           ;; 18
    "c4oc:pid\00"                                            ;; 19
    "c4oc:clock\00"                                          ;; 20
    "none\00"                                                ;; 21
    "move30\00"                                              ;; 22
    "3+2\00"                                                 ;; 23
    "5+3\00"                                                 ;; 24
    "No clock\00"                                            ;; 25
    "30s per move\00"                                        ;; 26
    "3 min + 2s\00"                                          ;; 27
    "5 min + 3s\00"                                          ;; 28
    "/local\00"                                              ;; 29
    "/g/\00"                                                 ;; 30
    "/\00"                                                   ;; 31
    "/api/config\00"                                         ;; 32
    "/api/games\00"                                          ;; 33
    "\"turnstile\":\"\00"                                    ;; 34
    "\"code\":\"\00"                                         ;; 35
    "{\"pid\":\"\00"                                         ;; 36
    "\",\"name\":\"\00"                                      ;; 37
    "\",\"clock\":\"\00"                                     ;; 38
    "\",\"captcha\":\"\00"                                   ;; 39
    "\"}\00"                                                 ;; 40
    "/ws?code=\00"                                           ;; 41
    "&pid=\00"                                               ;; 42
    "?moves=\00"                                             ;; 43
    "Red\00"                                                 ;; 44
    "Yellow\00"                                              ;; 45
    "c4oc \c2\b7 Connect 4 with a friend\00"                 ;; 46
    "Practice \c2\b7 c4oc\00"                                ;; 47
    "Game \c2\b7 c4oc\00"                                    ;; 48
    " vs \00"                                                ;; 49
    " \c2\b7 c4oc\00"                                        ;; 50
    "<header id='hd'><a class='wordmark' href='/' data-a='2' aria-label='c4oc, home'><span aria-hidden='true'><span class='r'>c</span><span class='y'>4</span><span class='r'>o</span><span class='y'>c</span></span></a>\00" ;; 51
    "<div class='center'>\00"                                ;; 52
    "</div>\00"                                              ;; 53
    "<div class='tools'><button class='btn icon symbols' data-a='3' aria-pressed='\00" ;; 54
    "true\00"                                                ;; 55
    "false\00"                                               ;; 56
    "' aria-label='Shapes on pieces (colourblind mode)' title='Shapes on pieces'><svg viewBox='0 0 16 16' aria-hidden='true'><path d='M1.2 4.8l5.4 5.4M6.6 4.8l-5.4 5.4M11.8 4.2l3.6 6.2h-7.2Z'/></svg></button><button class='btn icon\00" ;; 57
    " switched\00"                                           ;; 58
    "' data-a='4' aria-label='Switch to \00"                 ;; 59
    "light\00"                                               ;; 60
    "dark\00"                                                ;; 61
    " mode'><svg class='sun' viewBox='0 0 16 16' aria-hidden='true'><path d='M8 3.5V1.5M8 14.5v-2M3.5 8h-2M14.5 8h-2M4.8 4.8 3.4 3.4M12.6 12.6l-1.4-1.4M4.8 11.2l-1.4 1.4M12.6 3.4l-1.4 1.4'/><circle cx='8' cy='8' r='2.6'/></svg><svg class='moon' viewBox='0 0 16 16' aria-hidden='true'><path d='M13.5 9.5A5.5 5.5 0 1 1 6.5 2.5a4.5 4.5 0 0 0 7 7Z'/></svg></button></div></header>\00" ;; 62
    "<div class='bar rise'>\00"                              ;; 63
    "<div class='player \00"                                 ;; 64
    " active\00"                                             ;; 65
    " away\00"                                               ;; 66
    " empty\00"                                              ;; 67
    "'><span class='chip \00"                                ;; 68
    "' aria-hidden='true'></span><span class='name\00"       ;; 69
    " rise\00"                                               ;; 70
    "' data-k='\00"                                          ;; 71
    "'>\00"                                                  ;; 72
    "Waiting&hellip;\00"                                     ;; 73
    "<span class='you'> (you)</span>\00"                     ;; 74
    "<span class='visually-hidden'> (disconnected)</span>\00" ;; 75
    "</span>\00"                                             ;; 76
    "<span class='clock\00"                                  ;; 77
    " low\00"                                                ;; 78
    "<span class='visually-hidden'>, to move</span>\00"      ;; 79
    "<div class='middle'><div class='score' aria-label='Score \00" ;; 80
    " to \00"                                                ;; 81
    "'><span class='point rise' data-k='\00"                 ;; 82
    "</span><span class='dash'>&ndash;</span><span class='point rise' data-k='\00" ;; 83
    "</span></div>\00"                                       ;; 84
    "<div class='watching rise' title='\00"                  ;; 85
    " watching'><svg viewBox='0 0 16 16' aria-hidden='true'><path d='M1.5 8S4 3.5 8 3.5 14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8Z'/><circle cx='8' cy='8' r='2'/></svg><span><span class='visually-hidden'>Watching: </span>\00" ;; 86
    "clickable\00"                                           ;; 87
    "1\00"                                                   ;; 88
    "0\00"                                                   ;; 89
    "<main id='hero' style='top:\00"                         ;; 90
    "px'><div class='hero rise'><h1>Connect 4, instantly.</h1><p class='lede'>Send a link, play a friend.</p>\00" ;; 91
    "<div class='name' data-leave='grow'><label for='name'>Your name</label><input id='name' class='field' data-a='10' maxlength='20' autocomplete='nickname' placeholder='e.g. Ada' value='\00" ;; 92
    "'><button type='button' class='btn accent icon-btn rise' data-a='11' aria-label='Save name' title='Save name'\00" ;; 93
    " disabled\00"                                           ;; 94
    "><svg viewBox='0 0 16 16' aria-hidden='true'><path d='M3 8.5l3.2 3.2L13 4.8'/></svg></button></div>\00" ;; 95
    "<div class='actions'><button class='btn primary play' data-a='12'\00" ;; 96
    ">\00"                                                   ;; 97
    "Setting up&hellip;\00"                                  ;; 98
    "Play a friend\00"                                       ;; 99
    "</button><button class='btn gear' type='button' data-a='13' aria-controls='settings' aria-label='Game settings' aria-expanded='\00" ;; 100
    "'><svg viewBox='0 0 16 16' aria-hidden='true'><circle cx='8' cy='8' r='2.2'/><path d='M13.14 6.72L14.93 7.01L14.93 8.99L13.14 9.28L12.54 10.73L13.6 12.2L12.2 13.6L10.73 12.54L9.28 13.14L8.99 14.93L7.01 14.93L6.72 13.14L5.27 12.54L3.8 13.6L2.4 12.2L3.46 10.73L2.86 9.28L1.07 8.99L1.07 7.01L2.86 6.72L3.46 5.27L2.4 3.8L3.8 2.4L5.27 3.46L6.72 2.86L7.01 1.07L8.99 1.07L9.28 2.86L10.73 3.46L12.2 2.4L13.6 3.8L12.54 5.27Z'/></svg></button></div><div class='captcha' id='cap' data-keep></div><p class='meta'>\00" ;; 101
    "<span class='bit rise'>Playing as <strong>\00"          ;; 102
    "</strong> &middot; <button type='button' class='link' data-a='14'>change</button> &middot;</span> \00" ;; 103
    "<span class='bit rise' data-k='\00"                     ;; 104
    "</span></p>\00"                                         ;; 105
    "<fieldset id='settings' class='settings card' data-leave='grow'><legend>Clock</legend>\00" ;; 106
    "<label class='option'><input type='radio' name='clock' data-a='\00" ;; 107
    "'\00"                                                   ;; 108
    " checked\00"                                            ;; 109
    "</label>\00"                                            ;; 110
    "</fieldset>\00"                                         ;; 111
    "<p class='error rise' role='alert'>\00"                 ;; 112
    "</p>\00"                                                ;; 113
    "<a class='practice' href='/local' data-a='19'>or practice on one device &rarr;</a></div></main>\00" ;; 114
    "The bot check didn't finish. Try again?\00"             ;; 115
    "Couldn't check you're not a bot. Try again?\00"         ;; 116
    "Couldn't reach the game server. Is it running?\00"      ;; 117
    "Escape\00"                                              ;; 118
    "ArrowLeft\00"                                           ;; 119
    "<div class='result card rise' role='dialog' aria-labelledby='rt' style='top:\00" ;; 120
    "px'><h2 id='rt'>\00"                                    ;; 121
    "<span class='chip \00"                                  ;; 122
    "' aria-hidden='true'></span>\00"                        ;; 123
    " wins!\00"                                              ;; 124
    "It's a draw\00"                                         ;; 125
    "</h2><button class='btn primary' data-a='27'>Play again</button></div>\00" ;; 126
    "ArrowRight\00"                                          ;; 127
    "ArrowDown\00"                                           ;; 128
    "Enter\00"                                               ;; 129
    "<div class='stack' style='top:\00"                      ;; 130
    "px'>\00"                                                ;; 131
    "<section class='card panel rise'><h2>This game doesn't exist</h2><p>It may have finished a while ago and been cleared away, or the link is mistyped.</p><a class='btn primary' href='/' data-a='2'>Start a new game</a></section>\00" ;; 132
    "<p class='pill rise' data-leave='fade'>Connecting&hellip;</p>\00"         ;; 133
    "<p class='pill rise' role='status' data-leave='fade'>Connection lost. Reconnecting&hellip;</p>\00" ;; 134
    "<section class='card panel rise'><h2>Send this link to a friend</h2><div class='row'><input class='field link' readonly data-a='20' aria-label='Game link' value='\00" ;; 135
    "'><button class='btn primary' data-a='21'><span class='swap'><span class='ghost' aria-hidden='true'>Copied!</span><span class='rise' data-k='\00" ;; 136
    "Copied!\00"                                             ;; 137
    "Copy\00"                                                ;; 138
    "</span></span></button>\00"                             ;; 139
    "<button class='btn' data-a='22'>Share</button>\00"      ;; 140
    "</div><p class='sub'>The game starts as soon as they open it &middot; \00" ;; 141
    "</p></section>\00"                                      ;; 142
    "<section class='card panel rise'><h2>\00"               ;; 143
    " wants to play Connect 4</h2><div class='row'><input class='field' data-a='23' maxlength='20' autocomplete='nickname' placeholder='Your name' aria-label='Your name' value='\00" ;; 144
    "'><button class='btn primary' data-a='24'\00"           ;; 145
    ">Join game</button></div><p class='sub'>\00"            ;; 146
    " &middot; you'll play yellow</p></section>\00"          ;; 147
    "<p class='pill rise' data-leave='fade'>You're watching</p>\00"            ;; 148
    "<p class='pill toast rise' role='status' data-leave='fade'>\00"           ;; 149
    "<section class='card panel slim rise' role='status' data-leave='fade'>\00" ;; 150
    "<p>\00"                                                 ;; 151
    " disconnected. Waiting for them&hellip; \00"            ;; 152
    "s</p>\00"                                               ;; 153
    " hasn't come back.</p><button class='btn primary rise' data-a='25'>Claim the win</button>\00" ;; 154
    " disconnected. The game is paused.</p>\00"              ;; 155
    "</section>\00"                                          ;; 156
    "<section class='card panel result rise'><h2>\00"        ;; 157
    "</h2>\00"                                               ;; 158
    "<p class='sub'>\00"                                     ;; 159
    "You ran out of time.\00"                                ;; 160
    " ran out of time.\00"                                   ;; 161
    " left the game.\00"                                     ;; 162
    "<p class='sub rise' role='status'>Waiting for \00"      ;; 163
    " to accept&hellip;</p>\00"                              ;; 164
    "<button class='btn primary rise' data-a='26'>\00"       ;; 165
    " wants a rematch &mdash; play again\00"                 ;; 166
    "Rematch\00"                                             ;; 167
    "</button>\00"                                           ;; 168
    "<p class='pill rise' role='alert' data-leave='fade'>\00"                  ;; 169
    "You win!\00"                                            ;; 170
    " wins\00"                                               ;; 171
    "Coin flip: \00"                                         ;; 172
    "you go\00"                                              ;; 173
    " goes\00"                                               ;; 174
    " first\00"                                              ;; 175
    "Game \00"                                               ;; 176
    " \c2\b7 \00"                                            ;; 177
    "You go\00"                                              ;; 178
    " played column \00"                                     ;; 179
    " dropped in column \00"                                 ;; 180
    "It's a draw.\00"                                        ;; 181
    "New game. \00"                                          ;; 182
    " goes first.\00"                                        ;; 183
    "s per move\00"                                          ;; 184
    " min + \00"                                             ;; 185
    "s\00"                                                   ;; 186
    "Play Connect 4 with me\00"                              ;; 187
    " \00"                                                   ;; 188
    "abcdefghjkmnpqrstuvwxyz23456789\00"                     ;; 189
    "c4oc: kernel booted, wasm in charge\00"                 ;; 190
    "\00")                                                   ;; end of the table

  ;; ---- output: everything printed goes to $o and on ----
  (func $ch (param $c i32)
    (i32.store8 (global.get $o) (local.get $c))
    (global.set $o (i32.add (global.get $o) (i32.const 1))))
  (func $bytes (param $p i32) (param $n i32)
    (if (i32.le_s (local.get $n) (i32.const 0)) (then (return)))
    (memory.copy (global.get $o) (local.get $p) (local.get $n))
    (global.set $o (i32.add (global.get $o) (local.get $n))))
  (func $sp (param $i i32) (result i32)
    (i32.load (i32.add (i32.const 0x7000) (i32.shl (local.get $i) (i32.const 3)))))
  (func $sl (param $i i32) (result i32)
    (i32.load offset=4 (i32.add (i32.const 0x7000) (i32.shl (local.get $i) (i32.const 3)))))
  (func $S (param $i i32) (call $bytes (call $sp (local.get $i)) (call $sl (local.get $i))))
  ;; decimal, by recursion, because why not
  (func $num (param $n i32)
    (if (i32.lt_s (local.get $n) (i32.const 0))
      (then (call $ch (i32.const 45)) (local.set $n (i32.sub (i32.const 0) (local.get $n)))))
    (if (i32.ge_u (local.get $n) (i32.const 10))
      (then (call $num (i32.div_u (local.get $n) (i32.const 10)))))
    (call $ch (i32.add (i32.const 48) (i32.rem_u (local.get $n) (i32.const 10)))))
  (func $hexd (param $d i32) (result i32)
    (select (i32.add (i32.const 48) (local.get $d)) (i32.add (i32.const 87) (local.get $d))
      (i32.lt_u (local.get $d) (i32.const 10))))
  (func $hex2 (param $b i32)
    (call $ch (call $hexd (i32.shr_u (local.get $b) (i32.const 4))))
    (call $ch (call $hexd (i32.and (local.get $b) (i32.const 15)))))
  ;; user text into HTML: & < > " ' as numeric references
  (func $esc (param $p i32) (param $n i32)
    (local $e i32) (local $c i32)
    (local.set $e (i32.add (local.get $p) (local.get $n)))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $p) (local.get $e)))
      (local.set $c (i32.load8_u (local.get $p)))
      (if (i32.or (i32.or (i32.eq (local.get $c) (i32.const 38)) (i32.eq (local.get $c) (i32.const 60)))
                  (i32.or (i32.or (i32.eq (local.get $c) (i32.const 62)) (i32.eq (local.get $c) (i32.const 34)))
                          (i32.eq (local.get $c) (i32.const 39))))
        (then (call $ch (i32.const 38)) (call $ch (i32.const 35)) (call $num (local.get $c)) (call $ch (i32.const 59)))
        (else (call $ch (local.get $c))))
      (local.set $p (i32.add (local.get $p) (i32.const 1)))
      (br $l))))
  ;; user text into JSON: escape " and backslash (cleaned names hold no controls)
  (func $jesc (param $p i32) (param $n i32)
    (local $e i32) (local $c i32)
    (local.set $e (i32.add (local.get $p) (local.get $n)))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $p) (local.get $e)))
      (local.set $c (i32.load8_u (local.get $p)))
      (if (i32.or (i32.eq (local.get $c) (i32.const 34)) (i32.eq (local.get $c) (i32.const 92)))
        (then (call $ch (i32.const 92))))
      (call $ch (local.get $c))
      (local.set $p (i32.add (local.get $p) (i32.const 1)))
      (br $l))))
  (func $fnv (param $p i32) (param $n i32) (result i32)
    (local $h i32) (local $e i32)
    (local.set $h (i32.const 0x811c9dc5))
    (local.set $e (i32.add (local.get $p) (local.get $n)))
    (block $done (loop $l
      (br_if $done (i32.ge_u (local.get $p) (local.get $e)))
      (local.set $h (i32.mul (i32.xor (local.get $h) (i32.load8_u (local.get $p))) (i32.const 0x01000193)))
      (local.set $p (i32.add (local.get $p) (i32.const 1)))
      (br $l)))
    (local.get $h))

  ;; wasm has f32.min but no i32.min: the instruction set's little joke
  (func $imin (param $a i32) (param $b i32) (result i32)
    (select (local.get $a) (local.get $b) (i32.lt_s (local.get $a) (local.get $b))))
  (func $imax (param $a i32) (param $b i32) (result i32)
    (select (local.get $a) (local.get $b) (i32.gt_s (local.get $a) (local.get $b))))

  ;; ---- bytes ----
  (func $eq (param $a i32) (param $an i32) (param $b i32) (param $bn i32) (result i32)
    (local $i i32)
    (if (i32.ne (local.get $an) (local.get $bn)) (then (return (i32.const 0))))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $i) (local.get $an)))
      (if (i32.ne (i32.load8_u (i32.add (local.get $a) (local.get $i))) (i32.load8_u (i32.add (local.get $b) (local.get $i))))
        (then (return (i32.const 0))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (i32.const 1))
  (func $eqS (param $p i32) (param $n i32) (param $i i32) (result i32)
    (call $eq (local.get $p) (local.get $n) (call $sp (local.get $i)) (call $sl (local.get $i))))
  ;; the offset just past string $i inside p[0..n), or -1
  (func $find (param $p i32) (param $n i32) (param $i i32) (result i32)
    (local $k i32) (local $nl i32)
    (local.set $nl (call $sl (local.get $i)))
    (block $done (loop $l
      (br_if $done (i32.gt_s (i32.add (local.get $k) (local.get $nl)) (local.get $n)))
      (if (call $eq (i32.add (local.get $p) (local.get $k)) (local.get $nl) (call $sp (local.get $i)) (local.get $nl))
        (then (return (i32.add (local.get $k) (local.get $nl)))))
      (local.set $k (i32.add (local.get $k) (i32.const 1)))
      (br $l)))
    (i32.const -1))
  (func $lsGet (param $k i32) (param $out i32) (param $max i32) (result i32)
    (call $lsget (call $sp (local.get $k)) (call $sl (local.get $k)) (local.get $out) (local.get $max)))
  (func $lsSet (param $k i32) (param $p i32) (param $n i32)
    (call $lsset (call $sp (local.get $k)) (call $sl (local.get $k)) (local.get $p) (local.get $n)))
  ;; announce whatever was printed from 0xd400 to $o, through the live region
  (func $say
    (call $put (i32.const 1) (i32.const 0xd400) (i32.sub (global.get $o) (i32.const 0xd400))))

  ;; ---- the inks: eight-step ramps from plum through the ink toward cream ----
  (func $hexv (param $c i32) (result i32)
    (select (i32.sub (local.get $c) (i32.const 48)) (i32.sub (i32.or (local.get $c) (i32.const 32)) (i32.const 87))
      (i32.lt_u (local.get $c) (i32.const 58))))
  (func $chan (param $s i32) (param $j i32) (result f64)
    (local $p i32)
    (local.set $p (i32.add (i32.add (call $sp (local.get $s)) (i32.const 1)) (i32.shl (local.get $j) (i32.const 1))))
    (f64.div
      (f64.convert_i32_u (i32.or (i32.shl (call $hexv (i32.load8_u (local.get $p))) (i32.const 4))
                                 (call $hexv (i32.load8_u offset=1 (local.get $p)))))
      (f64.const 255)))
  (func $rampc (param $ink i32) (param $i i32) (param $j i32) (result f64)
    (local $t f64) (local $d f64) (local $c f64) (local $l f64)
    (local.set $t (f64.div (f64.convert_i32_s (local.get $i)) (f64.const 7)))
    (local.set $d (call $chan (i32.const 0) (local.get $j)))
    (local.set $c (call $chan (local.get $ink) (local.get $j)))
    (local.set $l (call $chan (i32.const 1) (local.get $j)))
    (if (result f64) (f64.lt (local.get $t) (f64.const 0.6))
      (then (f64.add (local.get $d) (f64.mul (f64.sub (local.get $c) (local.get $d)) (f64.div (local.get $t) (f64.const 0.6)))))
      (else (f64.add (local.get $c)
        (f64.mul (f64.mul (f64.sub (local.get $l) (local.get $c)) (f64.div (f64.sub (local.get $t) (f64.const 0.6)) (f64.const 0.4)))
                 (f64.const 0.7))))))
  (func $b255 (param $v f64) (result i32)
    (i32.trunc_sat_f64_s (f64.floor (f64.add (f64.mul (local.get $v) (f64.const 255)) (f64.const 0.5)))))
  ;; ink k (0 page, 1 blue, 2 red, 3 yellow) in theme t, as a string index
  (func $inkOf (param $k i32) (param $t i32) (result i32)
    (select (i32.add (i32.const 2) (local.get $t)) (i32.add (i32.const 3) (local.get $k)) (i32.eqz (local.get $k))))
  ;; the page's ground: its ramp read at the page's light
  (func $ground (param $t i32) (param $j i32) (result f64)
    (local $lv f64) (local $lo i32) (local $hi i32) (local $a f64)
    (local.set $lv (f64.mul (select (f64.const 0.96) (f64.const 0.22) (local.get $t)) (f64.const 7)))
    (local.set $lo (i32.trunc_sat_f64_s (f64.min (f64.const 7) (f64.floor (local.get $lv)))))
    (local.set $hi (select (i32.const 7) (i32.add (local.get $lo) (i32.const 1)) (i32.ge_s (local.get $lo) (i32.const 7))))
    (local.set $a (call $rampc (i32.add (i32.const 2) (local.get $t)) (local.get $lo) (local.get $j)))
    (f64.add (local.get $a)
      (f64.mul (f64.sub (call $rampc (i32.add (i32.const 2) (local.get $t)) (local.get $hi) (local.get $j)) (local.get $a))
               (f64.sub (local.get $lv) (f64.convert_i32_s (local.get $lo))))))
  (func $groundHex (param $t i32)
    (call $ch (i32.const 35))
    (call $hex2 (call $b255 (call $ground (local.get $t) (i32.const 0))))
    (call $hex2 (call $b255 (call $ground (local.get $t) (i32.const 1))))
    (call $hex2 (call $b255 (call $ground (local.get $t) (i32.const 2)))))
  ;; every step of every ramp, both themes, as CSS custom properties
  (func $inks
    (local $t i32) (local $k i32) (local $i i32) (local $j i32)
    (global.set $o (i32.const 0x10000))
    (block $tt (loop $tl
      (br_if $tt (i32.ge_s (local.get $t) (i32.const 2)))
      (call $S (i32.const 13)) (call $S (i32.add (i32.const 11) (local.get $t))) (call $S (i32.const 14))
      (local.set $k (i32.const 0))
      (block $kk (loop $kl
        (br_if $kk (i32.ge_s (local.get $k) (i32.const 4)))
        (local.set $i (i32.const 0))
        (block $ii (loop $il
          (br_if $ii (i32.ge_s (local.get $i) (i32.const 8)))
          (call $ch (i32.const 45)) (call $ch (i32.const 45))
          (call $S (i32.add (i32.const 7) (local.get $k)))
          (call $ch (i32.const 45)) (call $ch (i32.add (i32.const 48) (local.get $i)))
          (call $ch (i32.const 58)) (call $ch (i32.const 35))
          (local.set $j (i32.const 0))
          (block $jj (loop $jl
            (br_if $jj (i32.ge_s (local.get $j) (i32.const 3)))
            (call $hex2 (call $b255 (call $rampc (call $inkOf (local.get $k) (local.get $t)) (local.get $i) (local.get $j))))
            (local.set $j (i32.add (local.get $j) (i32.const 1)))
            (br $jl)))
          (call $ch (i32.const 59))
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br $il)))
        (local.set $k (i32.add (local.get $k) (i32.const 1)))
        (br $kl)))
      (call $S (i32.const 15)) (call $groundHex (local.get $t)) (call $ch (i32.const 59))
      (call $ch (i32.const 125))
      (local.set $t (i32.add (local.get $t) (i32.const 1)))
      (br $tl)))
    (call $put (i32.const 5) (i32.const 0x10000) (i32.sub (global.get $o) (i32.const 0x10000))))
  (func $applyTheme
    (local $k i32) (local $i i32) (local $j i32) (local $p i32) (local $t i32)
    (global.set $theme (select (global.get $chosen) (global.get $syslight) (i32.ge_s (global.get $chosen) (i32.const 0))))
    (local.set $t (global.get $theme))
    (global.set $pl (select (f32.const 0.96) (f32.const 0.22) (local.get $t)))
    (global.set $pf (f32.const 0))
    (global.set $shd (select (f32.const 0.8) (f32.const 0.7) (local.get $t)))
    (global.set $edge (select (f32.const 0.8) (f32.const 0.85) (local.get $t)))
    (global.set $wsign (select (f32.const -0.5) (f32.const 1) (local.get $t)))
    (block $kk (loop $kl
      (br_if $kk (i32.ge_s (local.get $k) (i32.const 4)))
      (local.set $i (i32.const 0))
      (block $ii (loop $il
        (br_if $ii (i32.ge_s (local.get $i) (i32.const 8)))
        (local.set $p (i32.add (i32.const 0x7800) (i32.shl (i32.add (i32.shl (local.get $k) (i32.const 3)) (local.get $i)) (i32.const 2))))
        (local.set $j (i32.const 0))
        (block $jj (loop $jl
          (br_if $jj (i32.ge_s (local.get $j) (i32.const 3)))
          (i32.store8 (i32.add (local.get $p) (local.get $j))
            (call $b255 (call $rampc (call $inkOf (local.get $k) (local.get $t)) (local.get $i) (local.get $j))))
          (local.set $j (i32.add (local.get $j) (i32.const 1)))
          (br $jl)))
        (i32.store8 offset=3 (local.get $p) (i32.const 255))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $il)))
      (local.set $k (i32.add (local.get $k) (i32.const 1)))
      (br $kl)))
    (call $put (i32.const 3) (call $sp (i32.add (i32.const 11) (local.get $t))) (call $sl (i32.add (i32.const 11) (local.get $t))))
    (global.set $o (i32.const 0xe000))
    (call $groundHex (local.get $t))
    (call $put (i32.const 6) (i32.const 0xe000) (i32.const 7))
    (global.set $full (i32.const 1))
    (global.set $uiHash (i32.const 0)))
  (func $putSymbols
    (call $put (i32.const 4) (call $sp (i32.const 88)) (global.get $symbols)))

  ;; ---- the rules: 7 x 6, row 0 at the top, cell = row * 7 + col ----
  (func $landing (param $b i32) (param $col i32) (result i32)
    (local $r i32)
    (if (i32.gt_u (local.get $col) (i32.const 6)) (then (return (i32.const -1))))
    (local.set $r (i32.const 5))
    (block $done (loop $l
      (br_if $done (i32.lt_s (local.get $r) (i32.const 0)))
      (if (i32.eqz (i32.load8_u (i32.add (local.get $b) (i32.add (i32.mul (local.get $r) (i32.const 7)) (local.get $col)))))
        (then (return (local.get $r))))
      (local.set $r (i32.sub (local.get $r) (i32.const 1)))
      (br $l)))
    (i32.const -1))
  ;; the run of player $p's cells from (r, c), not counting it, stepping (dr, dc)
  (func $run (param $b i32) (param $r i32) (param $c i32) (param $dr i32) (param $dc i32) (param $p i32) (result i64)
    (local $m i64)
    (block $done (loop $l
      (local.set $r (i32.add (local.get $r) (local.get $dr)))
      (local.set $c (i32.add (local.get $c) (local.get $dc)))
      (br_if $done (i32.or (i32.gt_u (local.get $r) (i32.const 5)) (i32.gt_u (local.get $c) (i32.const 6))))
      (br_if $done (i32.ne (i32.load8_u (i32.add (local.get $b) (i32.add (i32.mul (local.get $r) (i32.const 7)) (local.get $c)))) (local.get $p)))
      (local.set $m (i64.or (local.get $m) (i64.shl (i64.const 1) (i64.extend_i32_u (i32.add (i32.mul (local.get $r) (i32.const 7)) (local.get $c))))))
      (br $l)))
    (local.get $m))
  ;; every line of four or more through (r, c), as a bitmask; 0 when it wins nothing
  (func $winmask (param $b i32) (param $r i32) (param $c i32) (result i64)
    (local $p i32) (local $won i64) (local $m i64) (local $d i32) (local $dr i32) (local $dc i32)
    (local.set $p (i32.load8_u (i32.add (local.get $b) (i32.add (i32.mul (local.get $r) (i32.const 7)) (local.get $c)))))
    (if (i32.eqz (local.get $p)) (then (return (i64.const 0))))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $d) (i32.const 4)))
      ;; across (0,1), down (1,0), down-right (1,1), down-left (1,-1)
      (local.set $dr (i32.ne (local.get $d) (i32.const 0)))
      (local.set $dc (select (i32.const -1) (i32.ne (local.get $d) (i32.const 1)) (i32.eq (local.get $d) (i32.const 3))))
      (local.set $m (i64.or (i64.or
        (i64.shl (i64.const 1) (i64.extend_i32_u (i32.add (i32.mul (local.get $r) (i32.const 7)) (local.get $c))))
        (call $run (local.get $b) (local.get $r) (local.get $c) (local.get $dr) (local.get $dc) (local.get $p)))
        (call $run (local.get $b) (local.get $r) (local.get $c) (i32.sub (i32.const 0) (local.get $dr)) (i32.sub (i32.const 0) (local.get $dc)) (local.get $p))))
      (if (i64.ge_u (i64.popcnt (local.get $m)) (i64.const 4))
        (then (local.set $won (i64.or (local.get $won) (local.get $m)))))
      (local.set $d (i32.add (local.get $d) (i32.const 1)))
      (br $l)))
    (local.get $won))
  (func $count (param $b i32) (result i32)
    (local $i i32) (local $n i32)
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $i) (i32.const 42)))
      (if (i32.load8_u (i32.add (local.get $b) (local.get $i)))
        (then (local.set $n (i32.add (local.get $n) (i32.const 1)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (local.get $n))
  (func $isFull (param $b i32) (result i32)
    (i32.eq (call $count (local.get $b)) (i32.const 42)))

  ;; ---- names: no control or format characters, single spaces, trimmed,
  ;; at most 20 code points. Writes to $dst, answers the length in bytes.
  ;; \p{C}, all of it, unassigned included: a binary search over the 741
  ;; ranges at 0x20000 (Unicode 17.0, generated from Node's own regex).
  (func $isCtl (param $c i32) (result i32)
    (local $lo i32) (local $hi i32) (local $mid i32) (local $p i32)
    (local.set $hi (i32.const 741))
    (block $no (loop $bs
      (br_if $no (i32.ge_u (local.get $lo) (local.get $hi)))
      (local.set $mid (i32.shr_u (i32.add (local.get $lo) (local.get $hi)) (i32.const 1)))
      (local.set $p (i32.add (i32.const 0x20000) (i32.shl (local.get $mid) (i32.const 3))))
      (if (i32.lt_u (local.get $c) (i32.load (local.get $p)))
        (then (local.set $hi (local.get $mid)) (br $bs)))
      (if (i32.le_u (local.get $c) (i32.load offset=4 (local.get $p)))
        (then (return (i32.const 1))))
      (local.set $lo (i32.add (local.get $mid) (i32.const 1)))
      (br $bs)))
    (i32.const 0))
  (func $isSpace (param $c i32) (result i32)
    (i32.or (i32.or (i32.or (i32.eq (local.get $c) (i32.const 0x20)) (i32.eq (local.get $c) (i32.const 0xa0)))
                    (i32.or (i32.eq (local.get $c) (i32.const 0x1680))
                            (i32.and (i32.ge_u (local.get $c) (i32.const 0x2000)) (i32.le_u (local.get $c) (i32.const 0x200a)))))
            (i32.or (i32.or (i32.eq (local.get $c) (i32.const 0x2028)) (i32.eq (local.get $c) (i32.const 0x2029)))
                    (i32.or (i32.or (i32.eq (local.get $c) (i32.const 0x202f)) (i32.eq (local.get $c) (i32.const 0x205f)))
                            (i32.eq (local.get $c) (i32.const 0x3000))))))
  (func $clean (param $src i32) (param $n i32) (param $dst i32) (result i32)
    (local $i i32) (local $b i32) (local $cp i32) (local $l i32) (local $out i32) (local $cnt i32) (local $gap i32)
    (if (i32.le_s (local.get $n) (i32.const 0)) (then (return (i32.const 0))))
    (block $done (loop $next
      (br_if $done (i32.ge_s (local.get $i) (local.get $n)))
      (local.set $b (i32.load8_u (i32.add (local.get $src) (local.get $i))))
      (if (i32.lt_u (local.get $b) (i32.const 0x80))
        (then (local.set $cp (local.get $b)) (local.set $l (i32.const 1)))
        (else (if (i32.lt_u (local.get $b) (i32.const 0xe0))
          (then (local.set $l (i32.const 2)) (local.set $cp (i32.and (local.get $b) (i32.const 0x1f))))
          (else (if (i32.lt_u (local.get $b) (i32.const 0xf0))
            (then (local.set $l (i32.const 3)) (local.set $cp (i32.and (local.get $b) (i32.const 0x0f))))
            (else (local.set $l (i32.const 4)) (local.set $cp (i32.and (local.get $b) (i32.const 0x07)))))))))
      (br_if $done (i32.gt_s (i32.add (local.get $i) (local.get $l)) (local.get $n)))
      (if (i32.ge_u (local.get $l) (i32.const 2)) (then
        (local.set $cp (i32.or (i32.shl (local.get $cp) (i32.const 6)) (i32.and (i32.load8_u offset=1 (i32.add (local.get $src) (local.get $i))) (i32.const 0x3f))))))
      (if (i32.ge_u (local.get $l) (i32.const 3)) (then
        (local.set $cp (i32.or (i32.shl (local.get $cp) (i32.const 6)) (i32.and (i32.load8_u offset=2 (i32.add (local.get $src) (local.get $i))) (i32.const 0x3f))))))
      (if (i32.eq (local.get $l) (i32.const 4)) (then
        (local.set $cp (i32.or (i32.shl (local.get $cp) (i32.const 6)) (i32.and (i32.load8_u offset=3 (i32.add (local.get $src) (local.get $i))) (i32.const 0x3f))))))
      (if (i32.eqz (call $isCtl (local.get $cp))) (then
        (if (call $isSpace (local.get $cp))
          (then (local.set $gap (i32.ne (local.get $cnt) (i32.const 0))))
          (else
            (if (local.get $gap) (then
              ;; a space only where a letter can follow it within the 20
              (br_if $done (i32.ge_s (local.get $cnt) (i32.const 19)))
              (i32.store8 (i32.add (local.get $dst) (local.get $out)) (i32.const 32))
              (local.set $out (i32.add (local.get $out) (i32.const 1)))
              (local.set $cnt (i32.add (local.get $cnt) (i32.const 1)))
              (local.set $gap (i32.const 0))))
            (br_if $done (i32.ge_s (local.get $cnt) (i32.const 20)))
            (memory.copy (i32.add (local.get $dst) (local.get $out)) (i32.add (local.get $src) (local.get $i)) (local.get $l))
            (local.set $out (i32.add (local.get $out) (local.get $l)))
            (local.set $cnt (i32.add (local.get $cnt) (i32.const 1)))))))
      (local.set $i (i32.add (local.get $i) (local.get $l)))
      (br $next)))
    (local.get $out))
  ;; keep a name on this device, cleaned
  (func $saveName (param $p i32) (param $n i32)
    (local $l i32)
    (local.set $l (call $clean (local.get $p) (local.get $n) (i32.const 0x7c00)))
    (if (local.get $l) (then
      (memory.copy (i32.const 0x7b80) (i32.const 0x7c00) (local.get $l))
      (global.set $snameLen (local.get $l))
      (call $lsSet (i32.const 18) (i32.const 0x7c00) (local.get $l)))))

  ;; ---- maths, without Math: sin and exp by hand ----
  ;; sin: fold onto [-pi/2, pi/2], then Taylor to x^11
  (func $sin (param $x f64) (result f64)
    (local $x2 f64)
    (local.set $x (f64.sub (local.get $x)
      (f64.mul (f64.const 6.283185307179586) (f64.nearest (f64.div (local.get $x) (f64.const 6.283185307179586))))))
    (if (f64.gt (local.get $x) (f64.const 1.5707963267948966))
      (then (local.set $x (f64.sub (f64.const 3.141592653589793) (local.get $x)))))
    (if (f64.lt (local.get $x) (f64.const -1.5707963267948966))
      (then (local.set $x (f64.sub (f64.const -3.141592653589793) (local.get $x)))))
    (local.set $x2 (f64.mul (local.get $x) (local.get $x)))
    (f64.mul (local.get $x)
      (f64.add (f64.const 1) (f64.mul (local.get $x2)
      (f64.add (f64.const -0.16666666666666666) (f64.mul (local.get $x2)
      (f64.add (f64.const 0.008333333333333333) (f64.mul (local.get $x2)
      (f64.add (f64.const -0.0001984126984126984) (f64.mul (local.get $x2)
      (f64.add (f64.const 2.7557319223985893e-06) (f64.mul (local.get $x2) (f64.const -2.505210838544172e-08)))))))))))))
  ;; exp: x = k ln2 + r, 2^k forged straight into the exponent bits
  (func $exp (param $x f64) (result f64)
    (local $k f64) (local $r f64)
    (if (f64.lt (local.get $x) (f64.const -700)) (then (return (f64.const 0))))
    (if (f64.gt (local.get $x) (f64.const 700)) (then (local.set $x (f64.const 700))))
    (local.set $k (f64.nearest (f64.mul (local.get $x) (f64.const 1.4426950408889634))))
    (local.set $r (f64.sub (local.get $x) (f64.mul (local.get $k) (f64.const 0.6931471805599453))))
    (f64.mul
      (f64.reinterpret_i64 (i64.shl (i64.add (i64.trunc_sat_f64_s (local.get $k)) (i64.const 1023)) (i64.const 52)))
      (f64.add (f64.const 1) (f64.mul (local.get $r)
      (f64.add (f64.const 1) (f64.mul (local.get $r)
      (f64.add (f64.const 0.5) (f64.mul (local.get $r)
      (f64.add (f64.const 0.16666666666666666) (f64.mul (local.get $r)
      (f64.add (f64.const 0.041666666666666664) (f64.mul (local.get $r)
      (f64.add (f64.const 0.008333333333333333) (f64.mul (local.get $r)
      (f64.add (f64.const 0.001388888888888889) (f64.mul (local.get $r) (f64.const 0.0001984126984126984)))))))))))))))))
  (func $len (param $x f32) (param $y f32) (result f32)
    (f32.sqrt (f32.add (f32.mul (local.get $x) (local.get $x)) (f32.mul (local.get $y) (local.get $y)))))
  (func $mix (param $a f32) (param $b f32) (param $t f32) (result f32)
    (f32.add (local.get $a) (f32.mul (f32.sub (local.get $b) (local.get $a)) (local.get $t))))
  (func $smooth (param $e0 f32) (param $e1 f32) (param $x f32) (result f32)
    (local $t f32)
    (local.set $t (f32.min (f32.const 1) (f32.max (f32.const 0)
      (f32.div (f32.sub (local.get $x) (local.get $e0)) (f32.sub (local.get $e1) (local.get $e0))))))
    (f32.mul (f32.mul (local.get $t) (local.get $t)) (f32.sub (f32.const 3) (f32.mul (f32.const 2) (local.get $t)))))

  ;; ---- the rasterizer: board.gl.ts's fragment shader, one pixel at a time ----
  ;; (LIGHT is the direction toward the light: up and to the left.)
  (func $boardAt (param $x f32) (param $y f32) (result i32)
    (local $lx f32) (local $ly f32)
    (local.set $lx (f32.sub (local.get $x) (global.get $rOx)))
    (local.set $ly (f32.sub (local.get $y) (global.get $rOy)))
    (if (i32.or (i32.or (f32.lt (local.get $lx) (f32.const 0)) (f32.lt (local.get $ly) (f32.const 0)))
                (i32.or (f32.ge (local.get $lx) (global.get $c7)) (f32.ge (local.get $ly) (global.get $c6))))
      (then (return (i32.const 0))))
    (f32.gt
      (call $len
        (f32.sub (f32.sub (local.get $lx) (f32.mul (f32.floor (f32.div (local.get $lx) (global.get $rC))) (global.get $rC))) (global.get $hc))
        (f32.sub (f32.sub (local.get $ly) (f32.mul (f32.floor (f32.div (local.get $ly) (global.get $rC))) (global.get $rC))) (global.get $hc)))
      (global.get $R)))
  (func $pageLight (param $y f32) (result f32)
    (f32.add (global.get $pl) (f32.mul (global.get $pf) (f32.div (local.get $y) (f32.convert_i32_s (global.get $H))))))
  ;; a ridged checker: a raised rim, a soft fold, a recessed face
  (func $ridge (param $dx f32) (param $dy f32) (result f32)
    (local $e f32) (local $lit f32) (local $f f32) (local $fall f32) (local $ri f32) (local $v f32) (local $af f32)
    (local.set $e (call $len (local.get $dx) (local.get $dy)))
    (local.set $lit (f32.add (f32.mul (local.get $dx) (f32.const -0.55)) (f32.mul (local.get $dy) (f32.const -0.83))))
    (local.set $f (select (f32.div (local.get $lit) (local.get $e)) (f32.const 0) (f32.gt (local.get $e) (f32.const 0))))
    (local.set $af (f32.abs (local.get $f)))
    (local.set $fall (f32.add (f32.const 0.92) (f32.mul (f32.const 0.14) (f32.div (local.get $lit) (global.get $RP)))))
    (local.set $ri (f32.mul (global.get $RP) (f32.const 0.58)))
    (local.set $v (f32.mul (select (f32.const 0.64) (f32.const 0.56) (f32.gt (local.get $e) (local.get $ri))) (local.get $fall)))
    (local.set $v (call $mix (local.get $v) (select (f32.const 0.5) (f32.const 0.74) (f32.gt (local.get $f) (f32.const 0)))
      (f32.mul (f32.mul (f32.mul (global.get $edge)
        (f32.sub (f32.const 1) (call $smooth (f32.const 0) (f32.div (f32.mul (f32.const 1.4) (global.get $rC)) (f32.const 14))
                                           (f32.abs (f32.sub (local.get $e) (local.get $ri))))))
        (local.get $af)) (f32.const 0.8))))
    (call $mix (local.get $v) (select (f32.const 0.76) (f32.const 0.42) (f32.gt (local.get $f) (f32.const 0)))
      (f32.mul (f32.mul (global.get $edge) (call $smooth (f32.sub (global.get $RP) (global.get $E)) (global.get $RP) (local.get $e)))
               (f32.add (f32.const 0.4) (f32.mul (f32.const 0.6) (local.get $af))))))
  ;; the colourblind shapes: a cross on red, a triangle (point up) on yellow
  (func $sym (param $qx f32) (param $qy f32) (param $p i32) (result i32)
    (local $ax f32) (local $ay f32)
    (if (result i32) (i32.eq (local.get $p) (i32.const 1))
      (then
        (local.set $ax (f32.abs (local.get $qx)))
        (local.set $ay (f32.abs (local.get $qy)))
        (i32.and (f32.lt (f32.max (local.get $ax) (local.get $ay)) (f32.const 0.62))
                 (f32.lt (f32.abs (f32.sub (local.get $ax) (local.get $ay))) (f32.const 0.3))))
      (else
        (i32.and (i32.and (f32.lt (local.get $qy) (f32.const 0.5)) (f32.gt (local.get $qy) (f32.const -0.72)))
                 (f32.lt (f32.abs (local.get $qx)) (f32.mul (f32.add (local.get $qy) (f32.const 0.72)) (f32.const 0.62)))))))
  ;; a piece: the checker, and its shape pressed in (lit wall lower right)
  (func $piece (param $dx f32) (param $dy f32) (param $p i32) (result f32)
    (local $r f32) (local $rs f32)
    (local.set $r (call $ridge (local.get $dx) (local.get $dy)))
    (if (i32.eqz (global.get $symbols)) (then (return (local.get $r))))
    (local.set $rs (f32.mul (global.get $RP) (f32.const 0.86)))
    (if (i32.eqz (call $sym (f32.div (local.get $dx) (local.get $rs)) (f32.div (local.get $dy) (local.get $rs)) (local.get $p)))
      (then (return (local.get $r))))
    (if (i32.eqz (call $sym (f32.div (f32.add (local.get $dx) (f32.const 1)) (local.get $rs))
                            (f32.div (f32.add (local.get $dy) (f32.const 1)) (local.get $rs)) (local.get $p)))
      (then (return (f32.const 0.12))))
    (if (i32.eqz (call $sym (f32.div (f32.sub (local.get $dx) (f32.const 1)) (local.get $rs))
                            (f32.div (f32.sub (local.get $dy) (f32.const 1)) (local.get $rs)) (local.get $p)))
      (then (return (f32.const 0.66))))
    (f32.const 0.26))
  (func $inDisc (param $x f32) (param $y f32) (param $cx f32) (param $cy f32) (param $p i32) (result i32)
    (local $dx f32) (local $dy f32)
    (if (i32.eqz (local.get $p)) (then (return (i32.const 0))))
    (local.set $dx (f32.sub (local.get $x) (local.get $cx)))
    (local.set $dy (f32.sub (local.get $y) (local.get $cy)))
    (f32.le (f32.add (f32.mul (local.get $dx) (local.get $dx)) (f32.mul (local.get $dy) (local.get $dy)))
            (f32.mul (global.get $RP) (global.get $RP))))

  ;; one pixel (ix, iy): which ink, how light; answers the RGBA word
  (func $shade (param $ix i32) (param $iy i32) (result i32)
    (local $x f32) (local $y f32) (local $lx f32) (local $ly f32) (local $light f32) (local $ink i32)
    (local $inF i32) (local $inH i32) (local $cx f32) (local $cy f32) (local $dx f32) (local $dy f32) (local $dd f32)
    (local $f f32) (local $te f32) (local $be f32) (local $v i32) (local $pc i32) (local $sh f32) (local $ghost i32)
    (local $ox f32) (local $oy f32) (local $z f32) (local $lv f32) (local $lvl i32)
    (local.set $x (f32.add (f32.convert_i32_s (local.get $ix)) (f32.const 0.5)))
    (local.set $y (f32.add (f32.convert_i32_s (local.get $iy)) (f32.const 0.5)))
    (local.set $lx (f32.sub (local.get $x) (global.get $rOx)))
    (local.set $ly (f32.sub (local.get $y) (global.get $rOy)))
    (local.set $inF (call $inDisc (local.get $x) (local.get $y) (global.get $fx) (global.get $fy) (global.get $fpl)))
    (local.set $inH (call $inDisc (local.get $x) (local.get $y) (global.get $hx) (global.get $hy) (global.get $hpl)))
    (block $out
      (if (i32.and (i32.and (f32.ge (local.get $lx) (f32.const 0)) (f32.ge (local.get $ly) (f32.const 0)))
                   (i32.and (f32.lt (local.get $lx) (global.get $c7)) (f32.lt (local.get $ly) (global.get $c6))))
        (then
          (local.set $cx (f32.floor (f32.div (local.get $lx) (global.get $rC))))
          (local.set $cy (f32.floor (f32.div (local.get $ly) (global.get $rC))))
          (local.set $dx (f32.sub (f32.sub (local.get $lx) (f32.mul (local.get $cx) (global.get $rC))) (global.get $hc)))
          (local.set $dy (f32.sub (f32.sub (local.get $ly) (f32.mul (local.get $cy) (global.get $rC))) (global.get $hc)))
          (local.set $dd (call $len (local.get $dx) (local.get $dy)))
          (if (f32.gt (local.get $dd) (global.get $R))
            (then
              ;; the board's face: blue plastic, each hole's lip and its own edges picked out
              (local.set $ink (i32.const 1))
              (local.set $light (f32.mul (f32.const 0.6) (f32.add (f32.const 0.94)
                (f32.div (f32.mul (f32.const 0.1)
                  (f32.add (f32.mul (f32.sub (local.get $lx) (f32.mul (f32.const 3.5) (global.get $rC))) (f32.const -0.55))
                           (f32.mul (f32.sub (local.get $ly) (f32.mul (f32.const 3) (global.get $rC))) (f32.const -0.83))))
                  (f32.mul (f32.const 3.5) (global.get $rC))))))
              (local.set $f (f32.div (f32.add (f32.mul (local.get $dx) (f32.const -0.55)) (f32.mul (local.get $dy) (f32.const -0.83))) (local.get $dd)))
              (local.set $light (call $mix (local.get $light) (select (f32.const 0.46) (f32.const 0.74) (f32.gt (local.get $f) (f32.const 0)))
                (f32.mul (f32.mul (global.get $edge)
                  (f32.sub (f32.const 1) (call $smooth (global.get $R) (f32.add (global.get $R) (global.get $E)) (local.get $dd))))
                  (f32.add (f32.const 0.4) (f32.mul (f32.const 0.6) (f32.abs (local.get $f)))))))
              (local.set $te (f32.min (local.get $lx) (local.get $ly)))
              (local.set $be (f32.min (f32.sub (global.get $c7) (local.get $lx)) (f32.sub (global.get $c6) (local.get $ly))))
              (if (f32.lt (local.get $te) (global.get $E))
                (then (local.set $light (call $mix (local.get $light) (f32.const 0.76)
                  (f32.mul (global.get $edge) (f32.sub (f32.const 1) (call $smooth (f32.const 0) (global.get $E) (local.get $te)))))))
                (else (if (f32.lt (local.get $be) (global.get $E))
                  (then (local.set $light (call $mix (local.get $light) (f32.const 0.44)
                    (f32.mul (global.get $edge) (f32.sub (f32.const 1) (call $smooth (f32.const 0) (global.get $E) (local.get $be))))))))))
              (br $out)))
          ;; a hole: whatever sits in it, in the board's shade
          (local.set $v (i32.load8_u (i32.add (i32.const 0x7f80)
            (i32.add (i32.mul (i32.trunc_sat_f32_s (local.get $cy)) (i32.const 7)) (i32.trunc_sat_f32_s (local.get $cx))))))
          (local.set $pc (i32.and (local.get $v) (i32.const 3)))
          (local.set $sh (select (global.get $shd) (f32.const 1)
            (call $boardAt (f32.sub (local.get $x) (global.get $CP)) (f32.sub (local.get $y) (global.get $CP)))))
          (local.set $ghost (i32.and (i32.and (i32.ne (global.get $gpl) (i32.const 0))
                                              (f32.lt (f32.abs (f32.sub (local.get $cx) (global.get $gc))) (f32.const 0.5)))
                                     (f32.lt (f32.abs (f32.sub (local.get $cy) (global.get $gr))) (f32.const 0.5))))
          (if (i32.and (i32.ne (local.get $pc) (i32.const 0)) (f32.le (local.get $dd) (global.get $RP)))
            (then
              (local.set $ink (i32.add (local.get $pc) (i32.const 1)))
              (local.set $light (call $piece (local.get $dx) (local.get $dy) (local.get $pc)))
              (if (i32.ge_u (local.get $v) (i32.const 4))
                (then (local.set $light (f32.add (local.get $light) (f32.mul (global.get $glow) (f32.const 0.18)))))
                (else (local.set $light (call $mix (local.get $light) (f32.const 0.5) (f32.mul (global.get $dim) (f32.const 0.35))))))
              (local.set $light (f32.mul (local.get $light) (local.get $sh)))
              (br $out)))
          (if (local.get $inF)
            (then
              (local.set $ink (i32.add (global.get $fpl) (i32.const 1)))
              (local.set $light (f32.mul (call $piece (f32.sub (local.get $x) (global.get $fx)) (f32.sub (local.get $y) (global.get $fy)) (global.get $fpl))
                                         (local.get $sh)))
              (br $out)))
          (if (i32.and (i32.and (local.get $ghost) (f32.le (local.get $dd) (global.get $RP)))
                       (i32.eqz (i32.and (i32.add (local.get $ix) (local.get $iy)) (i32.const 1))))
            (then
              ;; the landing preview: the piece printed at half coverage
              (local.set $ink (i32.add (global.get $gpl) (i32.const 1)))
              (local.set $light (f32.mul (f32.mul (call $piece (local.get $dx) (local.get $dy) (global.get $gpl)) (f32.const 0.92)) (local.get $sh)))
              (br $out)))
          (local.set $light (f32.mul (call $pageLight (local.get $y))
            (select (global.get $shd) (f32.const 1)
              (call $boardAt (f32.sub (local.get $x) (global.get $CB)) (f32.sub (local.get $y) (global.get $CB))))))
          (br $out)))
      (if (local.get $inF)
        (then
          (local.set $ink (i32.add (global.get $fpl) (i32.const 1)))
          (local.set $light (call $piece (f32.sub (local.get $x) (global.get $fx)) (f32.sub (local.get $y) (global.get $fy)) (global.get $fpl)))
          (br $out)))
      (if (local.get $inH)
        (then
          (local.set $ink (i32.add (global.get $hpl) (i32.const 1)))
          (local.set $light (call $piece (f32.sub (local.get $x) (global.get $hx)) (f32.sub (local.get $y) (global.get $hy)) (global.get $hpl)))
          (br $out)))
      ;; the page, and the shadows cast on it
      (local.set $light (call $pageLight (local.get $y)))
      (if (i32.or (i32.or
            (call $boardAt (f32.sub (local.get $x) (global.get $CB)) (f32.sub (local.get $y) (global.get $CB)))
            (call $inDisc (f32.sub (local.get $x) (global.get $CB)) (f32.sub (local.get $y) (global.get $CB)) (global.get $fx) (global.get $fy) (global.get $fpl)))
            (call $inDisc (f32.sub (local.get $x) (global.get $CB)) (f32.sub (local.get $y) (global.get $CB)) (global.get $hx) (global.get $hy) (global.get $hpl)))
        (then (local.set $light (f32.mul (local.get $light) (global.get $shd)))))
      (if (f32.gt (global.get $wl) (f32.const 0))
        (then
          (local.set $ox (f32.max (f32.max (f32.neg (local.get $lx)) (f32.const 0)) (f32.sub (local.get $lx) (global.get $c7))))
          (local.set $oy (f32.max (f32.max (f32.neg (local.get $ly)) (f32.const 0)) (f32.sub (local.get $ly) (global.get $c6))))
          (local.set $z (f32.div (f32.sub (call $len (local.get $ox) (local.get $oy)) (global.get $wave))
                                 (f32.div (f32.mul (f32.const 8) (global.get $rC)) (f32.const 14))))
          (local.set $light (f32.add (local.get $light)
            (f32.mul (f32.mul (global.get $wsign) (global.get $wl))
                     (f32.demote_f64 (call $exp (f64.promote_f32 (f32.neg (f32.mul (local.get $z) (local.get $z))))))))))))
    ;; print it: eight steps, the Bayer matrix choosing between neighbours
    (local.set $lv (f32.mul (f32.min (f32.const 1) (f32.max (f32.const 0) (local.get $light))) (f32.const 7)))
    (local.set $lvl (i32.add (i32.trunc_sat_f32_s (f32.floor (local.get $lv)))
      (f32.gt (f32.sub (local.get $lv) (f32.floor (local.get $lv)))
              (f32.load (i32.add (i32.const 0x78c0) (i32.shl (i32.or (i32.shl (i32.and (local.get $iy) (i32.const 3)) (i32.const 2))
                                                                     (i32.and (local.get $ix) (i32.const 3))) (i32.const 2)))))))
    (if (i32.gt_s (local.get $lvl) (i32.const 7)) (then (local.set $lvl (i32.const 7))))
    (i32.load (i32.add (i32.const 0x7800) (i32.shl (i32.add (i32.shl (local.get $ink) (i32.const 3)) (local.get $lvl)) (i32.const 2)))))

  ;; fill the rectangle [x0, x1) x [y0, y1) of the framebuffer, then blit it
  (func $raster (param $x0 i32) (param $y0 i32) (param $x1 i32) (param $y1 i32)
    (local $x i32) (local $y i32) (local $p i32)
    (if (i32.lt_s (local.get $x0) (i32.const 0)) (then (local.set $x0 (i32.const 0))))
    (if (i32.lt_s (local.get $y0) (i32.const 0)) (then (local.set $y0 (i32.const 0))))
    (if (i32.gt_s (local.get $x1) (global.get $W)) (then (local.set $x1 (global.get $W))))
    (if (i32.gt_s (local.get $y1) (global.get $H)) (then (local.set $y1 (global.get $H))))
    (if (i32.or (i32.ge_s (local.get $x0) (local.get $x1)) (i32.ge_s (local.get $y0) (local.get $y1))) (then (return)))
    (global.set $R (f32.div (f32.mul (f32.const 5.5) (global.get $rC)) (f32.const 14)))
    (global.set $RP (f32.sub (global.get $R) (f32.div (f32.mul (f32.const 0.6) (global.get $rC)) (f32.const 14))))
    (global.set $E (f32.div (f32.mul (f32.const 1.8) (global.get $rC)) (f32.const 14)))
    (global.set $CB (f32.div (f32.mul (f32.const 3) (global.get $rC)) (f32.const 14)))
    (global.set $CP (f32.div (f32.mul (f32.const 2) (global.get $rC)) (f32.const 14)))
    (global.set $c7 (f32.mul (f32.const 7) (global.get $rC)))
    (global.set $c6 (f32.mul (f32.const 6) (global.get $rC)))
    (global.set $hc (f32.mul (f32.const 0.5) (global.get $rC)))
    (local.set $y (local.get $y0))
    (block $yd (loop $yl
      (br_if $yd (i32.ge_s (local.get $y) (local.get $y1)))
      (local.set $p (i32.add (i32.const 0x22000) (i32.shl (i32.add (i32.mul (local.get $y) (global.get $W)) (local.get $x0)) (i32.const 2))))
      (local.set $x (local.get $x0))
      (block $xd (loop $xl
        (br_if $xd (i32.ge_s (local.get $x) (local.get $x1)))
        (i32.store (local.get $p) (call $shade (local.get $x) (local.get $y)))
        (local.set $p (i32.add (local.get $p) (i32.const 4)))
        (local.set $x (i32.add (local.get $x) (i32.const 1)))
        (br $xl)))
      (local.set $y (i32.add (local.get $y) (i32.const 1)))
      (br $yl)))
    (call $blit (i32.const 0x22000) (global.get $W) (global.get $H) (local.get $x0) (local.get $y0)
      (i32.sub (local.get $x1) (local.get $x0)) (i32.sub (local.get $y1) (local.get $y0))))

  ;; ---- the board widget (Board.svelte): layout, aim, the fall, the win ----
  (func $layout (param $top i32) (param $bottom i32)
    (local $t i32) (local $b i32) (local $portrait i32) (local $across f64) (local $c i32) (local $free f64)
    (global.set $W (call $imax (i32.const 1) (i32.div_s (i32.add (global.get $cssw) (i32.const 1)) (i32.const 2))))
    (global.set $H (call $imax (i32.const 1) (i32.div_s (i32.add (global.get $cssh) (i32.const 1)) (i32.const 2))))
    (local.set $t (i32.div_s (i32.add (local.get $top) (i32.const 1)) (i32.const 2)))
    (local.set $b (i32.div_s (i32.add (local.get $bottom) (i32.const 1)) (i32.const 2)))
    ;; on a tall phone the board takes nearly the full width and sits low, where a thumb can reach
    (local.set $portrait (f64.gt (f64.convert_i32_s (global.get $H)) (f64.mul (f64.convert_i32_s (global.get $W)) (f64.const 1.3))))
    (local.set $across (select (f64.const 7.15) (f64.const 7.3) (local.get $portrait)))
    (local.set $c (i32.trunc_sat_f64_s (f64.max (f64.const 14) (f64.min (f64.const 40) (f64.floor (f64.min
      (f64.div (f64.convert_i32_s (i32.sub (global.get $W) (i32.const 8))) (local.get $across))
      (f64.div (f64.convert_i32_s (i32.sub (i32.sub (global.get $H) (local.get $t)) (local.get $b))) (f64.const 7.8))))))))
    (local.set $free (f64.sub (f64.convert_i32_s (i32.sub (i32.sub (global.get $H) (local.get $t)) (local.get $b)))
                              (f64.mul (f64.const 7.8) (f64.convert_i32_s (local.get $c)))))
    (global.set $Lc (local.get $c))
    (global.set $Lx (i32.trunc_sat_f64_s (f64.floor (f64.div (f64.convert_i32_s (i32.sub (global.get $W) (i32.mul (i32.const 7) (local.get $c)))) (f64.const 2)))))
    (global.set $Ly (i32.trunc_sat_f64_s (f64.nearest (f64.add (f64.add (f64.convert_i32_s (local.get $t)) (f64.mul (f64.const 1.8) (f64.convert_i32_s (local.get $c))))
      (f64.mul (f64.max (f64.const 0) (local.get $free)) (select (f64.const 0.8) (f64.const 0.5) (local.get $portrait))))))))
  (func $colX (param $col i32) (result f64)
    (f64.add (f64.convert_i32_s (global.get $Lx)) (f64.mul (f64.add (f64.convert_i32_s (local.get $col)) (f64.const 0.5)) (f64.convert_i32_s (global.get $Lc)))))
  (func $rowY (param $row i32) (result f64)
    (f64.add (f64.convert_i32_s (global.get $Ly)) (f64.mul (f64.add (f64.convert_i32_s (local.get $row)) (f64.const 0.5)) (f64.convert_i32_s (global.get $Lc)))))
  (func $hoverY (result f64)
    (f64.sub (f64.convert_i32_s (global.get $Ly)) (f64.mul (f64.const 1.2) (f64.convert_i32_s (global.get $Lc)))))

  ;; a piece that has just appeared falls into place; anything else just shows
  (func $settle
    (local $i i32) (local $a i32) (local $b i32) (local $added i32) (local $at i32) (local $removed i32)
    (if (global.get $fresh) (then
      (global.set $fresh (i32.const 0))
      (global.set $fallOn (i32.const 0))
      (global.set $winStart (f64.const -1))
      (memory.copy (i32.const 0x7940) (global.get $bPtr) (i32.const 42))
      (return)))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $i) (i32.const 42)))
      (local.set $a (i32.load8_u (i32.add (i32.const 0x7940) (local.get $i))))
      (local.set $b (i32.load8_u (i32.add (global.get $bPtr) (local.get $i))))
      (if (i32.and (i32.eqz (local.get $a)) (i32.ne (local.get $b) (i32.const 0)))
        (then (local.set $added (i32.add (local.get $added) (i32.const 1))) (local.set $at (local.get $i)))
        (else (if (i32.and (i32.ne (local.get $a) (i32.const 0)) (i32.ne (local.get $a) (local.get $b)))
          (then (local.set $removed (i32.const 1))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (if (i32.and (i32.eqz (local.get $added)) (i32.eqz (local.get $removed))) (then (return)))
    (if (i32.and (i32.eq (local.get $added) (i32.const 1)) (i32.eqz (local.get $removed)))
      (then
        (global.set $fallOn (i32.const 1))
        (global.set $fallIdx (local.get $at))
        (global.set $fallCol (i32.rem_u (local.get $at) (i32.const 7)))
        (global.set $fallRow (i32.div_u (local.get $at) (i32.const 7)))
        (global.set $fallP (i32.load8_u (i32.add (global.get $bPtr) (local.get $at))))
        (global.set $fallY (call $hoverY))
        (global.set $fallVy (f64.const 0))
        (global.set $hoverX (call $colX (global.get $fallCol))))
      (else (global.set $fallOn (i32.const 0))))
    (if (i32.eqz (global.get $bHasWin)) (then (global.set $winStart (f64.const -1))))
    (memory.copy (i32.const 0x7940) (global.get $bPtr) (i32.const 42)))

  (func $choose (param $col i32)
    (if (i32.or (i32.or (i32.eqz (global.get $bInter)) (global.get $fallOn)) (global.get $bHasWin)) (then (return)))
    (if (i32.lt_s (call $landing (global.get $bPtr) (local.get $col)) (i32.const 0)) (then (return)))
    (if (i32.eq (global.get $route) (i32.const 1)) (then (call $localDrop (local.get $col))))
    (if (i32.eq (global.get $route) (i32.const 2)) (then (call $gameDrop (local.get $col)))))
  (func $columnAt (param $cx f64) (result i32)
    (i32.trunc_sat_f64_s (f64.max (f64.const 0) (f64.min (f64.const 6) (f64.floor
      (f64.div (f64.sub (f64.div (local.get $cx) (f64.const 2)) (f64.convert_i32_s (global.get $Lx))) (f64.convert_i32_s (global.get $Lc))))))))
  (func $landedNow
    (if (i32.eq (global.get $route) (i32.const 1)) (then (call $localLanded)))
    (if (i32.eq (global.get $route) (i32.const 2)) (then (global.set $landed (call $count (global.get $bPtr))))))

  ;; one frame of the board: physics, then the draw parameters, then as
  ;; little rasterizing as what changed needs
  (func $boardFrame
    (local $dt f64) (local $c f64) (local $unit f64) (local $t f64) (local $i i32) (local $v i32)
    (local $show i32) (local $target f64) (local $bob f64) (local $gr i32) (local $P i32) (local $Q i32)
    (local $glob i32) (local $loc i32) (local $need i32) (local $x0 i32) (local $y0 i32)
    (local.set $dt (f64.min (f64.const 0.03333333333333333) (f64.div (f64.sub (global.get $tnow) (global.get $last)) (f64.const 1000))))
    (if (f64.lt (local.get $dt) (f64.const 0)) (then (local.set $dt (f64.const 0))))
    (local.set $c (f64.convert_i32_s (global.get $Lc)))
    (local.set $unit (f64.div (local.get $c) (f64.const 14)))
    (call $settle)
    ;; the fall: gravity, a small bounce, then rest
    (if (global.get $fallOn) (then
      (global.set $fallVy (f64.add (global.get $fallVy) (f64.mul (f64.mul (f64.const 90) (local.get $c)) (local.get $dt))))
      (global.set $fallY (f64.add (global.get $fallY) (f64.mul (global.get $fallVy) (local.get $dt))))
      (if (f64.ge (global.get $fallY) (call $rowY (global.get $fallRow))) (then
        (global.set $fallY (call $rowY (global.get $fallRow)))
        (if (i32.and (i32.eqz (global.get $reduced)) (f64.gt (global.get $fallVy) (f64.mul (f64.const 1.5) (local.get $c))))
          (then (global.set $fallVy (f64.mul (f64.neg (global.get $fallVy)) (f64.const 0.15))))
          (else (global.set $fallOn (i32.const 0)) (call $landedNow)))))))
    (if (i32.and (i32.and (global.get $bHasWin) (i32.eqz (global.get $fallOn))) (f64.lt (global.get $winStart) (f64.const 0)))
      (then (global.set $winStart (global.get $tnow))))
    (local.set $t (select (f64.const -1) (f64.div (f64.sub (global.get $tnow) (global.get $winStart)) (f64.const 1000))
      (f64.lt (global.get $winStart) (f64.const 0))))
    (local.set $P (i32.const 0xd700))
    (block $done (loop $l
      (br_if $done (i32.ge_s (local.get $i) (i32.const 42)))
      (local.set $v (select (i32.const 0) (i32.load8_u (i32.add (i32.const 0x7940) (local.get $i)))
        (i32.and (global.get $fallOn) (i32.eq (global.get $fallIdx) (local.get $i)))))
      (if (i32.and (f64.ge (local.get $t) (f64.const 0))
            (i64.ne (i64.and (global.get $bWin) (i64.shl (i64.const 1) (i64.extend_i32_u (local.get $i)))) (i64.const 0)))
        (then (local.set $v (i32.add (local.get $v) (i32.const 4)))))
      (i32.store8 (i32.add (i32.const 0x7f80) (local.get $i)) (local.get $v))
      (i32.store8 offset=80 (i32.add (local.get $P) (local.get $i)) (local.get $v))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    ;; the waiting piece glides to the column aimed at, and bobs
    (local.set $show (i32.and (i32.and (global.get $bInter) (i32.eqz (global.get $fallOn)))
                              (i32.and (i32.eqz (global.get $bHasWin)) (i32.ge_s (global.get $aim) (i32.const 0)))))
    (if (i32.ge_s (global.get $aim) (i32.const 0)) (then
      (local.set $target (call $colX (global.get $aim)))
      (global.set $hoverX (f64.add (global.get $hoverX)
        (f64.mul (f64.sub (local.get $target) (global.get $hoverX)) (f64.sub (f64.const 1) (call $exp (f64.mul (local.get $dt) (f64.const -22)))))))
      (if (f64.lt (f64.abs (f64.sub (local.get $target) (global.get $hoverX))) (f64.const 0.25))
        (then (global.set $hoverX (local.get $target))))))
    (local.set $bob (select (f64.const 0) (f64.nearest (f64.mul (call $sin (f64.div (global.get $tnow) (f64.const 320))) (local.get $unit)))
      (global.get $reduced)))
    (local.set $gr (select (call $landing (global.get $bPtr) (global.get $aim)) (i32.const -1) (local.get $show)))
    (global.set $rOx (f32.convert_i32_s (global.get $Lx)))
    (global.set $rOy (f32.convert_i32_s (global.get $Ly)))
    (global.set $rC (f32.convert_i32_s (global.get $Lc)))
    (global.set $fpl (select (global.get $fallP) (i32.const 0) (global.get $fallOn)))
    (global.set $fx (f32.demote_f64 (call $colX (global.get $fallCol))))
    (global.set $fy (f32.demote_f64 (f64.nearest (global.get $fallY))))
    (global.set $hpl (select (global.get $bTurn) (i32.const 0) (local.get $show)))
    (global.set $hx (f32.demote_f64 (f64.nearest (global.get $hoverX))))
    (global.set $hy (f32.demote_f64 (f64.add (f64.nearest (call $hoverY)) (local.get $bob))))
    (global.set $gpl (select (global.get $bTurn) (i32.const 0) (i32.ge_s (local.get $gr) (i32.const 0))))
    (global.set $gc (f32.convert_i32_s (global.get $aim)))
    (global.set $gr (f32.convert_i32_s (local.get $gr)))
    (global.set $glow (select (f32.const 0)
      (select (f32.const 0.6) (f32.demote_f64 (f64.add (f64.const 0.5) (f64.mul (f64.const 0.5) (call $sin (f64.mul (local.get $t) (f64.const 6)))))) (global.get $reduced))
      (f64.lt (local.get $t) (f64.const 0))))
    (global.set $dim (select (f32.const 0) (f32.demote_f64 (f64.min (f64.const 1) (f64.div (local.get $t) (f64.const 0.4)))) (f64.lt (local.get $t) (f64.const 0))))
    (global.set $wl (select (f32.const 0) (f32.demote_f64 (f64.mul (f64.max (f64.const 0) (f64.sub (f64.const 1) (local.get $t))) (f64.const 0.3)))
      (i32.or (f64.lt (local.get $t) (f64.const 0)) (global.get $reduced))))
    (global.set $wave (select (f32.demote_f64 (f64.mul (f64.mul (local.get $t) (f64.const 60)) (local.get $unit))) (f32.const 0)
      (f32.gt (global.get $wl) (f32.const 0))))
    ;; the frame's parameters, to compare with the last: the first 32 bytes
    ;; need the whole canvas, the rest only the board's neighbourhood
    (i32.store (local.get $P) (global.get $W))
    (i32.store offset=4 (local.get $P) (global.get $H))
    (i32.store offset=8 (local.get $P) (global.get $Lx))
    (i32.store offset=12 (local.get $P) (global.get $Ly))
    (i32.store offset=16 (local.get $P) (global.get $Lc))
    (i32.store offset=20 (local.get $P) (global.get $theme))
    (f32.store offset=24 (local.get $P) (global.get $wave))
    (f32.store offset=28 (local.get $P) (global.get $wl))
    (f32.store offset=32 (local.get $P) (global.get $fx))
    (f32.store offset=36 (local.get $P) (global.get $fy))
    (i32.store offset=40 (local.get $P) (global.get $fpl))
    (f32.store offset=44 (local.get $P) (global.get $hx))
    (f32.store offset=48 (local.get $P) (global.get $hy))
    (i32.store offset=52 (local.get $P) (global.get $hpl))
    (f32.store offset=56 (local.get $P) (global.get $gc))
    (f32.store offset=60 (local.get $P) (global.get $gr))
    (i32.store offset=64 (local.get $P) (global.get $gpl))
    (f32.store offset=68 (local.get $P) (global.get $glow))
    (f32.store offset=72 (local.get $P) (global.get $dim))
    (i32.store offset=76 (local.get $P) (global.get $symbols))
    (local.set $Q (i32.const 0xd780))
    (local.set $i (i32.const 0))
    (block $cd (loop $cl
      (br_if $cd (i32.ge_s (local.get $i) (i32.const 124)))
      (if (i32.ne (i32.load8_u (i32.add (local.get $P) (local.get $i))) (i32.load8_u (i32.add (local.get $Q) (local.get $i))))
        (then (if (i32.lt_s (local.get $i) (i32.const 32))
          (then (local.set $glob (i32.const 1)))
          (else (local.set $loc (i32.const 1))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $cl)))
    (memory.copy (local.get $Q) (local.get $P) (i32.const 124))
    ;; room for the framebuffer
    (local.set $need (i32.add (i32.const 0x22000) (i32.shl (i32.mul (global.get $W) (global.get $H)) (i32.const 2))))
    (if (i32.gt_u (local.get $need) (i32.shl (memory.size) (i32.const 16))) (then
      (drop (memory.grow (i32.sub (i32.shr_u (i32.add (local.get $need) (i32.const 0xffff)) (i32.const 16)) (memory.size))))))
    (if (i32.or (local.get $glob) (global.get $full))
      (then
        (global.set $full (i32.const 0))
        (call $raster (i32.const 0) (i32.const 0) (global.get $W) (global.get $H)))
      (else (if (local.get $loc) (then
        ;; the hover row above, the board, and its cast shadow below and right
        (local.set $x0 (i32.sub (global.get $Lx) (global.get $Lc)))
        (local.set $y0 (i32.sub (global.get $Ly) (i32.div_s (i32.mul (global.get $Lc) (i32.const 5)) (i32.const 2))))
        (call $raster (local.get $x0) (local.get $y0)
          (i32.add (global.get $Lx) (i32.mul (global.get $Lc) (i32.const 8)))
          (i32.add (global.get $Ly) (i32.add (i32.mul (global.get $Lc) (i32.const 6)) (global.get $Lc))))))))
    (global.set $last (global.get $tnow)))

  ;; ---- small printing helpers for the pages ----
  (func $Sif (param $c i32) (param $i i32) (if (local.get $c) (then (call $S (local.get $i)))))
  (func $S2 (param $c i32) (param $a i32) (param $b i32) (call $S (select (local.get $a) (local.get $b) (local.get $c))))
  (func $other (param $s i32) (result i32) (i32.xor (local.get $s) (i32.const 1)))
  (func $sb (param $off i32) (result i32) (i32.load8_u (i32.add (i32.const 0xd000) (local.get $off))))
  (func $sw (param $off i32) (result i32) (i32.load16_u (i32.add (i32.const 0xd000) (local.get $off))))
  (func $sd (param $off i32) (result i32) (i32.load (i32.add (i32.const 0xd000) (local.get $off))))
  (func $me (result i32) (call $sb (i32.const 1)))
  (func $phase (result i32) (call $sb (i32.const 2)))
  (func $moves (result i32) (call $sb (i32.const 11)))
  (func $endKind (result i32) (call $sb (i32.const 6)))
  (func $winner (result i32) (call $sb (i32.const 7)))
  ;; a seat's name, or "Red" / "Yellow" while the seat is empty
  (func $nameOf (param $seat i32) (param $html i32)
    (local $p i32) (local $n i32)
    (local.set $p (select (global.get $n1p) (global.get $n0p) (local.get $seat)))
    (local.set $n (select (global.get $n1l) (global.get $n0l) (local.get $seat)))
    (if (i32.eqz (local.get $n)) (then (call $S2 (local.get $seat) (i32.const 45) (i32.const 44)) (return)))
    (if (local.get $html) (then (call $esc (local.get $p) (local.get $n))) (else (call $bytes (local.get $p) (local.get $n)))))
  (func $clockLabel
    (local $k i32)
    (local.set $k (call $sb (i32.const 8)))
    (if (i32.eqz (local.get $k)) (then (call $S (i32.const 25)) (return)))
    (call $num (call $sb (i32.const 9)))
    (if (i32.eq (local.get $k) (i32.const 1)) (then (call $S (i32.const 184)) (return)))
    (call $S (i32.const 185)) (call $num (call $sb (i32.const 10))) (call $S (i32.const 186)))
  ;; the time on a seat's clock now, in ms
  (func $msLeft (param $seat i32) (result i32)
    (local $ms i32)
    (local.set $ms (call $sd (i32.add (i32.const 24) (i32.shl (local.get $seat) (i32.const 2)))))
    (if (i32.eq (call $sb (i32.const 5)) (local.get $seat))
      (then (local.set $ms (i32.sub (local.get $ms) (i32.trunc_sat_f64_s (f64.sub (global.get $tnow) (global.get $snapAt)))))))
    (local.get $ms))
  ;; m:ss, or seconds and tenths under ten seconds
  (func $fmtClock (param $ms i32)
    (local $s i32)
    (if (i32.lt_s (local.get $ms) (i32.const 0)) (then (local.set $ms (i32.const 0))))
    (if (i32.lt_s (local.get $ms) (i32.const 10000)) (then
      (local.set $s (i32.div_s (local.get $ms) (i32.const 100)))
      (call $num (i32.div_s (local.get $s) (i32.const 10))) (call $ch (i32.const 46))
      (call $num (i32.rem_s (local.get $s) (i32.const 10)))
      (return)))
    (local.set $s (i32.div_s (i32.add (local.get $ms) (i32.const 999)) (i32.const 1000)))
    (call $num (i32.div_s (local.get $s) (i32.const 60))) (call $ch (i32.const 58))
    (call $ch (i32.add (i32.const 48) (i32.div_s (i32.rem_s (local.get $s) (i32.const 60)) (i32.const 10))))
    (call $ch (i32.add (i32.const 48) (i32.rem_s (local.get $s) (i32.const 10)))))

  ;; ---- the header and the player bar ----
  (func $player (param $seat i32) (param $active i32) (param $you i32) (param $away i32) (param $game i32)
    (local $p i32) (local $n i32) (local $ms i32)
    (if (local.get $game)
      (then (local.set $p (select (global.get $n1p) (global.get $n0p) (local.get $seat)))
            (local.set $n (select (global.get $n1l) (global.get $n0l) (local.get $seat))))
      (else (local.set $p (call $sp (i32.add (i32.const 44) (local.get $seat))))
            (local.set $n (call $sl (i32.add (i32.const 44) (local.get $seat))))))
    (call $S (i32.const 64)) (call $S (i32.add (i32.const 9) (local.get $seat)))
    (call $Sif (local.get $active) (i32.const 65)) (call $Sif (local.get $away) (i32.const 66)) (call $Sif (i32.eqz (local.get $n)) (i32.const 67))
    (call $S (i32.const 68)) (call $S (i32.add (i32.const 9) (local.get $seat))) (call $S (i32.const 69))
    (call $Sif (local.get $n) (i32.const 70)) (call $S (i32.const 71)) (call $num (i32.and (call $fnv (local.get $p) (local.get $n)) (i32.const 0xffffff))) (call $S (i32.const 72))
    (if (local.get $n) (then (call $esc (local.get $p) (local.get $n))) (else (call $S (i32.const 73))))
    (call $Sif (local.get $you) (i32.const 74)) (call $Sif (local.get $away) (i32.const 75)) (call $S (i32.const 76))
    (if (i32.and (local.get $game) (i32.ne (call $sd (i32.add (i32.const 24) (i32.shl (local.get $seat) (i32.const 2)))) (i32.const -1))) (then
      (local.set $ms (call $msLeft (local.get $seat)))
      (call $S (i32.const 77))
      (call $Sif (i32.and (i32.eq (call $sb (i32.const 5)) (local.get $seat)) (i32.lt_s (local.get $ms) (i32.const 10000))) (i32.const 78))
      (call $S (i32.const 72)) (call $fmtClock (local.get $ms)) (call $S (i32.const 76))))
    (call $Sif (local.get $active) (i32.const 79))
    (call $S (i32.const 53)))
  (func $middle (param $a i32) (param $b i32) (param $watching i32)
    (call $S (i32.const 80)) (call $num (local.get $a)) (call $S (i32.const 81)) (call $num (local.get $b))
    (call $S (i32.const 82)) (call $num (local.get $a)) (call $S (i32.const 72)) (call $num (local.get $a))
    (call $S (i32.const 83)) (call $num (local.get $b)) (call $S (i32.const 72)) (call $num (local.get $b)) (call $S (i32.const 84))
    (if (local.get $watching) (then
      (call $S (i32.const 85)) (call $num (local.get $watching)) (call $S (i32.const 86)) (call $num (local.get $watching))
      (call $S (i32.const 76)) (call $S (i32.const 53))))
    (call $S (i32.const 53)))
  (func $header (param $center i32)
    (local $playing i32) (local $me i32)
    (call $S (i32.const 51))
    (if (local.get $center) (then
      (call $S (i32.const 52)) (call $S (i32.const 63))
      (if (i32.eq (global.get $route) (i32.const 1))
        (then
          (local.set $playing (i32.eqz (global.get $lOut)))
          (call $player (i32.const 0) (i32.and (local.get $playing) (i32.eq (global.get $lTurn) (i32.const 1))) (i32.const 0) (i32.const 0) (i32.const 0))
          (call $middle (global.get $lScore0) (global.get $lScore1) (i32.const 0))
          (call $player (i32.const 1) (i32.and (local.get $playing) (i32.eq (global.get $lTurn) (i32.const 2))) (i32.const 0) (i32.const 0) (i32.const 0)))
        (else
          (local.set $playing (i32.eq (call $phase) (i32.const 1)))
          (local.set $me (call $me))
          (call $player (i32.const 0) (i32.and (local.get $playing) (i32.eqz (call $sb (i32.const 4))))
            (i32.eqz (local.get $me)) (i32.eq (call $sb (i32.const 22)) (i32.const 2)) (i32.const 1))
          (call $middle (call $sw (i32.const 14)) (call $sw (i32.const 16)) (call $sw (i32.const 18)))
          (call $player (i32.const 1) (i32.and (local.get $playing) (i32.eq (call $sb (i32.const 4)) (i32.const 1)))
            (i32.eq (local.get $me) (i32.const 1)) (i32.eq (call $sb (i32.const 23)) (i32.const 2)) (i32.const 1))))
      (call $S (i32.const 53)) (call $S (i32.const 53))))
    (call $S (i32.const 54)) (call $S2 (global.get $symbols) (i32.const 55) (i32.const 56)) (call $S (i32.const 57))
    (call $Sif (global.get $switched) (i32.const 58)) (call $S (i32.const 59))
    (call $S2 (global.get $theme) (i32.const 61) (i32.const 60)) (call $S (i32.const 62)))

  ;; ---- home ----
  (func $nameOk (param $p i32) (param $n i32) (result i32)
    (i32.ne (call $clean (local.get $p) (local.get $n) (i32.const 0x7c00)) (i32.const 0)))
  (func $homeHtml
    (local $i i32)
    (call $header (i32.const 0))
    (call $S (i32.const 90)) (call $num (global.get $hd)) (call $S (i32.const 91))
    (if (global.get $askName) (then
      (call $S (i32.const 92)) (call $esc (i32.const 0x7a80) (global.get $nameLen)) (call $S (i32.const 93))
      (call $Sif (i32.eqz (call $nameOk (i32.const 0x7a80) (global.get $nameLen))) (i32.const 94)) (call $S (i32.const 95))))
    (call $S (i32.const 96)) (call $Sif (global.get $busy) (i32.const 94)) (call $S (i32.const 97))
    (call $S2 (global.get $busy) (i32.const 98) (i32.const 99))
    (call $S (i32.const 100)) (call $S2 (global.get $settings) (i32.const 55) (i32.const 56)) (call $S (i32.const 101))
    (if (i32.and (i32.ne (global.get $nameLen) (i32.const 0)) (i32.eqz (global.get $askName))) (then
      (call $S (i32.const 102)) (call $esc (i32.const 0x7a80) (global.get $nameLen)) (call $S (i32.const 103))))
    (call $S (i32.const 104)) (call $num (global.get $clock)) (call $S (i32.const 72)) (call $S (i32.add (i32.const 25) (global.get $clock)))
    (call $S (i32.const 105))
    (if (global.get $settings) (then
      (call $S (i32.const 106))
      (block $d (loop $l
        (br_if $d (i32.ge_s (local.get $i) (i32.const 4)))
        (call $S (i32.const 107)) (call $num (i32.add (i32.const 15) (local.get $i))) (call $S (i32.const 108))
        (call $Sif (i32.eq (global.get $clock) (local.get $i)) (i32.const 109)) (call $S (i32.const 97))
        (call $S (i32.add (i32.const 25) (local.get $i))) (call $S (i32.const 110))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $l)))
      (call $S (i32.const 111))))
    (if (i32.ge_s (global.get $err) (i32.const 0)) (then
      (call $S (i32.const 112)) (call $S (global.get $err)) (call $S (i32.const 113))))
    (call $S (i32.const 114)))
  (func $confirmName
    (local $l i32)
    (local.set $l (call $clean (i32.const 0x7a80) (global.get $nameLen) (i32.const 0x7c00)))
    (if (i32.eqz (local.get $l)) (then (return)))
    (memory.copy (i32.const 0x7a80) (i32.const 0x7c00) (local.get $l))
    (global.set $nameLen (local.get $l))
    (call $saveName (i32.const 0x7a80) (local.get $l))
    (global.set $askName (i32.const 0)))
  (func $play
    (global.set $err (i32.const -1))
    (if (i32.eqz (call $nameOk (i32.const 0x7a80) (global.get $nameLen))) (then
      (global.set $askName (i32.const 1)) (global.set $focusReq (i32.const 10)) (return)))
    (if (global.get $busy) (then (return)))
    (global.set $busy (i32.const 1))
    (global.set $wantPlay (i32.const 1))
    (global.set $wantUntil (f64.add (global.get $tnow) (f64.const 30000))))
  ;; POST /api/games, once the captcha (if any) has given its token
  (func $create
    (local $l i32)
    (global.set $wantPlay (i32.const 0))
    (local.set $l (call $clean (i32.const 0x7a80) (global.get $nameLen) (i32.const 0x7c00)))
    (global.set $o (i32.const 0xe400))
    (call $S (i32.const 36)) (call $bytes (i32.const 0x7c80) (i32.const 36))
    (call $S (i32.const 37)) (call $jesc (i32.const 0x7c00) (local.get $l))
    (call $S (i32.const 38)) (call $S (i32.add (i32.const 21) (global.get $clock)))
    (call $S (i32.const 39)) (call $jesc (i32.const 0xc000) (global.get $tokLen))
    (call $S (i32.const 40))
    (call $fetch (i32.const 2) (i32.const 1) (call $sp (i32.const 33)) (call $sl (i32.const 33))
      (i32.const 0xe400) (i32.sub (global.get $o) (i32.const 0xe400)))
    ;; each token is good once: get a fresh one ready for another try
    (if (i32.eq (global.get $cfg) (i32.const 2)) (then
      (global.set $tokLen (i32.const 0))
      (call $ts (i32.const 1) (i32.const 0) (i32.const 0) (i32.const 0)))))
  (func $homeTick
    (if (i32.and (global.get $wantPlay) (i32.ne (global.get $cfg) (i32.const 0))) (then
      (if (i32.or (i32.eq (global.get $cfg) (i32.const 1)) (i32.ne (global.get $tokLen) (i32.const 0)))
        (then (call $create))
        (else (if (f64.gt (global.get $tnow) (global.get $wantUntil)) (then
          (global.set $wantPlay (i32.const 0)) (global.set $busy (i32.const 0)) (global.set $err (i32.const 115)))))))))

  ;; ---- practice: both players on one device ----
  (func $localReset
    (memory.fill (i32.const 0x79c0) (i32.const 0) (i32.const 42))
    (global.set $lOut (i32.const 0)) (global.set $lWin (i64.const 0))
    (global.set $lShow (i32.const 0)) (global.set $lShowAt (f64.const -1)))
  ;; drop the piece to move in col; answers 1 if it went in
  (func $localPut (param $col i32) (result i32)
    (local $row i32) (local $m i64)
    (local.set $row (call $landing (i32.const 0x79c0) (local.get $col)))
    (if (i32.lt_s (local.get $row) (i32.const 0)) (then (return (i32.const 0))))
    (i32.store8 (i32.add (i32.const 0x79c0) (i32.add (i32.mul (local.get $row) (i32.const 7)) (local.get $col))) (global.get $lTurn))
    (local.set $m (call $winmask (i32.const 0x79c0) (local.get $row) (local.get $col)))
    (if (i64.ne (local.get $m) (i64.const 0))
      (then (global.set $lOut (i32.const 1)) (global.set $lWinner (global.get $lTurn)) (global.set $lWin (local.get $m)))
      (else (if (call $isFull (i32.const 0x79c0)) (then (global.set $lOut (i32.const 2))))))
    (i32.const 1))
  (func $localDrop (param $col i32)
    (local $who i32)
    (if (global.get $lOut) (then (return)))
    (local.set $who (global.get $lTurn))
    (if (i32.eqz (call $localPut (local.get $col))) (then (return)))
    (global.set $o (i32.const 0xd400))
    (call $S (i32.add (i32.const 43) (local.get $who))) (call $S (i32.const 180)) (call $num (i32.add (local.get $col) (i32.const 1))) (call $ch (i32.const 46))
    (call $say)
    (if (i32.eqz (global.get $lOut)) (then (global.set $lTurn (i32.sub (i32.const 3) (global.get $lTurn))))))
  (func $localLanded
    (if (i32.eqz (global.get $lOut)) (then (return)))
    (global.set $o (i32.const 0xd400))
    (if (i32.eq (global.get $lOut) (i32.const 1))
      (then
        (if (i32.eq (global.get $lWinner) (i32.const 1))
          (then (global.set $lScore0 (i32.add (global.get $lScore0) (i32.const 1))))
          (else (global.set $lScore1 (i32.add (global.get $lScore1) (i32.const 1)))))
        (call $S (i32.add (i32.const 43) (global.get $lWinner))) (call $S (i32.const 124)))
      (else (call $S (i32.const 181))))
    (call $say)
    (global.set $lShowAt (f64.add (global.get $tnow) (f64.const 900))))
  (func $playAgain
    (call $localReset)
    (global.set $lFirst (i32.sub (i32.const 3) (global.get $lFirst)))
    (global.set $lTurn (global.get $lFirst))
    (global.set $o (i32.const 0xd400))
    (call $S (i32.const 182)) (call $S (i32.add (i32.const 43) (global.get $lTurn))) (call $S (i32.const 183))
    (call $say))
  (func $localHtml
    (call $header (i32.const 1))
    (if (global.get $lShow) (then
      (call $S (i32.const 120)) (call $num (i32.add (global.get $hd) (i32.const 8))) (call $S (i32.const 121))
      (if (i32.eq (global.get $lOut) (i32.const 1))
        (then
          (call $S (i32.const 122)) (call $S (i32.add (i32.const 8) (global.get $lWinner))) (call $S (i32.const 123))
          (call $S (i32.add (i32.const 43) (global.get $lWinner))) (call $S (i32.const 124)))
        (else (call $S (i32.const 125))))
      (call $S (i32.const 126)))))
  ;; ?moves=4453... sets up a position (columns 1-7, red first), for testing
  (func $localMoves
    (local $n i32) (local $k i32) (local $c i32)
    (local.set $n (call $loc (i32.const 1) (i32.const 0x8000) (i32.const 512)))
    (local.set $k (call $find (i32.const 0x8000) (local.get $n) (i32.const 43)))
    (if (i32.lt_s (local.get $k) (i32.const 0)) (then (return)))
    (block $d (loop $l
      (br_if $d (i32.ge_s (local.get $k) (local.get $n)))
      (local.set $c (i32.sub (i32.load8_u (i32.add (i32.const 0x8000) (local.get $k))) (i32.const 49)))
      (br_if $d (i32.gt_u (local.get $c) (i32.const 6)))
      (br_if $d (i32.eqz (call $localPut (local.get $c))))
      (br_if $d (global.get $lOut))
      (global.set $lTurn (i32.sub (i32.const 3) (global.get $lTurn)))
      (local.set $k (i32.add (local.get $k) (i32.const 1)))
      (br $l)))
    (call $localLanded))

  ;; ---- a game at a link ----
  (func $myTurn (result i32)
    (i32.and (i32.and (i32.and (global.get $hasSnap) (i32.eq (call $phase) (i32.const 1)))
                      (i32.and (i32.lt_u (call $me) (i32.const 2)) (i32.eq (call $sb (i32.const 4)) (call $me))))
             (i32.and (i32.ne (call $sb (i32.const 5)) (i32.const 255)) (i32.eq (global.get $status) (i32.const 1)))))
  (func $send (param $n i32) (call $wssend (i32.const 0xe100) (local.get $n)))
  (func $gameDrop (param $col i32)
    (local $row i32)
    (if (i32.or (i32.eqz (call $myTurn)) (global.get $pend)) (then (return)))
    (memory.copy (i32.const 0x7a00) (i32.const 0xd030) (i32.const 42))
    (local.set $row (call $landing (i32.const 0x7a00) (local.get $col)))
    (if (i32.lt_s (local.get $row) (i32.const 0)) (then (return)))
    (i32.store8 (i32.add (i32.const 0x7a00) (i32.add (i32.mul (local.get $row) (i32.const 7)) (local.get $col))) (i32.add (call $me) (i32.const 1)))
    (global.set $pend (i32.const 1))
    (global.set $pendPly (call $moves))
    (i32.store8 (i32.const 0xe100) (i32.const 77))
    (i32.store8 (i32.const 0xe101) (local.get $col))
    (i32.store8 (i32.const 0xe102) (call $moves))
    (call $send (i32.const 3)))
  (func $openWs
    (global.set $o (i32.const 0xe100))
    (call $S (i32.const 41)) (call $bytes (i32.const 0x7cc0) (i32.const 5))
    (call $S (i32.const 42)) (call $bytes (i32.const 0x7c80) (i32.const 36))
    (global.set $wsOn (i32.const 1))
    (call $wsopen (i32.const 0xe100) (i32.sub (global.get $o) (i32.const 0xe100))))
  (func $resultTitle (param $html i32)
    (local $k i32) (local $w i32)
    (local.set $k (call $endKind)) (local.set $w (call $winner))
    (if (i32.eq (local.get $k) (i32.const 2)) (then (call $S (i32.const 125)) (return)))
    (if (i32.eq (call $me) (i32.const 255)) (then (call $nameOf (local.get $w) (local.get $html)) (call $S (i32.const 124)) (return)))
    (if (i32.eq (local.get $w) (call $me)) (then (call $S (i32.const 170)) (return)))
    (call $nameOf (local.get $w) (local.get $html)) (call $S (i32.const 171)))
  (func $onSnap (param $n i32)
    (local $p i32) (local $mv i32) (local $mover i32) (local $mine i32)
    (memory.copy (i32.const 0xd000) (i32.const 0x8000) (call $imin (local.get $n) (i32.const 1024)))
    (global.set $snapAt (global.get $tnow))
    (global.set $hasSnap (i32.const 1))
    (local.set $p (i32.const 0xd08a))
    (global.set $n0l (i32.load8_u (local.get $p))) (global.set $n0p (i32.add (local.get $p) (i32.const 1)))
    (local.set $p (i32.add (global.get $n0p) (global.get $n0l)))
    (global.set $n1l (i32.load8_u (local.get $p))) (global.set $n1p (i32.add (local.get $p) (i32.const 1)))
    (local.set $mv (call $moves))
    (if (i32.eqz (global.get $seenGame))
      (then (global.set $landed (local.get $mv)))
      (else (if (i32.ne (call $sw (i32.const 12)) (global.get $seenGame)) (then (global.set $landed (i32.const 0))))))
    (global.set $seenGame (call $sw (i32.const 12)))
    (if (global.get $pend) (then
      (if (i32.or (i32.gt_s (local.get $mv) (global.get $pendPly))
                  (i32.or (i32.ne (call $phase) (i32.const 1)) (i32.ne (call $sb (i32.const 4)) (call $me))))
        (then (global.set $pend (i32.const 0))))))
    ;; "Game 2 . Bea goes first", for a moment at the start of each game
    (if (i32.and (i32.and (i32.eq (call $phase) (i32.const 1)) (i32.eqz (local.get $mv)))
                 (i32.ne (global.get $toastFor) (call $sw (i32.const 12)))) (then
      (global.set $toastFor (call $sw (i32.const 12)))
      (local.set $mine (i32.eq (call $me) (call $sb (i32.const 3))))
      (global.set $o (i32.const 0x7e00))
      (if (i32.eq (call $sw (i32.const 12)) (i32.const 1))
        (then (call $S (i32.const 172))
          (if (local.get $mine) (then (call $S (i32.const 173))) (else (call $nameOf (call $sb (i32.const 3)) (i32.const 0)) (call $S (i32.const 174)))))
        (else (call $S (i32.const 176)) (call $num (call $sw (i32.const 12))) (call $S (i32.const 177))
          (if (local.get $mine) (then (call $S (i32.const 178))) (else (call $nameOf (call $sb (i32.const 3)) (i32.const 0)) (call $S (i32.const 174))))))
      (call $S (i32.const 175))
      (global.set $toastLen (i32.sub (global.get $o) (i32.const 0x7e00)))
      (global.set $toastUntil (f64.add (global.get $tnow) (f64.const 2600)))
      (call $put (i32.const 1) (i32.const 0x7e00) (global.get $toastLen))))
    (if (local.get $mv) (then (global.set $toastUntil (f64.const 0))))
    ;; say each move and each result aloud, for screen readers
    (if (i32.and (i32.ge_s (global.get $lastMoves) (i32.const 0)) (i32.eq (local.get $mv) (i32.add (global.get $lastMoves) (i32.const 1)))) (then
      (local.set $mover
        (if (result i32) (i32.eq (call $phase) (i32.const 2))
          (then (select (call $winner) (call $sb (i32.const 4)) (i32.ne (call $endKind) (i32.const 2))))
          (else (call $other (call $sb (i32.const 4))))))
      (global.set $o (i32.const 0xd400))
      (call $nameOf (local.get $mover) (i32.const 0)) (call $S (i32.const 179))
      (call $num (i32.add (i32.load8_u (i32.add (i32.const 0xd05a) (i32.sub (local.get $mv) (i32.const 1)))) (i32.const 1)))
      (call $ch (i32.const 46)) (call $say)))
    (global.set $lastMoves (local.get $mv))
    (if (i32.and (i32.eq (call $phase) (i32.const 2)) (i32.ne (call $endKind) (i32.const 0))) (then
      (global.set $o (i32.const 0xd400)) (call $resultTitle (i32.const 0)) (call $say)))
    ;; the tab's title
    (global.set $o (i32.const 0xe100))
    (if (call $phase)
      (then (call $nameOf (i32.const 0) (i32.const 0)) (call $S (i32.const 49)) (call $nameOf (i32.const 1) (i32.const 0)) (call $S (i32.const 50)))
      (else (call $S (i32.const 48))))
    (call $put (i32.const 2) (i32.const 0xe100) (i32.sub (global.get $o) (i32.const 0xe100))))
  (func $gameTick
    (local $k i32)
    (if (i32.and (i32.and (i32.eq (global.get $status) (i32.const 2)) (i32.eqz (global.get $wsOn)))
                 (f64.ge (global.get $tnow) (global.get $retryAt)))
      (then (call $openWs)))
    (if (i32.eqz (global.get $hasSnap)) (then (return)))
    (local.set $k (call $endKind))
    (if (i32.or (i32.ne (call $phase) (i32.const 2)) (i32.eqz (local.get $k)))
      (then (global.set $showOver (i32.const 0)) (global.set $overAt (f64.const -1)) (return)))
    (if (global.get $showOver) (then (return)))
    (if (i32.and (i32.le_u (local.get $k) (i32.const 2)) (i32.lt_s (global.get $landed) (call $moves)))
      (then (global.set $overAt (f64.const -1)) (return)))
    (if (f64.lt (global.get $overAt) (f64.const 0))
      (then (global.set $overAt (f64.add (global.get $tnow) (select (f64.const 900) (f64.const 300) (i32.eq (local.get $k) (i32.const 1)))))))
    (if (f64.ge (global.get $tnow) (global.get $overAt)) (then (global.set $showOver (i32.const 1)))))
  (func $link
    (call $bytes (i32.const 0xd600) (global.get $originLen)) (call $S (i32.const 30)) (call $bytes (i32.const 0x7cc0) (i32.const 5)))
  (func $gameHtml
    (local $me i32) (local $ph i32) (local $seat i32) (local $left i32) (local $th i32)
    (call $header (global.get $hasSnap))
    (call $S (i32.const 130)) (call $num (i32.add (global.get $hd) (i32.const 8))) (call $S (i32.const 131))
    (block $body
      (if (i32.eq (global.get $status) (i32.const 3)) (then (call $S (i32.const 132)) (br $body)))
      (if (i32.eqz (global.get $hasSnap)) (then (call $S (i32.const 133)) (br $body)))
      (local.set $me (call $me)) (local.set $ph (call $phase))
      (call $Sif (i32.eq (global.get $status) (i32.const 2)) (i32.const 134))
      (if (i32.and (i32.eqz (local.get $ph)) (i32.eqz (local.get $me)))
        (then
          (call $S (i32.const 135)) (call $link) (call $S (i32.const 136))
          (call $num (f64.lt (global.get $tnow) (global.get $copiedUntil))) (call $S (i32.const 72))
          (call $S2 (f64.lt (global.get $tnow) (global.get $copiedUntil)) (i32.const 137) (i32.const 138)) (call $S (i32.const 139))
          (call $Sif (global.get $canshare) (i32.const 140))
          (call $S (i32.const 141)) (call $clockLabel) (call $S (i32.const 142)))
        (else (if (i32.and (i32.eqz (local.get $ph)) (i32.eq (local.get $me) (i32.const 255)))
          (then
            (call $S (i32.const 143)) (call $nameOf (i32.const 0) (i32.const 1)) (call $S (i32.const 144))
            (call $esc (i32.const 0x7b00) (global.get $jnameLen)) (call $S (i32.const 145))
            (call $Sif (i32.eqz (call $nameOk (i32.const 0x7b00) (global.get $jnameLen))) (i32.const 94))
            (call $S (i32.const 146)) (call $clockLabel) (call $S (i32.const 147)))
          (else (call $Sif (i32.eq (local.get $me) (i32.const 255)) (i32.const 148))))))
      (if (f64.lt (global.get $tnow) (global.get $toastUntil)) (then
        (call $S (i32.const 149)) (call $esc (i32.const 0x7e00) (global.get $toastLen)) (call $S (i32.const 113))))
      ;; someone dropped out mid-game: how long until the win can be claimed
      (if (i32.eq (local.get $ph) (i32.const 1)) (then
        (local.set $seat (select (i32.const 0) (i32.const 1) (i32.ne (call $sd (i32.const 32)) (i32.const -1))))
        (if (i32.ne (call $sd (i32.add (i32.const 32) (i32.shl (local.get $seat) (i32.const 2)))) (i32.const -1)) (then
          (local.set $left (i32.sub (i32.const 30000) (i32.add (call $sd (i32.add (i32.const 32) (i32.shl (local.get $seat) (i32.const 2))))
            (i32.trunc_sat_f64_s (f64.sub (global.get $tnow) (global.get $snapAt))))))
          (call $S (i32.const 150)) (call $S (i32.const 151)) (call $nameOf (local.get $seat) (i32.const 1))
          (if (i32.gt_s (local.get $left) (i32.const 0))
            (then (call $S (i32.const 152)) (call $num (i32.div_s (i32.add (local.get $left) (i32.const 999)) (i32.const 1000))) (call $S (i32.const 153)))
            (else (if (i32.and (i32.lt_u (local.get $me) (i32.const 2)) (i32.ne (local.get $seat) (local.get $me)))
              (then (call $S (i32.const 154)))
              (else (call $S (i32.const 155))))))
          (call $S (i32.const 156))))))
      (if (global.get $showOver) (then
        (call $S (i32.const 157))
        (if (i32.ne (call $endKind) (i32.const 2)) (then
          (call $S (i32.const 122)) (call $S (i32.add (i32.const 9) (call $winner))) (call $S (i32.const 123))))
        (call $resultTitle (i32.const 1)) (call $S (i32.const 158))
        (if (i32.eq (call $endKind) (i32.const 3)) (then
          (call $S (i32.const 159))
          (if (i32.eq (call $other (call $winner)) (local.get $me))
            (then (call $S (i32.const 160)))
            (else (call $nameOf (call $other (call $winner)) (i32.const 1)) (call $S (i32.const 161))))
          (call $S (i32.const 113))))
        (if (i32.eq (call $endKind) (i32.const 4)) (then
          (call $S (i32.const 159)) (call $nameOf (call $other (call $winner)) (i32.const 1)) (call $S (i32.const 162)) (call $S (i32.const 113))))
        (if (i32.lt_u (local.get $me) (i32.const 2)) (then
          (local.set $th (call $other (local.get $me)))
          (if (call $sb (i32.add (i32.const 20) (local.get $me)))
            (then (call $S (i32.const 163)) (call $nameOf (local.get $th) (i32.const 1)) (call $S (i32.const 164)))
            (else
              (call $S (i32.const 165))
              (if (call $sb (i32.add (i32.const 20) (local.get $th)))
                (then (call $nameOf (local.get $th) (i32.const 1)) (call $S (i32.const 166)))
                (else (call $S (i32.const 167))))
              (call $S (i32.const 168))))))
        (call $S (i32.const 156))))
      (if (f64.lt (global.get $tnow) (global.get $noticeUntil)) (then
        (call $S (i32.const 169)) (call $esc (i32.const 0x7e80) (global.get $noticeLen)) (call $S (i32.const 113)))))
    (call $S (i32.const 53)))
  (func $join
    (local $l i32)
    (local.set $l (call $clean (i32.const 0x7b00) (global.get $jnameLen) (i32.const 0xe101)))
    (if (i32.eqz (local.get $l)) (then (return)))
    (call $saveName (i32.const 0x7b00) (global.get $jnameLen))
    (i32.store8 (i32.const 0xe100) (i32.const 74))
    (call $send (i32.add (local.get $l) (i32.const 1))))
  (func $sendByte (param $b i32)
    (i32.store8 (i32.const 0xe100) (local.get $b)) (call $send (i32.const 1)))

  ;; ---- the router: /, /local, /g/<code> ----
  (func $isCodeChar (param $c i32) (result i32)
    (local $i i32)
    (block $d (loop $l
      (br_if $d (i32.ge_s (local.get $i) (i32.const 31)))
      (if (i32.eq (i32.load8_u (i32.add (call $sp (i32.const 189)) (local.get $i))) (local.get $c)) (then (return (i32.const 1))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (i32.const 0))
  (func $go (param $s i32)
    (call $nav (call $sp (local.get $s)) (call $sl (local.get $s)))
    (call $route))
  (func $route (export "route")
    (local $n i32) (local $i i32) (local $c i32) (local $ok i32)
    (if (global.get $wsOn) (then (global.set $wsOn (i32.const 0)) (call $wsclose)))
    (if (i32.and (i32.eqz (global.get $route)) (i32.eq (global.get $cfg) (i32.const 2)))
      (then (call $ts (i32.const 2) (i32.const 0) (i32.const 0) (i32.const 0))))
    (global.set $aim (i32.const -1)) (global.set $fresh (i32.const 1)) (global.set $full (i32.const 1))
    (global.set $uiHash (i32.const 0)) (global.set $switched (i32.const 0))
    (local.set $n (call $loc (i32.const 0) (i32.const 0x8000) (i32.const 256)))
    (if (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 29)) (then
      (global.set $route (i32.const 1))
      (call $localReset)
      (global.set $lFirst (i32.const 1)) (global.set $lTurn (i32.const 1))
      (global.set $lScore0 (i32.const 0)) (global.set $lScore1 (i32.const 0))
      (call $localMoves)
      (call $put (i32.const 2) (call $sp (i32.const 47)) (call $sl (i32.const 47)))
      (return)))
    (if (i32.and (i32.ge_s (local.get $n) (i32.const 3))
                 (call $eq (i32.const 0x8000) (i32.const 3) (call $sp (i32.const 30)) (i32.const 3))) (then
      (global.set $route (i32.const 2))
      (local.set $ok (i32.eq (local.get $n) (i32.const 8)))
      (local.set $i (i32.const 0))
      (block $d (loop $l
        (br_if $d (i32.ge_s (local.get $i) (i32.const 5)))
        (local.set $c (i32.load8_u (i32.add (i32.const 0x8003) (local.get $i))))
        (if (i32.and (i32.ge_u (local.get $c) (i32.const 65)) (i32.le_u (local.get $c) (i32.const 90)))
          (then (local.set $c (i32.or (local.get $c) (i32.const 32)))))
        (i32.store8 (i32.add (i32.const 0x7cc0) (local.get $i)) (local.get $c))
        (local.set $ok (i32.and (local.get $ok) (call $isCodeChar (local.get $c))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $l)))
      (global.set $hasSnap (i32.const 0)) (global.set $pend (i32.const 0)) (global.set $seenGame (i32.const 0))
      (global.set $lastMoves (i32.const -1)) (global.set $toastFor (i32.const 0)) (global.set $toastUntil (f64.const 0))
      (global.set $showOver (i32.const 0)) (global.set $overAt (f64.const -1)) (global.set $retry (i32.const 0))
      (global.set $noticeUntil (f64.const 0)) (global.set $copiedUntil (f64.const 0))
      (memory.copy (i32.const 0x7b00) (i32.const 0x7b80) (global.get $snameLen))
      (global.set $jnameLen (global.get $snameLen))
      (call $put (i32.const 2) (call $sp (i32.const 48)) (call $sl (i32.const 48)))
      (if (local.get $ok)
        (then (global.set $status (i32.const 0)) (call $openWs))
        (else (global.set $status (i32.const 3))))
      (return)))
    (global.set $route (i32.const 0))
    (global.set $askName (i32.eqz (global.get $snameLen)))
    (memory.copy (i32.const 0x7a80) (i32.const 0x7b80) (global.get $snameLen))
    (global.set $nameLen (global.get $snameLen))
    (global.set $busy (i32.const 0)) (global.set $err (i32.const -1)) (global.set $wantPlay (i32.const 0))
    (if (i32.eq (global.get $cfg) (i32.const 2)) (then (global.set $tsReq (i32.const 1)) (global.set $tokLen (i32.const 0))))
    (call $put (i32.const 2) (call $sp (i32.const 46)) (call $sl (i32.const 46))))

  ;; ---- a frame ----
  (global $clk (mut i32) (i32.const -1))
  (func (export "frame") (param $t f64)
    (local $h i32) (local $c i32)
    (global.set $tnow (local.get $t))
    (global.set $hd (call $q (i32.const 0)))
    (if (i32.eqz (global.get $route))
      (then
        (global.set $hero (call $q (i32.const 1)))
        (call $homeTick)
        (global.set $bPtr (i32.const 0x7a40)) (global.set $bTurn (i32.const 1)) (global.set $bInter (i32.const 0))
        (global.set $bHasWin (i32.const 0)) (global.set $bWin (i64.const 0))
        (call $layout (i32.add (i32.add (global.get $hd) (global.get $hero)) (i32.const 12)) (i32.const 24)))
      (else
        (if (i32.eq (global.get $route) (i32.const 1))
          (then
            (if (i32.and (f64.ge (global.get $lShowAt) (f64.const 0)) (f64.ge (global.get $tnow) (global.get $lShowAt)))
              (then (global.set $lShow (i32.const 1)) (global.set $lShowAt (f64.const -1))))
            (global.set $bPtr (i32.const 0x79c0)) (global.set $bTurn (global.get $lTurn))
            (global.set $bInter (i32.eqz (global.get $lOut)))
            (global.set $bHasWin (i32.eq (global.get $lOut) (i32.const 1))) (global.set $bWin (global.get $lWin)))
          (else
            (call $gameTick)
            (global.set $bPtr (select (i32.const 0x7a00) (i32.const 0xd030) (global.get $pend)))
            (global.set $bTurn (i32.add (call $sb (i32.const 4)) (i32.const 1)))
            (global.set $bInter (i32.and (call $myTurn) (i32.eqz (global.get $pend))))
            (global.set $bHasWin (i32.and (global.get $hasSnap) (i32.eq (call $endKind) (i32.const 1))))
            (global.set $bWin (i64.load (i32.const 0xd028)))))
        (call $layout (i32.add (global.get $hd) (i32.const 8)) (i32.const 24))))
    ;; no board until the first snapshot of a game arrives
    (if (i32.and (i32.eq (global.get $route) (i32.const 2)) (i32.eqz (global.get $hasSnap)))
      (then (memory.fill (i32.const 0xd030) (i32.const 0) (i32.const 42)) (global.set $bInter (i32.const 0))))
    (call $boardFrame)
    (local.set $c (i32.and (global.get $bInter) (i32.eqz (global.get $bHasWin))))
    (if (i32.ne (local.get $c) (global.get $clk)) (then
      (global.set $clk (local.get $c))
      (call $put (i32.const 7) (call $sp (i32.const 87)) (i32.mul (local.get $c) (call $sl (i32.const 87))))))
    ;; the overlay: rebuilt every frame, handed over only when it changed
    (global.set $o (i32.const 0x10000))
    (if (i32.eqz (global.get $route)) (then (call $homeHtml)))
    (if (i32.eq (global.get $route) (i32.const 1)) (then (call $localHtml)))
    (if (i32.eq (global.get $route) (i32.const 2)) (then (call $gameHtml)))
    (local.set $h (call $fnv (i32.const 0x10000) (i32.sub (global.get $o) (i32.const 0x10000))))
    (if (i32.ne (local.get $h) (global.get $uiHash)) (then
      (global.set $uiHash (local.get $h))
      (call $put (i32.const 0) (i32.const 0x10000) (i32.sub (global.get $o) (i32.const 0x10000)))))
    (if (global.get $focusReq) (then (call $focus (global.get $focusReq) (i32.const 0)) (global.set $focusReq (i32.const 0))))
    (if (i32.and (i32.eqz (global.get $route)) (global.get $tsReq)) (then
      (global.set $tsReq (i32.const 0))
      (call $ts (i32.const 0) (i32.const 0x7cd0) (global.get $skLen) (global.get $theme)))))

  ;; ---- events from the kernel ----
  (func (export "resize") (param $w i32) (param $h i32)
    (global.set $cssw (local.get $w)) (global.set $cssh (local.get $h)) (global.set $full (i32.const 1)))
  (func (export "scheme") (param $light i32)
    (global.set $syslight (local.get $light)) (call $applyTheme))
  (func (export "pmove") (param $x f64) (param $y f64)
    (global.set $aim (call $columnAt (local.get $x))))
  (func (export "pleave") (param $mouse i32)
    (if (local.get $mouse) (then (global.set $aim (i32.const -1)))))
  (func (export "pup") (param $x f64) (param $button i32) (param $mouse i32)
    (local $col i32)
    (if (local.get $button) (then (return)))
    (local.set $col (call $columnAt (local.get $x)))
    (global.set $aim (local.get $col))
    (call $choose (local.get $col))
    (if (i32.eqz (local.get $mouse)) (then (global.set $aim (i32.const -1)))))
  ;; a key, its name at 0x8000; a = the data-a of where it was pressed (-1:
  ;; the board). Answers 1 when the kernel should swallow it.
  (func (export "key") (param $a i32) (param $n i32) (result i32)
    (local $cur i32) (local $c i32)
    (if (i32.eq (local.get $a) (i32.const 10)) (then
      (if (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 129)) (then (call $confirmName) (return (i32.const 1))))
      (if (i32.and (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 118)) (i32.ne (global.get $snameLen) (i32.const 0))) (then
        (memory.copy (i32.const 0x7a80) (i32.const 0x7b80) (global.get $snameLen))
        (global.set $nameLen (global.get $snameLen)) (global.set $askName (i32.const 0))))
      (return (i32.const 0))))
    (if (i32.eq (local.get $a) (i32.const 23)) (then
      (if (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 129)) (then (call $join) (return (i32.const 1))))
      (return (i32.const 0))))
    (if (i32.ne (local.get $a) (i32.const -1)) (then (return (i32.const 0))))
    (local.set $cur (select (i32.const 3) (global.get $aim) (i32.lt_s (global.get $aim) (i32.const 0))))
    (if (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 119))
      (then (global.set $aim (select (i32.const 0) (i32.sub (local.get $cur) (i32.const 1)) (i32.eqz (local.get $cur)))) (return (i32.const 1))))
    (if (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 127))
      (then (global.set $aim (select (i32.const 6) (i32.add (local.get $cur) (i32.const 1)) (i32.eq (local.get $cur) (i32.const 6)))) (return (i32.const 1))))
    (if (i32.or (i32.or (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 129)) (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 128)))
                (call $eqS (i32.const 0x8000) (local.get $n) (i32.const 188)))
      (then (global.set $aim (local.get $cur)) (call $choose (local.get $cur)) (return (i32.const 1))))
    (if (i32.eq (local.get $n) (i32.const 1)) (then
      (local.set $c (i32.sub (i32.load8_u (i32.const 0x8000)) (i32.const 49)))
      (if (i32.le_u (local.get $c) (i32.const 6)) (then
        (global.set $aim (local.get $c)) (call $choose (local.get $c)) (return (i32.const 1))))))
    (i32.const 0))
  (func (export "input") (param $a i32) (param $n i32)
    (local.set $n (call $imin (local.get $n) (i32.const 120)))
    (if (i32.eq (local.get $a) (i32.const 10)) (then
      (memory.copy (i32.const 0x7a80) (i32.const 0x8000) (local.get $n)) (global.set $nameLen (local.get $n))))
    (if (i32.eq (local.get $a) (i32.const 23)) (then
      (memory.copy (i32.const 0x7b00) (i32.const 0x8000) (local.get $n)) (global.set $jnameLen (local.get $n)))))
  ;; a click on an element with data-a; answers 1 to stop the browser's own action
  (func (export "click") (param $a i32) (result i32)
    (if (i32.eq (local.get $a) (i32.const 2)) (then (call $go (i32.const 31)) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 19)) (then (call $go (i32.const 29)) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 3)) (then
      (global.set $symbols (i32.xor (global.get $symbols) (i32.const 1)))
      (call $lsSet (i32.const 17) (call $sp (i32.sub (i32.const 89) (global.get $symbols))) (i32.const 1))
      (call $putSymbols) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 4)) (then
      (global.set $chosen (i32.eqz (global.get $theme)))
      (call $lsSet (i32.const 16) (call $sp (i32.add (i32.const 11) (global.get $chosen))) (call $sl (i32.add (i32.const 11) (global.get $chosen))))
      (global.set $switched (i32.const 1))
      (call $applyTheme) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 11)) (then (call $confirmName) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 12)) (then (call $play) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 13)) (then (global.set $settings (i32.eqz (global.get $settings))) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 14)) (then (global.set $askName (i32.const 1)) (global.set $focusReq (i32.const 10)) (return (i32.const 1))))
    (if (i32.and (i32.ge_u (local.get $a) (i32.const 15)) (i32.le_u (local.get $a) (i32.const 18))) (then
      (global.set $clock (i32.sub (local.get $a) (i32.const 15)))
      (call $lsSet (i32.const 20) (call $sp (i32.add (i32.const 21) (global.get $clock))) (call $sl (i32.add (i32.const 21) (global.get $clock))))
      (return (i32.const 0))))
    (if (i32.eq (local.get $a) (i32.const 20)) (then (call $focus (i32.const 20) (i32.const 1)) (return (i32.const 0))))
    (if (i32.eq (local.get $a) (i32.const 21)) (then
      (global.set $o (i32.const 0xe100)) (call $link)
      (call $clip (i32.const 0xe100) (i32.sub (global.get $o) (i32.const 0xe100)))
      (global.set $copiedUntil (f64.add (global.get $tnow) (f64.const 2000))) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 22)) (then
      (global.set $o (i32.const 0xe100)) (call $link)
      (call $share (call $sp (i32.const 187)) (call $sl (i32.const 187)) (i32.const 0xe100) (i32.sub (global.get $o) (i32.const 0xe100)))
      (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 24)) (then (call $join) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 25)) (then (call $sendByte (i32.const 67)) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 26)) (then (call $sendByte (i32.const 82)) (return (i32.const 1))))
    (if (i32.eq (local.get $a) (i32.const 27)) (then (call $playAgain) (return (i32.const 1))))
    (i32.const 0))
  (func (export "wsopen")
    (global.set $status (i32.const 1)) (global.set $retry (i32.const 0)))
  (func (export "wsmsg") (param $n i32)
    (local $k i32)
    (if (i32.ne (global.get $route) (i32.const 2)) (then (return)))
    (local.set $k (i32.load8_u (i32.const 0x8000)))
    (if (i32.and (i32.eq (local.get $k) (i32.const 83)) (i32.ge_s (local.get $n) (i32.const 140)))
      (then (if (i32.ne (global.get $status) (i32.const 3)) (then (global.set $status (i32.const 1)))) (call $onSnap (local.get $n)) (return)))
    (if (i32.eq (local.get $k) (i32.const 69)) (then
      (if (i32.eq (i32.load8_u (i32.const 0x8001)) (i32.const 1)) (then (global.set $status (i32.const 3)) (return)))
      (global.set $noticeLen (call $imin (i32.const 256) (i32.sub (local.get $n) (i32.const 2))))
      (memory.copy (i32.const 0x7e80) (i32.const 0x8002) (global.get $noticeLen))
      (global.set $noticeUntil (f64.add (global.get $tnow) (f64.const 3000)))
      (global.set $pend (i32.const 0)))))
  ;; the line dropped: try again, backing off to five seconds
  (func (export "wsclose") (param $code i32)
    (global.set $wsOn (i32.const 0))
    (if (i32.or (i32.ne (global.get $route) (i32.const 2)) (i32.eq (global.get $status) (i32.const 3))) (then (return)))
    (if (i32.eq (local.get $code) (i32.const 4404)) (then (global.set $status (i32.const 3)) (return)))
    (global.set $status (i32.const 2))
    (global.set $retryAt (f64.add (global.get $tnow)
      (f64.convert_i32_s (call $imin (i32.const 5000) (i32.shl (i32.const 400) (call $imin (global.get $retry) (i32.const 8)))))))
    (global.set $retry (i32.add (global.get $retry) (i32.const 1))))
  (func (export "fetched") (param $tag i32) (param $status i32) (param $n i32)
    (local $k i32) (local $e i32)
    (if (i32.eq (local.get $tag) (i32.const 1)) (then
      (global.set $cfg (i32.const 1))
      (if (i32.ne (local.get $status) (i32.const 200)) (then (return)))
      (local.set $k (call $find (i32.const 0x8000) (local.get $n) (i32.const 34)))
      (if (i32.lt_s (local.get $k) (i32.const 0)) (then (return)))
      (local.set $e (local.get $k))
      (block $d (loop $l
        (br_if $d (i32.ge_s (local.get $e) (local.get $n)))
        (br_if $d (i32.eq (i32.load8_u (i32.add (i32.const 0x8000) (local.get $e))) (i32.const 34)))
        (local.set $e (i32.add (local.get $e) (i32.const 1)))
        (br $l)))
      (global.set $skLen (call $imin (i32.const 120) (i32.sub (local.get $e) (local.get $k))))
      (memory.copy (i32.const 0x7cd0) (i32.add (i32.const 0x8000) (local.get $k)) (global.get $skLen))
      (global.set $cfg (i32.const 2))
      (global.set $tsReq (i32.eqz (global.get $route)))
      (return)))
    (if (i32.ne (global.get $route) (i32.const 0)) (then (return)))
    (if (i32.eq (local.get $status) (i32.const 403)) (then
      (global.set $err (i32.const 116)) (global.set $busy (i32.const 0)) (return)))
    (local.set $k (call $find (i32.const 0x8000) (local.get $n) (i32.const 35)))
    (if (i32.or (i32.ne (local.get $status) (i32.const 200)) (i32.lt_s (local.get $k) (i32.const 0))) (then
      (global.set $err (i32.const 117)) (global.set $busy (i32.const 0)) (return)))
    (call $saveName (i32.const 0x7a80) (global.get $nameLen))
    (global.set $o (i32.const 0xe100))
    (call $S (i32.const 30)) (call $bytes (i32.add (i32.const 0x8000) (local.get $k)) (i32.const 5))
    (call $nav (i32.const 0xe100) (i32.sub (global.get $o) (i32.const 0xe100)))
    (call $route))
  (func (export "token") (param $n i32)
    (global.set $tokLen (call $imax (i32.const 0) (call $imin (local.get $n) (i32.const 4000))))
    (memory.copy (i32.const 0xc000) (i32.const 0x8000) (global.get $tokLen)))

  ;; ---- boot ----
  (func (export "init")
    (local $p i32) (local $i i32) (local $s i32) (local $n i32)
    ;; index the string table: (ptr, len) for each NUL-terminated string
    (local.set $p (i32.const 0x400))
    (block $d (loop $l
      (local.set $s (local.get $p))
      (block $e (loop $m
        (br_if $e (i32.eqz (i32.load8_u (local.get $p))))
        (local.set $p (i32.add (local.get $p) (i32.const 1)))
        (br $m)))
      (br_if $d (i32.eq (local.get $p) (local.get $s)))
      (i32.store (i32.add (i32.const 0x7000) (i32.shl (local.get $i) (i32.const 3))) (local.get $s))
      (i32.store offset=4 (i32.add (i32.const 0x7000) (i32.shl (local.get $i) (i32.const 3))) (i32.sub (local.get $p) (local.get $s)))
      (local.set $p (i32.add (local.get $p) (i32.const 1)))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_s (local.get $i) (i32.const 256)))))
    ;; the Bayer thresholds, (v + 0.5) / 16
    (local.set $i (i32.const 0))
    (block $d (loop $l
      (br_if $d (i32.ge_s (local.get $i) (i32.const 16)))
      (f32.store (i32.add (i32.const 0x78c0) (i32.shl (local.get $i) (i32.const 2)))
        (f32.div (f32.add (f32.convert_i32_u (i32.load8_u (i32.add (i32.const 0x300) (local.get $i)))) (f32.const 0.5)) (f32.const 16)))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    ;; the home page's demo: a game in progress
    (i32.store8 (i32.const 0x7a66) (i32.const 1)) (i32.store8 (i32.const 0x7a65) (i32.const 2))
    (i32.store8 (i32.const 0x7a5f) (i32.const 2)) (i32.store8 (i32.const 0x7a67) (i32.const 1))
    (i32.store8 (i32.const 0x7a60) (i32.const 1)) (i32.store8 (i32.const 0x7a64) (i32.const 2))
    (i32.store8 (i32.const 0x7a58) (i32.const 1)) (i32.store8 (i32.const 0x7a5e) (i32.const 2))
    ;; what this device remembers
    (local.set $n (call $lsGet (i32.const 16) (i32.const 0xe000) (i32.const 16)))
    (if (call $eqS (i32.const 0xe000) (local.get $n) (i32.const 11)) (then (global.set $chosen (i32.const 0))))
    (if (call $eqS (i32.const 0xe000) (local.get $n) (i32.const 12)) (then (global.set $chosen (i32.const 1))))
    (local.set $n (call $lsGet (i32.const 17) (i32.const 0xe000) (i32.const 16)))
    (global.set $symbols (call $eqS (i32.const 0xe000) (local.get $n) (i32.const 88)))
    (local.set $n (call $lsGet (i32.const 20) (i32.const 0xe000) (i32.const 16)))
    (local.set $i (i32.const 0))
    (block $d (loop $l
      (br_if $d (i32.ge_s (local.get $i) (i32.const 4)))
      (if (call $eqS (i32.const 0xe000) (local.get $n) (i32.add (i32.const 21) (local.get $i))) (then (global.set $clock (local.get $i))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (local.set $n (call $lsGet (i32.const 18) (i32.const 0xe000) (i32.const 512)))
    (global.set $snameLen (call $clean (i32.const 0xe000) (local.get $n) (i32.const 0x7b80)))
    ;; the player id: 36 of [0-9a-f-], or a fresh random v4 one
    (local.set $n (call $lsGet (i32.const 19) (i32.const 0x7c80) (i32.const 40)))
    (local.set $p (i32.eq (local.get $n) (i32.const 36)))
    (local.set $i (i32.const 0))
    (block $d (loop $l
      (br_if $d (i32.ge_s (local.get $i) (i32.const 36)))
      (local.set $s (i32.or (i32.load8_u (i32.add (i32.const 0x7c80) (local.get $i))) (i32.const 32)))
      (local.set $p (i32.and (local.get $p) (i32.or (i32.or (i32.eq (local.get $s) (i32.const 45))
        (i32.and (i32.ge_u (local.get $s) (i32.const 48)) (i32.le_u (local.get $s) (i32.const 57))))
        (i32.and (i32.ge_u (local.get $s) (i32.const 97)) (i32.le_u (local.get $s) (i32.const 102))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (if (i32.eqz (local.get $p)) (then
      (call $rand (i32.const 0xe000) (i32.const 16))
      (i32.store8 (i32.const 0xe006) (i32.or (i32.and (i32.load8_u (i32.const 0xe006)) (i32.const 0x0f)) (i32.const 0x40)))
      (i32.store8 (i32.const 0xe008) (i32.or (i32.and (i32.load8_u (i32.const 0xe008)) (i32.const 0x3f)) (i32.const 0x80)))
      (global.set $o (i32.const 0x7c80))
      (local.set $i (i32.const 0))
      (block $d (loop $l
        (br_if $d (i32.ge_s (local.get $i) (i32.const 16)))
        (if (i32.or (i32.or (i32.eq (local.get $i) (i32.const 4)) (i32.eq (local.get $i) (i32.const 6)))
                    (i32.or (i32.eq (local.get $i) (i32.const 8)) (i32.eq (local.get $i) (i32.const 10))))
          (then (call $ch (i32.const 45))))
        (call $hex2 (i32.load8_u (i32.add (i32.const 0xe000) (local.get $i))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $l)))
      (call $lsSet (i32.const 19) (i32.const 0x7c80) (i32.const 36))))
    (global.set $reduced (call $q (i32.const 2)))
    (global.set $syslight (call $q (i32.const 3)))
    (global.set $canshare (call $q (i32.const 4)))
    (global.set $originLen (call $loc (i32.const 2) (i32.const 0xd600) (i32.const 250)))
    (call $inks)
    (call $applyTheme)
    (call $putSymbols)
    (call $fetch (i32.const 1) (i32.const 0) (call $sp (i32.const 32)) (call $sl (i32.const 32)) (i32.const 0) (i32.const 0))
    (call $route)
    (call $log (call $sp (i32.const 190)) (call $sl (i32.const 190))))
)
