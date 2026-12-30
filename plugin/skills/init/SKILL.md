---
name: init
description: Add the flutter-pr-test-kit setup to a Flutter project - a test_env.yaml config, a PR template with the test setup block, a starter tests playbook, a debug-only sign-in hook, a scenarios folder and a CI job that checks the seed. Use when the user asks to "set up the PR test kit", "init test_env", or when pr-test-setup finds no test_env.yaml.
---

# Add the PR test kit to a project

The templates are in this skill's `templates/` folder. You copy them into the project and adapt them, then hand the user a list of what's theirs to do. Ask before you overwrite anything that already exists.

## 1. Look before you write

Find out, from the repo itself:
- **Flavors and entry points:** `lib/main_*.dart`, the iOS schemes, the Android `productFlavors`. Note the debug or dev flavor and its bundle id or application id.
- **Backend:** for example `supabase/config.toml`, a `docker-compose.yml`, or a Firebase emulator config. You need a command that starts it, one that reports whether it runs, one that resets its database to migrations plus seed, and one that runs a SQL (or other) file against it. Check that its ports are free (`lsof -nP -iTCP:<port> -sTCP:LISTEN`): another project's local Supabase often holds the default 543xx ports. If so, move this project's ports in its config (for Supabase, every port in `supabase/config.toml`) and use the new API port in `api_url` and `health_url`.
- **Seed:** an existing seed file and the test accounts in it.
- **How the app signs in**, so the sign-in hook calls the right thing.
- **GitHub repo slug:** `gh repo view --json nameWithOwner`.
- **Existing PR template:** `.github/pull_request_template.md`.

If something can't be found, ask the user rather than guess.

## 2. Write the files

| Template | Goes to | Adapt |
| --- | --- | --- |
| `test_env.yaml` | repo root | Every value: repo, worktree, backend commands, app flavor and ids, simulator names, accounts |
| `pull_request_template.md` | `.github/pull_request_template.md` | Merge into an existing template rather than replace it. Keep the marker line `# 🤖 agent test setup` |
| `tests-playbook.md` | the `playbook:` path in `test_env.yaml` (default `docs/testing/tests-playbook.md`) | Project name, accounts table, backend section |
| `dev_login.dart` | next to the app's auth code, for example `lib/app/auth/dev_login.dart` | The sign-in call and the account list. Wire it into the debug or dev entry point only |
| `seed-check.yml` | `.github/workflows/seed-check.yml`, or merged into the existing CI workflow | The backend's start and reset commands |
| `example_scenario.sql` | `<scenarios_dir>/example_scenario.sql` | Rewrite against the real schema, or leave it out |

A local backend on `http://127.0.0.1` needs plain HTTP allowed in debug builds:
- **iOS:** `NSAppTransportSecurity` → `NSAllowsLocalNetworking` = `true` in `ios/Runner/Info.plist`.
- **Android:** `android:usesCleartextTraffic="true"` on `<application>` in `android/app/src/debug/AndroidManifest.xml`, so release builds stay HTTPS-only.

The CLI keeps its state in `.git/test_env/` by default, so nothing needs to go in `.gitignore`. Only if you set `state_dir:` to a folder inside the repo, add it.

## 3. Check it

- Install the CLI if it's missing:
  ```bash
  dart pub global activate --source git https://github.com/LWitteman96/flutter-pr-test-kit --git-path packages/test_env
  ```
- Run `test_env --check-config`. If an open PR has a setup block, also run `test_env <pr> --check`.
- Don't run a full setup unless the user asks. It boots simulators and resets the local database.

## 4. Tell the user what's theirs

End with this list, ticked where you already did it:
- [ ] **A seed with accounts that each have a job:** an active user with content in every state, a second user, a blocked user, a new user mid-onboarding, a moderator, an admin. Enough content for more than one page of every list.
- [ ] **CI fails when the seed no longer fits the schema** (the `seed-check.yml` job).
- [ ] **The sign-in hook** is wired into debug builds only, with a test that proves release builds can't sign in this way.
- [ ] **Accessibility labels on the controls**, so agents can find them by name. They help screen-reader users too.
- [ ] **mobile-mcp connected**: the plugin is installed at user scope (`claude plugin install pr-test-kit --marketplace LWitteman96/flutter-pr-test-kit --scope user`), Node.js is installed (the plugin runs it with `npx`), Claude Code was restarted after installing the plugin, and `/mcp` lists mobile-mcp as connected. For Android, `adb` is on the PATH.
- [ ] **A setup block on every PR.** Tell the agents that open PRs to fill it in from the template, and run `test_env <pr> --check` in review.
