import assert from 'node:assert/strict';

/* The handful of matchers the server tests use, on top of node:assert, so
   the tests need nothing beyond Node itself. */

type Matchers = {
	toBe(want: unknown): void;
	toEqual(want: unknown): void;
	toContain(want: unknown): void;
	toMatch(re: RegExp): void;
	toStartWith(prefix: string): void;
	toBeLessThan(n: number | bigint): void;
	toBeGreaterThan(n: number | bigint): void;
	not: { toBe(want: unknown): void };
};

export function expect(got: unknown): Matchers {
	return {
		toBe: (want) => assert.ok(Object.is(got, want), `expected ${String(want)}, got ${String(got)}`),
		toEqual: (want) => assert.deepStrictEqual(got, want),
		toContain: (want) =>
			assert.ok(
				typeof got === 'string' ? got.includes(String(want)) : (got as unknown[]).includes(want),
				`expected ${JSON.stringify(got)} to contain ${JSON.stringify(want)}`
			),
		toMatch: (re) => assert.match(String(got), re),
		toStartWith: (prefix) => assert.ok(String(got).startsWith(prefix), `expected ${String(got)} to start with ${prefix}`),
		toBeLessThan: (n) => assert.ok((got as number) < (n as number), `expected ${String(got)} < ${String(n)}`),
		toBeGreaterThan: (n) => assert.ok((got as number) > (n as number), `expected ${String(got)} > ${String(n)}`),
		not: { toBe: (want) => assert.ok(!Object.is(got, want), `expected anything but ${String(want)}`) }
	};
}
