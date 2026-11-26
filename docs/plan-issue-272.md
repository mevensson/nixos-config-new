# Plan: reliable new-wt handoff during slow startup

Issue: [#272](https://github.com/mevensson/nixos-config-new/issues/272)

## Goal

Allow a slowly starting OpenCode agent to receive the original prompt once,
despite transient `agent_not_found` responses. Keep startup bounded, preserve
actionable failures, and prevent duplicate launches or prompt submissions.

## Current behavior

- `scripts/new-wt.sh` polls `agent list` for up to 60 seconds, then starts a
  separate 30-second readiness window. Any failed `agent get` or `agent read`
  immediately aborts, including the observed transient `agent_not_found`.
- Discovery currently suppresses CLI and JSON errors as though no agent exists.
- The helper already requires Herdr interactive readiness, an idle/done OpenCode
  agent, and both rendered welcome input controls. These checks must remain.
- `plugin/auto-tabs.sh` uses the default 30-second `agent start` timeout and
  retries every launch failure up to 15 times, even if OpenCode already launched.
- `tests/new-wt.sh` exercises successful pending responses, readiness timeout,
  blocked/disappeared agents, inspection errors, and submission errors. It does
  not reproduce the list/get race or transient failures from readiness reads.
- These shell tests are not currently included in the flake checks.

Paths below are relative to `users/profiles/programming/herdr/` unless stated
otherwise. The local CLI confirms `agent start --timeout` uses milliseconds,
defaults to `30000`, and accepts up to `300000`.

## Implementation steps

### 1. Define the startup policy and reproduce the race

Inspect the pinned Herdr CLI/API contract or source before implementing response
classification. Confirm error envelopes, pane/workspace inspection fields, and
which launch failures, if any, conclusively happen before command dispatch.
Do not infer retryability from human-readable error messages.

Extend `tests/stub.sh` and `tests/new-wt.sh` to reproduce:

- An agent listed in the new workspace whose first `agent get` calls return a
  nonzero exit with structured `agent_not_found`, followed by pending and ready.
- A ready agent whose `agent read` temporarily returns `agent_not_found` before
  the welcome controls become readable.
- An agent that remains absent until the startup deadline while its pane exists.

Record command calls and original prompt arguments, and model workspace/pane
inspection independently of agent detection. Use the fake clock to demonstrate
both recovery after more than the old 30-second readiness window and deadline
exhaustion without real waiting. Confirm the new regressions fail on the current
implementation; retain the existing passing scenarios.

### 2. Make helper startup bounded and identity-aware

Update `scripts/new-wt.sh`:

1. Use one 120-second startup deadline beginning immediately after successful
   worktree creation, shared by discovery and readiness. Do not reset it when an
   agent appears, disappears, or changes readiness. Keep the existing independent
   120-second prompt/activity timeout.
2. Validate discovery responses and surface CLI/API or malformed JSON failures
   instead of silently treating them as an empty list. A valid empty list is a
   wait condition while the expected workspace still exists.
3. Once selected, pin the pane and workspace; validate available identity fields
   on successful responses. Do not switch to another agent after disappearance.
4. Treat only a validated `agent_not_found` from startup `agent get` or
   `agent read` as transient. Before retrying, verify through pane/workspace
   inspection that the selected pane still belongs to the created workspace.
   Failure or ambiguity in that inspection is terminal. Reject a detectable
   replacement agent or incompatible identity rather than adopting it.
5. Handle valid launch-pending responses as pending. Preserve immediate failure
   for blocked startup, changed identity, missing resources, malformed responses,
   and all other API errors. Use the same classification for get/read errors.
6. After a transient read failure, restart the readiness checks; do not submit
   using stale readiness data. Retain both Herdr readiness and rendered-control
   checks before reaching the single prompt command.
7. Report the last startup condition on deadline exhaustion, state that no prompt
   was submitted, and print branch, path, workspace, and pane when known. Explain
   that the existing agent may still be launching. Keep submission/activity
   errors distinct, including their delivery-uncertainty guidance.

Keep polling paced and check the deadline before retries. Inspect the API's
request-timeout behavior and bound individual inspections to the remaining
budget if they can otherwise outlive it. The deadline covers startup inspection,
not git fetch, worktree creation, or the subsequent prompt/activity wait.

### 3. Prevent unsafe plugin relaunches

Update `plugin/auto-tabs.sh` and add `tests/auto-tabs.sh` with suitable stub
support:

- Pass `--timeout 90000` to `agent start`, leaving room for discovery and welcome
  control checks within the helper's 120-second startup window.
- After a failed start, inspect the same pane and launch state before considering
  another attempt. A matching agent or pending launch means no relaunch; leave
  readiness handling to the helper and report useful context.
- Retry only a documented, allowlisted pre-launch failure when inspection also
  confirms the original pane is eligible and no launch is in progress. Preserve
  a finite attempt limit and delay. If the pinned API provides no conclusive
  pre-launch classification, remove automatic retries rather than guessing.
- Unknown errors, inconsistent identity, unreadable state, and startup timeout
  without proof that dispatch never happened must not trigger another start.
- Emit workspace/pane identifiers and the original failure for terminal or
  uncertain outcomes. Preserve existing tab creation and naming behavior.

Test successful start, timeout with a pending or detected agent, ambiguous
absence, inspection failure, changed identity, and retry exhaustion for any
verified pre-launch retry case. Assert exact start-call counts and timeout
arguments; particularly, timeout after dispatch must produce one launch call.

### 4. Document recovery and complete verification

Update `skills/new-wt/SKILL.md` to explain the bounded startup window and that
startup failure can leave OpenCode launching in the existing pane. Recovery must
use the reported resource identifiers, inspect that pane's identity, readiness,
screen and submission state, and confirm whether submission occurred before
sending input. A pre-submission failure reports zero helper submissions; a
submission/activity error can mean delivery happened. Never automatically
recreate the worktree or resend after stalled/timeout responses.

Complete the helper regression matrix:

| Scenario | Expected helper prompt calls |
| --- | --- |
| List/get race, then pending and ready | Exactly one, original multiline text |
| Transient read disappearance, then fully revalidated readiness | Exactly one |
| Repeated absence or missing input controls until shared deadline | Zero |
| Missing workspace/pane or changed workspace/agent identity | Zero |
| Blocked startup | Zero |
| Malformed list/get/error response or genuine list/get/read API error | Zero |
| Idle without interactive readiness or without both welcome controls | Zero until all checks pass |
| Submission rejected, stalled, timed out, or otherwise unconfirmed | One attempt, never retried |

For failures, assert the diagnostic category and available resource identifiers.
Distinguish prompt command attempts from actual acceptance: the rejected fixture
currently records a call, not proof of submission. Assert the shared deadline
does not reset across discovery, pending state, or transient errors.

Run from the repository root:

```sh
sh users/profiles/programming/herdr/tests/new-wt.sh
sh users/profiles/programming/herdr/tests/auto-tabs.sh
sh -n users/profiles/programming/herdr/scripts/new-wt.sh
sh -n users/profiles/programming/herdr/plugin/auto-tabs.sh
nix flake check
```

Run ShellCheck on changed shell files when available, and retain trailing
newlines. If any Nix files are changed, run `fmt` followed by `check` as required
by `AGENTS.md`. The shell suites must be run explicitly unless wired into flake
checks during implementation.

After deploying the changed helper/plugin, verify in an isolated disposable
workspace with deliberately delayed OpenCode startup beyond 30 seconds: one
launch, the same pane throughout, and one delivery of the original prompt. Also
verify a beyond-deadline startup produces identifiers and zero helper prompt
calls even if the agent appears later. Record observed results before closing
the issue.

## Delivery checkpoints

Use the existing issue branch based on `main`. For each implementation step,
run its focused checks, present the diff and results, and wait for user
verification before committing. After the approved implementation commits,
push and create a PR referencing #272 according to the repository workflow.
