# Releases

ummh supports Apple Silicon and macOS 26 or later. One DMG covers both macOS 26
and newer versions.

Open the DMG and drag ummh into Applications. The build is ad-hoc signed and is
not notarized by Apple. macOS may require explicit first-launch approval; see
[Apple's guidance](https://support.apple.com/en-gb/102445).

Speech weights download separately from the DMG. For builds with model selection,
only the chosen model is prepared. The app asks for Microphone and Accessibility access.

## Packaging

```sh
./scripts/build-local.sh
./scripts/package-preview.sh
```

The local build embeds the transcribe.cpp framework. The weights remain a separate download.
The packaging script copies the local app, strips debug symbols, replaces the
copy's signing identity with an ad-hoc signature and creates a DMG plus SHA-256.
It does not change the local app, its signature or existing permissions.

Publish the DMG and checksum with a source tag matching the application build.
The current release is v0.1.2, build 3. Its DMG is
`ummh-0.1.2-arm64-adhoc.dmg`, with a matching `.sha256` file.
Keep LICENSE, NOTICE.md and dependency source references available with the release.
Homebrew Cask is not currently provided.
