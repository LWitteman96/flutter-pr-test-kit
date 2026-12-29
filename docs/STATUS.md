# Status and pick-up notes

Where the kit stands, for whoever works on it next. Last updated 26 Dec 2026.

## What exists

- **The CLI**, `packages/test_env/` (about 2,700 lines). `dart analyze` is clean and 57 tests pass. The config reference is `packages/test_env/README.md`.
- **The Claude Code plugin** `pr-test-kit`, in `plugin/`, with three skills: `init` (and its templates), `pr-test-setup` and `pr-test-run`. Both manifests pass `claude plugin validate`.
- **Proven on a sample app.** Running `test_env <pr>` on a small Flutter + local Supabase app took about 5 minutes. In that time it:
  - created the worktree and built the app;
  - reset the database with the seed and a scenario;
  - started two simulators, each signed in as a different seeded account;
  - saved a screenshot of each.

## CLI layout

| File | What it does |
| --- | --- |
| `bin/test_env.dart` | Entry point, calls `run()` |
| `lib/src/config.dart` | Reads `test_env.yaml` with `parseConfig()`. Rejects unknown keys and names their path (``backends.a: unknown key "stat"``). Fills in defaults and the `{flavor}` paths |
| `lib/src/setup_block.dart` | Parses the PR's setup block. `validateTestSetup()` is the whole of `--check`: backend, accounts, scenarios, limits and whether Android is needed |
| `lib/src/cli.dart` | Parses the flags and runs the setup: worktree, backend, devices, build, install, sign-in, attach, summary. Exports `pickSimulatorType`, `simulatorsToShutDown` and `shellQuote` so the tests can reach them |
| `lib/src/env_owner_lock.dart` | Owner lock: `owner.json` plus an OS mutex. Stale when the owning session's pid has died, or after 6 hours |
| `lib/src/heavy_lock.dart` | Heavy-job lock: a folder made with `mkdir` that holds the pid and what is running. Stale when `kill -0` fails |

## Design choices

- **Backend actions are shell commands in the config.** They run with `/bin/sh` in the PR's worktree; `--reset` runs in the current checkout instead. The values put into `{file}`, `{key}`, `{value}`, `{path}` and `{branch}` are shell-quoted. There are no adapter classes.
- **State lives in `<git common dir>/test_env`** by default, so every worktree shares one lock and one set of logs.
- **Simulators share one debug build.** The account goes into `<app data container>/tmp/<login.file>`.
  - Phones and the emulator get `--dart-define=<login.define>=<account>` instead.
  - With `login.file: none`, it builds once per simulator.
- **Build artefacts:** the build stamp is `build/test_env_build`. The simulator app is the newest `*.app` in `build/ios/iphonesimulator`.
- **Apps run attached for hot reload.** They run under `flutter attach --no-dds --no-track-widget-creation` in the background, and the VM service URL is in `device_<name>.log`.
- **Only this project's simulators are touched.** The CLI shuts down only the simulators named in the config. Set `devices.shut_down_other_simulators: true` to change that.
- **`locks.heavy_path`** lets several projects share one heavy-job lock.

## Things that trip people up

- The CLI finds `test_env.yaml` by walking up from the current folder, so run it inside the repo.
- Run `dart test` from `packages/test_env`. One config test parses `plugin/skills/init/templates/test_env.yaml` through a relative path, so a template edit that breaks the loader fails the tests. That's on purpose.
- `packages/test_env/pubspec.lock` is committed on purpose: the root `.gitignore` un-ignores it.
- `--check` fetches the PR branch. The remote must work without asking for a login: an https remote without saved credentials fails with "could not read Username", and ssh works.
- The backend health check counts any HTTP status below 500 as up.
- After pushing, reinstall with `dart pub global activate --source git https://github.com/LWitteman96/flutter-pr-test-kit --git-path packages/test_env`. The installed copy doesn't update itself.

## Known gaps

- **Few tests for the setup flow.** Most of `cli.dart` has no unit tests: only the helpers, the config, the block parser and the locks are tested. The flow itself has been checked by real runs only.
- **Paths not run yet on the sample app:**
  - a physical iPhone over the LAN (the `{host}` rewrite);
  - an Android phone;
  - the Android emulator (creating the AVD, `adb reverse`);
  - `install: {upgrade_from: main}`;
  - `set_flag`;
  - `login.file: none`;
  - `--erase`;
  - `restart_if_status_matches`;
  - a custom `worktree.create`.
- **One nesting variable per tool.** The heavy lock's nesting variable is `TEST_ENV_HEAVY_LOCK`. If another tool shares the same lock folder under a different variable, and one runs inside the other, the inner one waits until it times out. A config key such as `locks.nesting_env` would fix it.
- **macOS only**, because it uses `xcrun simctl`.
- **`cli.dart` could be split** into smaller files. It doesn't need to be for correctness.

## Next steps

1. Let an agent run a sample PR's test plan with the `pr-test-run` skill. The plugin brings mobile-mcp (`plugin/.mcp.json`); restart the session after installing it.
2. Install the plugin with `/plugin marketplace add LWitteman96/flutter-pr-test-kit` and run `/pr-test-kit:init` on a fresh project, instead of applying the templates by hand.
3. Write a sample PR that uses the Android emulator and a `set_flag`, to run the paths above.
4. Write unit tests for the setup flow.
