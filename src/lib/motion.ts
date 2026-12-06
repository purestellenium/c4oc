import { cubicOut } from 'svelte/easing';
import type { TransitionConfig } from 'svelte/transition';

/* Svelte transitions for things that come and go. (Simple arrivals use the
   global `.rise` and `.fade-in` classes in the root layout instead.) */

const still = () => typeof matchMedia !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;

/** Open and close by height, fading too, so what is below glides rather
    than jumps. For fields and settings that push the layout about. */
export function grow(node: HTMLElement, { duration = 220 } = {}): TransitionConfig {
	if (duration === 0) return { duration: 0 };
	if (still()) return { duration: 120, css: (t) => `opacity:${t}` };
	const style = getComputedStyle(node);
	const height = node.offsetHeight;
	const pt = parseFloat(style.paddingTop);
	const pb = parseFloat(style.paddingBottom);
	// In a flex or grid stack the gap after it would snap; close that too.
	const gap = node.parentElement ? parseFloat(getComputedStyle(node.parentElement).rowGap) || 0 : 0;
	return {
		duration,
		easing: cubicOut,
		// border-box, so the measured height (padding and all) is the height it
		// ends at; clip-path rather than overflow, so the drop shadow is drawn
		// all the way through instead of appearing at the end.
		css: (t) =>
			`box-sizing:border-box;clip-path:inset(0 -8px -8px -8px);` +
			`opacity:${t};height:${t * height}px;margin-bottom:${-(1 - t) * gap}px;` +
			`padding-top:${t * pt}px;padding-bottom:${t * pb}px;translate:0 ${(1 - t) * -6}px`
	};
}

/** A quick fade on the way out, for messages that leave on their own. */
export function leave(node: HTMLElement, { duration = 160 } = {}): TransitionConfig {
	return { duration, easing: cubicOut, css: (t) => `opacity:${t};translate:0 ${(1 - t) * -6}px` };
}
