# macOS CI

`.github/workflows/macos-ci.yml` runs on GitHub's supported `xcode-27` arm64 runner label and selects its full Xcode toolchain. Command Line Tools alone are insufficient because `scripts/test.sh` imports XCTest. The retired `macos-14` label is intentionally not used.

The workflow covers the repository lint self-test, Xcode unit tests, app build and bundle checks, E2E case discovery, and the ready `app.launch.identity` case. The ready E2E case only starts the signed development bundle, verifies its identity, and cleans up the process.

TCC requirements remain explicit. The current CI cases do not need Accessibility or Screen Recording. Future menu-bar cases require Accessibility permission for Finepin and the test controller. Future region-capture cases require Screen Recording permission for Finepin and the test controller. GitHub-hosted jobs cannot grant those permissions, so those desktop cases require a pre-authorized self-hosted macOS runner or local/manual acceptance and stay planned until that environment exists.
