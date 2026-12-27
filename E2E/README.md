# Finepin E2E

This is Finepin's native macOS E2E skeleton. Cases are defined in `plans.json`, the runner is provided by `FinepinE2E.swift`, and `scripts/e2e.sh` is the entry point.

```sh
scripts/e2e.sh --list
scripts/e2e.sh --case app.launch.identity
scripts/e2e.sh --all
```

The runner does not build Finepin and does not report unimplemented scenarios as passing. A `ready` case requires a built application bundle at `.build/Finepin.app` by default, or at the path in `FINEPIN_APP`. A `planned` case prints `CASE_BLOCKED` and returns exit code 3.

The current baseline can run only the launch identity case. The menu-bar accessibility and region capture cases remain in the plan until their desktop entry points and permission requirements are available.
