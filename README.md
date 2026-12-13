# OMP Sidebar for Tern

A resizable right-hand pane for [Tern](https://docs.stencil.so/tern/) on macOS. Follow OMP sessions, review Git changes, run local development servers and keep project notes alongside your terminal. Tern’s built-in Files pane stays available.

## Install

From this checkout, with Tern installed:

```sh
tern plugin install .
```

1. Open the command palette and run **Toggle OMP sidebar**.
2. Focus a terminal in your project. Run `omp` in that tab to use live History and Todo, or open a saved conversation from History.
3. If the tab has multiple OMP sessions, click the folder name in the bottom bar to choose one.

To update a copied installation, run `tern plugin install . --force`. For a live development checkout, see [Develop](#develop). If you used `omp-history`, follow the [upgrade instructions](#upgrading-from-omp-history).

### Requirements

Tested with Tern 0.9.53 on macOS. Changes, Servers, Scratch and the external app launchers require a local project. Remote panes show the folder and host without running local scans.

| Feature | Additional requirements |
| --- | --- |
| History timestamps | `/usr/bin/python3` and a saved local OMP session. Prompts and replies work without timestamps. |
| Project sessions | `/usr/bin/python3`, Git, Tern and a local OMP installation supporting `omp session lease --json`. |
| Git turn filters | `/usr/bin/python3` and Git |
| PR & worktrees | `/usr/bin/python3` and Git. PR status also needs an authenticated GitHub CLI (`gh`). |
| Servers | `/usr/bin/python3`, macOS `lsof` and the project’s package manager to run scripts. Reading `pnpm-workspace.yaml` also requires `/usr/bin/ruby`. |

### Widgets

Open **Edit widgets…** to add any of these controls:

- **OMP Sidebar** toggles the pane. Place it last to keep it on the right. The header button hides the pane.
- **Agent attention** cycles through waiting agents. If nobody is waiting, it opens the inbox when there are unread turns, otherwise the live overview.
- **Open in Zed**, **Open in VS Code** and **Open in GitHub Desktop** open the focused project’s Git root in the installed app. Zed and VS Code also accept a folder outside Git. Place these widgets before **OMP Sidebar** to group them, or use the **Open project in …** palette commands.

## Using the sidebar

The header shows the workspace project and host. Click the project name to collapse or expand the branch, ahead/behind counts, staged plus unstaged line totals and local TCP listener count. Click the listener count to open Servers.

The bottom bar shows the selected OMP session’s state and model. **Focus** jumps to that session. **Stop** interrupts its current turn. History and Todo follow that selection. Changes, Servers and Scratch follow the workspace terminal.

Each tab remembers its view. Each window remembers whether the sidebar is enabled, though Tern shares the layout when two windows show the same session. Tern also saves the sidebar width, header collapse state and widget selection locally.

### Agents

Agents groups live sessions in this window by **Needs attention**, **Working** and **Idle**. Each entry identifies the project, session, pane and model or command. It shows the current task or latest message and checklist progress when available. **Focus** jumps to the pane. **New agent** opens Tern’s configured agent in the current tab.

Below each session, Agents shows up to four running or queued subagents and background jobs from OMP’s live tray, including elapsed time and the current activity when available. **Focus** opens the parent pane for the full tray. Finished work drops off the list. The sidebar doesn’t read job output or scan session files for activity.

**Inbox** keeps the latest 20 completed or failed turns, newest first. Each entry shows the project, pane, elapsed time and a short reply preview when available. Turns that finish outside the focused pane are unread. **Focus** opens a live agent and marks the turn read. **Mark read** keeps the preview; **Dismiss** removes it. Closing an agent leaves its previews available until you reload the plugin or close the window.

### History

History shows recent prompts, the last completed reply and available timestamps in UTC. **Search** matches literal text in the latest 1,000 prompts and replies, newest first. Search again to update results or use **Clear** to return to recent activity.

**Project sessions** lists saved local conversations newest first, even when OMP isn’t running. Type to filter titles, opening prompt excerpts and project subfolders. Excerpts come from the first 64 KiB after each journal header. The picker follows the selected OMP session, or the workspace terminal if none is selected. It includes subfolders of the same Git root, not nested repositories or other worktrees. Outside Git, it matches the exact folder.

Choose a conversation to focus its live pane or resume it in a new tab in its original folder. The sidebar won’t launch a second copy if OMP reports the session is in use or ownership can’t be verified. It reads local journals under `OMP_AGENT_DIR/sessions` when configured, otherwise `~/.omp/agent/sessions` and `~/.pi/agent/sessions`. The list isn’t saved.

Hover over a message to read or copy the full text, save it as a quoted Scratch note, or use **+** to edit it into a task for the agent’s project. **Reuse** puts a prompt into an empty OMP draft without sending it.

Search and expanded messages reset when any of the latest eight messages changes. Tern doesn’t expose a conversation ID, so conversations with identical recent messages can look the same. History omits timestamps when multiple journal branches match.

### Todo

Todo shows the selected agent’s live checklist and progress. **Add** appends an item. Click the box beside an open item to mark it done. Both actions run OMP’s `/todo` command, so send or clear any draft first. Complete tasks with ambiguous labels or surrounding whitespace directly in OMP.

### Changes

**PR & worktrees** shows the current checkout first, then up to four other worktrees with their branches and paths. On a branch, opening the panel asks `gh` for the associated GitHub pull request, including its state and review decision. Local worktrees remain visible if GitHub is unavailable. Close and reopen the panel to refresh. Switching branches or commits clears the snapshot.

Open a filename in the editor or click **Diff** for an inline preview. **Hide** closes the preview. A partially staged file has separate staged and working-tree entries. **Copy patch** copies the full returned patch even when the preview is shortened. **Open Git** opens Tern’s Git block.

**Ask OMP** immediately sends a read-only review request for the file’s full staged or unstaged changes and focuses the agent. Choose an idle OMP session in the same local project with an empty prompt.

**Mark reviewed** tracks that exact patch in this window. Staged and working-tree marks are independent. A changed or removed patch loses its mark when refreshed.

**Comment** opens a searchable list of lines in the preview. Deleted lines use the old line number; additions and context use the new one. Collect up to 12 comments across files in the same repository. **Draft feedback** pastes them into the selected OMP composer without sending. **Send feedback** immediately asks for a read-only response. Both check the patches again and clear the batch after pasting. Remove outdated comments and reselect the lines before sending. Marks and unsent comments disappear when you reload the plugin or close the window.

When a local agent starts working, the sidebar records fingerprints of dirty files in memory. For the selected agent’s latest turn in the same repository, choose:

| Filter | Current Git changes shown |
| --- | --- |
| All changes | Conflicted, staged and unstaged files |
| Since turn | Files added or changed since capture, including concurrent edits |
| Already modified | Files that were dirty at capture |

A file edited both before and during a turn appears in both filters. Files that become clean disappear. The filters don’t establish authorship or narrow the diff sent for review. Capture runs asynchronously and can miss early edits. Resuming after a request for input keeps the baseline; reloading the plugin clears it.

### Servers

**Open** opens a local listener in the browser. **Preview** opens a browser split beside the workspace and reuses it for other ports in the same tab and project. If you move it to another tab, close it or navigate away, Preview opens a fresh split.

**Workspace** identifies managed listeners. **OMP** means a listener’s process ancestry leads to OMP. Detached servers may have no label. **Stop** rechecks the listener before sending `SIGTERM`. Listeners refresh every five seconds while Servers is open. Scripts refresh every 30 seconds. Use **Refresh** after editing a manifest. A broken manifest produces a warning without hiding other packages or running servers.

To run a single script, use **Search**, expand its package and click **Start**. **Pin** moves the script to Favorites. To launch several services:

1. Choose **Edit selection** and check the scripts you want.
2. Click **Done** and review the selection.
3. Click **Start workspace**. Busy managed terminals are skipped.

Pins and workspace selections are saved separately per project. Nothing starts automatically. Only run scripts from projects you trust.

**Server terminals** shows startup errors and exit codes. **Logs** previews recent output. **Show** opens a bottom split; **Hide** collapses it without stopping the server. **Restart** reruns the command. After you focus a managed terminal or reload the plugin, starting again uses a fresh tab and leaves the old shell alone.

Scripts come from `composer.json`, `package.json` and packages declared in `workspaces` (an array or a `packages` object) or `pnpm-workspace.yaml`. Directory globs include `apps/*`, `packages/**` and `!**/test/**`. Discovery skips symlinked directories and `node_modules`. An explicit `packageManager` takes precedence over lockfiles. Packages inherit the project’s npm, pnpm, Yarn or Bun selection unless they specify their own.

### Scratch

Start a line with `- [ ]` and a space, choose **Turn into task** on an existing line, or click **Add**. Enter continues a checklist. Enter on an empty checkbox returns to regular text.

- **Open tasks** lists unchecked lines. Click a square to complete a task, its label to jump to the note, or the send icon to prompt OMP. **Run next** sends the first open task in document order. Sending doesn’t mark it done.
- **To OMP** adds open tasks to OMP’s Scratch phase. Use **Select** first to send a subset. Editing the note resets the selection. An **OMP** badge marks a match on the visible checklist. **From OMP** imports unfinished todos. Both directions skip existing matches.
- **Archive** saves checked lines to `archive.md` beside the pad before removing them. If removal fails, retry in the same window before reloading to avoid copying the batch twice. **Archived** opens that file. **Clear** removes checked lines without archiving. **Undo** reverses the last completion or clear until the note changes.
- **Boards** opens Tern’s picker for project boards such as `TODO.md`, separate from the private pad.

Scratch only exchanges tasks with an OMP session in the same local project. If OMP hides its checklist, **To OMP** asks before sending without duplicate checks. The sidebar confirms an update only when it appears on the checklist.

Scratch rechecks the live note before sending tasks or removing checked lines. If another window changed it, review the refreshed list and try again. If Tern reports a disk conflict, use **Compare** in the editor before choosing which version to keep. Archive and Clear wait for the open pad to save first.

Switching away or hiding the sidebar saves and closes the editor. If the save fails or more edits arrive during the save, the editor stays open. Files may follow the editor into Tern’s data folder. Focus your terminal to return to the project.

## Keyboard shortcuts

| Shortcut | Command palette | Action ID |
| --- | --- | --- |
| ⌃⌘1 | Show OMP History | `plugin.omp-sidebar.history` |
| ⌃⌘2 | Show OMP Todo | `plugin.omp-sidebar.todo` |
| ⌃⌘3 | Show OMP Changes | `plugin.omp-sidebar.changes` |
| ⌃⌘4 | Show OMP Servers | `plugin.omp-sidebar.servers` |
| ⌃⌘5 | Show OMP Scratch | `plugin.omp-sidebar.scratch` |
| ⌃⌘J | Next waiting agent | `plugin.omp-sidebar.next-waiting` |
| ⌃⌘A | Quick-add Scratch task | `plugin.omp-sidebar.quick-add` |
| — | Show agent control center | `plugin.omp-sidebar.agents` |
| — | Show agent completion inbox | `plugin.omp-sidebar.inbox` |
| — | Search OMP history | `plugin.omp-sidebar.search-history` |
| — | Copy last OMP reply | `plugin.omp-sidebar.copy-last-reply` |
| — | Reuse last OMP prompt | `plugin.omp-sidebar.reuse-last-prompt` |
| — | Run next Scratch task | `plugin.omp-sidebar.run-next` |
| — | Review current diff with OMP | `plugin.omp-sidebar.review-diff` |
| — | Start workspace | `plugin.omp-sidebar.start-workspace` |

Hold Control and Command together. View shortcuts open the sidebar if hidden. Quick-add appends a task to the local workspace project’s Scratch pad without switching views or sending anything to OMP. The prompt names the project. Press Enter to save or Escape to cancel.

From any view, search the selected session, copy its last completed reply, or reuse its latest prompt as an unsent draft. **Run next Scratch task**, **Review current diff with OMP** and **Start workspace** require Scratch, an expanded text diff in Changes, and Servers respectively. These actions send or launch immediately.

Tern skips shortcuts already used by a preset. To customize them, use the action IDs in [Tern’s `keybinds` settings](https://docs.stencil.so/tern/guides/commands.md#plugin-actions-in-settingsjson).

## Local data

Scratch autosaves outside the checkout in Tern’s `plugin-data/omp-sidebar/scratch/<project-hash>/scratch.md`. These files are **plain text, not encrypted**. Moving the Git root or project folder leaves the old pad under the previous path’s hash. In an empty pad, **Import scratch.md** copies the project note without changing the original.

The timestamp helper keeps one local index at `plugin-data/omp-sidebar/prompt-times.json`. It contains file metadata, hashes, journal entry links and UTC timestamps, not message text. Switching journals replaces the index. Delete it to force a rebuild.

### Upgrading from `omp-history`

Versions before 0.4.0 used the plugin id `omp-history`. After installing this version, remove the old copy or link from `tern plugin dir`, move `plugin-data/omp-history` to `plugin-data/omp-sidebar` in Tern’s data folder to keep the sidebar width and server records, and put the **OMP Sidebar** widget back in the widget bar.

## Develop

See [AGENTS.md](AGENTS.md) for the module map, safety rules and verification guidance.

To work directly from this checkout, use `tern plugin link .` instead of installing a copy. If a copy is already installed, back it up and move it out of Tern’s plugin directory before linking. Tern reloads linked plugin files when they change.

Check the Luau code against the API your Tern ships and run the regression tests. [`luau-lsp`](https://github.com/JohnnyMorganz/luau-lsp/releases) is a separate install:

```sh
tern plugin types .
luau-lsp analyze --platform=standard --definitions=@tern=tern.d.luau window.luau lib/*.luau
python3 -m unittest test_servers test_prompt_times test_sessions test_baseline test_repo_context
./test_window.sh  # requires the standalone luau interpreter
```

`tern.d.luau` is generated per Tern version and is Git-ignored.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
