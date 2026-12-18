# Working on OMP Sidebar

This repository contains a window-only [Tern](https://docs.stencil.so/tern/) plugin for macOS. Read [README.md](README.md) for the user-facing behavior. The plugin ID is `omp-sidebar`. Changing it affects saved data, widget references and key bindings.

## Where to make changes

| File | Responsibility |
| --- | --- |
| `plugin.toml`, `sidebar.css` | Plugin metadata, entry point, scoped styles and robot animations |
| `window.luau` | Window lifecycle, canvas layout, refresh scheduling, events, widgets and view commands |
| `lib/sidebar.luau` | Project and host resolution, header, navigation, pagination and helper processes |
| `lib/commands.luau` | Palette actions that operate on the current session or project |
| `lib/review_selection.luau`, `lib/handoff.luau` | Selected text and same-host OMP review and handoff drafts |
| `lib/checkpoints.luau`, `checkpoints.py` | Named message bookmarks and verified journal-prefix forks |
| `lib/agents.luau`, `lib/motion.luau` | Agent selection, monitor labels and activity, attention counts, snoozes, completion inbox, session dock and prompt delivery |
| `lib/projects.luau` | Live agent checkout resolution for project groups and worktree navigation |
| `lib/usage.luau`, `usage.py` | Local provider quota widget, usage picker and account redaction |
| `lib/cache.luau`, `cache.py` | Selected OMP request cache usage, savings and retention estimates |
| `lib/timeline.luau`, `timeline.py` | Window activity, test command outcomes, Git and GitHub Actions timeline |
| `lib/workspace.luau`, `workspace.py` | Project snapshots and additive restoration of local tab trees, sessions and explicitly selected servers |
| `lib/followups.luau` | Window-local agent and PR watches, snapshot checks and unsent follow-up drafts |
| `lib/history.luau`, `prompt-times.py`, `sessions.py`, `session_search.py` | Transcript search and reuse, journal timestamps, saved sessions, labels and forks |
| `lib/todo.luau` | Live OMP checklist and `/todo` commands |
| `lib/scratch.luau` | Private project notes, editor lifecycle, existing archives and the native Board picker |
| `lib/changes.luau`, `lib/review.luau`, `baseline.py`, `repo_context.py` | Git status, inline patches, review feedback, turn fingerprints, PR status and worktrees |
| `lib/servers.luau`, `servers.py`, `lib/runs.luau`, `runs.py` | Listeners, workspace scripts, saved run configurations, managed terminals and process validation |

Keep Luau modules in strict mode. Use Tern’s native canvas, editor, Board and Git APIs where they cover the operation. Check signatures in the installed SDK’s `tern.d.luau`; regenerate it with `tern plugin types .` when missing or after upgrading Tern. Don’t edit or commit the generated file.

## Invariants

- **Resolve the right target.** The selected OMP session and the last workspace terminal can differ. Use `Agents.source` for the session and `Sidebar.workspace_pane` for the workspace. Check `Sidebar.local_cwd` before passing a path to a local helper. A remote path can look like a local one.
- **Keep robot labels separate from identity.** Use `TabInfo.name` (the user’s name), not `TabInfo.title` (the focused pane’s title). Number duplicate labels across all live agents in pane ID order, before pagination. Route clicks through `Agents.focus_live` using the pane ID, never the label or display order.
- **Recheck after asynchronous work.** Use the fresh callback context. Discard replies for a superseded request, closed pane or changed project. Before a side effect, verify the identity and version of the item the user saw. A row number or PID alone can point to a different target after refresh.
- **Protect user input.** Use `Agents.paste_prompts` for prompt delivery. Preserve drafts and distinguish reuse from sending. Never type into a busy or user-controlled server shell. Starting a script requires an explicit action. Revalidate a listener before sending a signal.
- **Separate backlogs from agent plans.** Use Tern Board for project tasks and OMP Todo for the selected agent’s live checklist. Don’t duplicate project task management in Scratch or sync private notes into a board.
- **Protect notes and history.** Save Scratch before closing its editor. Keep private notes and existing archives under plugin data, not in the checkout. Keep reply previews and turn baselines in memory. Don’t log prompts, patches or terminal contents.
- **Keep comparisons honest.** Git baselines filter current dirty paths, not authorship. Preserve the distinction between staged and unstaged patches. Neither capture nor review should mutate Git state.
- **Bound rendering.** Use `Sidebar.clip` and the shared pagination helpers for long or repeated content. Keep the full source available for copy and review. Give repeated controls target-specific accessible labels. Preserve existing command IDs and shortcuts.

## Verification

Run checks from the repository root. See [development setup](README.md#develop) for dependencies.

- Luau: follow the `awk` and `luau-lsp analyze` steps in [Develop](README.md#develop). Tern 0.9.60 still declares `PaneEvent` twice. The workaround renames only the second declaration in a temporary copy. Drop it once the generated SDK declares the type once.
- Window behavior: `./test_window.sh` uses the standalone `luau` interpreter. If you add a module, include it in the fixture’s module list before its dependents. Cover stale callbacks and target changes for actions that send, save, launch or stop anything.
- Python helpers: run `/usr/bin/python3 -m unittest` with the matching module from [Develop](README.md#develop). Use temporary repositories and synthetic session data.
- UI: exercise the changed flow in an isolated Tern window. Check narrow and wide layouts, switching tabs and returning focus to the intended pane. The Luau fixture can’t verify native rendering or shell timing.
- Agent monitor: check unnamed and renamed tabs, duplicate labels after a state change, click-to-focus and collapse state after reload. For animation changes, compare native frames with `tern ctl --control "$endpoint" motion-at 0` and `motion-at 1600` for the idle robot. Keep preview captures out of commits.
- Fresh Tern profiles: before testing, run `tern ctl --control "$endpoint" system` for each isolated window. If “Let Tern keep omp up to date?” is pending and **Not Now** is its cancel action, run `tern ctl --control "$endpoint" dialog "$id" cancel` using that dialog’s ID. Leave other dialogs untouched. The prompt can appear a few seconds after launch, so check again right before `quit`. An unanswered prompt can block shutdown and trigger exit 137 after the harness’s 10-second timeout. After `quit`, verify the process exits, not just that it acknowledged the request.

Update the README when commands, settings, storage or visible behavior change. Report which checks ran and any live behavior you couldn’t exercise.
