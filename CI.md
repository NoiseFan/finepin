# Local macOS CI replay

Use `scripts/ci-local.sh` to replay the repository's non-interactive macOS checks on a developer machine. The entry point selects the fixed full Xcode installation at `/Applications/Xcode.app/Contents/Developer` and fails during toolchain preflight when that path or its Xcode toolchain is unavailable. It does not fall back to Command Line Tools or another Xcode installation.

```sh
bash scripts/ci-local.sh
bash scripts/ci-local.sh --build-root /tmp/finepin-build --worktree-name review
```

The replay stops at the first failing stage and returns that command's exit code. Output keeps a stable boundary for each stage. `--build-root PATH` and `--worktree-name NAME` are accepted by the build, check, unit, E2E, doctor, and local replay scripts. They override automatic path resolution for that invocation and are passed through by `ci-local.sh`.

```text
STAGE_START name=<stage>
STAGE_EXIT name=<stage> code=<exit-code>
STAGE_PASS name=<stage>
```

A failed run ends with `CI_LOCAL_FAIL boundary=<stage> exit=<exit-code>`. A successful run ends with `CI_LOCAL_PASS stages=6`.

## Stage order

| Stage | Existing entry point | Purpose |
| --- | --- | --- |
| `lint.self-test` | `bash scripts/lint.sh --self-test` | Lint Swift and localized resources, then exercise the checked-in lint fixtures |
| `unit` | `bash scripts/test.sh` | Run the SwiftPM XCTest suite with the selected Xcode toolchain |
| `app.build` | `bash scripts/build.sh` | Build and sign `$FINEPIN_APP_PATH` with the reusable Finepin Signing identity |
| `bundle.check` | `bash scripts/check.sh` | Validate the app bundle, resources, identity, executable, and signature |
| `e2e.discovery` | `bash scripts/e2e.sh --list` | Compile or reuse the E2E runner and list the plan |
| `e2e.app.launch.identity` | `bash scripts/e2e.sh --case app.launch.identity` | Launch the built app, verify its bundle identity, and clean up the process |

The script exports `DEVELOPER_DIR` for every entry point. The E2E runner uses the bundle produced by the preceding build stage and does not build the app itself.

## Desktop and TCC boundary

Only `app.launch.identity` is ready for this replay. The menu-bar and region-capture cases remain `planned` in `E2E/plans.json`, so this entry point does not run them or report desktop interaction as passing. Menu-bar cases require Accessibility and a desktop session. Region-capture cases require Screen Recording and a desktop session. Those permissions and product flows need a separately authorized manual or pre-authorized self-hosted environment.

## Artifact location

All build, SwiftPM scratch, module-cache, E2E runner, and doctor probe output is written outside the checkout under `/Users/noisefan/code/oss/p/f/build/` in this workspace. The app bundle is named `<worktree_name>.app`, so the main worktree uses `/Users/noisefan/code/oss/p/f/build/finepin.app`. A linked worktree uses its directory name, such as `e2e-skeleton.app` or `unit-test-foundation.app`. Auxiliary output uses the same prefix with `.module-cache`, `.swiftpm`, `.e2e`, or `.doctor` suffixes. The scripts resolve this path from the Git common directory and work when called from another current directory. Set `FINEPIN_BUILD_ROOT` or `FINEPIN_WORKTREE_NAME` only when an integration environment needs an explicit equivalent path.

The canonical runtime artifact for desktop acceptance is `/Users/noisefan/code/oss/p/f/build/finepin.app` with bundle identifier `dev.finepin.app`. Artifact isolation by worktree does not make macOS TCC grants persistent across app identity, signing, or runtime changes.

## Stable local signing

The build entry point requires one valid local codesigning identity named `Finepin Signing` and resolves its SHA-1 fingerprint before every build. The identity name is fixed so desktop builds cannot silently switch to another certificate. It never falls back to ad hoc signing. Create the identity once in the login keychain with:

```sh
bash scripts/setup-signing.sh
```

The setup script reuses an existing valid identity with that exact name. When it is absent, it creates a self-signed code-signing certificate, imports the certificate and private key into the login keychain, and trusts that certificate locally. The generated private key is temporary during setup and no private-key password is stored in this repository. If the keychain cannot be updated, setup exits with an error and the build remains blocked. A duplicate valid identity name is also an error because it would make the signing result ambiguous.

`bash scripts/build.sh` and `bash scripts/check.sh` fail with a setup hint when the identity is missing. The bundle check verifies `Authority=Finepin Signing`, `Identifier=dev.finepin.app`, a non-ad hoc signature, and the designated requirement. Rebuilding the same canonical app with the same identity keeps the certificate-root portion of the designated requirement stable. The identity and requirement checks do not grant or prove Screen Recording or Accessibility. Those remain separate real desktop acceptance steps against the canonical app.

## Hosted macOS verification

`.github/workflows/macos-ci.yml` runs on the supported `macos-15` GitHub-hosted runner and selects the full Xcode toolchain. It covers the lint self-test, Xcode unit tests, app build and bundle checks, E2E discovery, and the ready `app.launch.identity` case.

The workflow prepares the reusable `Finepin Signing` identity before building because the canonical build and bundle checks reject ad hoc or missing signatures. TCC requirements remain explicit. The current CI cases do not need Accessibility or Screen Recording. Future menu-bar cases require Accessibility permission for Finepin and the test controller. Future region-capture cases require Screen Recording permission for Finepin and the test controller. GitHub-hosted jobs cannot grant those permissions, so those desktop cases require a pre-authorized self-hosted macOS runner or local/manual acceptance and stay planned.
