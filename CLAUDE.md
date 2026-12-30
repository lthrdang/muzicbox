# MuzicBox — project rules

## Language

- **English for everything in the development process:** source code, identifiers, comments, doc
  comments, tests (names, messages, comments), log and debug output, commit messages, branch names,
  pull request titles and descriptions, code review, README/SPEC/design docs, scripts and their output.
- **Vietnamese only for what the end user sees while using the app:** UI labels, buttons, help
  tooltips, status lines, alerts, the web remote page, built-in preset/channel names, and Info.plist
  usage strings, and error/status messages surfaced in the UI. A test, comment or log line may quote
  such a string verbatim (e.g. a log line naming the source "Tất cả app").
- The engine log (`record(...)`, shown on the DEBUG page and in the unified log), the debug report and
  self-test output are developer diagnostics: English.

## Build and test

- Command Line Tools only (no Xcode): no SwiftUI `@State` (use `@Observable` models).
- Build: `scripts/build-app.sh` → `build/MuzicBox.app`. Tests: `scripts/test.sh` (swift-testing).
- Installer: `scripts/make-installer.sh` → `build/MuzicBox-<version>.pkg`.
- Headless muted engine check, run through the bundle so macOS attributes permissions to the app:
  `open -n -W --stdout out.txt build/MuzicBox.app --args --selftest N [--in DGM20] [--app all]`.
  Run from a shell directly, mic/app-audio permission is attributed to the shell and taps stay silent.

## Commits and releases

- Commit messages and PR titles follow Conventional Commits: `type(scope)?!?: subject`, lowercase
  type, e.g. `fix(remote): reject an empty PIN`. CI rejects a PR whose title does not match.
- Types that release (on merge to `main`, computed by `scripts/next-version.sh`): `feat` → minor,
  `fix` / `perf` → patch, `!` after the type or a `BREAKING CHANGE:` footer → major (minor while the
  version is `0.x`). Types that do not: `docs`, `chore`, `ci`, `test`, `refactor`, `style`, `build`.
- With squash merge only the PR title reaches `main`, so the PR title is what counts. With merge
  commits every commit of the branch counts.
- The version lives in git tags `vX.Y.Z`; never bump `Support/Info.plist` by hand for a release.

## Audio rules

- Nothing on the render thread allocates, locks, or uses heavy Swift runtime.
- A launch resumes the saved session (scene, levels, mutes, sources, devices, buffer). Safety latches
  that always apply: Advanced mode opens with MUTE ALL on and the engine stopped; Simple mode starts the
  engine with MIC OFF and the mic channels muted.
- Without a saved session, Advanced mode starts muted with a low master and every channel and output
  muted; Simple mode starts the engine at unity with only the app channel unmuted.
- No third-party libraries without asking.
