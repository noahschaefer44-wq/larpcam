# Workflows

## Feature

1. State the goal and how it will be checked.
2. More than three files or a change to the data flow: `ios-architect` first. Otherwise start.
3. Implement, run the narrowest test, look at the screen (`visual-check`).
4. Pull request, then `/code-review`. Add `security-reviewer` when storage, network or permissions changed.
5. `docs-keeper` if a fact in docs/ changed.

## Bug

Reproduce, find the cause (`debugger` if it is not obvious), fix, add a test that failed before.

## Keeping sessions small

- New topic: `/clear`. Same topic, long session: `/compact` after a finished step.
- `/context` shows what fills the window. `/usage` shows which skill, agent or server costs most.
- Set up plugins and servers before a session, not during it: changing tools rebuilds the prompt cache.
- Lower `/effort` for routine work, raise it for hard bugs and architecture.
