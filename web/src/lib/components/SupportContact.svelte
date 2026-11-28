<script lang="ts">
	import { SUPPORT_EMAIL } from '$lib/site';
	let { privacy = false }: { privacy?: boolean } = $props();
</script>

<div class="info-callout">
	<p><strong>{privacy ? 'Privacy questions' : 'Need a hand?'}</strong></p>
	<p>Email <a href={`mailto:${SUPPORT_EMAIL}?subject=${encodeURIComponent(privacy ? 'Harmonica privacy question' : 'Harmonica support')}`}>{SUPPORT_EMAIL}</a>.</p>
	<p>{privacy ? 'You can ask about this policy or the data you have shared with support.' : 'Include your device model, iOS or iPadOS version, app version, what you were trying to do, and any error message.'}</p>
	<p>Please do not send passwords, payment details, or private recordings. Only include a screenshot if you are comfortable sharing what it shows.</p>
</div>
