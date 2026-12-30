# flutter-pr-test-kit

One command to set up the manual test of a Flutter pull request, and agents that can run the test for you.

When coding agents write your PRs, checking them becomes the slow part, and most of that time goes into setup: the right branch, the right migrations, a simulator per role, each one signed in, and data that matches the test. This kit removes the setup:

- **A fixed dataset**: a seed with accounts that each have a job, plus small per-PR scenarios on top. CI fails when the seed no longer fits the schema.
- **A setup block on every PR**: a few lines of YAML that say which devices the test needs, who is signed in on each, and what state the database starts in.
- **One command**: `test_env 105` creates the worktree, resets the local database with that PR's migrations, seed and scenarios, boots the simulators, builds once, and launches each one signed in as its account, attached for hot reload.

Because the environment is the same every time, an agent can use it too. The Claude Code plugin adds a test agent skill that walks through the test plan with [mobile-mcp](https://github.com/mobile-next/mobile-mcp), posts a findings comment on the PR, and keeps a **tests playbook** up to date, so every test session starts where the last one stopped.

> Status: early. Extracted from a working setup in one Flutter + Supabase app. macOS only, because of the iOS simulators.

## Install

**1. The CLI** (the core: setup is plain code, so it's the same every time)

```sh
dart pub global activate --source git https://github.com/LWitteman96/flutter-pr-test-kit --git-path packages/test_env
```

**2. The Claude Code plugin** (optional, but it's what lets agents set up and run tests)

```sh
claude plugin install pr-test-kit --marketplace LWitteman96/flutter-pr-test-kit --scope user
```

Install it at user scope, once per machine. A project-scope install only reaches the folder it was installed in, so in a bare repo with worktrees the worktrees (including the ones `test_env` creates) wouldn't get it. Committing the plugin to the repo's `.claude/settings.json` doesn't install it for others either: Claude Code doesn't prompt for it.

The plugin brings [mobile-mcp](https://github.com/mobile-next/mobile-mcp) with it (the latest version, started through `npx`), which the test agent uses to drive simulators and phones. It needs Node.js for `npx`. Restart Claude Code after installing so the server starts.

**3. Add it to your project**: in Claude Code, run `/pr-test-kit:init`. It looks at your project and writes:

| File | What it's for |
| --- | --- |
| `test_env.yaml` | Your project's config: backend commands, flavors, bundle ids, simulators, accounts |
| `.github/pull_request_template.md` | The PR template with the setup block |
| `docs/testing/tests-playbook.md` | The starter tests playbook |
| `lib/.../dev_login.dart` | Debug-only sign-in as a seeded account |
| `.github/workflows/seed-check.yml` | CI that applies migrations plus the seed |

No Claude Code? Copy the files from [`plugin/skills/init/templates/`](plugin/skills/init/templates/) and fill them in by hand.

## What you bring

- **A seed** with accounts that each have a job (an active user, a second user, a blocked one, a new one, a moderator, an admin) and enough content for more than one page of every list.
- **A backend you can reset from a terminal.** The example config uses local Supabase, but anything with a start, status, reset and run-a-file command works.
- **A few lines in your app** that sign in as a seeded account at startup, in debug builds only.
- **Accessibility labels on your controls**, so agents can find them by name instead of by coordinates. Screen-reader users benefit too.

## The setup block

```yaml
# 🤖 agent test setup
branch: fix/own-post-missing-from-feed
backend: local
database: reset            # this PR's migrations, plus the seed
scenarios: [old_replaced_post]
install: fresh             # or keep, or {upgrade_from: main}
devices:
  - name: A
    kind: ios-simulator
    login: alice
    start: /feed
  - name: B
    kind: ios-simulator
    login: moderator
    start: /moderation
```

`test_env <pr> --check` validates it, so a block that names a missing account or scenario is caught in review. Every option is in the [CLI README](packages/test_env/README.md).

## Repo layout

```
.claude-plugin/marketplace.json   Claude Code marketplace
plugin/                           The pr-test-kit plugin
  skills/init/                    Adds the kit to a project (templates/ inside)
  skills/pr-test-setup/           Runs test_env for a PR
  skills/pr-test-run/             The test agent: run the plan, report, keep the playbook
packages/test_env/                The Dart CLI
```

## License

MIT
