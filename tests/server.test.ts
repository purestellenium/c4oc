import { after, before, describe, test } from 'node:test';
import { spawn, type ChildProcess } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { expect } from './expect.ts';

/* The assembly server, from the outside: spawn asm/build/c4oc (build it
   first with `make -C asm`) on a port the kernel picks, and talk to it the
   way the browser does, in the binary protocol of asm/PROTOCOL.md. */

const BIN = new URL('../asm/build/c4oc', import.meta.url).pathname;

const A = '00000000-0000-4000-8000-00000000000a';
const B = '00000000-0000-4000-8000-00000000000b';
const C = '00000000-0000-4000-8000-00000000000c';

let proc: ChildProcess;
let base = '';

before(async () => {
	const env: Record<string, string> = { PORT: '0', HOST: '127.0.0.1' };
	proc = spawn(BIN, [], { env, stdio: ['ignore', 'pipe', 'inherit'] });
	let text = '';
	for await (const chunk of proc.stdout!) {
		text += chunk.toString();
		if (text.includes('\n')) break;
	}
	if (!text.includes('\n')) throw new Error(`server exited: ${text}`);
	const port = /localhost:(\d+)/.exec(text)?.[1];
	if (!port) throw new Error(`no banner: ${text}`);
	base = `127.0.0.1:${port}`;
});

after(() => {
	proc?.kill();
});

/* ------------------------------------------------------------ decoding */

type Snap = {
	seat: number;
	phase: number;
	first: number;
	turn: number;
	ticking: number;
	endKind: number;
	endWinner: number;
	clockKind: number;
	clockA: number;
	clockB: number;
	moves: number[];
	game: number;
	score: [number, number];
	spectators: number;
	rematch: [number, number];
	players: [number, number];
	remaining: [number, number];
	absent: [number, number];
	win: bigint;
	board: number[];
	code: string;
	names: [string, string];
};

type Msg = { t: 'S'; s: Snap } | { t: 'E'; kind: number; message: string };

function decode(buf: ArrayBuffer): Msg {
	const v = new DataView(buf);
	const u = new Uint8Array(buf);
	const text = new TextDecoder();
	if (u[0] === 0x45) return { t: 'E', kind: u[1], message: text.decode(u.subarray(2)) };
	if (u[0] !== 0x53) throw new Error(`unknown frame ${u[0]}`);
	const n = u[11];
	const codeLen = u[132];
	let off = 133 + codeLen;
	const name = () => {
		const len = u[off++];
		const s = text.decode(u.subarray(off, off + len));
		off += len;
		return s;
	};
	const code = text.decode(u.subarray(133, 133 + codeLen));
	const names: [string, string] = [name(), name()];
	expect(off).toBe(u.length);
	return {
		t: 'S',
		s: {
			seat: u[1],
			phase: u[2],
			first: u[3],
			turn: u[4],
			ticking: u[5],
			endKind: u[6],
			endWinner: u[7],
			clockKind: u[8],
			clockA: u[9],
			clockB: u[10],
			moves: [...u.subarray(90, 90 + n)],
			game: v.getUint16(12, true),
			score: [v.getUint16(14, true), v.getUint16(16, true)],
			spectators: v.getUint16(18, true),
			rematch: [u[20], u[21]],
			players: [u[22], u[23]],
			remaining: [v.getUint32(24, true), v.getUint32(28, true)],
			absent: [v.getUint32(32, true), v.getUint32(36, true)],
			win: v.getBigUint64(40, true),
			board: [...u.subarray(48, 90)],
			code,
			names
		}
	};
}

/* --------------------------------------------------------------- client */

/** A WebSocket with a queue, so a test can wait for "the next snapshot". */
class Client {
	ws: WebSocket;
	queue: Msg[] = [];
	waiters: (() => void)[] = [];
	closed: Promise<CloseEvent>;
	opened: Promise<void>;

	constructor(code: string, pid: string) {
		this.ws = new WebSocket(`ws://${base}/ws?code=${code}&pid=${pid}`);
		this.ws.binaryType = 'arraybuffer';
		this.opened = new Promise((ok, fail) => {
			this.ws.onopen = () => ok();
			this.ws.onerror = (e) => fail(e);
		});
		this.closed = new Promise((ok) => (this.ws.onclose = (e) => ok(e)));
		this.ws.onmessage = (e) => {
			this.queue.push(decode(e.data as ArrayBuffer));
			this.waiters.splice(0).forEach((w) => w());
		};
	}

	async next(): Promise<Msg> {
		const deadline = Date.now() + 3000;
		while (this.queue.length === 0) {
			if (Date.now() > deadline) throw new Error('no message');
			await new Promise<void>((ok) => {
				this.waiters.push(ok);
				setTimeout(ok, 100);
			});
		}
		return this.queue.shift()!;
	}

	async snap(): Promise<Snap> {
		const m = await this.next();
		if (m.t !== 'S') throw new Error(`expected a snapshot, got ${JSON.stringify(m)}`);
		return m.s;
	}

	/** Skip to the latest snapshot once things go quiet. */
	async settle(): Promise<Snap> {
		let s = await this.snap();
		await sleep(60);
		while (this.queue.length) {
			const m = this.queue.shift()!;
			if (m.t === 'S') s = m.s;
		}
		return s;
	}

	send(...bytes: (number | string)[]) {
		const parts: number[] = [];
		for (const b of bytes) {
			if (typeof b === 'number') parts.push(b);
			else parts.push(...new TextEncoder().encode(b));
		}
		this.ws.send(new Uint8Array(parts));
	}

	join(name: string) {
		this.send('J', name);
	}

	move(col: number, ply: number) {
		this.send('M', col, ply);
	}

	close() {
		this.ws.close();
	}
}

async function create(body: unknown) {
	return fetch(`http://${base}/api/games`, {
		method: 'POST',
		headers: { 'content-type': 'application/json' },
		body: typeof body === 'string' ? body : JSON.stringify(body)
	});
}

async function newGame(clock = 'none', name = 'Ada'): Promise<string> {
	const res = await create({ pid: A, name, clock });
	expect(res.status).toBe(200);
	const { code } = (await res.json()) as { code: string };
	expect(code).toMatch(/^[abcdefghjkmnpqrstuvwxyz23456789]{5}$/);
	return code;
}

/** Ada and Bea, both in, game on. */
async function started(clock = 'none') {
	const code = await newGame(clock);
	const a = new Client(code, A);
	await a.opened;
	await a.snap();
	const b = new Client(code, B);
	await b.opened;
	await b.snap();
	await a.snap();
	b.join('Bea');
	const sb = await b.snap();
	const sa = await a.snap();
	return { code, a, b, sa, sb };
}

/** Play columns in turn, from whoever moves first. */
async function play(a: Client, b: Client, first: number, cols: number[]) {
	let last!: Snap;
	for (let i = 0; i < cols.length; i++) {
		const mover = (i % 2 === 0) === (first === 0) ? a : b;
		mover.move(cols[i], i);
		last = await a.snap();
		await b.snap();
	}
	return last;
}

/* ---------------------------------------------------------------- tests */

describe('http', () => {
	test('health and config', async () => {
		const h = await fetch(`http://${base}/health`);
		expect(h.status).toBe(200);
		expect(await h.text()).toBe('ok');
		const c = await fetch(`http://${base}/api/config`);
		expect(c.headers.get('content-type')).toBe('application/json');
		expect(await c.json()).toEqual({ turnstile: null });
	});

	test('making a game', async () => {
		await newGame('3+2');
		await newGame('move30');
		await newGame('5+3');
	});

	test('bad requests are refused', async () => {
		expect((await create('{nope')).status).toBe(400);
		expect((await create('')).status).toBe(400);
		expect((await create({ pid: 'x', name: 'Ada', clock: 'none' })).status).toBe(400);
		expect((await create({ pid: A, name: '  \u0007 ', clock: 'none' })).status).toBe(400);
		expect((await create({ pid: A, name: 'Ada', clock: '1+0' })).status).toBe(400);
		expect((await create({ pid: A, name: 42, clock: 'none' })).status).toBe(400);
		expect((await create({ pid: A, name: 'Ada', clock: 'none', captcha: 'x'.repeat(5000) })).status).toBe(413);
	});

	test('static files and the app shell', async () => {
		for (const [path, type] of [
			['/', 'text/html'],
			['/g/abcde', 'text/html'],
			// No JS files: the glue is inline in the shell, so this is the shell.
			['/syscalls.js', 'text/html'],
			['/client.wasm', 'application/wasm'],
			['/font.woff2', 'font/woff2'],
			['/favicon.svg', 'image/svg+xml']
		]) {
			const res = await fetch(`http://${base}${path}`);
			expect(res.status).toBe(200);
			expect(res.headers.get('content-type')).toStartWith(type);
			expect(res.headers.get('cache-control')).toBe('no-cache');
			await res.arrayBuffer();
		}
		const font = await fetch(`http://${base}/font.woff2`);
		expect((await font.arrayBuffer()).byteLength).toBeGreaterThan(20000);
		const head = await fetch(`http://${base}/favicon.svg`, { method: 'HEAD' });
		expect(head.status).toBe(200);
		expect(Number(head.headers.get('content-length'))).toBeGreaterThan(100);
		expect((await fetch(`http://${base}/api/nope`)).status).toBe(404);
		expect((await fetch(`http://${base}/thing`, { method: 'DELETE' })).status).toBe(405);
	});

	test('/ws without an upgrade or with a bad query', async () => {
		expect((await fetch(`http://${base}/ws?code=abcde&pid=${A}`)).status).toBe(426);
		expect((await fetch(`http://${base}/ws?code=abc&pid=${A}`)).status).toBe(400);
	});
});

describe('websocket', () => {
	test('a missing game says so and closes with 4404', async () => {
		const c = new Client('zzzzz', A);
		const m = await c.next();
		expect(m.t).toBe('E');
		if (m.t === 'E') {
			expect(m.kind).toBe(1);
			expect(m.message).toContain('does not exist');
		}
		expect((await c.closed).code).toBe(4404);
	});

	test('the creator waits; the second player joins; a coin decides', async () => {
		const code = await newGame('3+2');
		const a = new Client(code, A);
		const s = await a.snap();
		expect(s.seat).toBe(0);
		expect(s.phase).toBe(0);
		expect(s.code).toBe(code);
		expect(s.names).toEqual(['Ada', '']);
		expect(s.players).toEqual([1, 0]);
		expect(s.clockKind).toBe(2);
		expect([s.clockA, s.clockB]).toEqual([3, 2]);
		expect(s.remaining).toEqual([180_000, 180_000]);
		expect(s.ticking).toBe(255);
		expect(s.absent).toEqual([0xffffffff, 0xffffffff]);

		const b = new Client(code, B);
		expect((await b.snap()).seat).toBe(255); // watching, until they join
		expect((await a.snap()).spectators).toBe(1);
		b.join('Bea');
		const sb = await b.snap();
		expect(sb.seat).toBe(1);
		expect(sb.phase).toBe(1);
		expect(sb.game).toBe(1);
		expect([0, 1]).toContain(sb.first);
		expect(sb.turn).toBe(sb.first);
		expect(sb.ticking).toBe(sb.first);
		expect(sb.names).toEqual(['Ada', 'Bea']);
		expect(sb.players).toEqual([1, 1]);
		expect(sb.spectators).toBe(0);
		a.close();
		b.close();
	});

	test('a vertical win, out-of-turn moves, full columns, rematch, a watcher', async () => {
		const { a, b, sa } = await started();
		const first = sa.first;
		const mover = first === 0 ? a : b;
		const waiter = first === 0 ? b : a;

		// out of turn: refused, then put right with a fresh snapshot
		waiter.move(0, 0);
		const e = await waiter.next();
		expect(e).toEqual({ t: 'E', kind: 2, message: "It isn't your turn." });
		expect((await waiter.snap()).moves).toEqual([]);

		// stale ply
		mover.move(0, 3);
		expect(await mover.next()).toEqual({ t: 'E', kind: 2, message: 'That move is out of date.' });
		await mover.snap();

		// the first player stacks column 3, the other column 4: vertical four
		const s = await play(a, b, first, [3, 4, 3, 4, 3, 4, 3]);
		expect(s.phase).toBe(2);
		expect(s.endKind).toBe(1);
		expect(s.endWinner).toBe(first);
		const cells = [2, 3, 4, 5].map((r) => r * 7 + 3);
		expect(s.win).toBe(cells.reduce((m, i) => m | (1n << BigInt(i)), 0n));
		expect(s.board[5 * 7 + 3]).toBe(first + 1);
		expect(s.board[5 * 7 + 4]).toBe(2 - first);
		const score: [number, number] = [0, 0];
		score[first] = 1;
		expect(s.score).toEqual(score);
		expect(s.ticking).toBe(255);

		// a watcher
		const code = s.code;
		const c = new Client(code, C);
		const sc = await c.snap();
		expect(sc.seat).toBe(255);
		expect(sc.spectators).toBe(1);
		expect((await a.snap()).spectators).toBe(1);
		await b.snap();
		c.send('M', 0, 7);
		expect(await c.next()).toEqual({ t: 'E', kind: 2, message: 'You are watching this game.' });
		await c.snap();
		c.join('Cy');
		expect(await c.next()).toEqual({ t: 'E', kind: 2, message: 'This game already has two players.' });
		await c.snap();

		// rematch: needs both, then the other player goes first
		a.send('R');
		expect((await a.snap()).rematch).toEqual([1, 0]);
		await b.snap();
		await c.snap();
		b.send('R');
		const r = await a.snap();
		await b.snap();
		await c.snap();
		expect(r.phase).toBe(1);
		expect(r.game).toBe(2);
		expect(r.first).toBe(1 - first);
		expect(r.turn).toBe(1 - first);
		expect(r.moves).toEqual([]);
		expect(r.score).toEqual(score);
		expect(r.win).toBe(0n);

		// fill column 0 (six moves, alternating, no win), then a seventh is refused
		const f = await play(a, b, r.first, [0, 0, 0, 0, 0, 0]);
		expect(f.moves.length).toBe(6);
		const next = r.first === 0 ? a : b; // six moves later, it's the first player again
		next.move(0, 6);
		expect(await next.next()).toEqual({ t: 'E', kind: 2, message: 'That column is full.' });
		await next.snap();
		a.close();
		b.close();
		c.close();
	});

	test('names are cleaned', async () => {
		const code = await newGame('none', '  Ada \t\u0000​  Lovelace  ');
		const a = new Client(code, A);
		expect((await a.snap()).names[0]).toBe('Ada Lovelace');
		const b = new Client(code, B);
		await b.snap();
		await a.snap();
		b.join('   ');
		expect(await b.next()).toEqual({ t: 'E', kind: 2, message: 'Pick a name first.' });
		await b.snap();
		b.join('😀'.repeat(25));
		const s = await b.snap();
		expect(s.names[1]).toBe('😀'.repeat(20));
		a.close();
		b.close();
	});

	test('names lose all of \\p{C}, unassigned code points included', async () => {
		// U+0378 is unassigned (Cn), U+00AD a soft hyphen (Cf), U+E000 private use (Co).
		const code = await newGame('none', 'Zo\u0378\u00ADë\uE000 🎲');
		const a = new Client(code, A);
		expect((await a.snap()).names[0]).toBe('Zoë 🎲');
		a.close();
	});

	test('a player who drops out pauses the game; the win cannot be claimed yet', async () => {
		const { a, b } = await started('3+2');
		b.close();
		await b.closed;
		const s = await a.settle();
		expect(s.players).toEqual([1, 2]);
		expect(s.absent[0]).toBe(0xffffffff);
		expect(s.absent[1]).not.toBe(0xffffffff);
		expect(s.absent[1]).toBeLessThan(5000);
		expect(s.ticking).toBe(255);
		a.send('C');
		expect(await a.next()).toEqual({ t: 'E', kind: 2, message: 'Give them a little longer.' });
		await a.snap();

		// back again: the clock runs
		const b2 = new Client(s.code, B);
		const back = await b2.snap();
		expect(back.seat).toBe(1);
		expect(back.absent).toEqual([0xffffffff, 0xffffffff]);
		expect(back.ticking).toBe(back.turn);
		a.close();
		b2.close();
	});

	test('oversized frames get closed with 1009', async () => {
		const code = await newGame();
		const a = new Client(code, A);
		await a.snap();
		a.ws.send(new Uint8Array(2000));
		expect((await a.closed).code).toBe(1009);
	});
});

/* The real timers, waited out in real time (CI has the time): the 30 s grace
   before a claim, and a 30 s move clock running out. Both at once, so the
   suite waits about 31 s rather than a minute. */
describe('timers', { concurrency: true }, () => {
	test('after 30 s away, the win can be claimed', { timeout: 45_000 }, async () => {
		const { a, b, sa } = await started('none');
		b.close();
		await b.closed;
		await a.settle();
		await sleep(30_500);
		a.send('C');
		const s = await a.settle();
		expect(s.phase).toBe(2);
		expect(s.endKind).toBe(4);
		expect(s.endWinner).toBe(0);
		expect(s.score).toEqual([1, 0]);
		expect(sa.phase).toBe(1);
		a.close();
	});

	test('a 30 s move clock runs out and the other player wins', { timeout: 45_000 }, async () => {
		const { a, b, sa } = await started('move30');
		const mover = sa.turn;
		const deadline = Date.now() + 33_000;
		let s = sa;
		while (s.phase !== 2 && Date.now() < deadline) {
			await sleep(500);
			while (a.queue.length) {
				const m = a.queue.shift()!;
				if (m.t === 'S') s = m.s;
			}
		}
		expect(s.phase).toBe(2);
		expect(s.endKind).toBe(3);
		expect(s.endWinner).toBe(mover === 0 ? 1 : 0);
		expect(s.remaining[mover]).toBe(0);
		expect(s.score[mover === 0 ? 1 : 0]).toBe(1);
		a.close();
		b.close();
	});
});
