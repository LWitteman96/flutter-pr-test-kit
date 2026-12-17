---
name: pr-test-setup
description: Set up the manual test of a Flutter app pull request with the test_env CLI - the PR's worktree, a reset local database with the seed and the PR's scenarios, booted simulators or connected phones, and a build signed in as the right seeded account on each. Use when the user asks to "set up the test for PR 105", "get 105 ready to test", "load the scenario for 105", or to stop, reset or check a test setup.
---

# Set up a PR's manual test

Every PR has a **test setup block**: a YAML block whose first line is `# 🤖 agent test setup`, under `## Test setup` in the PR body. The `test_env` CLI reads it, together with the project's `test_env.yaml`, and builds the whole environment. You run the CLI and handle what it can't. Don't do its steps by hand: the point is that setup is the same every time.

If the project has no `test_env.yaml` yet, stop and suggest the `init` skill of this plugin.

## Steps

1. **Run the CLI** from the repo root, in the background because builds take minutes, and wait for it to finish:
   ```bash
   test_env <pr> --owner <your-name>
   ```
   Use a name that identifies you, such as `T-<pr>` for a test session. The environment has one owner at a time. Without `--owner`, the CLI uses `$TEST_ENV_OWNER`, then the name this session already holds the lock under, then `PR <pr>`. If another session holds it, the CLI stops before touching anything and says who. Wait (`--wait [minutes]`) or ask whoever coordinates the sessions. Never use `--force` on a lock that's in use. `test_env --status` shows the owner.
   Every build, test suite and setup takes a heavy-job lock, so the CLI may wait for another one to finish first. That's intended.
2. **When it stops with a problem**, fix what's in your power and run it again:
   - *No block, or an invalid one* (`test_env <pr> --check` says why): write one from the PR's test plan and the diff, using the project's PR template. Show it to the user before you add it to the PR body, because PR text goes out under their name.
   - *Scenario missing*: write `<scenarios_dir>/<name>.sql` on the PR's branch, commit it with a normal push (never force-push, never stash), then rerun.
   - *The branch lacks a required file* (usually the seed): the branch predates it. Ask the user before merging the main branch into it.
   - *The worktree has uncommitted or unpushed work*: stop and tell the user. Never touch it.
   - *No phone connected*: ask the user to connect and unlock it.
3. **Check every device** with the screenshot the CLI saved for it (the path is in its summary): the right account, the right screen, images loading. Check the device, not the log: a log that says "Reloaded" can sit next to a red error screen. If a device has a `start` route and getting there is quick, navigate there (see the `pr-test-run` skill for driving devices). Otherwise say where to start.
4. **Report** in a short table: device, account, where it is, and anything not done (for example steps that need a physical device). Then list the test plan steps.
5. **During the test**, the apps run attached for hot reload (logs with the VM service URL, PIDs and screenshots are in the CLI's state directory, by default `.git/test_env/` in the main checkout, shared by every worktree), so a code fix can be hot reloaded without a new setup. When the test is done: `test_env --stop`. It stops the apps, shuts down the simulators and frees the lock. Only the owner can stop it.

## Rules

- One heavy job at a time: don't run test suites or builds yourself while a setup runs. Run anything heavy through the same lock: `test_env --with-heavy-lock -- <command>` (exit code 75 means the wait timed out).
- The local backend is shared by every worktree: a setup replaces its data. That's fine for testing. Never write to a shared or production backend during a setup.
- Simulators have no airplane mode. Offline steps need a physical Android phone over USB (see the tests playbook for the exact sequence).
- A broken simulator: `test_env --erase`. It's slow, because iOS keeps a freshly erased simulator busy for minutes.
- Never merge, approve or resolve review threads as part of a setup.
