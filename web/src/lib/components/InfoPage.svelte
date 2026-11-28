<script lang="ts">
	import type { Snippet } from 'svelte';
	import { resolve } from '$app/paths';
	import Seo from './Seo.svelte';
	import SiteNav from './SiteNav.svelte';
	import SiteFooter from './SiteFooter.svelte';
	import { canonicalUrl, jsonLd } from '$lib/site';
	import { themeState } from '$lib/theme.svelte';

	let { page, title, intro, metadata, sections, children }: {
		page: 'privacy' | 'support'; title: string; intro: string;
		metadata: { path: string; title: string; description: string };
		sections: { id: string; label: string }[]; children: Snippet;
	} = $props();
	const label = $derived(page === 'privacy' ? 'Privacy Policy' : 'Support');
	const breadcrumbs = $derived({
		'@context': 'https://schema.org', '@type': 'BreadcrumbList',
		itemListElement: [
			{ '@type': 'ListItem', position: 1, name: 'Harmonica', item: canonicalUrl('/') },
			{ '@type': 'ListItem', position: 2, name: label, item: canonicalUrl(metadata.path) }
		]
	});
</script>

<Seo {...metadata} />
<svelte:head>
	{@html `<script type="application/ld+json">${jsonLd(breadcrumbs)}</script>`}
</svelte:head>

<div class="info-root" class:theme-light={themeState.current === 'light'}>
	<a class="skip-link" href="#main-content">Skip to content</a>
	<SiteNav activePage={page} />
	<main id="main-content" class="info-main">
		<nav class="breadcrumb" aria-label="Breadcrumb">
			<ol><li><a href={resolve('/')}>Harmonica</a></li><li aria-current="page">{label}</li></ol>
		</nav>
		<header class="info-hero">
			<p class="eyebrow">HARMONICA LEARNER · {label}</p>
			<h1>{title}</h1>
			<p class="intro">{intro}</p>
			<p class="edition">iPhone & iPad · Version 1.0 · Updated <time datetime="2026-10-15">October 15, 2026</time></p>
		</header>
		<div class="info-layout">
			<aside>
				<nav class="contents" aria-label="On this page">
					<p>On this page</p>
					<ol>{#each sections as section}<li><a href={`#${section.id}`}>{section.label}</a></li>{/each}</ol>
				</nav>
			</aside>
			<div class="info-content">{@render children()}</div>
		</div>
	</main>
	<SiteFooter isInnerPage={true} />
</div>

<style>
	.info-root { --muted: #aab8cc; --accent: #93c5fd; --line: #29364b; --panel: #131d2d; background: var(--bg-base); color: var(--text-base); min-height: 100vh; }
	.info-root.theme-light { --muted: #4b5b71; --accent: #1d4ed8; --line: #d8e1ed; --panel: #eff6ff; }
	.info-main { max-width: 1120px; padding: 36px 24px 96px; margin: auto; }
	.skip-link { position: fixed; top: -100px; left: 16px; z-index: 200; background: var(--bg-base); padding: 12px 20px; border: 2px solid var(--accent); border-radius: 12px; }
	.skip-link:focus { top: 16px; }
	.breadcrumb ol { display: flex; flex-wrap: wrap; gap: 12px; padding: 0; margin: 0; list-style: none; font-size: 13px; color: var(--muted); }
	.breadcrumb li + li::before { content: '/'; margin-right: 12px; }
	.breadcrumb a { text-underline-offset: 4px; }
	.info-hero { max-width: 820px; padding: 48px 0 44px; }
	.eyebrow { font-size: 12px; margin: 0 0 16px; color: var(--accent); }
	h1 { font-family: 'Outfit', sans-serif; font-size: clamp(42px, 6vw, 68px); letter-spacing: -0.035em; line-height: 1.08; margin: 0 0 22px; }
	.intro { color: var(--muted); font-size: 19px; line-height: 1.7; margin: 0; max-width: 720px; }
	.edition { font-size: 12px; color: var(--muted); margin: 24px 0 0; }
	.info-layout { display: grid; grid-template-columns: 220px minmax(0, 1fr); gap: 64px; border-top: 1px solid var(--line); padding-top: 36px; }
	.contents { position: sticky; top: 150px; font-size: 14px; }
	.contents p { font-weight: 800; margin: 0 0 16px; }
	.contents ol { list-style: none; padding: 0; margin: 0; display: grid; gap: 14px; }
	.contents a { color: var(--muted); text-decoration: none; }
	.contents a:hover { color: var(--accent); text-decoration: underline; text-underline-offset: 4px; }
	.info-content { max-width: 740px; min-width: 0; }
	.info-content :global(section) { margin-bottom: 36px; scroll-margin-top: 165px; }
	.info-content :global(h2) { font-family: 'Outfit', sans-serif; font-size: 26px; letter-spacing: -0.015em; line-height: 1.25; margin: 0 0 14px; }
	.info-content :global(p), .info-content :global(li) { color: var(--muted); font-size: 16px; line-height: 1.8; }
	.info-content :global(p) { margin: 0 0 16px; }
	.info-content :global(ul), .info-content :global(ol) { padding-left: 22px; }
	.info-content :global(li) { padding-left: 4px; margin-bottom: 10px; }
	.info-content :global(strong) { color: var(--text-base); font-weight: 700; }
	.info-content :global(a) { color: var(--accent); text-underline-offset: 4px; overflow-wrap: anywhere; }
	.info-content :global(.info-callout) { background: var(--panel); border: 1px solid var(--line); border-radius: 20px; padding: 24px; }
	.info-content :global(.info-callout p:last-child) { margin-bottom: 0; }
	@media (max-width: 760px) {
		.info-main { padding: 24px 20px 56px; }
		.info-hero { padding: 36px 0; }
		.intro { font-size: 17px; }
		.info-layout { grid-template-columns: 1fr; gap: 32px; padding-top: 24px; }
		.contents { position: static; }
		.contents ol { display: flex; flex-wrap: wrap; gap: 10px 20px; }
		.info-content :global(section) { scroll-margin-top: 180px; }
	}
</style>
