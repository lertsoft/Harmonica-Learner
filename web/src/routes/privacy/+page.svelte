<script lang="ts">
	import { resolve } from '$app/paths';
	import InfoPage from '$lib/components/InfoPage.svelte';
	import SupportContact from '$lib/components/SupportContact.svelte';
	import { PAGES } from '$lib/site';
	const sections = [
		{ id: 'overview', label: 'At a glance' },
		{ id: 'audio', label: 'Microphone & imports' },
		{ id: 'storage', label: 'Storage & deletion' },
		{ id: 'purchases', label: 'Apple purchases' },
		{ id: 'website', label: 'Website & support' },
		{ id: 'choices', label: 'Your choices' },
		{ id: 'contact', label: 'Changes & contact' }
	];
</script>

<InfoPage page="privacy" title="Privacy Policy" metadata={PAGES[2]} {sections}
	intro="Your practice belongs to you. Here is how Harmonica handles audio, saved songs, purchases, and information you choose to share.">
	<section id="overview" class="info-callout">
		<h2>At a glance</h2>
		<p>This policy covers Harmonica Learner, also presented as “Harmonica: Learn to Play,” for iPhone and iPad, and this website.</p>
		<p><strong>The app analyzes audio on your device.</strong> It does not upload microphone audio, imported audio, or captured notes to us. You do not need a Harmonica account. The app has no advertising, cross-app tracking, or integrated analytics SDK.</p>
		<p>Some actions use other services: Apple handles purchases, and importing a direct audio link contacts the host of that file.</p>
	</section>
	<section id="audio">
		<h2>Microphone and song imports</h2>
		<p><strong>Microphone.</strong> With your permission, Harmonica listens for pitch feedback during practice. Freestyle recording and Record a Playing Song capture audio and detected notes so you can save and revisit them. Listening for live pitch feedback alone does not create a saved audio recording.</p>
		<p><strong>Files and Music Library.</strong> Audio you select is analyzed locally to suggest playable harmonica notes. Music Library access is used to choose downloaded, unprotected tracks; subscription-protected and cloud-only music cannot be imported this way. Files stored with a cloud provider may first need to be downloaded by that provider.</p>
		<p><strong>Direct audio links.</strong> When you import a direct audio-file URL, the app downloads it from that host and analyzes it on-device. The host receives the requested URL and standard network information, such as your IP address, under its own privacy practices. Do not paste a private link unless you intend to request that file.</p>
		<p><strong>Streaming links.</strong> Spotify, YouTube, and Apple Music streaming links cannot currently be transcribed. This version does not send them to a transcription service.</p>
	</section>
	<section id="storage">
		<h2>What is saved, and how to remove it</h2>
		<p>Saved recordings and imported songs are stored in the app’s local storage. They can include audio, captured or suggested notes, a title, creation date, duration, source type, and harmonica settings. The app also saves preferences, onboarding and review-prompt state, and the count of successful song imports on your device.</p>
		<p>Saved items remain until you remove them. In the song library, use a saved item’s <strong>Delete</strong> action to remove its entry, notes, and stored audio. Where playback audio is available, <strong>Remove Stored Audio</strong> removes the playback file while keeping the note targets. Removing an imported copy does not delete the original from Files or Music Library.</p>
		<p>Harmonica does not provide its own cloud sync or a server copy of your recordings. Device backups may include app data according to your Apple or computer backup settings. Deleting something in the app does not remove older backups; manage those separately. Deleting a song does not reset the free-import count or cancel an Apple purchase.</p>
	</section>
	<section id="purchases">
		<h2>Purchases are handled by Apple</h2>
		<p>The optional Unlimited Song Imports unlock is a one-time in-app purchase. Apple processes payment. Harmonica uses Apple’s purchase status to verify the unlock and restore an existing purchase; we do not receive your payment-card details through the app.</p>
		<p>Apple’s App Store, purchase, backup, and any diagnostics services you enable operate under <a href="https://www.apple.com/legal/privacy/">Apple’s privacy policy</a> and your Apple settings.</p>
	</section>
	<section id="website">
		<h2>This website and support messages</h2>
		<p>This website saves your light or dark theme preference in your browser’s local storage. The interactive music demos run in your browser. The site does not add advertising trackers, analytics scripts, or tracking cookies.</p>
		<p>To deliver a web page, the hosting service receives standard request information such as your IP address and the page requested. Any operational logs and their retention depend on the hosting service. Links to Apple or other websites are subject to those services’ privacy practices.</p>
		<p>If you email support, your email provider and the receiving email service process your message. The information you choose to send, such as your email address, message, or screenshot, is used to respond to your request. You can ask about removal of information you have shared with support using the contact below.</p>
	</section>
	<section id="choices">
		<h2>Your choices</h2>
		<ul>
			<li>Allow or revoke Microphone and Media & Apple Music access in your device’s Settings. Microphone access is needed for live pitch feedback and recording; Music Library access is only needed for that import source.</li>
			<li>Delete saved items or remove stored playback audio in the app. Manage device backups separately.</li>
			<li>Clear this site’s browser storage to remove the saved theme preference.</li>
			<li>Choose what you include in a support message. The app does not require an account or a support message to practice.</li>
		</ul>
		<p>See <a href={resolve('/support')}>Support</a> for practical steps and troubleshooting.</p>
	</section>
	<section id="contact">
		<h2>Policy changes and contact</h2>
		<p>Updates to this policy will be posted on this page with a revised date. The description above applies to version 1.0; changes to online features or data handling will need an updated policy.</p>
		<SupportContact privacy={true} />
	</section>
</InfoPage>
