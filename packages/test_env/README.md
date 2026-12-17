# test_env

One command to set up the manual test of a Flutter pull request:

```sh
test_env 42
```

It reads the PR's test setup block, then:

1. creates or updates the PR's worktree (and refuses to touch one with uncommitted or unpushed work);
2. resets the local backend to the PR's migrations and seed, then applies the PR's scenarios and feature flags;
3. boots the fixed simulators (and the Android emulator or a connected phone);
4. builds the app once for all simulators, installs it on each, and signs each in as its seeded account;
5. attaches `flutter attach` / `flutter run` in the background so hot reload works;
6. prints a summary with a screenshot per device and the PR's test steps.

It runs on macOS (iOS simulators need `xcrun simctl`) and needs `git`, `gh` (signed in), `flutter`, plus whatever your backend commands use (for example the Supabase CLI and Docker). Android needs the Android SDK (`ANDROID_HOME`, or the default SDK folder).

## Install

```sh
dart pub global activate --source git https://github.com/LWitteman96/flutter-pr-test-kit --git-path packages/test_env
```

Make sure `~/.pub-cache/bin` is on your `PATH`. Then add a `test_env.yaml` to your app's repo root (the plugin's `/pr-test-kit:init` writes one) and check it:

```sh
test_env --check-config
```

## The setup block

Put it in the PR body under `## Test setup`: a ```` ```yaml ```` fence whose first line is `# 🤖 agent test setup`. Any text after the fence is the test plan, and the summary repeats it.

```yaml
# 🤖 agent test setup
branch: feature/report-post     # must match the PR's head branch
backend: local                  # a backend from test_env.yaml; default: default_backend
database: reset                 # reset | keep; default: reset when the backend has a reset command
scenarios: [reported_post]      # <scenarios_dir>/<name>.sql, applied after the seed
flags: {reporting: true}        # the backend's set_flag command, per flag
install: fresh                  # fresh (uninstall first) | keep | {upgrade_from: main}
android:
  need: recommended             # required | recommended | not_needed
  reason: back button on the report sheet
devices:
  - name: A                     # label in the summary and the log file names
    kind: ios-simulator         # ios-simulator | android-emulator | ios-device | android-device
    login: alice                # a seeded account, or none
    start: /feed                # route to start at (summary only)
  - name: B
    login: moderator
notes: B reviews the report from A
```

`--check` validates the block against `test_env.yaml` and the PR's branch (unknown accounts, scenarios that don't exist on the branch, too many simulators, an Android test without an Android device, a backend without the command a field needs).

## test_env.yaml

See [`plugin/skills/init/templates/test_env.yaml`](../../plugin/skills/init/templates/test_env.yaml) for a commented example with a local Supabase. The keys:

| Key | Default | What |
| --- | --- | --- |
| `repo` | from the checkout | GitHub `owner/name` for `gh pr view` |
| `worktree.path` | `../worktrees/{branch}` | Where a PR's worktree goes, relative to the checkout; `{branch}` has `/` replaced by `_` |
| `worktree.create` | `git worktree add {path} {branch}` | Shell command that creates it |
| `state_dir` | `<git common dir>/test_env` | Logs, screenshots, PIDs and locks; shared by every worktree |
| `default_backend` | the first backend | |
| `backends.<name>.flavor` | none | `--flavor`, and `{flavor}` in the `app` paths |
| `backends.<name>.api_url` / `health_url` | none | Waited on after start and reset (any status below 500 is up) |
| `backends.<name>.status` / `start` / `stop` | none | `status` failing runs `start`; `restart_if_status_matches` (a regex on its output) runs `stop` + `start` |
| `backends.<name>.reset` / `after_reset` | none | Reset to the worktree's migrations + seed, then the extra commands |
| `backends.<name>.apply_scenario` / `scenarios_dir` | none | Applies one scenario; `{file}` is its path |
| `backends.<name>.set_flag` | none | Sets one flag; `{key}`, `{value}` |
| `backends.<name>.required_files` | `[]` | Files the PR's branch must have |
| `backends.<name>.adb_reverse` | the `api_url` port when local | Ports Android devices reach on 127.0.0.1 |
| `backends.<name>.login` | `true` | Whether seeded sign-in works on this backend |
| `backends.<name>.dart_defines` | `{}` | Passed to every build; `{host}` (127.0.0.1, or the Mac's LAN address on a physical iPhone), `{api_url}` |
| `app.entry_point` | `lib/main.dart` | `{flavor}` is filled in |
| `app.ios_bundle_id` / `android_package` | none | Needed for the shared simulator build and `install: fresh` |
| `login.define` | `DEV_LOGIN` | The define phones and the emulator get the account in |
| `login.file` | `dev_login` | The file in the simulator app's `tmp` folder the account goes in; `none` builds per simulator instead |
| `accounts` | none (any login allowed) | Seeded accounts, as a list or `name: label` (the label is shown in the summary) |
| `devices.ios_simulators` | `[Test A]` | The fixed simulators, used in order |
| `devices.ios_simulator_type` | `newest iPhone Pro` | Or an exact simctl type name |
| `devices.android_emulator` | none | `avd`, `port` (5570), `device` (`pixel_9a`, only used to create the AVD) |
| `devices.open_simulator_app` | `true` | Open Simulator / Device Hub after booting |
| `devices.shut_down_other_simulators` | `false` | Also shut down booted simulators that aren't in `ios_simulators` (by hand or another project's). Off, a setup only shuts down its own unused fixed simulators |
| `locks.heavy_path` | `<state dir>/heavy.lock` | The heavy-job lock folder (absolute, `~/…`, or relative to the checkout). Point several projects at one path so their builds take turns |
| `limits.simulators` / `emulators` / `virtual_devices` | all simulators / 1 / 3 | What one setup may boot |
| `playbook` | `docs/testing/tests-playbook.md` | Read by the pr-test-run skill; the CLI ignores it |

Commands run with `/bin/sh` in the PR's worktree (`--reset`: in the current checkout). Values filled into `{…}` are shell-quoted.

## Sign-in

The app reads the account in debug builds only (see the plugin's `dev_login.dart` template):

- **Simulators** share one debug build without the define. Before launching, `test_env` writes the account name to `<app data container>/tmp/<login.file>`, which the app sees as `Directory.systemTemp/<login.file>`.
- **Phones and the Android emulator** get `flutter run --dart-define=<login.define>=<account>`.

## Commands

| Command | What |
| --- | --- |
| `test_env <pr>` | Set up the PR's test |
| `test_env <pr> --check` | Only read and validate the block |
| `test_env <pr> --erase` | Set up, erasing the simulators first (for a broken one) |
| `test_env --check-config` | Only validate `test_env.yaml` |
| `test_env --stop` | Stop the builds, shut down the simulators and emulator, free the environment |
| `test_env --reset [--backend <name>]` | Reset the backend's database from the current checkout |
| `test_env --claim <owner>` | Take the environment without a setup |
| `test_env --status` | Who holds the environment |
| `test_env --with-heavy-lock [--wait <min>] -- <command…>` | Run any heavy command (a test suite, a build) under the heavy-job lock; exit 75 when the wait runs out |

Options for the setup, `--reset`, `--claim` and `--stop`: `--owner <name>` (default `$TEST_ENV_OWNER`, else the name this Claude Code session holds it under, else `PR <pr>`), `--wait [minutes]` (default 30) to wait for the environment, `--force` to take it anyway.

Exit code 0 means done; 1 means it failed, with the reason on stderr after `✖`.

## Two locks

- **Environment owner** (`<state dir>/owner.json`): the backend and the devices belong to one test at a time. The setup takes it and keeps it after it exits; `--stop` frees it. It goes stale when the owning Claude Code session ends, or after 6 hours when taken from a plain terminal.
- **Heavy job** (`<state dir>/heavy.lock`, or `locks.heavy_path`): one build, test suite or simulator setup at a time, so parallel agents don't swamp the machine. Only held while the command runs. It is a folder holding `pid` and `what` files, created with `mkdir` (atomic); a holder whose process is gone is stale and taken over. Any tool that follows the same protocol can share it.

`--stop` only shuts down the simulators its own last setup booted (listed in `<state dir>/simulators`) and its own emulator, never another project's.

## Output

Progress lines start with `▸` (a step) or two spaces (detail). The last step is:

```
▸ Ready to test PR #42
  A: My App A (simulator), alice@example.test, start at /feed
     screenshot: /path/to/repo/.git/test_env/device_A.png
  B: Pixel 9 (phone), moderator@example.test
     screenshot: /path/to/repo/.git/test_env/device_B.png
  Notes: B reviews the report from A
  Android: recommended (back button on the report sheet)
  Stop the builds: test_env --stop. Logs: /path/to/repo/.git/test_env

<the PR body without the setup block: the test steps>
```

A device line says `signed out` without a login. A backend with `login: false` adds `Backend <name>: sign in by hand.` Physical iPhones get no screenshot.

The state dir holds:

- `device_<name>.log`: the `flutter run` / `flutter attach` output. It runs in the background with no terminal, so hot reload goes through the app's VM service (the log prints its URL): connect your IDE or a Flutter MCP server to it;
- `device_<name>.png`: the screenshot taken once the app runs;
- `device_<name>.pid`: the background process `--stop` ends;
- `upgrade_<name>.log`, `emulator.log`, `simulators`, `owner.json`, `heavy.lock/`.

## Develop

```sh
dart pub get
dart test
dart analyze
```
