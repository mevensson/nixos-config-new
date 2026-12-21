# Issue #272 implementation checkpoints

## Step 1: API contracts and failing regressions

The installed CLI reports Herdr 0.9.5, matching the version in the issue.
Inspected the tagged upstream sources:

- [`src/api/schema/agents.rs`](https://github.com/herdrdev/herdr/blob/v0.9.5/src/api/schema/agents.rs):
  `AgentInfo` includes required `terminal_id`, `workspace_id`, and `pane_id`,
  plus optional native `agent_session` identity. `launch_pending` and
  `interactive_ready` default to false when omitted.
- [Socket API response shapes](https://github.com/herdrdev/herdr/blob/v0.9.5/docs/next/website/src/content/docs/socket-api.mdx):
  pane inspection returns `.result.pane`, including terminal, pane, and workspace
  identifiers; errors use `.error.code` and `.error.message`.
- [`src/cli/agent.rs`](https://github.com/herdrdev/herdr/blob/v0.9.5/src/cli/agent.rs):
  `agent start` already retries `agent_pane_busy` while it can prove the same
  terminal's shell is initializing. Its subsequent startup wait pins terminal,
  agent kind, and name. A startup `timeout` is returned after dispatch and does
  not establish that the process stopped.
- [`src/app/agents.rs`](https://github.com/herdrdev/herdr/blob/v0.9.5/src/app/agents.rs):
  `agent_pane_busy` precedes dispatch but can mean an agent already occupies the
  pane. `agent_pane_unavailable` can arise both before and after dispatch, so its
  code alone is not a safe retry condition.

Implementation implication: pin `terminal_id` as well as workspace/pane, and
prefer one plugin `agent start --timeout 90000` call with post-failure inspection
over duplicating the CLI's guarded shell-initialization retry loop. Do not retry
on timeout, transport uncertainty, or `agent_pane_unavailable`.

### Regression results before the helper fix

Command:

```sh
sh users/profiles/programming/herdr/tests/new-wt.sh
```

- Existing scenarios pass: `delayed`, `timeout`, `blocked`, `disappeared`,
  `api-error`, `stalled`, and `rejected`.
- New scenarios fail as expected: `transient-get`, `transient-read`, and
  `absent-startup`. Each aborts on the first structured `agent_not_found` instead
  of recovering or waiting until the deadline. None reaches prompt submission.
- The test runner now reports all scenarios and returns nonzero if any fail.
- Fixtures record inspection calls and independent get/read counts, expose pane
  and workspace inspection, and include terminal/pane identity in agent records.
  The get-race fixture requires recovery after 40 transient failures, followed by
  pending and ready states; the read-race fixture requires a fresh readiness
  inspection before the second read and submission.
- Shell syntax checks for both modified test scripts and `git diff --check`
  pass. No Nix files changed at this checkpoint.

## Step 2: bounded, identity-aware helper startup

`scripts/new-wt.sh` now uses one 120-second deadline for discovery and readiness.
Every startup CLI inspection is capped by the remaining budget using coreutils
`timeout`, with a one-second forced-termination grace period. This bounds the
request independently of Herdr's internal transport timeout, including any
protocol compatibility check performed by the CLI.

Discovery errors and malformed lists are terminal. After discovery, the helper
pins workspace, pane, and terminal identifiers, plus the agent name and native
session identity when available. Only structured `agent_not_found` failures from
get/read are retried, after successful workspace and pane inspection. A transient
read failure restarts readiness inspection. Both Herdr readiness and the rendered
welcome controls remain required. Startup failure reports resource identifiers,
zero prompt submissions, and the possibility that startup is still in progress.
Prompt/activity error handling remains separate and never resends automatically.

### Verification

- All 29 helper scenarios pass, including the three previously failing
  regressions, discovery and readiness API errors, malformed responses, missing
  resources, changed terminal/workspace/agent/session identity, incomplete welcome
  controls, and a prompt/activity timeout.
- The shared-deadline fixture spends 80 simulated seconds in discovery and 40
  in transient get failures, then fails at 120 rather than resetting the budget.
- A stalled get fixture leaves one second of budget and runs a real five-second
  blocking command. The inspection is terminated before submission and reports
  the startup inspection timeout.
- Successful recovery fixtures assert exactly one call with the original
  multiline prompt. Submission-error fixtures assert one attempt without retry;
  all startup-failure fixtures assert zero attempts and resource diagnostics.
- The fake clock now advances on polling sleeps, rather than on reads of the
  clock, so adding inspections cannot artificially consume the startup budget.
- Shell syntax checks, ShellCheck 0.11.0, and `git diff --check` pass.
- `nix flake check` passed during this checkpoint. No Nix files changed.

Plugin launch handling and skill recovery documentation remain for the next
implementation checkpoints. Live delayed-start verification has not yet run.
