---
name: new-wt
description: "Load only when the user starts a request with @new-wt (including plain text). Dispatch the task to a new Herdr worktree instead of doing it here. Never use for ordinary tasks, examples, or questions about new-wt."
---

# new-wt

`@new-wt <prompt>` is an explicit dispatch request. The prompt belongs only to
the agent started by `matte.auto-tabs` in the new Herdr workspace. Do not
investigate, plan, or perform the task here. If the prompt is missing, ask
for it and stop. Quoted examples and questions about the skill are not requests.

Stay in the original checkout and pane. Never substitute OpenCode's
`worktree_create` or `session.move`, `git worktree`, or `herdr worktree`
for the installed helper, even if dispatch fails.

## Steps

1. Derive a slug from the user's prompt:
   - lowercase ASCII letters and digits, words joined by single dashes
   - 3-5 words, at most 40 characters
   - verb-noun shape, e.g. `add-grub-theme`, `fix-build-problem`
   - if the prompt references an issue or PR number, prefix it, e.g. `issue-79-continue`
2. Run the installed helper exactly once. Pass only the task after the leading
   `@new-wt` on stdin, preserving its wording and line breaks. Use a quoted
   heredoc with a delimiter that does not appear on a line by itself in the task:

   ```sh
   new-wt --slug <slug> <<'PROMPT'
   <task without the invocation prefix>
   PROMPT
   ```

3. On success, report only the printed `branch`, `path`, `workspace`, and `pane`
   lines and stop. On failure, show the command output verbatim and stop;
   the worktree may still have been created.

## Recovery after a failed dispatch

The helper waits for Herdr interactive readiness and OpenCode's rendered welcome
input controls before submitting once. Use the failure message to distinguish
these cases:

- **Startup failure:** the helper sent no prompt. OpenCode may still be launching
  in the existing pane, even if Herdr temporarily reports `agent_not_found`.
- **Prompt rejected before submission:** the agent was blocked. Inspect the
  blocked UI and ask the user before answering it.
- **Submission or activity unconfirmed:** `agent_prompt_stalled` or a timeout
  after a submission attempt can mean the prompt was delivered.

If asked to recover, use the reported branch, path, workspace and pane. If the
pane was unknown, locate it with `herdr pane list --workspace <workspace>`.
Check `herdr pane get <pane>`, `herdr agent get <pane>` and
`herdr agent read <pane> --source recent-unwrapped --lines 120`. Confirm the
intended OpenCode session is ready and the original prompt was not submitted
before sending any input. If delivery remains uncertain, stop and report that
uncertainty. Never automatically resend, relaunch the agent or recreate the
worktree.
