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

The helper waits for Herdr interactive readiness and OpenCode's rendered welcome
input controls before submitting once. A startup-readiness failure means the
prompt was not submitted. A submission/activity error (including
`agent_prompt_stalled` or a timeout) does not prove the prompt was lost. Inspect
the reported pane with `herdr agent get` and `herdr agent read` before deciding
whether to resend; never automatically retry the prompt or recreate the worktree.
