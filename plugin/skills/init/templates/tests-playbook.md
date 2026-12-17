# Tests playbook: <my_app>

How test agents set up and run a PR's manual test in this project, and what earlier sessions learned the hard way. Read all of it before you start. Before you finish, add what you learned (see the last section).

## Your job

Run every step of the PR's test plan you can do yourself, prove each result, and report it on the PR. The user does the steps that need a human, and decides whether the PR is tested.

## Hard rules

- Never fix app code, merge, approve, or resolve review threads.
- Add `AI Tested` after your findings comment. Add `tested` only on the user's own words.
- Never take over the environment lock from another session. Wait, or ask.
- Never write to a shared or production backend.
- No secrets, tokens or personal data in this playbook, in PR comments or in screenshots.

## Starting a test

1. `test_env <pr> --owner T-<pr>`, in the background. It prints a summary with a screenshot per device.
2. Look at every screenshot: right account, right screen, images loading.
3. Check the plan's expectations against the database before you start. Test plans are written by people and agents, and their numbers can be wrong.

## Taking turns

There is one test environment. The CLI's owner lock says who has it (`test_env --status`). Before steps on a device the setup didn't boot: `test_env --claim T-<pr>`. When you're done: `test_env --stop`.

## Devices

| Name | What | Notes |
| --- | --- | --- |
| A, B, C | iOS simulators, reused by every setup | No airplane mode |
| Android emulator | Created by the CLI when a block asks for it | |
| Android phone | USB, the backend through `adb reverse` | Offline tests |
| iPhone | Wi-Fi, the backend on the Mac's LAN address | Needs the mobile-mcp helper app |

## Accounts

| Account | What it's for |
| --- | --- |
| `alice` | <the active user: content in every state> |
| `bob` | <a second user> |
| `moderator` | <review queue with items waiting> |
| `admin` | <feature flags> |

## Local backend

<How to check it runs, where its logs are, and how to query the database. For example the API URL, the SQL command, and which tables prove the most common results.>

## Offline

Simulators have no airplane mode, so offline steps run on an Android phone over USB. Airplane mode alone isn't offline there: requests still reach the local backend through the USB port forward.
1. Airplane mode on.
2. Remove the port forward (`adb reverse --remove-all`).
3. Wait about 8 seconds, so connections the app already had open time out.
4. Do the offline step.
5. Restore the port forward **before** airplane mode goes off. Otherwise the app's reconnect races the restore and fakes a failure.

## Driving devices

- mobile-mcp for everything it can do. Find controls by accessibility label.
- Take a screenshot after every action that matters. Element lists can include screens that aren't visible.
- Retry a tap that did nothing once before you call it a bug.
- `adb` or `xcrun simctl` for slow drags and press-and-hold. Two-finger gestures and an iPhone's airplane mode are left for the user.

## Reporting

One findings comment per PR: a table of every step, the result, and who ran it (agent or user), then "Not tested" with reasons, and "Left for you". Put a screenshot next to every failure. Then the `AI Tested` label. Then tell the user what's left, with the full PR URL.

## Handover

Before you finish:
- `test_env --stop`, and shut down anything you booted by hand.
- Update this playbook. Your last message says what you added.

## Gotchas

Add a row when something cost you time and could cost the next session time too. Edit a row in place instead of adding a second one. Keep it short.

| Gotcha | What to do | Found in |
| --- | --- | --- |
| Hot reload says "Reloaded" but the device shows an error screen | Trust the device, not the log. Take a screenshot | |
| A tap didn't register, so it looks like a bug | Retry once and take a screenshot before you report it | |
| Black screenshots from a physical phone | The phone is locked. Ask the user to unlock it | |
| The app shows fewer items than the test plan expects | Count in the database first. The plan may count items the test user can't see | |
