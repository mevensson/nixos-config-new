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

Remaining contract check for the helper implementation: determine the CLI's
per-request transport deadline and cap inspection calls to the remaining shared
startup budget where necessary.
