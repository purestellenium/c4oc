<script lang="ts">
	/* The two players and the series score, for the top of the screen:
	   red on the left, yellow on the right. The player to move is raised
	   like a button; the other sits flat. Clocks show when there are any. */

	export type Side = {
		/** Null while the seat is empty. */
		name: string | null;
		active: boolean;
		you?: boolean;
		/** Dropped out (their connection is gone). */
		away?: boolean;
		/** Their clock, formatted; omitted when there is no clock. */
		clock?: string;
		/** Under ten seconds: the clock warns. */
		low?: boolean;
	};

	let { red, yellow, score, spectators = 0 }: { red: Side; yellow: Side; score: [number, number]; spectators?: number } =
		$props();
</script>

{#snippet player(side: Side, piece: 'red' | 'yellow')}
	<div class="player {piece}" class:active={side.active} class:away={side.away} class:empty={!side.name}>
		<span class="chip {piece}" aria-hidden="true"></span>
		{#key side.name}
			<span class="name" class:rise={side.name !== null}>
				{side.name ?? 'Waiting…'}{#if side.you}<span class="you">{' (you)'}</span>{/if}
				{#if side.away}<span class="visually-hidden"> (disconnected)</span>{/if}
			</span>
		{/key}
		{#if side.clock !== undefined}
			<span class="clock" class:low={side.low}>{side.clock}</span>
		{/if}
		{#if side.active}<span class="visually-hidden">, to move</span>{/if}
	</div>
{/snippet}

<div class="bar rise">
	{@render player(red, 'red')}
	<div class="middle">
		<div class="score" aria-label="Score {score[0]} to {score[1]}">
			{#key score[0]}<span class="point rise">{score[0]}</span>{/key}<span class="dash">–</span>{#key score[1]}<span
					class="point rise">{score[1]}</span
				>{/key}
		</div>
		{#if spectators > 0}
			<div class="watching rise" title="{spectators} watching">
				<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M1.5 8S4 3.5 8 3.5 14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8Z" /><circle cx="8" cy="8" r="2" /></svg>
				<span><span class="visually-hidden">Watching: </span>{spectators}</span>
			</div>
		{/if}
	</div>
	{@render player(yellow, 'yellow')}
</div>

<style>
	.bar {
		display: grid;
		grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr);
		align-items: center;
		gap: 12px;
		width: min(640px, 100%);
		font-size: 18px;
	}

	.player {
		display: flex;
		align-items: center;
		gap: 10px;
		min-width: 0;
		padding: 8px 12px;
		border-radius: 6px;
		color: var(--sub);
		/* The turn passes across smoothly rather than snapping. */
		transition:
			background-color 0.2s ease-out,
			box-shadow 0.2s ease-out,
			color 0.2s ease-out;
	}

	.point {
		display: inline-block;
	}

	.player.yellow {
		flex-direction: row-reverse;
	}

	.player.active {
		color: var(--fg);
		background: var(--panel);
		box-shadow:
			inset 2px 2px 0 var(--panel-hi),
			inset -2px -2px 0 var(--panel-lo),
			3px 3px 0 var(--drop);
	}

	.player.away .name,
	.player.empty .name {
		opacity: 0.6;
	}

	.player.away .chip {
		opacity: 0.45;
	}

	.name {
		flex: 1;
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.player.yellow .name {
		text-align: right;
	}

	.you {
		color: var(--sub);
	}

	.clock {
		flex: none;
		font-variant-numeric: tabular-nums;
	}

	.clock.low {
		color: var(--warn);
	}

	.middle {
		display: flex;
		flex-direction: column;
		align-items: center;
		gap: 2px;
	}

	.score {
		font-size: 25px;
		letter-spacing: 1px;
		font-variant-numeric: tabular-nums;
	}

	.dash {
		margin: 0 6px;
		color: var(--sub);
	}

	.watching {
		display: flex;
		align-items: center;
		gap: 4px;
		font-size: 14px;
		color: var(--sub);
	}

	.watching svg {
		width: 14px;
		height: 14px;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.5;
	}

	/* On a phone each clock drops under its name, so names keep the width. */
	@media (max-width: 520px) {
		.bar {
			gap: 6px;
			font-size: 16px;
		}
		.player {
			flex-wrap: wrap;
			padding: 6px 8px;
			gap: 2px 6px;
		}
		.name {
			flex: 1 1 0;
		}
		.clock {
			flex-basis: 100%;
			padding-left: 24px;
		}
		.player.yellow .clock {
			padding: 0 24px 0 0;
			text-align: right;
		}
	}
</style>
