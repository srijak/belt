# Belt: grades singing against a song's melody

iPhone app, iOS 17+, SwiftUI, XcodeGen. Owner: Srijak. "Belt" is a working title.

    ./setup.sh                                   # first time: fetches ONNX Runtime, makes the project
    xcodegen generate && open Belt.xcodeproj     # after that; set your signing team
    cd BeltCore && swift test -c release -Xswiftc -enable-testing   # ~1 min; debug is far slower
    BELT_TABLE=1 swift test -c release -Xswiftc -enable-testing --filter ScoreTable   # score table

## Shape

- `BeltCore/`: pure Swift, no Apple frameworks. Pitch tracking, scoring, coaching, songs, party rules. Fully tested.
- `Belt/`: the app. `Stage.swift` owns all audio and timing. One view per step.

Flow: set up -> sing -> reveal (show) -> breakdown (blunt) -> coach (drill one line) -> sing again.
Party mode uses the reveal only.

## Scoring

100 points spread over the notes, weighted by sqrt(duration). Each note splits its points:
pitch 55, hold 13, timing 20, steadiness 12. Notes under 0.35 s give hold and steadiness to pitch.
Every lost point belongs to one note and one skill, so the breakdown always adds up.

- Pitch: free within 15 cents, zero at 120. Averaged over one vibrato cycle, so vibrato is free.
- Timing: free within 50 ms, zero at 300 ms.
- Timing, hold and steadiness only pay out on the right note.
- Any octave is free, chosen per phrase. Any key is free only when there is no backing.
- `follow` (does the voice move with the tune) scales pitch. Without it, humming one note
  scored 59 on Jingle Bells.
- Lag up to +/-0.4 s is found and removed. Beyond 0.12 s it is charged to timing, except on
  Bluetooth, where reported latency can't be trusted.

Frames come from a fixed 10 ms sample clock, not from tap callbacks. This is what Held's
0.09 s cadence constant was guessing at.

## Audio

- Song time = host time - inputLatency - (start + outputLatency). See the comment on `Stage`.
- Speaker: voice processing on (AGC on), for echo cancellation. If the mic is dead 5 s into the song, `checkMic` stops the take,
  switches to the raw mic (`mic.raw` in UserDefaults) and shows route, format, buffers and peak. Headphones: `.measurement`, raw signal.
- A2DP only. Allowing HFP would drop Bluetooth to call quality.
- `Bleed` compares mic level before the first note with level while singing. Above -13 dB the
  take is flagged and can't set a best. Simulated scores fall apart at about -6 dB of true leak.
- On speaker the guide melody is plucked (`Synth.pluckedGuide`), never sustained: the phone would score itself.
  `testPluckedMelodyCannotScore` covers a silent player with the leak at full voice level.

## Any song: from a file or the room

`AddSongView` -> `SongLearner`: read as 44.1 kHz stereo -> `Separator` (BeltCore) with the SCNet network
(`VoiceModel`, ONNX Runtime) -> `MelodyExtractor` (BeltCore) -> voice, backing and notes in Documents/Mine.
Listening to the room records to a WAV, then takes the same path.

- SCNet: 13 MB, MIT weights, so it can ship. Demucs weights are research-only. Downloaded once from
  Hugging Face at a pinned revision and checked against a pinned SHA-256.
- `Separator` owns the STFT, segments and cross-fades. The network is a closure, so the maths is tested exactly.
  Segments overlap 25%; the reference uses 75% for a tenth of a dB at three times the time.
- `MelodyExtractor`: silence gate relative to the singer's loudness, tuning offset, Viterbi (Held's costs rescaled
  to 10 ms frames), tidy, then a quality verdict. `.shaky` warns; `.none` refuses the song.
- Tests: a song learned from a simulated voice with -22 dB of leftover band grades people within 9 points of the
  sheet music.

- Real audio, with Demucs standing in for SCNet (one 11 s song with vocals): agrees with Held's extractor wherever
  both have notes, and finds more of the singing. Simulated room recordings agree 98-100% with the clean file.
  A real instrumental left a voice stem 60 dB down; `hasVoice` refuses anything below -30 dB.
- `RealAudio` tests run the extractor on your own files: `BELT_VOICE=voice.f32 swift test ... --filter RealAudio`.

## Track library

Settings > Track repo reads the held-tracks repo: same JSON, same index.json, branch `master`.
Unlike Held, a failed clip download fails the whole download and says so.

## Not verified on hardware

0. SCNet's real weights have not been run through this pipeline. Its architecture with random weights has:
   peak 1.35 GB, 4.5 s per segment on two 2.3 GHz Xeon cores, so about 2 min for a 4 min song. Phone unknown.
   If iOS kills the app while "Pulling the voice out", it's memory.
1. The app builds in Xcode (Dec 23 2026) but no feature has been confirmed on a phone. It was first type-checked on Linux against
   hand-written stubs of SwiftUI, UIKit, AVFoundation, ONNX Runtime and others.
2. Whether voice processing keeps speaker leak below the limit.
3. Whether outputLatency + inputLatency is right to ~30 ms with voice processing on. If wired
   and speaker takes both show a steady lag, it isn't.
4. The thresholds above were tuned on synthesized voices, not real ones.

## Before a public release

Bundled songs are public domain (melody, words) with synthesized backing. Tracks from the
extractor, and songs people add, are derived from commercial recordings: they stay on the phone, no sharing feature.

Icon source: `Design/icon.svg`, exported to `Belt/Assets.xcassets` at 1024 px, no alpha.
