# Attribution

ummh is distributed under GNU GPL version 3. See LICENSE.

Selected code is derived from **VoiceInk**, copyright its contributors:
https://github.com/Beingpax/VoiceInk

VoiceInk reference revision `1b04d42c`.

- `Sources/ummh/SpeechEngine.swift` retains the short-session VAD trimming and
  silence-padding approach from `FluidAudioStreamingProvider.swift` and
  `FluidAudioTranscriptionService.swift`. The former word-agreement and
  punctuation-confirmation implementation has been removed.
- `Sources/ummh/Interface.swift` adapts the waveform amplitude/phase formula
  from `AudioVisualizerView.swift`, the live-text layout and rotating-arc
  `ProcessingIndicator` from `RecorderComponents.swift` (larger dimensions
  and TimelineView-driven rotation).
- `Sources/ummh/Hotkey.swift` uses the event-tap lifecycle pattern from
  `ShortcutMonitor.swift`; it is a smaller Accessibility-authorized event tap
  that returns all original events unchanged.
- The recording panel's cursor-first placement and retained display selection
  follow VoiceInk's `RecorderScreenResolver.swift` at revision `f2c6563e`.
- `Sources/ummh/ScreenSleepPreventer.swift` adapts the recording-scoped display
  sleep assertion from `ScreenSleepPreventer.swift` at revision `c9e2544d`.
  Menu-bar updates follow the state-change-only approach in VoiceInk PR #1069.
- `Sources/ummh/AudioCapture.swift` and `CaptureBuffer.swift` adapt the input-only
  AUHAL setup, hardware-format configuration, bounded capture queue and callback
  teardown from `VoiceInk/Infrastructure/Audio/CoreAudioRecorder.swift` at
  revision `b5d1be9a7c7377dd059f37bb3e0f791b802d4001`.
  Input selection, closed-lid fallback and internal-microphone identification
  follow `AudioDeviceManager+RecordingRouting.swift` and `AudioDeviceManager.swift`
  at the same revision. ummh retains audio in memory and uses AVAudioConverter
  on its processing queue for mono Float32 16 kHz output.

`resources/sounds/start.mp3` and `finish.mp3` are VoiceInk's default
`sound5.mp3` and `sound6.mp3`, used at volume 0.3.

Selected lifecycle and paste helpers are adapted from **FluidVoice**, copyright its contributors,
under GPL-3.0:
https://github.com/altic-dev/FluidVoice/tree/e40db323da79b5b34f1cfcfb3890ec72e31a7344

- `Sources/ummh/PasteVerifier.swift` adapts `PasteVerifier.swift` from
  `Sources/Fluid/Services`, retaining bounded focused-field reads and three-way
  delivery evidence. ummh adds a shared read deadline, cancellation checks,
  secure-field exclusion and a guard against contradictory readable values.
  Clipboard receipts, recovery history and logging helpers are not included.
- `Sources/ummh/PasteKeyCodeResolver.swift` and `PasteKeyCodeCache.swift` adapt
  the corresponding services for Command-V mapping and input-source changes.
- `Sources/ummh/HotkeyEventLoop.swift` adapts dedicated keyboard run-loop ownership
  from `GlobalHotkeyManager.swift`, including its `keyboardTapRunLoopStartingIfNeeded`
  and native-source teardown. ummh returns keyboard events unchanged and delivers
  immutable shortcut-field snapshots asynchronously to the main actor. It adds
  invalidation and expiry guards for queued events. Clipboard audits, key logging
  and application-specific interception are not included.
- `Sources/ummh/HotkeyRecovery.swift` follows the failed-reenable/recreate
  approach in `GlobalHotkeyManager.swift`, with a three-attempt budget.
  The existing VoiceInk-derived event-tap and hold-shortcut handling remains.

- `Sources/ummh/AudioHardwareQueue.swift` adapts `BoundedAudioHardwareQueue.swift`,
  retaining serialized native ownership and cancellation-safe cleanup. Unused
  topology and application-coordination entry points are omitted.
- `Sources/ummh/AudioCaptureSession.swift` follows the first-PCM attempt isolation
  and bounded route-recovery approach in `ASRService.swift` and
  `AudioCaptureReadinessGate.swift`, around the retained VoiceInk-derived AUHAL
  input and converter. It does not import FluidVoice's IOProc backend or resampler.
- Completed-window reuse and delta PCM follow `FluidAudioProvider.swift` and
  `ParakeetIncrementalSession.swift` in FluidVoice's FluidAudio fork at
  `386f7195670b77f2954c7ee143ec63fcb50b6c3b`. The local SDK patch keeps the pinned
  upstream decoder, adaptive boundaries, token merger and seam repair. It does
  not replace the SDK with that fork or import pronunciation dictionaries.

FluidVoice's analytics, application services and private AI runtime are not used.
The remaining VoiceInk-derived components listed above are still in use.

FluidAudio is an independently maintained dependency, pinned at
`762baf6733ca0f0dbeb1ce335363fc75066bd2c9`:
https://github.com/FluidInference/FluidAudio (Apache-2.0).
Its third-party notices and model licenses remain applicable. Model weights
are not bundled, committed or uploaded with this project.

`patches/fluidaudio.patch` backports FluidAudio PR #1168 (joint output backings)
and the model-cache validation and file-size recovery from PR #1150, under
FluidAudio's Apache-2.0 license. ummh also checks cache completeness before the
existing ModelHub loader begins loading models, so repair can precede Core ML.
The same tracked patch contains the recording-scoped BufferedAsrSession and
completed-window cache in the existing transcription and chunk-processing files.
https://github.com/FluidInference/FluidAudio/pull/1168
https://github.com/FluidInference/FluidAudio/pull/1150

The menu-bar microphone and application icon are original vector drawings.
The app icon is generated by
`scripts/render-app-icon.swift`. No ChatGPT asset was extracted or bundled.
