<script lang="ts">
	import favicon from '#lib/assets/favicon.svg';
	// Geist Pixel (Vercel, SIL OFL 1.1; see the LICENSE.txt beside it).
	import geistPixel from '#lib/assets/fonts/geist-pixel/GeistPixel-Square.woff2';
	import { THEMES, cssVariables } from '#lib/render/palette.ts';
	import { prefs } from '#lib/prefs.svelte.ts';
	import { theme } from '#lib/theme.svelte.ts';
	import type { LayoutProps } from './$types';

	let { children }: LayoutProps = $props();

	// Print the UI in the same inks as the board: both themes' inks as CSS
	// variables, picked by html[data-theme] (which app.html sets before the
	// first paint, and this keeps up to date).
	const inks = Object.values(THEMES)
		.map((t) => `html[data-theme='${t.name}']{${Object.entries(cssVariables(t)).map(([k, v]) => `${k}:${v};`).join('')}}`)
		.join('');

	$effect(() => {
		const root = document.documentElement;
		root.dataset.theme = theme.name;
		if (prefs.symbols) root.dataset.symbols = '';
		else delete root.dataset.symbols;
		document.querySelector('meta[name="theme-color"]')?.setAttribute('content', cssVariables(theme.current)['--ground']);
	});
</script>

<svelte:head>
	<title>c4oc</title>
	<link rel="icon" href={favicon} />
	<link rel="preload" href={geistPixel} as="font" type="font/woff2" crossorigin="anonymous" />
	<meta name="theme-color" content="#4d4553" />
	{@html `<style>@font-face{font-family:'Geist Pixel';src:url(${geistPixel}) format('woff2');font-display:swap;}${inks}</style>`}
</svelte:head>

{@render children()}

<style>
	:global(html) {
		/* Warm Night until the theme loads, so nothing flashes. */
		--ground: #4d4553;
		color-scheme: dark;
	}

	:global(html[data-theme='night']) {
		color-scheme: dark;
		--fg: #f6efe3;
		--sub: var(--page-7);
		--panel: var(--page-2);
		--panel-hi: var(--page-3);
		--panel-lo: var(--page-1);
		--drop: var(--page-0);
		--warn: var(--red-6);
		/* The accent: bright on the dark page. */
		--accent: var(--page-7);
		--accent-hi: #f6efe3;
		--accent-lo: var(--page-5);
		--on-accent: var(--page-0);
	}

	:global(html[data-theme='paper']) {
		color-scheme: light;
		--fg: var(--page-0);
		--sub: var(--page-1);
		--panel: var(--page-6);
		--panel-hi: var(--page-7);
		--panel-lo: var(--page-5);
		--drop: var(--page-4);
		--warn: var(--red-2);
		/* The accent: dark on the light page. */
		--accent: var(--page-1);
		--accent-hi: var(--page-2);
		--accent-lo: var(--page-0);
		--on-accent: #f6efe3;
	}

	:global(body) {
		margin: 0;
		background: var(--ground);
		color: var(--fg);
		font-family: 'Geist Pixel', ui-monospace, monospace;
		font-synthesis: none;
		-webkit-font-smoothing: none;
	}

	:global(button, input) {
		font: inherit;
	}

	/* Geist Pixel has one weight; headings stay in it rather than smear. */
	:global(h1, h2, h3, strong, b) {
		font-weight: normal;
	}

	/* ---- The UI's printed parts: raised panels and buttons, lit from the
	   upper left like the board, with flat drop shadows. ---- */

	:global(.card) {
		border-radius: 6px;
		background: var(--panel);
		box-shadow:
			inset 2px 2px 0 var(--panel-hi),
			inset -2px -2px 0 var(--panel-lo),
			4px 4px 0 var(--drop);
	}

	:global(.btn) {
		border: 0;
		border-radius: 4px;
		padding: 10px 18px;
		cursor: pointer;
		color: var(--fg);
		background: var(--panel);
		box-shadow:
			inset 2px 2px 0 var(--panel-hi),
			inset -2px -2px 0 var(--panel-lo),
			3px 3px 0 var(--drop);
		text-decoration: none;
		display: inline-flex;
		align-items: center;
		justify-content: center;
		gap: 8px;
		/* Every button presses in and pops out smoothly; what's on it just
		   rides along. (Saved settings are applied before the first paint, so
		   nothing slides on load.) */
		transition:
			transform 0.12s ease-out,
			box-shadow 0.12s ease-out,
			background-color 0.12s ease-out,
			opacity 0.12s ease-out;
	}

	:global(.btn:active:not(:disabled)) {
		transform: translate(2px, 2px);
		box-shadow:
			inset 2px 2px 0 var(--panel-lo),
			inset -2px -2px 0 var(--panel-hi),
			1px 1px 0 var(--drop);
	}

	:global(.btn.primary) {
		color: #f6efe3;
		background: var(--blue-3);
		box-shadow:
			inset 2px 2px 0 var(--blue-5),
			inset -2px -2px 0 var(--blue-2),
			3px 3px 0 var(--drop);
	}

	:global(.btn.primary:active:not(:disabled)) {
		box-shadow:
			inset 2px 2px 0 var(--blue-2),
			inset -2px -2px 0 var(--blue-5),
			1px 1px 0 var(--drop);
	}

	/* Confirming something small, like a name: the page's own ink, flipped. */
	:global(.btn.accent) {
		color: var(--on-accent);
		background: var(--accent);
		box-shadow:
			inset 2px 2px 0 var(--accent-hi),
			inset -2px -2px 0 var(--accent-lo),
			3px 3px 0 var(--drop);
	}

	:global(.btn.accent:active:not(:disabled)) {
		box-shadow:
			inset 2px 2px 0 var(--accent-lo),
			inset -2px -2px 0 var(--accent-hi),
			1px 1px 0 var(--drop);
	}

	:global(.btn:disabled) {
		cursor: default;
		opacity: 0.55;
	}

	:global(.btn:focus-visible, .field:focus-visible, a:focus-visible) {
		outline: 2px solid var(--fg);
		outline-offset: 3px;
	}

	/* A field is pressed into the panel: the bevel the other way round. */
	:global(.field) {
		border: 0;
		border-radius: 4px;
		padding: 10px 12px;
		min-width: 0;
		color: var(--fg);
		background: var(--panel-lo);
		box-shadow:
			inset 2px 2px 0 var(--drop),
			inset -2px -2px 0 var(--panel-hi);
	}

	:global(.field::placeholder) {
		color: var(--sub);
		opacity: 0.8;
	}

	/* A piece, small: for names, turns and the score. */
	:global(.chip) {
		display: inline-block;
		flex: none;
		width: 18px;
		height: 18px;
		border-radius: 50%;
	}

	:global(.chip.red) {
		background: var(--red-4);
		box-shadow:
			inset 2px 2px 0 var(--red-6),
			inset -2px -2px 0 var(--red-2);
	}

	:global(.chip.yellow) {
		background: var(--yellow-4);
		box-shadow:
			inset 2px 2px 0 var(--yellow-6),
			inset -2px -2px 0 var(--yellow-2);
	}

	/* Colourblind mode: the pieces' shapes on the small chips too, pressed
	   in the ink's dark step. */
	:global(.chip) {
		position: relative;
	}

	:global(html[data-symbols] .chip::after) {
		content: '';
		position: absolute;
		inset: 4px;
		mask: var(--shape) center / contain no-repeat;
	}

	:global(html[data-symbols] .chip.red::after) {
		background: var(--red-1);
		--shape: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'%3E%3Cpath d='M1 1l8 8M9 1l-8 8' stroke='black' stroke-width='2.6'/%3E%3C/svg%3E");
	}

	:global(html[data-symbols] .chip.yellow::after) {
		background: var(--yellow-1);
		--shape: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'%3E%3Cpath d='M5 0.5L9.8 9.5H0.2Z'/%3E%3C/svg%3E");
	}

	:global(.visually-hidden) {
		position: absolute;
		width: 1px;
		height: 1px;
		overflow: hidden;
		clip-path: inset(50%);
		white-space: nowrap;
	}

	:global(a) {
		color: inherit;
	}

	/* ---- Arrivals. Nothing pops in: panels and pills drop from just above
	   and settle with a little overshoot; the board fades up. These use the
	   `translate`/`scale` properties, so they stack on any `transform` an
	   element already has (like a centring translateX(-50%)). ---- */

	@keyframes -global-c4-rise {
		from {
			opacity: 0;
			translate: 0 -10px;
			scale: 0.96;
		}
	}

	@keyframes -global-c4-fade {
		from {
			opacity: 0;
		}
	}

	@keyframes -global-c4-turn {
		from {
			opacity: 0;
			rotate: -90deg;
			scale: 0.6;
		}
	}

	:global(.rise) {
		animation: c4-rise 0.28s cubic-bezier(0.2, 1.4, 0.4, 1) both;
	}

	:global(.fade-in) {
		animation: c4-fade 0.45s ease-out both;
	}

	@media (prefers-reduced-motion: reduce) {
		:global(.rise) {
			animation-name: c4-fade;
		}
	}

	/* Until the font is in (see app.html), arrivals wait at their start:
	   hidden, so the swap from the fallback font happens out of sight. */
	:global(html[data-loading] .rise),
	:global(html[data-loading] .fade-in) {
		animation-play-state: paused;
	}
</style>
