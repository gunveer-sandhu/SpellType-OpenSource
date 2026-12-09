# SpellType

SpellType is local autocomplete for Apple Silicon Macs. It shows inline
suggestions as you write. Press Tab to accept the next complete unit, or keep
typing to dismiss or consume matching text. Inference runs on your Mac.

## Project status

SpellType is a one-time open-source release provided as-is. Community forks
are welcome to continue development and distribute their own versions.

## Build and run

Use an Apple Silicon Mac with macOS 14 or later, Xcode 26 with Swift 6.2 or
later, the Metal Toolchain, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and
[ripgrep](https://github.com/BurntSushi/ripgrep). If Xcode does not have the
Metal Toolchain, install it with `xcodebuild -downloadComponent metalToolchain`.

```sh
./script/build_and_run.sh --verify
```

The launcher builds and opens a locally signed Debug app. If you need a
specific installed signing identity, set `CODESIGN_IDENTITY` for the build.
macOS manages permissions for the resulting app identity.

On first launch, grant Accessibility and Input Monitoring when prompted. These
permissions let SpellType read the focused field, follow typing, place inline
text, and insert what you accept. Follow the model setup guide to verify and
import the local model folder. [Model setup and provenance](docs/model.md)

## How it works

- **Surface adapters** read the active writing surface and perform the placement
  and insertion authorized by autocomplete policy.
- **Product and writing adapters** select useful context and format a raw
  continuation prompt while keeping the live draft intact.
- **Autocomplete** manages the current suggestion, its one-ahead continuation,
  and interactions such as repeated Tab, matching typing, and edits.
- **Model runtime** generates continuations locally using MLX and returns token,
  cache, and timing facts to autocomplete.

[Follow a suggestion through the code](docs/architecture.md).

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
