# Harmonica Learner release — October 12, 2026

## Release identity

- App Store Connect app: https://appstoreconnect.apple.com/apps/6821666223/distribution
- Bundle ID: `com.kosukobo.Harmonica`
- Version/build: `1.0 (12)`
- Signed archive: `/private/tmp/Harmonica-1.0-12.xcarchive`
- Upload log: `/private/tmp/HarmonicaAppStoreUpload.log` — `Upload succeeded`, `EXPORT SUCCEEDED`.

## One-time unlock

- Non-consumable: **Unlimited Song Imports**
- Product ID: `com.kosukobo.Harmonica.fullunlock`
- Apple ID: `6822115306`
- US base price: **$5.00**, with Apple's comparable regional prices.
- First five successfully saved imports are free across Files, Music Library, recorded songs, and supported links. Failed/cancelled imports do not count. The persistent allowance is not reset by deleting a song. Existing non-freestyle imports seed the allowance on upgrade.
- The sixth import opens a dismissible purchase sheet. Saved/bundled songs and freestyle practice remain available. A verified purchase or restore unlocks additional imports.
- Local StoreKit pricing is for testing only; release pricing comes from App Store Connect.

## Validation

- Focused iPhone 16e / iOS 26.2 simulator run: **5 passed, 0 failed**. Covers purchase/restore, mixed-source fifth/sixth imports, recorded/link entry-point blocking, deletion/relaunch persistence, and dismissible purchase UI with continued practice.
- Result bundle: `/private/tmp/HarmonicaReleaseQA-tests-v2.xcresult`.
- Signed Release archive succeeded. Version/build, bundle ID, exempt-encryption declaration, and bundled privacy manifest were inspected before upload.
- UserDefaults use is declared in `PrivacyInfo.xcprivacy` with reason `CA92.1`. No tracking or collected-data categories are declared; audio processing is local and no licensed transcription endpoint is configured.
- Simulator StoreKit verification is separate from live TestFlight sandbox purchases and physical-device microphone/Music Library QA.

## Submission status

- The app binary uploaded and processed successfully. Build 12 is attached to the version 1.0 App Store draft.
- App description, promotional text, keywords, copyright, review notes, and the owner-provided review contact are saved.
- The non-consumable purchase has its English (U.S.) display name/description and $5.00 US base-price schedule saved, with all-country availability.
- Internal TestFlight group **Internal Testing** was created with automatic distribution **off**. Build **1.0 (12)** is assigned and shows **Ready to Test**.
- After explicit owner approval, `ronnycoste@pm.me` was added to **Internal Testing**. App Store Connect confirms **Invited**, dated October 12, 2026; the group has **1 tester and 1 build**. Future builds require manual assignment because automatic distribution is off.
- Screenshot journeys passed on iPhone 17 Pro Max and iPad Pro 13-inch (M5). Exported assets are in `Docs/AppStore/1.0/`. The purchase screenshot shows the $5.00 local test price; production uses the saved App Store price.
- Uploaded and verified `iphone-practice.png` in the large Dynamic Island iPhone slot and `ipad-practice.png` in the required 13-inch iPad slot. Preserved the three existing medium-iPhone screenshots. Uploaded the purchase review screenshot to the non-consumable.
- The non-consumable is included in an **iOS Draft Submission**, shown as **Item Ready to Submit**. Apple requires the app version in the same submission; it has not been submitted for review or approved.
- Saved primary category **Music** and the questionnaire's calculated **4+** age rating (regional equivalents apply). Saved the content-rights declaration after the owner explicitly confirmed the necessary rights or legal permission.
- Configured a **$0.00 app download**, availability in 175 countries/regions on release, and disabled Apple silicon Mac and Vision Pro distribution to retain the iPhone/iPad scope.
- Saved **Data Not Collected** as the App Privacy draft. It remains unpublished pending the real privacy-policy URL.
- The final **Add for Review** check lists only: unpublished App Privacy information, missing Privacy Policy URL, and missing English (U.S.) Support URL. The owner plans to upload the public support and privacy pages later. No placeholder URLs were entered.

## Remaining release steps

1. Enter the live support URL in the version 1.0 English (U.S.) metadata and save.
2. Enter the live privacy-policy URL under App Privacy and publish the saved disclosure.
3. Add version 1.0 (build 12) to the existing iOS draft containing Unlimited Song Imports, then submit both for Apple review. Automatic release after approval is selected.
4. Accept the invitation in TestFlight and validate purchase/restore and microphone/import behavior on a physical device. Simulator purchase tests do not establish live TestFlight sandbox availability.

