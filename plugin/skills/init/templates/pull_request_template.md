## What and why

<!-- What changes for the user (or the codebase), and why. Link issues and related PRs. -->

## Test setup

<!-- `test_env <pr>` builds the manual test from this block. Keep the marker line.
Options: see the test_env README (backend, database, scenarios, install, devices). -->

```yaml
# 🤖 agent test setup
branch: <this branch>
backend: local
database: reset            # this PR's migrations, plus the seed
scenarios: []              # extra SQL on top of the seed, from the scenarios folder
install: fresh             # or keep, or {upgrade_from: main}
android:
  need: not_needed         # or required, with the reason
  reason: <why>
devices:
  - name: A
    kind: ios-simulator
    login: alice
    start: /home
```

## Manual test plan

<!-- Numbered steps, each with its expected result. Destructive steps (delete) last. -->

1.

## Checks

- [ ] Format, analyze and tests pass
- [ ] Changed a table the seed fills? The seed is updated
- [ ] `test_env <pr> --check` passes
