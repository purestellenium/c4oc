/* Cloudflare Turnstile, the captcha in front of making a game. Most people
   never see it: it checks the browser quietly when the page opens and only
   shows a box to tick if it's unsure. It's on only when the server has keys
   (TURNSTILE_SITE_KEY and TURNSTILE_SECRET), so development needs none. */

type Widget = { size?: string; sitekey: string; appearance?: string; callback(token: string): void; 'expired-callback'?(): void; 'error-callback'?(): void; theme?: string; 'refresh-expired'?: string };
type TurnstileApi = { render(el: HTMLElement, options: Widget): string; reset(id: string): void; remove(id: string): void };
declare global {
	interface Window {
		turnstile?: TurnstileApi;
	}
}

export type Captcha = {
	/** A fresh token once the check has passed (waits for it if need be). */
	token(): Promise<string>;
	/** After a token is used: each one is good once. */
	reset(): void;
	destroy(): void;
};

let script: Promise<TurnstileApi> | null = null;

function load(): Promise<TurnstileApi> {
	script ??= new Promise((resolve, reject) => {
		const s = document.createElement('script');
		s.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
		s.async = true;
		s.onload = () => (window.turnstile ? resolve(window.turnstile) : reject(new Error('Turnstile missing')));
		s.onerror = () => {
			script = null;
			reject(new Error("Couldn't load the captcha"));
		};
		document.head.append(s);
	});
	return script;
}

/** Puts the check in `el`, or answers null if the server doesn't use one. */
export async function captcha(el: HTMLElement, theme: 'light' | 'dark'): Promise<Captcha | null> {
	const res = await fetch('/api/config');
	if (!res.ok) return null;
	const { turnstile: sitekey } = (await res.json()) as { turnstile: string | null };
	if (!sitekey) return null;
	const api = await load();

	let current: string | null = null;
	let waiting: ((token: string) => void)[] = [];
	const id = api.render(el, {
		sitekey,
		theme,
		appearance: 'interaction-only',
		'refresh-expired': 'auto',
		callback(token) {
			current = token;
			for (const resolve of waiting) resolve(token);
			waiting = [];
		},
		'expired-callback'() {
			current = null;
		}
	});

	return {
		token: () => (current ? Promise.resolve(current) : new Promise((resolve) => waiting.push(resolve))),
		reset() {
			current = null;
			api.reset(id);
		},
		destroy() {
			api.remove(id);
		}
	};
}
