# c4oc — plan

Connect 4 with super nice visuals and instant online multiplayer. Classic rules (7×6, four in a row); all the "crack" is in feel, looks, and speed-to-play.

Visual mockups: https://claude.ai/artifact/91wyuQ21VCutVKYKWho1ge (artboards A "Warm Night" and C "Paper" are the locked looks).

## Look

- **Style:** printed depth, in the manner of hackclub/phantom's spinning wheel (`src/lib/components/pass/wheel.gl.ts` in that repo). Each part is flat paint with a gentle light falloff from an upper-left light, a light edge line where it faces the light and a dark one where it turns away, and flat offset cast shadows. The board's front shadows the pieces sitting in its holes.
- **Pieces:** ridged checkers (outer rim, a soft dithered fold, a recessed face).
- **Pixels:** fine, 2px cells (board drawn at 256×240 logical px, scaled up without smoothing).
- **Color:** a 4×4 Bayer dither over an 8-step ramp per ink. Ramps run from a warm plum (`#3a3142`) through the ink to cream (`#f6efe3`), with no true black. Edge lines feather over about 2px.
  - Inks: board blue `#2f6fd8`, red `#e2493f`, yellow `#f2c33a`.
- **Themes:** follow the system light/dark setting, with a remembered toggle to override it.
  - **Warm Night** (dark): page ink `#6f6872`, page light about 0.20, shadow ×0.70, edge strength 0.85.
  - **Paper** (light): page ink `#b9a9b4`, page light about 0.90, shadow ×0.80, edge strength 0.80.
- **UI font:** Geist Pixel, Square style (Vercel, SIL OFL), vendored in `asm/assets/`. It has one weight, so no faux bold.
- **Accessibility:** optional pressed-in symbols on pieces (off by default).

## Feel

- **Aiming:** your piece hovers above the column under your cursor or finger, with a dithered ghost where it would land. Click or tap to drop.
- **Drop:** gravity fall, a small bounce, and the piece passes behind the board's front face.
- **Win:** soft but satisfying. The winning four glow and pulse, the rest of the board dims, a soft shockwave ripples out from the board, then a small result card.
- **Sound:** soft tactile effects (plastic clacks, a thunk on landing, a warm chime on a win) plus an optional lo-fi background loop.

## Multiplayer (v1: play a friend by link)

- **Homepage:** one big "Play a friend" button. It creates a game, copies the link and shows a waiting screen with the link and share options. Settings (the clock) sit behind a gear.
- **Link:** a short random code, e.g. `/g/k7f2q`.
- **Guests:** asked for a name when they join.
- **First move:** a random coin flip for game 1, then alternating on each rematch.
- **Clock:** the creator picks none, a per-move timer or a total clock plus increment. The default is **3 min + 2s**. Running out of time loses the game.
- **Rematch:** both players press Rematch at the same link. A running series score (e.g. 3–2) stays until someone leaves.
- **Spectators:** a third visitor or later watches live, read-only. Players see a viewer count.
- **Disconnects:** the game pauses, and reopening the link within **30s** restores it. After that, the remaining player can claim the win or keep waiting.
- **Chat:** none. No emotes either.
- **AI opponent:** not in v1.

## Accounts (Hack Club Auth, optional)

Guests can play instantly. Signing in gives:

- a W/L/D record
- match history
- move-by-move replays (shareable)
- a public profile page

## Ranked (later)

- Glicko-2 rating, shown as a single number.
- Clock: **3 min + 3s** (total plus increment). Running out of time loses the game.
- Signed-in players only.
- Matchmaking queue and leaderboards.

## Tech

- **Frontend:** SvelteKit + TypeScript.
- **Board:** a WebGL2 fragment shader drawing the whole scene at 2px cells, ported from the mockup's Canvas 2D renderer.
- **Realtime:** the x86-64 server in `asm/server.asm` is authoritative. It owns game state, validates every move, and syncs players and spectators. It later handles matchmaking and ratings.
- **Data:** Postgres (accounts, games, moves, ratings).
- **Hosting:** Hack Club Nest.

## Milestones

1. **Board:** WebGL2 renderer with both themes, hover and ghost, drop physics, win effect. Local hot-seat play only, for testing.
2. **Friend multiplayer:** WebSocket server, invite links, name on join, coin flip, clocks, rematch plus score, spectators, reconnect and the 30s grace period.
3. **Polish:** sound and the lo-fi loop, colorblind symbols, mobile layout, deploy to Nest.
4. **Accounts:** Hack Club Auth, Postgres, record, history, replays, profile pages.
5. **Ranked:** matchmaking, Glicko-2, ranked clock, leaderboards.
