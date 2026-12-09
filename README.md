# SpellType

SpellType is local autocomplete for Apple Silicon Macs. It shows inline
suggestions as you write. Press Tab to accept the next complete unit, or keep
typing to dismiss or consume matching text. Inference runs on your Mac.

[Interactive demo](https://spelltype.app/) · [Architecture walkthrough](docs/architecture.md) ·
[Build instructions](#build-and-run) · [Model setup](docs/model.md)

## Project status

SpellType is a one-time open-source release provided as-is. Issues, pull
requests, and community forks are welcome. There is no commitment to ongoing
maintenance or replies.

## Build and run

The app targets macOS 14 or later on Apple Silicon. To build from source, use
Xcode 26 or later with Swift 6.2 or later. Xcode 26.0 requires at least macOS
Sequoia 15.6. Xcode 26.5, used by the verification workflow, requires at least
macOS Tahoe 26.2. Check the supported macOS versions for your chosen Xcode
version. [Apple's Xcode system requirements](https://developer.apple.com/xcode/system-requirements)

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen),
[ripgrep](https://github.com/BurntSushi/ripgrep), and the Metal Toolchain.
If Xcode needs the Metal Toolchain, run `xcodebuild -downloadComponent metalToolchain`.
Run the launcher from the repository root.

```sh
./script/build_and_run.sh --verify
```

The launcher builds and opens a locally signed Debug app. If you need a
specific installed signing identity, set `CODESIGN_IDENTITY` for the build.
macOS manages permissions for the resulting app identity.

On first launch, grant Accessibility and Input Monitoring when prompted. These
permissions let SpellType read the focused field, follow typing, place inline
text, and insert what you accept. Download, verify, and import the local
model using the [model setup guide](docs/model.md).

## How it works

- **Surface adapters** read the active writing surface and perform the placement
  and insertion authorized by autocomplete policy.
- **Product and writing adapters** select useful context and format a raw
  continuation prompt while keeping the live draft intact.
- **Autocomplete** manages the current suggestion, its one-ahead continuation,
  and interactions such as repeated Tab, matching typing, and edits.
- **Model runtime** generates continuations locally using MLX and returns token,
  cache, and timing facts to autocomplete.

## Verify

```sh
make verify-all
```

This runs project generation, architecture checks, a Debug build, app tests,
and deterministic autocomplete replays. The automated gate uses synthetic
inputs and requires neither model weights nor macOS input permissions.
[Contributing](CONTRIBUTING.md) covers focused checks and live host verification.

Read the [privacy guide](docs/privacy.md), [source license](LICENSE), and
[third-party notices](THIRD_PARTY_NOTICES.md).
