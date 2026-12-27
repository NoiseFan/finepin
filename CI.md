# Local macOS CI replay

Use `scripts/ci-local.sh` to replay the repository's non-interactive macOS checks on a developer machine. The entry point selects the fixed full Xcode installation at `/Applications/Xcode.app/Contents/Developer` and fails during toolchain preflight when that path or its Xcode toolchain is unavailable. It does not fall back to Command Line Tools or another Xcode installation.

```sh
bash scripts/ci-local.sh
```

The replay stops at the first failing stage and returns that command's exit code. Output keeps a stable boundary for each stage.

```text
STAGE_START name=<stage>
STAGE_EXIT name=<stage> code=<exit-code>
STAGE_PASS name=<stage>
```

A failed run ends with `CI_LOCAL_FAIL boundary=<stage> exit=<exit-code>`. A successful run ends with `CI_LOCAL_PASS stages=6`.

## Stage order

| Stage | Existing entry point | Purpose |
| --- | --- | --- |
| `lint.self-test` | `bash scripts/lint.sh --self-test` | Lint Swift, project text, and localized resources, then exercise the checked-in lint fixtures |
| `unit` | `bash scripts/test.sh` | Run the SwiftPM XCTest suite with the selected Xcode toolchain |
| `app.build` | `bash scripts/build.sh` | Build and ad hoc sign `.build/Finepin.app` |
| `bundle.check` | `bash scripts/check.sh` | Validate the app bundle, resources, identity, executable, and signature |
| `e2e.discovery` | `bash scripts/e2e.sh --list` | Compile or reuse the E2E runner and list the plan |
| `e2e.app.launch.identity` | `bash scripts/e2e.sh --case app.launch.identity` | Launch the built app, verify its bundle identity, and clean up the process |

The script exports `DEVELOPER_DIR` for every entry point. The E2E runner uses the bundle produced by the preceding build stage and does not build the app itself.

## Text policy

The lint configuration rejects Han/CJK characters by default in `Sources`, `scripts`, `Resources`, `E2E`, `.github`, `CI.md`, and `README.md`. Each diagnostic includes the relative file, line number, matched character, and complete line content. The product's `Resources/zh-Hans.lproj` directories are explicitly exempt so Chinese UI copy remains available. The same locale exemption applies to the checked-in fixture resources used by the self-test. `scripts/fixtures` is excluded from the repository-wide scan because it contains intentional failing inputs, including the Chinese-character fixture that the self-test runs separately.

## Desktop and TCC boundary

Only `app.launch.identity` is ready for this replay. The menu-bar and region-capture cases remain `planned` in `E2E/plans.json`, so this entry point does not run them or report desktop interaction as passing. Menu-bar cases require Accessibility and a desktop session. Region-capture cases require Screen Recording and a desktop session. Those permissions and product flows need a separately authorized manual or pre-authorized self-hosted environment.
