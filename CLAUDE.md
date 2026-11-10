# MuzicBox (LiveMic) — project rules

## Language

- **English for everything in the development process:** source code, identifiers, comments, doc
  comments, tests (names, messages, comments), log and debug output, commit messages, branch names,
  pull request titles and descriptions, code review, README/SPEC/design docs, scripts and their output.
- **Vietnamese only for what the end user sees while using the app:** UI labels, buttons, help
  tooltips, status lines, alerts, the web remote page, built-in preset/channel names, and Info.plist
  usage strings. A test or comment may quote such a string verbatim when it checks or describes it.
- New code follows this rule. Existing Vietnamese in dev-facing places (README.md, SPEC.md, the engine
  log shown on the DEBUG page) is legacy, to be translated; don't add more of it.

## Build and test

- Command Line Tools only (no Xcode): no SwiftUI `@State` (use `@Observable` models).
- Build: `scripts/build-app.sh` → `build/MuzicBox.app`. Tests: `scripts/test.sh` (swift-testing).
- Installer: `scripts/make-installer.sh` → `build/MuzicBox-<version>.pkg`.
- Headless muted engine check, run through the bundle so macOS attributes permissions to the app:
  `open -n -W --stdout out.txt build/MuzicBox.app --args --selftest N [--in DGM20] [--app all]`.
  Run from a shell directly, mic/app-audio permission is attributed to the shell and taps stay silent.

## Audio rules

- Nothing on the render thread allocates, locks, or uses heavy Swift runtime.
- The app starts muted with a low master; every channel and output starts muted.
- No third-party libraries without asking.
