<script lang="ts">
	import { resolve } from '$app/paths';
	import InfoPage from '$lib/components/InfoPage.svelte';
	import SupportContact from '$lib/components/SupportContact.svelte';
	import { PAGES } from '$lib/site';
	const sections = [
		{ id: 'start', label: 'Getting started' },
		{ id: 'microphone', label: 'Microphone & pitch' },
		{ id: 'imports', label: 'Importing songs' },
		{ id: 'purchases', label: 'Purchases & restore' },
		{ id: 'recordings', label: 'Saved recordings' },
		{ id: 'contact', label: 'Contact support' }
	];
</script>

<InfoPage page="support" title="Let’s get you playing." metadata={PAGES[3]} {sections}
	intro="Help for Harmonica Learner on iPhone and iPad. Find a quick fix below, or get in touch if something still feels out of tune.">
	<section id="start" class="info-callout">
		<h2>Start with a simple song</h2>
		<p>Use a 10-hole diatonic harmonica in the key of C and an iPhone or iPad running iOS or iPadOS 17.6 or later. Choose the matching C layout in the app, select a built-in song, and start practice.</p>
		<p>Follow the hole number and blow/draw cue. Hold one clean note steadily to move forward. The <a href={resolve('/faq')}>FAQ</a> explains the practice flow and compatible harmonicas.</p>
	</section>
	<section id="microphone">
		<h2>No microphone or pitch feedback?</h2>
		<ol>
			<li>Allow microphone access when prompted. If you previously denied it, open your device’s Settings, find Harmonica, and enable Microphone. You can also check Privacy & Security → Microphone.</li>
			<li>Return to the app and start practice or recording. Play near the device microphone in a quiet room, with one clear note at a time.</li>
			<li>Check the selected C-harmonica layout. Adjust Microphone sensitivity or use the calibration control in the app’s settings if quiet notes are missed or room noise triggers feedback.</li>
		</ol>
		<p>Recording a playing song uses the microphone to hear a nearby speaker or live performance. It does not capture another app’s internal audio.</p>
	</section>
	<section id="imports">
		<h2>Importing your own songs</h2>
		<ul>
			<li><strong>Files:</strong> use the add-song control to choose an audio file, such as MP3, M4A, or WAV. If it is stored in a cloud service, make sure it is available to download.</li>
			<li><strong>Music Library:</strong> allow Media & Apple Music access and select a downloaded, unprotected track. Apple Music subscription tracks, DRM-protected music, and cloud-only items are excluded. An unprotected audio file from Files is another option.</li>
			<li><strong>Record a Playing Song:</strong> allow microphone access, start recording, then choose Stop and Analyze. Use Discard Recording if you do not want to keep it.</li>
			<li><strong>Song links:</strong> direct audio-file links can be downloaded and analyzed, with a 200 MB limit. Spotify, YouTube, and Apple Music streaming links cannot currently be transcribed. A web page URL is not a direct audio file.</li>
		</ul>
		<p>Arrangements are estimates. Dense mixes can be harder to analyze; notes may be transposed or moved to a playable register, and chord tones become notes played one at a time. If no reliable notes are found, the original audio can be saved without a suggested practice melody. Import only audio you have permission to use.</p>
	</section>
	<section id="purchases">
		<h2>The free imports and one-time unlock</h2>
		<p>Your first <strong>five successfully saved song imports</strong> are free in total across Files, Music Library, recorded songs, and supported links. Failed or cancelled imports do not count. Deleting a song does not reset the allowance. Freestyle sessions do not use this allowance.</p>
		<p>Further imports require <strong>Unlimited Song Imports</strong>, a one-time purchase with no subscription. The purchase sheet shows Apple’s current price in your region. You can dismiss it with Continue Practicing and keep using built-in songs, saved songs, and Freestyle.</p>
		<p><strong>Already bought it?</strong> Open the import-unlock sheet and tap Restore Purchase. Use the Apple Account that made the purchase and an internet connection. If the product does not load, use Retry Purchase Loading or try again later. Contact support if a completed purchase still does not unlock imports.</p>
		<p>For billing issues or a refund request, follow <a href="https://support.apple.com/118223">Apple’s refund instructions</a>. Apple determines refund eligibility.</p>
	</section>
	<section id="recordings">
		<h2>Manage saved songs and recordings</h2>
		<p>Freestyle sessions save audio and captured notes in your local library. Open the song picker and look under My Practice. Use an item’s context menu or swipe actions to rename or delete it.</p>
		<p><strong>Remove Stored Audio</strong> in the playback menu removes the saved audio while keeping note targets. <strong>Delete</strong> removes the saved item’s notes and audio from this device. The original file in Files or Music Library stays where it was.</p>
		<p>The app does not provide cloud sync or server recovery of recordings. Avoid deleting the app as a troubleshooting step if you want to keep local recordings. Check your device backup settings separately; deleting an item in Harmonica does not remove earlier backups.</p>
		<p>Read the <a href={resolve('/privacy')}>Privacy Policy</a> for details about audio, local storage, and permissions.</p>
	</section>
	<section id="contact">
		<h2>Contact Harmonica support</h2>
		<SupportContact />
	</section>
</InfoPage>
