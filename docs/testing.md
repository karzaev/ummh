# Testing

Run the automated suite with:

```sh
./scripts/test.sh
```

Tests cover session startup, recording, streaming previews, release, cancellation,
stale recognition results, clipboard delivery, paste guards and shortcut handling.
Release must drain an active preview without cancelling it; Escape must cancel it.
Delta PCM tests check offsets and retain complete audio for finalization.
Hardware lifecycle tests cover a blocked start, safe cancellation, serialized
retirement, bounded recovery, preserved PCM and replacement-input readiness.
They also cover display-sleep assertion lifetime, VoiceInk-style input selection,
closed-lid fallback, loss of input before release and headset identification.
The capture queue is exercised with deterministic 44.1/48 kHz PCM, stereo downmix,
converter flush, oversized callbacks and render failures.
They use isolated settings and fake I/O; they do not record the microphone,
download models or post keyboard events.

The test script resolves the versions in `Package.resolved` before compiling. The cache regressions use temporary directories and a stub HTTP
response. They cover missing programs and weights, truncated programs, wrong-size
file replacement, offline rejection before Core ML, and preservation of unmanaged
files. The joint-output test uses an already cached Parakeet v3 joint and skips
when it is absent; it never downloads one.

Paste tests use in-memory field snapshots. They cover late insertion, contradictory
readable values, unchanged fields, unreadable samples, focus changes, cancellation
during an AX read, UTF-16 selections and bounded editor search. Keyboard-layout
tests read installed layouts without switching the input source or posting keys.
Hotkey recovery tests use a controlled clock and fake tap operations to check
successful re-enable, bounded recreation, permission loss and stale recovery.
Keyboard-loop tests block the main thread while checking that the worker loop
still responds and queues delivery without waiting for UI processing. They cover
ordered press/release snapshots, tap invalidation, reconfiguration, expiry of
queued input, delayed recovery notifications and exclusion of synthetic paste
from both recording and cancellation. These tests install no global event tap
and post no keyboard events.
Session tests include Escape after copying but before paste, and a new recording
while a previous verification is pending.

For manual testing, use the packaged app and verify recording, release-to-copy,
optional paste, Escape cancellation and another recording after cancellation.
Microphone and Accessibility access are required. Check both the system-default
microphone and an explicitly selected input on macOS 26 and macOS 27 or later.
Check the packaged executable's minimum OS with `vtool -show-build`, alongside
`LSMinimumSystemVersion` in its Info.plist. Compilation for macOS 26 does not
replace a live recording and recognition check on that OS.

Verify these four combinations using the packaged app and the same short phrase.
Check that the waveform reacts, streaming continues and the final text is copied
or pasted after release.

| Input setting | Lid open | Lid closed |
| --- | --- | --- |
| System default | Uses the available default input | Skips the hardware-disabled internal microphone and selects an available external input |
| Explicit USB display microphone | Uses the selected microphone | Uses the selected microphone |

Close the lid before starting each closed-lid recording. If no external input is
available, expect a clear error rather than a successful silent recording. Check
Escape followed by another recording with both input settings. Change only the
audio output during recording and check that capture continues. Unplug the active
input and check bounded recovery to an available input, including audio captured
before the interruption. Speech during the outage can be lost. If no input becomes
ready, conversion fails or cleanup is unsafe, expect cancellation without pasted
text. Reconnect and verify another recording. Release during recovery must not
restart a microphone after recording ends.
Include different input and output sample rates, such as 44.1 kHz and 48 kHz.
The system input/output settings must remain unchanged after these checks.

For paste verification, check TextEdit and a browser text field. The result must
stay on the clipboard after an unsuccessful paste. Check that a slow editor gets
up to two seconds before an unchanged field is treated as a miss. No retry should
occur. Change focus, copy another item, type or start another recording during
verification; the old verification must not change the new session. Secure text
fields must not receive automatic paste. Check Command-V in a nonstandard layout
and return to the original layout afterwards.

During a long recording, check `pmset -g assertions` for the `ummh recording`
display-sleep assertion. It must disappear after release, Escape, a capture error
or app termination. During streaming, the menu and menu-bar image should remain
stable while the waveform and live text update.

With two displays and a microphone that stays connected, start dictation with
the cursor on the secondary display. Move the cursor to the other display and
check that the panel stays in place. Disconnect the panel's display during
recording and check that the panel moves to the remaining display and the
transcript is delivered on release. Start another recording with the cursor on
the desired display to verify that the selection resets when the panel closes.

On a Mac with two extended displays, an AppKit check opens the compact panel on
each display, moves the pointer to the other display and expands the panel with
a simulated live transcription. It checks the frame and display before closing
the panel, then restores the pointer. Run it from an unlocked desktop:

```sh
UMMH_TEST_RECORDING_DISPLAYS=1 ./scripts/test.sh --filter testRecordingPanelOpensAndExpandsOnEachDisplay
```

File replay is available for recognition diagnostics:

```sh
dist/ummh.app/Contents/MacOS/ummh --replay /path/to/sample.wav
dist/ummh.app/Contents/MacOS/ummh --replay /path/to/sample.wav --model gigaam
dist/ummh.app/Contents/MacOS/ummh --replay /path/to/sample.wav --language auto --hint "pull request"
```

Replay writes the supplied recording's transcript to standard output. It does not
record audio or change the clipboard. Close diagnostic replay processes before
launching the GUI: they share its bundle identifier and may be treated as another
running instance. Replay timings measure computation rather
than live microphone latency.

Switch to GigaAM in Settings, download it if prompted and record a phrase.
Verify that its transcript appears on release. Switch back to Parakeet,
enable live text, and record again. Check Escape and a fresh recording on
both models. With hints enabled, try a visible technical term in an active
window. Check that a new recording in another window gets fresh terms.
Replay without process networking after the models are installed.

## Network verification

Inspect transferred helpers and reachable dependencies for outbound requests,
analytics initialization, installation IDs and queued events. Check package pins
and the linked libraries in the Release app. Model download and repair are the
existing network boundary; audit those paths separately from local recognition.

With all models installed and networking enabled, observe the app process and
any children during startup, five minutes of idle time, recording, cancellation,
failure and paste. Use Instruments' Activity Monitor template with the Network
Connections instrument. The Network template also enables HTTP Traffic, which
can capture sensitive traffic from unrelated applications and is unsuitable here.
Connection tables can still contain system-wide metadata when attached to one
process. Resolve table references and filter rows by the target PID. Validate
the observer with a separate known request. Store raw traces outside the
repository; export no HTTP contents or unrelated process details.

Repeat local dictation without network access. Offline success alone does not
establish the absence of telemetry; use it alongside source review and connection
observation. Record the tested scenarios and any unavailable checks. Do not
publish transcripts, raw traces, signing details or local paths.

## FluidAudio dependency evaluations

Compare a candidate against the pinned FluidAudio revision in separate Release
builds, applying one upstream change at a time. Keep SpeechEngine,
the current decoder, model files and mono Float32 16 kHz input identical. Warm
the models before measurement and alternate the baseline/candidate order across
rounds. Compare exact transcript strings in Auto and Russian modes, finalization
time, first-text timing and peak process RSS.

Accelerated replay measures computation. For release-to-result latency, feed
audio at its original pace and time the final recognition call. Measure paste
separately; a recognition replay does not test focus, clipboard or keyboard events.
The output-buffer optimization is tracked in
[FluidAudio PR #1168](https://github.com/FluidInference/FluidAudio/pull/1168).

Test cache recovery only on disposable model copies. Include missing or truncated
`model.mil`, missing or empty weights, and wrong-size weights. Run unsafe Core ML
loads in separate child processes. Check that repair restores the expected bytes
and the model loads afterward. Also test altered weights with the original file
size: the layout and size checks in
[FluidAudio PR #1150](https://github.com/FluidInference/FluidAudio/pull/1150)
do not provide a content checksum. A valid cached model must still load offline.

## Buffered-decoder parity

An optional real-model check runs entirely on local Float32 16 kHz recordings:

```sh
UMMH_ASR_FIXTURES=/path/to/local/fixtures ./scripts/test.sh -c release \
  --filter BufferedRecognitionTests/testBufferedMatchesCurrentBatchDecoderOnLocalRecordings
```

The directory contains `long-60.f32`, `long-180.f32` and `long-600.f32`.
Without the environment variable, the check skips. It requires installed Parakeet
v3 models, enables offline model loading and never downloads fixtures or weights.
It appends one second of PCM at a time, verifies completed-window reuse, compares
cached text with a clean full pass of the same decoder, and rejects appends after
finalization. Timings are computation after completed previews, not live release
or insertion latency. Keep recordings, transcripts and timing logs outside Git.
Check uninterrupted natural speech separately from concatenated fixture replays.
