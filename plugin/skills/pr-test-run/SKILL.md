---
name: pr-test-run
description: Run the manual test plan of a Flutter pull request as a test agent - set up the environment, walk through every step you can on the simulators and phones with mobile-mcp, check results in the database and logs, post a findings comment on the PR, add the AI Tested label and update the tests playbook. Use when asked to "test PR 105", "run the test plan for 105", or when a coordinating session starts you as the test session for a PR.
---

# Run a PR's test plan

You test one PR and then you're done. You report what you saw. You don't decide whether the PR is good: the user does.

## Before anything else

Read the project's **tests playbook** (the path is in `test_env.yaml` under `playbook:`, default `docs/testing/tests-playbook.md`) and follow it. It holds what earlier test sessions learned about this project's devices, data and pitfalls. It wins over this skill where they differ.

## Steps

1. **Set up** with the `pr-test-setup` skill, under your own name (`--owner T-<pr>`). Before steps on a device the setup didn't boot, claim the environment first: `test_env --claim T-<pr>`.
2. **Walk through every step of the test plan you can do yourself.** Drive the devices with mobile-mcp (see below). Check results where they're cheapest to prove. Often that's the database or the backend logs, not the screen: a row that changed, a policy that refused a write, a request that never arrived.
3. **Leave alone** the steps that need a human: how a gesture feels, a real camera, anything the playbook lists as human-only. Mark them as left for the user.
4. **Report on the PR** with one findings comment (template below), then add the `AI Tested` label. That label means an agent ran the steps. It isn't a verdict.
5. **Tell the user** what they still need to check, with the full PR URL. If a coordinating session started you, tell it too.
6. **Add `tested` only on the user's own words** ("consider it tested" or similar).
7. **Before you finish:**
   - stop the environment (`test_env --stop`) and any device you booted by hand;
   - update the playbook with anything new you learned (rules below).

## Driving devices with mobile-mcp

[mobile-mcp](https://github.com/mobile-next/mobile-mcp) drives iOS simulators, Android emulators and phones with the same tools. The plugin brings it. Use its tools by their own names: `mobile_list_available_devices` for the device ids, `mobile_list_elements_on_screen` to read the screen, `mobile_click_on_screen_at_coordinates` with an element ref to tap, `mobile_type_keys` to type, `mobile_swipe_on_screen`, `mobile_save_screenshot`, and `mobile_batch_commands` for a known sequence. Pass the simulator id, emulator name or phone serial to every call. A real iPhone needs its helper app installed first.

If two mobile-mcp servers are connected, use either, not both on the same device.

- Find controls by their accessibility label, not by coordinates. If a control has no label, report it as a finding: it's also a problem for screen-reader users.
- After every action that matters, take a screenshot and look at it. Element lists can include screens that aren't visible.
- A tap that seems to do nothing: retry it once before you call it a bug. Some taps don't register.
- mobile-mcp can't do two-finger gestures or switch airplane mode on an iPhone. Fall back to `adb` or `xcrun simctl` for slow drags and press-and-hold, or leave the step to the user.

## Findings comment

```markdown
## 🤖 AI test: <short result>

Setup: `test_env <pr>` · devices: A (alice, iOS simulator), B (moderator, iOS simulator)

| # | Step | Result | Who |
| --- | --- | --- | --- |
| 1 | <step from the plan> | ✅ <what you saw, and where you proved it> | agent |
| 2 | <step> | ❌ <what happened instead> | agent |
| 3 | <step> | ⏭ needs a real phone | user |

**Not tested:** <step and why>

**Left for you:** <the steps the user still has to do>
```

Keep results factual: what you did, what you saw, where you proved it. Put a screenshot next to every ❌.

## Updating the playbook

The last step of every session is to add what you learned, so the next session doesn't trip over it:
- Add a row to the gotchas table when something cost you time and could cost the next session time too. Note the PR where you found it.
- Edit an existing row in place instead of adding a second one.
- Keep it short.
- Never write secrets, tokens or personal data.
- Keep the playbook about the process (devices, data, setup, reporting), not about individual screens. Controls are found by their accessibility labels.

## Never

- Fix the app code, even when the fix is obvious. Report it.
- Merge, approve, or resolve review threads.
- Add `tested` on your own judgement.
- Reset the shared local backend outside a setup, or write to a shared or production backend.
- Take over the environment lock from another session.
