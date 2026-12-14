# ummh

A small, native dictation app for macOS.

Dictation apps keep getting more features. I wanted Russian support and local
speech recognition. No cloud processing. No LLM with editorial ambitions.

## Use

Hold **Right Command**, speak, release. The text goes to your clipboard.
Enable **Paste automatically** to insert it into the active app. **Escape** cancels.
Paste checks the focused field when it can. The result stays on the clipboard
if insertion fails or cannot be confirmed; ummh never retries automatically.

Click the shortcut field in Settings to record a new key or key combination.
Settings also include microphone and language selection. Builds from source
include a speech-model picker and decoder hints.
Parakeet TDT v3 is the default and supports live text. The experimental GigaAM
Multilingual v2 shows the transcript after release.

**Use on-screen terms as hints** lets Parakeet use visible text from the active
window for one recording. It is off by default and can increase the time to
finish a long dictation.

Recognition and hints are processed on your Mac. Models need an initial
download. No saved recordings or transcript history.

On first launch, allow **Microphone** and **Accessibility** access, download the
model if prompted, and wait for **Ready to dictate**.

## Install

**Apple Silicon · macOS 26+**

[Download v0.1.2 (DMG)](https://github.com/karzaev/ummh/releases/download/v0.1.2/ummh-0.1.2-arm64-adhoc.dmg),
open it, and drag ummh into Applications. This build is not notarized; macOS may
require approval on first launch. See [release details](docs/releases.md).

To build from source, you need Xcode 27, Swift 6.2+ and an Apple Development
signing identity:

```sh
git clone https://github.com/karzaev/ummh.git
cd ummh
./scripts/test.sh
./scripts/build-local.sh
open dist/ummh.app
```

## Credits

Built with Swift, SwiftUI, AppKit and
[FluidAudio](https://github.com/FluidInference/FluidAudio) and
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp).
Microphone capture, short-utterance processing, recording UI and sounds come from
[VoiceInk](https://github.com/Beingpax/VoiceInk).
Window reuse, microphone recovery, paste verification, keyboard-layout handling
and event-tap recovery also adapt
selected code from [FluidVoice](https://github.com/altic-dev/FluidVoice).

[GPL v3](LICENSE) · [Attribution](NOTICE.md) ·
[Architecture](docs/architecture.md) · [Testing](docs/testing.md)

by [karzaev](https://karzaev.xyz)
