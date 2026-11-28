# Freestyle recording → music notation and export

Investigation date: October 12, 2026. Scope: feasibility and an implementation proposal; no production feature has been added.

## Recommendation

Yes. Build an on-device conversion pipeline from saved freestyle note events to an editable score, exporting MusicXML and MIDI first. Add an engraved score preview and PDF through a separate rendering step. No server or generative AI is necessary for converting captured note events into these files.

Assumption: “music notes” means conventional staff notation, optionally with harmonica hole/blow/draw labels. Exporting only a list of note names would be much simpler but would not provide a usable score.

The export writer is straightforward. Reliable performance capture and choosing a readable rhythm from freely played notes are the main engineering work. Start with one melodic line and user-confirmed tempo/meter; automatic transcription of harmonica chords, expressive bends, swing, and changing tempo needs further investigation.

## What the app already has

| Existing component | Useful capability | Current limitation |
| --- | --- | --- |
| `AudioEngineService` | Saves mono AAC/M4A; receives frequency/amplitude through AudioKit PitchTap | Only the first pitch/channel result is consumed; published updates are throttled to 50 ms and contain no audio-relative timestamp |
| `NoteMapper` | Converts frequency to scientific pitch name and MIDI number | Named pitches are rounded to semitones; cents are not retained in saved freestyle events |
| `PracticeViewModel.processFreestyleCapture` | Groups successive samples of the same note | Rejects notes absent from the selected natural-note harmonica map; short gaps under 150 ms can join repeated notes |
| `finalizeFreestyleCurrentEvent` | Saves note, duration, hole/airflow | Omits `startTime`; duration rounds to 50 ms and is forced to at least 100 ms |
| `HarmonicaNoteEvent` | Already supports optional `startTime`, `sourceNotes`, `sourceDuration` | Freestyle capture does not populate those optional fields |
| `FreestyleRecording` / store | Stable IDs, persistence, notes independent of audio | No measured tempo/meter; `asSong` uses a fixed 90 BPM |
| Saved-song library | Selection, rename, delete, notes-only practice | No score generation, score review, or notation export action |

Source pointers: `Harmonica/Audio/AudioEngineService.swift` (`PitchSample`, `start`, `startFreestyleRecording`); `Harmonica/UI/PracticeViewModel.swift` (`handleFrequency`, `processFreestyleCapture`, `finalizeFreestyleCurrentEvent`, `normalizeDuration`); `Harmonica/Models/HarmonicaSong.swift`; `Harmonica/Models/FreestyleRecording.swift`; `Harmonica/UI/Components/HeaderView.swift` (`songSection`).

Example of the timing loss: C5 for 0.5 seconds, a 1-second pause, then D5 for 0.5 seconds is saved as two durations without their positions. The recording's total length cannot tell whether the missing second was before, between, or after the notes. Concatenating those notes would erase the pause.

The stored harmonica key is instrument/setup metadata, not proof of the composition's key signature. A C harmonica can be used in other musical keys; score key and enharmonic spelling need their own settings.

## Proposed user flow

1. Record freestyle and save as today.
2. Open the saved recording and choose **Create Sheet Music**. Also expose the action in its library menu.
3. Confirm tempo (numeric or tap tempo), time signature, first beat/pickup alignment, and rhythm grid. A suggested value must be visibly editable rather than presented as a measured fact.
4. Review the melody, pauses, and note lengths; audition the generated line and compare it with the original audio. Allow pitch correction and split/join/delete before presenting the score as reviewed.
5. Choose **Export MusicXML** or **Export MIDI**, then save to Files or share. Add **Export PDF** when score rendering is implemented.

For an initial narrow release, support one voice, constant tempo, treble clef, straight eighth/sixteenth-note grids, dotted durations, and ties. Mark unsupported rhythms as approximations. Keep the original recording and notes intact; save score edits separately by recording ID.

Empty-note recordings should explain that no notes were recovered and offer reanalysis if audio exists. Do not create an apparently successful blank score.

## Functions and data boundaries

These are proposed interfaces, not existing symbols:

```swift
// Validates capture data and returns timed MIDI pitches plus quality warnings.
func makePerformance(from recording: FreestyleRecording) throws -> TimedPerformance

// Converts seconds to beats, quantizes, inserts rests, splits measures/ties.
func makeScore(
    from performance: TimedPerformance,
    settings: NotationSettings
) throws -> ScoreDraft

func makeMusicXML(from score: ScoreDraft) throws -> Data

// Allows performance timing or the reviewed score timing to be exported.
func writeMIDI(from performance: TimedPerformance, tempo: Double, to url: URL) throws
func writeMIDI(from score: ScoreDraft, to url: URL) throws

// Added only after selecting and verifying an engraving renderer.
func renderPDF(from score: ScoreDraft, to url: URL) async throws
```

`TimedPerformance` should retain pitch, start/duration in seconds, optional tablature, and timing provenance (`captured`, `reanalyzed`, or `legacySequential`). `NotationSettings` should contain tempo, meter, beat-zero offset/pickup, composition key/spelling, and rhythm grid. `ScoreDraft` should contain rational/integer beat positions, measures, rests, ties, annotations, and warnings; preserve the source event IDs so edits and audition stay traceable.

Keep the performance timeline separate from the quantized score. A precise MIDI performance and readable sheet music can legitimately have different note positions and lengths.

## Capture changes needed

- Populate `startTime` and retain unrounded duration in `sourceDuration` for new events. Use a monotonic, audio-relative clock aligned with recorder start; the current `Date()` received on the main actor is insufficient for precise synchronization. Measure recorder/detector latency on a device.
- Separate transcription capture from UI updates. Improve stability around pitch changes without discarding real short notes. Add attack/rearticulation detection so two tongued notes at the same pitch can remain separate even without a long silence.
- Decide whether the first release covers only today's supported natural notes. For full freestyle pitch capture, record concert pitches before applying the hole map; a detected pitch can lack a supported tablature label. A separate capture model avoids making a required `hole: String` stand for an unavailable mapping.
- Do not infer velocity from microphone amplitude without calibration. A fixed, documented MIDI velocity is sufficient initially. Continuous bend/pitch-bend export is a later extension because that information is not saved today.
- Save new score settings/edits in a separate versioned document keyed by recording ID. If recording fields are added instead, audit every reconstructing initializer in store loading, rename, and audio removal so metadata survives.

## Converting timing into notation

At a constant quarter-note tempo, `beats = seconds × BPM / 60`. At 120 BPM, 0.5 seconds is a quarter note; at 60 BPM it is an eighth note. Duration alone cannot establish the intended rhythm.

Quantize absolute starts and ends relative to the user-selected first beat, not each duration independently. Then reconcile overlaps, ensure positive lengths, insert rests from gaps, split at bar boundaries, and tie continued notes. Decompose lengths into supported note values and dots; support tuplets explicitly before offering a triplet grid. Avoid merging separately articulated same-pitch notes. Validate each measure's total against its meter, with explicit treatment for pickups and the final partial measure.

Before conversion, reject nonfinite or negative times, invalid/out-of-range MIDI pitches, impossible durations, and empty results. Flag any forced overlap resolution or substantial quantization displacement. Escape all user titles/annotations in MusicXML and use safe export filenames.

## Export formats

| Format | User outcome | Implementation choice |
| --- | --- | --- |
| MusicXML (`.musicxml`) | Editable notation, rests, measures, ties, key/meter, optional harmonica labels | Generate uncompressed MusicXML 4.0 from the score model; no engraving library required to write it |
| MIDI (`.mid`) | Note performance for music software and further editing | Use Apple's AudioToolbox MusicSequence/MusicTrack APIs and `MusicSequenceFileCreate`; include tempo and meter metadata |
| PDF (`.pdf`) | Printable/viewable sheet music | Engrave the score first, then render paginated output; exporting XML alone does not create a visual score |

MusicXML explicitly represents notation that MIDI omits. Its durations use divisions per quarter note; rests and ties are first-class elements. See the [MusicXML timing tutorial](https://www.w3.org/2021/06/musicxml40/tutorial/midi-compatible-part/), [notation tutorial](https://www.w3.org/2021/06/musicxml40/tutorial/notation-basics/), and [note element reference](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/note/).

Apple provides [MIDI file creation](https://developer.apple.com/documentation/audiotoolbox/musicsequencefilecreate(_:_:_:_:_:)) and SwiftUI's [file export dialog](https://developer.apple.com/documentation/swiftui/view/fileexporter(ispresented:document:contenttype:defaultfilename:oncompletion:)). An export document can hold generated data; a share action can expose a temporary file. Configure appropriate content types/extensions and retain temporary files through completion; handle cancellation without modifying the recording.

For engraving, Verovio is one candidate: it documents [Swift/iOS integration](https://book.verovio.org/installing-or-building-from-sources/swift-and-objective-c.html) and [MusicXML conversion](https://www.verovio.org/musicxml.html). It is not installed in this project. Packaging, fidelity, pagination, and its [LGPL license](https://github.com/rism-digital/verovio) require evaluation before choosing it. This investigation does not select or integrate a renderer.

## Existing recordings

With audio retained, offer opt-in reanalysis into a new transcription draft. Reuse audio reading/cancellation infrastructure from `ImportedSongAnalyzer`, but expose source concert pitches and timing before `HarmonicaArrangement.make`: that arranger transposes, folds octaves, approximates unavailable pitches, and arpeggiates chords for practice. Its playable output should not silently replace the original performance in an export.

Without audio and without start times, only a sequential, approximate reconstruction is possible. Preserve note order and saved lengths, let the user choose tempo and edit the score, and label missing pauses/timing. Do not distribute leftover recording length as invented rests. New accurate capture cannot retroactively restore lost data.

## Evidence and remaining validation

An isolated Swift probe was run with Xcode 27.0 on the host. Using AudioToolbox, it wrote and reloaded a 73-byte MIDI file containing C5 at 0.0 s for 0.5 s, repeated C5 at 1.0 s for 0.25 s, and E5 at 1.25 s for 0.75 s, at 120 BPM / 480 ticks per quarter. Assertions confirmed all three pitches, starts, durations, and the intervening 0.5-second gap survived within 1 ms. The same probe passed an arm64 iOS 17 SDK type check. This verifies the native MIDI serialization route, not on-device execution or transcription quality.

Before release, validate capture with physical-device recordings of known pitches, rests, tongued repeated notes, fast transitions, sustained tones, bends, and noisy input. Validate generated MusicXML against its schema and open representative files in a notation editor; verify ties, accidentals, pickup bars, and tablature labels. Round-trip MIDI with tempo/meter and compare performance timing. Exercise Files/share success, cancellation, notes-only sessions, legacy sessions, rename, deletion, and long recordings on iPhone/iPad. Inspect PDF pages visually once a renderer exists.

No app source, dependencies, or project settings were changed, and no full app test suite was run for this investigation.

## Suggested implementation order

1. Improve capture timing and preserve original pitches separately from practice mapping.
2. Add a performance model, review/settings flow, and MIDI export.
3. Add score quantization, MusicXML export, and pitch/rhythm correction.
4. Evaluate engraving; add staff preview and PDF, reusing the same score model.

MIDI is the smallest first implementation. MusicXML is the primary deliverable for editable sheet music. PDF requires the additional rendering work above.
