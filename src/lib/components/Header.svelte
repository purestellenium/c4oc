<script lang="ts">
	import type { Snippet } from 'svelte';
	import { prefs } from '#lib/prefs.svelte.ts';
	import { theme } from '#lib/theme.svelte.ts';

	/* The top of every page: the wordmark (home), whatever the page puts in
	   the middle (the players and the score, in a game), and the light/dark
	   switch. On a narrow screen the middle drops to its own row. Its height
	   is bound out so the board can keep clear of it. */

	let { center, height = $bindable(0) }: { center?: Snippet; height?: number } = $props();

	// The sun and moon turn in when you switch theme, and only then: not
	// when a page opens.
	let switched = $state(false);
</script>

<header bind:clientHeight={height}>
	<a class="wordmark" href="/" aria-label="c4oc, home">
		<span aria-hidden="true"><span class="r">c</span><span class="y">4</span><span class="r">o</span><span class="y">c</span></span>
	</a>
	{#if center}
		<div class="center">{@render center()}</div>
	{/if}
	<div class="tools">
		<button
			class="btn icon symbols"
			onclick={() => prefs.toggleSymbols()}
			aria-pressed={prefs.symbols}
			aria-label="Shapes on pieces (colourblind mode)"
			title="Shapes on pieces"
		>
			<!-- A cross and a triangle: the two pieces' shapes. -->
			<svg viewBox="0 0 16 16" aria-hidden="true"
				><path d="M1.2 4.8l5.4 5.4M6.6 4.8l-5.4 5.4M11.8 4.2l3.6 6.2h-7.2Z" /></svg
			>
		</button>
		<button
			class="btn icon"
			class:switched
			onclick={() => {
				switched = true;
				theme.toggle();
			}}
			aria-label={theme.name === 'night' ? 'Switch to light mode' : 'Switch to dark mode'}
		>
			<!-- Both drawn; CSS shows the one for the page's theme, which is
			     right from the first paint (see app.html). -->
			<svg class="sun" viewBox="0 0 16 16" aria-hidden="true"
				><path d="M8 3.5V1.5M8 14.5v-2M3.5 8h-2M14.5 8h-2M4.8 4.8 3.4 3.4M12.6 12.6l-1.4-1.4M4.8 11.2l-1.4 1.4M12.6 3.4l-1.4 1.4" /><circle cx="8" cy="8" r="2.6" /></svg
			>
			<svg class="moon" viewBox="0 0 16 16" aria-hidden="true"><path d="M13.5 9.5A5.5 5.5 0 1 1 6.5 2.5a4.5 4.5 0 0 0 7 7Z" /></svg>
		</button>
	</div>
</header>

<style>
	header {
		position: fixed;
		top: 0;
		left: 0;
		right: 0;
		z-index: 2;
		display: grid;
		grid-template-columns: auto 1fr auto;
		grid-template-areas: 'mark center toggle';
		/* The wordmark and buttons sit at the same height on every page,
		   however tall the middle (the players, in a game) grows. */
		align-items: start;
		gap: 12px 16px;
		padding: 14px 20px;
		pointer-events: none;
		user-select: none;
		-webkit-user-select: none;
	}

	header > * {
		pointer-events: auto;
	}

	.center {
		grid-area: center;
		display: flex;
		justify-content: center;
		align-items: center;
		min-height: 44px;
		min-width: 0;
	}

	@media (max-width: 720px) {
		header {
			grid-template-columns: 1fr auto;
			grid-template-areas: 'mark toggle' 'center center';
			padding: 10px 12px;
		}
	}

	/* The wordmark in the pieces' colours. Each letter is bold the pixel way
	   (struck twice, a pixel apart) and casts a flat shadow in its own ink's
	   darker step, as a piece's lower edge does. */
	.wordmark {
		grid-area: mark;
		font-size: 25px;
		line-height: 1;
		letter-spacing: 3px;
		text-decoration: none;
		justify-self: start;
		/* As tall as the buttons, with the letters centred on them. */
		display: flex;
		align-items: center;
		height: 44px;
	}

	.r {
		color: var(--red-4);
		text-shadow:
			1px 0 0 var(--red-4),
			2px 2px 0 var(--red-2),
			3px 2px 0 var(--red-2);
	}

	.y {
		color: var(--yellow-4);
		text-shadow:
			1px 0 0 var(--yellow-4),
			2px 2px 0 var(--yellow-2),
			3px 2px 0 var(--yellow-2);
	}

	.tools {
		grid-area: toggle;
		display: flex;
		gap: 10px;
	}

	.icon {
		width: 44px;
		height: 44px;
		padding: 0;
	}

	.icon svg {
		width: 22px;
		height: 22px;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.5;
		stroke-linecap: round;
		stroke-linejoin: round;
	}

	/* The sun and moon turn in as they swap. */
	.switched svg {
		animation: c4-turn 0.3s cubic-bezier(0.2, 1.4, 0.4, 1) both;
	}

	@media (prefers-reduced-motion: reduce) {
		.switched svg {
			animation-name: c4-fade;
		}
	}

	/* The icon for the page's theme. */
	:global(html[data-theme='paper']) .sun,
	:global(html:not([data-theme='paper'])) .moon {
		display: none;
	}

	/* Held down while the shapes are on: the same depth as a press, so a
	   click on it doesn't jump any further. */
	:global(html[data-symbols]) .symbols,
	:global(html[data-symbols]) .symbols:active {
		transform: translate(2px, 2px);
		background: var(--panel-lo);
		box-shadow:
			inset 2px 2px 0 var(--drop),
			inset -2px -2px 0 var(--panel-hi),
			1px 1px 0 var(--drop);
	}
</style>
