# Personal Tern setup

OMP Sidebar adds a resizable right-hand pane to Tern and leaves the built-in Files pane alone. Each window remembers whether the sidebar is enabled. Tern still shares the layout when two windows display the same session. The header identifies the project and host. History and Todo follow the selected OMP agent; other views follow the workspace terminal. Click the project name to collapse or expand details. Tern remembers this choice.

For local projects the header shows the Git branch, commits ahead or behind the upstream, staged plus unstaged line counts, and the number of local TCP listeners. Click the server count to open Servers. Remote panes show the folder and host without local scans.

Select a view at the top:

- **Agents** groups live agents across all sessions in this window by **Needs attention**, **Working**, and **Idle**. Each entry identifies the project, session, pane and model or command. It shows the current task or recent message and checklist progress when available. **Focus** jumps to the pane. **New agent** opens Tern’s configured agent in the current tab.
- **History** shows recent prompts, the last completed reply, and saved prompt timestamps in UTC. **Search** looks for literal text in the selected agent’s latest 1,000 prompts and replies, newest first. Search again to update results or **Clear** to return to recent activity. Hover a message to read a shortened message in full, copy its full text, or save it to Scratch as a quoted note or task. **Reuse** puts a prompt into an empty OMP draft without sending it.
  - Search and expanded messages reset when the latest eight messages change, including when a reply updates. Tern does not expose a conversation ID, so two conversations with identical recent messages look the same. History omits timestamps when multiple journal branches match.
- **Todo** shows the selected OMP agent’s live todo list and progress. **Add** appends an item and the box beside an open item marks it done; both run OMP’s own `/todo` command in that session, so send or clear a draft in its prompt first. Complete ambiguous or whitespace-padded tasks directly in OMP.
- **Changes** lists conflicted, staged, and unstaged files. Click **Diff** for an inline preview, **Hide** to collapse it, or the filename to open the editor. A partially staged file has separate staged and working-tree previews. **Copy patch** copies the full returned patch even when the preview is shortened. **Ask OMP** sends a review request immediately and focuses the selected agent. It asks OMP to inspect that file’s current staged or unstaged changes without editing, even if the preview is shortened. The agent must be idle, in the same local project, with an empty prompt. **Open Git** opens Tern’s Git block. The list and expanded diff refresh while Changes is selected.
  - When a local agent starts working, the sidebar records fingerprints of dirty files in memory. For the selected agent’s latest turn in the same repository, **All changes** shows the whole list, **Since turn** shows new or changed files, and **Already modified** shows files that were dirty at the start. Files edited again can appear in both filters. Resuming after a request for input keeps the baseline.
  - These are filters on current Git changes, not an edit history. Concurrent edits count, and files that are clean again disappear. **Diff** and **Ask OMP** still use the full staged or unstaged file diff. Capture runs asynchronously and can miss edits made before it finishes. It requires `/usr/bin/python3` and Git. Reloading clears the baselines.
- **Servers** lists local TCP listeners and project scripts. **Open** opens localhost and **Stop** rechecks the listener before sending `SIGTERM`. **Search** filters scripts. Click a package to collapse or expand it. **Pin** moves a script to Favorites. **Start** runs one script in a dedicated terminal.
  - Choose **Edit selection**, check the scripts you want, then click **Done**. Review the selection before clicking **Start workspace**. Pins and selections are saved separately per project. Nothing starts automatically. Busy managed terminals are skipped.
  - Listeners refresh every five seconds while Servers is open. Scripts refresh separately every 30 seconds. Click **Refresh** to pick up a manifest change immediately. A broken manifest shows a warning without hiding running servers or scripts from other readable packages.
  - **Server terminals** shows startup errors and exit codes. **Logs** previews recent output. **Show** brings the terminal into a bottom split; **Hide** collapses it without stopping the server. **Restart** reruns its command. After you focus a server terminal or reload the plugin, starting again uses a fresh tab and leaves the old shell alone. The list refreshes while Servers is selected.
  - Scripts come from the project’s `composer.json`, `package.json`, and packages declared in `workspaces` (array or `packages` object) or `pnpm-workspace.yaml` (uses macOS `/usr/bin/ruby` for YAML). Use directory globs such as `apps/*`, `packages/**` and `!**/test/**`. Symlinked directories and `node_modules` are skipped. `packageManager` selects npm, pnpm, Yarn or Bun before lockfile detection. Packages inherit the project manager unless they specify their own.
- **Scratch** is a project note and a checklist in one. Start a line with `- [ ]` and a space, use **Turn into task** on an existing line, or **Add** a task at the end. Enter continues a checklist; Enter on an empty checkbox returns to regular text. In History, click **+** on a prompt or reply to edit it into a task for the agent’s project.

### Scratch tasks

- **Open tasks** lists unchecked lines. Click the square to complete a task, its label to jump to the note, or the send icon to prompt OMP. **Run next** sends the first open task in document order. Sending a prompt doesn’t mark it done.
- **To OMP** adds open tasks to OMP’s Scratch phase. Use **Select** first to send only selected tasks. Changing the note resets the selection. An **OMP** badge marks a match on the visible checklist. **From OMP** imports unfinished todos. Both directions skip existing matches.
- **Archive** saves checked lines to `archive.md` beside the private pad before removing them. If removal fails, retry in the same window before reloading the plugin to avoid copying the same batch twice. **Archived** opens that file. **Clear** removes checked lines without archiving. **Undo** reverses the last completion or clear until the note changes.
- **Boards** opens Tern’s picker for discovered project boards such as `TODO.md`, separate from your private notes.

A bar along the bottom shows in every view whether the tab’s OMP session is working, idle, or waiting for you, and its model. **Stop** interrupts the current turn and **Focus** jumps to the session. Each tab remembers its selected view across reloads and restarts.

**Agents → Inbox** keeps the latest 20 completed or failed turns in this window, newest first. Each shows the project, pane, elapsed time and a short preview of the last assistant message when available. Turns that finish outside the focused pane are unread. **Focus** jumps to a live agent and marks that turn read. **Mark read** keeps the preview; **Dismiss** removes it. Closing an agent leaves its previews available. Reloading the plugin or closing the window clears the inbox.

Add **Agent attention** in **Edit widgets…** to see waiting agents even with the sidebar hidden. Click the count or run **Next waiting agent** to cycle through them. When nobody is waiting, the widget opens unread completions if any, otherwise the live overview.

Scratch autosaves outside the checkout, in Tern’s `plugin-data/omp-sidebar/scratch/<project-hash>/scratch.md`, keyed by the local Git root or folder. These are ordinary local files, not encrypted. In an empty pad, **Import scratch.md** copies the original project note without changing it. If you move a project, its old pad stays under the previous path’s hash. Switching away or hiding the sidebar saves and closes the editor.

Click the project name in the bottom bar to choose an OMP session in the tab. Scratch only exchanges tasks with a session in the same local project. If OMP hides its checklist, **To OMP** asks before sending without duplicate checks. A sent update is confirmed only when the checklist shows it. Use **Previous** and **Next** for long lists.

The Scratch editor lives in Tern’s data folder, so Files may follow it there while you edit. Focus your terminal to return to the project. Scratch, Changes, Servers and external editor launchers require a local project.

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

## Install

From this checkout, with Tern installed:

```sh
tern plugin install .
```

Use **Toggle OMP sidebar** in the command palette. To add the button, open **Edit widgets…** and put **OMP Sidebar** last in the widget bar. Use the header button to hide the pane and the widget to bring it back. Tern keeps the widget selection and sidebar width locally.

In **Edit widgets…**, place **Open in Zed**, **Open in VS Code**, and **Open in GitHub Desktop** before **OMP Sidebar** to group them on the right. Each also has an **Open project in …** palette command. They open the focused project’s Git root in the installed macOS app. Zed and VS Code open the project folder when it isn’t in Git; GitHub Desktop needs a Git repository.

Verified on Tern 0.9.53 on macOS. Prompt timestamps require `/usr/bin/python3` and a local, saved OMP session. History still shows prompts and replies if timestamps aren’t available. Servers also requires Python 3 and macOS `lsof`; starting a script requires its package manager.

The timestamp helper keeps one local index at `plugin-data/omp-sidebar/prompt-times.json`. It contains file metadata, hashes, journal entry links and UTC timestamps, not message text. Switching journals replaces the index. Delete it to force a rebuild.

### Upgrading from `omp-history`

Versions before 0.4.0 used the plugin id `omp-history`. After installing this version, remove the old copy or link from `tern plugin dir`, move `plugin-data/omp-history` to `plugin-data/omp-sidebar` in Tern’s data folder to keep the sidebar width and server records, and put the **OMP Sidebar** widget back in the widget bar.

## Develop

To work directly from this checkout, use `tern plugin link .` instead of installing a copy. If a copy is already installed, back it up and move it out of Tern’s plugin directory before linking. Tern reloads linked plugin files when they change. For a copied install, update with `tern plugin install . --force`.

Check the Lua against the API your Tern ships, and run the helper tests. [`luau-lsp`](https://github.com/JohnnyMorganz/luau-lsp/releases) is a separate install:

```sh
tern plugin types .
luau-lsp analyze --platform=standard --definitions=@tern=tern.d.luau window.luau lib/*.luau
python3 -m unittest test_servers test_prompt_times test_baseline
./test_window.sh  # requires the standalone luau interpreter
```

`tern.d.luau` is generated per Tern version and is Git-ignored.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
