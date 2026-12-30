# Vendored LSPatch CLI

- Project: [JingMatrix/LSPatch](https://github.com/JingMatrix/LSPatch)
- Source: [PR #133](https://github.com/JingMatrix/LSPatch/pull/133) commit `ba20bceec4116aba06067cfdb626abc7858667e7` (on `master` `4d573639`, bumping `core` submodule to [Vector `c4a701a`](https://github.com/JingMatrix/Vector/commit/c4a701aadbf9b4c7a7a65046fe4b9be322a909da) to fix the Android 17 `makeFieldWritable` `jfieldID` tag-bit crash tracked in [issue #134](https://github.com/JingMatrix/LSPatch/issues/134))
- Build: `lspatch-v1.2-493-release.jar` (built from source via `./gradlew :jar:buildRelease` with OpenJDK 21, CMake 3.31.6, and Android NDK 29.0.13113456), stored here as `lspatch.jar`
- SHA-256: `34a7611692b6cda1a21e3b26cbdaab3967bb83eff4ace6be69f2cd5392bb784f`
- License: GPL-3.0; see [LSPatch-LICENSE](LSPatch-LICENSE). This external command-line tool is separate from the MIT-licensed Android module.

The installer verifies the binary hash before running it. Upgrading requires reviewing CLI behavior, updating the binary and checksum together, and repeating split-set preparation validation. No automatic download or floating latest release is used at installation time.
