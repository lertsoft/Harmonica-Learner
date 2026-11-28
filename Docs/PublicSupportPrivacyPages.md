# Public Privacy Policy and Support pages

Prepared October 15, 2026 for the existing landing site. These are local, prerendered pages, with shared navigation/footer links, unique titles and descriptions, canonical/Open Graph/Twitter metadata, breadcrumbs, and sitemap entries. No deployment or App Store Connect change is part of this work.

## Intended URLs after deployment

| App Store Connect field | URL |
| --- | --- |
| App Privacy → Privacy Policy URL | `https://www.getharmonica.app/privacy` |
| Version 1.0 → English (U.S.) → Support URL | `https://www.getharmonica.app/support` |

The canonical origin defaults to `https://www.getharmonica.app` and can be changed with `PUBLIC_SITE_URL` at build time. Both routes render full readable HTML without JavaScript or authentication. Output files are `web/build/privacy.html` and `web/build/support.html`. The existing hosting setup must resolve extensionless URLs to those files. Redirect rules cover trailing-slash and `.html` alternatives on compatible hosts; they do not supply an SPA fallback.

Apple requires working support contact information and a privacy-policy link: [App Review preparation](https://developer.apple.com/app-store/review/). On-device processing is distinct from off-device collection in [Apple’s privacy disclosure definitions](https://developer.apple.com/app-store/app-privacy-details/). These pages describe observed behavior; they do not establish legal compliance or constitute a new App Privacy disclosure audit.

## Evidence used for public claims

| Topic | Repository evidence and scope |
| --- | --- |
| Current release | `Docs/AppStoreRelease-2026-10-12.md`: 1.0 (12), not yet submitted/approved; no claim that the app is publicly available. `CHANGELOG.md` provides history; current implementation/release notes take precedence over older analyzer and backend descriptions. |
| Microphone and local analysis | `Harmonica/Audio/AudioEngineService.swift`, `ImportedSongAnalyzer.swift`, `Harmonica/UI/PracticeViewModel.swift`, and `README.md`: local pitch processing and explicit recording flows; no audio-upload implementation. |
| Files and Music Library | `Harmonica/UI/MusicLibraryPicker.swift` and `PracticeView.swift`: permission-based selection, no cloud/protected library items, Files picker access. |
| Direct audio URLs | `Harmonica/Audio/SongLinkImportService.swift`: URLSession download, 200 MB limit, analysis on-device. Downloading necessarily contacts the source host; avoid blanket “no network” claims. |
| Streaming transcription | `SongLinkImportService.swift` reads an optional `HarmonicaTranscriptionAPIURL`; no endpoint is present in project configuration, and the release notes confirm none is configured. `Backend/spotify-worker.mjs` is optional source, not evidence of a deployed service used by the release. If an endpoint is enabled, revise the policy, support text, and App Privacy answers before shipping that build. |
| Stored information | `FreestyleRecording.swift`, `FreestyleRecordingStore.swift`, `LibraryImportAllowance.swift`, and `PracticeView.swift`: local audio/JSON metadata and preferences/import/review state. No app-owned cloud sync or account implementation. Documents are not explicitly excluded from device backups; no promise that data can never leave the device through backups. |
| Removal controls | `FreestyleRecordingStore.swift`, `PracticeViewModel.swift`, `Components/HeaderView.swift`, and `Components/ControlsView.swift`: Delete removes the entry and attempts audio removal; Remove Stored Audio keeps notes. Do not promise forensic erasure or deletion of earlier backups. |
| Imports and purchase | `Docs/AppStoreRelease-2026-10-12.md`, `LibraryImportAllowance.swift`, `FullAccessStore.swift`, and `PracticeView.swift`: first five successful imports across sources, failures/cancellations excluded, deletion does not reset count, Freestyle excluded; non-consumable unlock, restore, and continued practice. Public copy uses Apple’s localized price instead of freezing the US price or simulator price. |
| App privacy manifest | `Harmonica/Resources/PrivacyInfo.xcprivacy`: no tracking or collected-data categories declared; UserDefaults reason CA92.1. This is supporting evidence, not proof of third-party or hosting operations. No advertising/analytics SDK appears in app dependencies or source. Apple’s own services and user-enabled diagnostics are described separately. |
| Website | `web/src/app.html`, `lib/theme.svelte.ts`, locally bundled fonts and demo components: local theme storage and browser synthesis, no added analytics or tracking cookies. Hosting still receives web requests; repository source cannot establish deployed provider logging. |
| Support contact | Owner explicitly supplied **support@getharmonica.app** in this chat on October 15, 2026. Shared in `web/src/lib/site.ts`, with readable address and subject-prefilled mailto links on both pages. Private review/TestFlight addresses were not repurposed. |
| Refund help | [Apple’s refund instructions](https://support.apple.com/118223), verified October 15, 2026. No promise of eligibility or refund timing. |

## Owner-provided details and remaining checks

- **Mailbox delivery:** the public address is approved, but DNS, delivery, monitoring, and replies cannot be verified from the repository. Test receiving and replying before publication. No response-time promise has been invented.
- **Operator identity:** the existing footer attributes the app to “KosuKobo, LLC.” The repository does not independently establish the legal operator, jurisdiction, business/postal address, or required regional contact details. Confirm the existing attribution and supply any required details before publishing; no address or jurisdiction was invented.
- **Hosting:** confirm the actual hosting provider, processors, access/security logs, retention periods, and any analytics or cookies injected outside source control. The public policy distinguishes app-local processing from website request handling and does not assert that hosts keep no logs. Add provider-specific facts when established.
- **Support-message handling:** confirm the receiving mail provider, access, retention/deletion practice, and any required disclosures. Public wording explains voluntary messages and their support purpose without inventing a retention deadline or automatic erasure guarantee.
- **Release configuration:** verify that the shipped archive still has no transcription endpoint or additional data/analytics integration. If the binary differs from the audited repository/release notes, update the pages and App Privacy disclosure accordingly.
- **Publication date:** pages display “Updated October 15, 2026”; revise if actual publication or behavior changes warrant it. This does not claim an earlier effective date.

## Publish and App Store Connect handoff

1. Run `npm run check`, `npm run build`, and `npm run check:seo` in `web/`. Deploy the complete `web/build/` output through the existing hosting workflow. Preserve correct 404 responses; confirm clean-path mapping rather than adding a catch-all rewrite.
2. Confirm both intended HTTPS URLs return successful full page responses without a login, including in a private browser and on mobile. Check redirects, readable email/contact links, and navigation back to the home page. Local preview does not establish live deployment.
3. Test the public mailbox and resolve owner details above. The release notes’ saved “Data Not Collected” draft is historical; validate it against the actual shipped app and relevant partners before publishing the disclosure. Hosting and voluntary support correspondence are explained separately from app audio processing.
4. Enter the live Privacy Policy URL under App Privacy and the live Support URL in the English (U.S.) version metadata. Publish/save the appropriate App Store Connect fields only once the URLs are accessible. Do not mark release blockers resolved based solely on this local build.

## Validation

The existing SEO audit checks all four sitemap pages for rendered content, unique metadata, canonical URLs, structured data, navigation/footer links, fragment targets, assets, and size budgets. FAQ structured data is required only on pages that actually display FAQs. Both new pages must include a readable public contact and a working mailto destination in built HTML.

Verified locally on October 15, 2026:

- `npm run check`: 0 errors, 0 warnings.
- `npm run build`: static export succeeded.
- `npm run check:seo`: all four prerendered pages passed; JavaScript 59,139 bytes gzip, CSS 12,813 bytes gzip, fonts 59,640 bytes.
- Browser preview: both pages rendered; main navigation and the Support contact anchor worked; the public email and mailto destination were present; narrow and desktop layouts had no horizontal page overflow; Support rendered in light and dark themes; no browser warnings/errors were captured.
- `git diff --check`: passed. No iOS app code changed for these pages. Existing unrelated app/FAQ edits were preserved.

Live hosting, mailbox delivery, App Store Connect changes, and physical-device app behavior were not validated by these local checks.
