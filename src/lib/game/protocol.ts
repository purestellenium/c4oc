/* What the browser and the game server say to each other, and the settings
   they share. The server is the authority: the browser asks (join, move,
   rematch, claim) and the server answers with the whole game as it now is
   (a Snapshot), to everyone in it, after every change. */

import type { Cell } from './rules.ts';

/** A seat at the table. Seat 0 (the game's creator) plays red, seat 1 yellow. */
export type Seat = 0 | 1;

export const pieceOf = (seat: Seat) => (seat + 1) as 1 | 2;

export type ClockSpec =
	| { kind: 'none' }
	| { kind: 'move'; seconds: number }
	| { kind: 'total'; minutes: number; increment: number };

export const CLOCKS = {
	none: { label: 'No clock', spec: { kind: 'none' } },
	move30: { label: '30s per move', spec: { kind: 'move', seconds: 30 } },
	'3+2': { label: '3 min + 2s', spec: { kind: 'total', minutes: 3, increment: 2 } },
	'5+3': { label: '5 min + 3s', spec: { kind: 'total', minutes: 5, increment: 3 } }
} as const satisfies Record<string, { label: string; spec: ClockSpec }>;

export type ClockId = keyof typeof CLOCKS;
export const DEFAULT_CLOCK: ClockId = '3+2';
export const isClockId = (id: unknown): id is ClockId => typeof id === 'string' && id in CLOCKS;

/** How long a player who drops out mid-game has to come back before the
 *  other may claim the win. */
export const GRACE_MS = 30_000;

export const NAME_MAX = 20;

/** A display name, cleaned: no control characters, single spaces, at most
 *  NAME_MAX characters. Empty when nothing usable is left. */
export function cleanName(raw: unknown): string {
	if (typeof raw !== 'string') return '';
	return [...raw.replace(/[\p{C}]/gu, '').replace(/\s+/g, ' ').trim()].slice(0, NAME_MAX).join('').trim();
}

/** Game codes: five characters, with look-alikes (0/o, 1/l/i) left out. */
export const CODE_ALPHABET = 'abcdefghjkmnpqrstuvwxyz23456789';
export const isCode = (code: unknown): code is string =>
	typeof code === 'string' && /^[abcdefghjkmnpqrstuvwxyz23456789]{5}$/.test(code);

export type PlayerView = { name: string; connected: boolean };

export type GameEnd =
	| { kind: 'win'; winner: Seat; cells: number[] }
	| { kind: 'draw' }
	| { kind: 'timeout'; winner: Seat }
	| { kind: 'abandon'; winner: Seat };

export type Snapshot = {
	code: string;
	/** Your seat, or null if you are watching. */
	seat: Seat | null;
	players: [PlayerView | null, PlayerView | null];
	spectators: number;
	/** waiting: for a second player; playing; over: this game has ended. */
	phase: 'waiting' | 'playing' | 'over';
	/** Which game of the series this is, from 1. */
	game: number;
	/** Who moved first this game. */
	first: Seat;
	turn: Seat;
	board: Cell[];
	/** Every column played this game, in order. */
	moves: number[];
	end: GameEnd | null;
	score: [number, number];
	clock: ClockSpec;
	/** Time left for each seat at serverNow, in ms; null without a clock. */
	remaining: [number, number] | null;
	/** Whose clock is running at serverNow: null when none is (paused, over, waiting). */
	ticking: Seat | null;
	rematch: [boolean, boolean];
	/** When each seat dropped out mid-game (server ms), or null. */
	absentSince: [number | null, number | null];
	serverNow: number;
};

export type ClientMessage =
	| { t: 'join'; name: string }
	| { t: 'move'; col: number; ply: number }
	| { t: 'rematch' }
	| { t: 'claim' };

export type ServerMessage =
	| { t: 'state'; s: Snapshot }
	| { t: 'error'; code: 'not-found' | 'invalid' | 'full'; message: string };

/** `captcha`: a Turnstile token, when the server asks for one. */
export type CreateRequest = { pid: string; name: string; clock: ClockId; captcha?: string };
export type CreateResponse = { code: string };

/** A player's id: random, kept on their device, and only ever sent to the server. */
export const isPid = (pid: unknown): pid is string =>
	typeof pid === 'string' && /^[0-9a-f-]{36}$/i.test(pid);
