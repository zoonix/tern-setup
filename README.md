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

Tested with Tern 0.9.60 on macOS. Changes, Servers, Scratch and the external app launchers require a local project. Remote panes show the folder and host without running local scans.

| Feature | Additional requirements |
| --- | --- |
| History timestamps | `/usr/bin/python3` and a saved local OMP session. Prompts and replies work without timestamps. |
| Project sessions | `/usr/bin/python3`, Git, Tern and a local OMP installation supporting `omp session lease --json`. |
| Git turn filters | `/usr/bin/python3` and Git |
| PR & worktrees | `/usr/bin/python3` and Git. PR status also needs an authenticated GitHub CLI (`gh`). |
| Usage | `/usr/bin/python3` and a local OMP installation supporting `omp usage --json`. |
| Prompt cache | `/usr/bin/python3`, Tern and usage data in a local OMP journal. |
| Activity timeline | Git and `/usr/bin/python3` for commits. GitHub Actions requires an authenticated `gh`. |
| Workspaces | Same as Project sessions. Starting a server also requires its usual tools. |
| Tests | [Test Explorer](https://github.com/sneaky-bulgarian/tern-plugins/tree/main/tern-testview) installed on the local Tern host. |
| Servers | `/usr/bin/python3`, macOS `lsof` and the project’s package manager to run scripts. Reading `pnpm-workspace.yaml` also requires `/usr/bin/ruby`. |

### Widgets

Open **Edit widgets…** to add any of these controls:

- **OMP Sidebar** toggles the pane. Place it last to keep it on the right. The header button hides the pane.
- **Agent attention** cycles through waiting agents. If nobody is waiting, it opens the inbox when there are unread turns, otherwise the live overview.
- **Inbox** shows the unread count. Click it for the three latest completions without opening the sidebar. You can **Focus** a live agent, **Mark read**, or **Dismiss** from the card. Choose **Open full inbox** for all retained turns and longer previews.
- **OMP usage** shows the lowest reported percentage left across local accounts, not the selected pane’s context window. Open **Show OMP usage and quotas** for provider limits and local reset times. The widget checks every five minutes while displayed and retries failures after 30 seconds. The sidebar keeps readings in memory and omits account identifiers.
- **OMP cache** shows the share of input tokens reused on the last saved request in the selected local session. Click it or use **Agents → Cache** for token counts, estimated savings or extra cost compared with uncached input, and estimated expiry. Cost uses OMP’s reported rates, including cache writes, not your bill. The widget reads only the last 1 MiB of the journal and refreshes every 30 seconds while displayed.
- **Open in Zed**, **Open in VS Code** and **Open in GitHub Desktop** open the focused project’s Git root in the installed app. Zed and VS Code also accept a folder outside Git. Place these widgets before **OMP Sidebar** to group them, or use the **Open project in …** palette commands.

## Using the sidebar

The header shows the workspace project and host. Click the project name to collapse or expand the branch, ahead/behind counts, staged plus unstaged line totals and local TCP listener count. Click the listener count to open Servers. The expanded header reserves space for these details while they load. Sidebar width is relative to the whole tab, subject to Tern’s minimum pane sizes.

The bottom bar shows the selected OMP session’s state and model. **Focus** jumps to that session. **Stop** interrupts its current turn. History and Todo follow that selection. Changes, Servers and Scratch follow the workspace terminal.

Each tab remembers its view. Each window remembers whether the sidebar is enabled. When you move a tab to another window or share a session, select a sidebar view in the new window to take over the existing sidebar. Only the controlling window refreshes it. Tern also saves the sidebar width, header collapse state and widget selection locally.

Tern persists the sidebar canvas and shares it with clients viewing the same session. They can see whatever the sidebar shows, including History prompts and replies, completion previews, Git patches, server logs and the Scratch preview.

### Agents

**Timeline** opens a searchable feed for the local project, newest first in local time. It combines the last 40 commits on HEAD and 20 recent GitHub Actions runs with agent completions and recognized test commands. The window remembers the last 100 local events across projects until reload. For tests it records the runner and exit status, not command arguments, output or individual test cases. Compound shell commands, agent-internal tools and Test Explorer’s private results aren’t included.

**Cache** warns in the last minute of an estimated retention window and after it passes. OMP’s reported 5-minute or 1-hour cache writes take precedence. Otherwise the meter estimates 5 minutes for Anthropic and 30 minutes for direct OpenAI GPT-5.5 and newer. Reuse can extend retention. Direct Codex and unknown providers don’t get a countdown without a reported deadline.

Open **Agents** or run **Show agent control center** to see live sessions in this window grouped by **Needs attention**, **Working** and **Idle**. Each entry identifies the project, session, pane and model or command. It shows the current task or latest message and checklist progress when available. **Focus** jumps to the pane. **New agent** opens Tern’s configured agent in the current tab.

**By project** groups the list by local Git checkout, including agents in subfolders. Worktrees stay separate. Outside Git the folder is the group, and remote folders are grouped by host and path without a local lookup. Within each project, agents needing attention come first. Turn **By project** off to return to status groups. Tern remembers this choice.

**Later · 10m** moves a waiting agent to **Snoozed** and skips it in the attention widget and **Next waiting agent**. Click **Resume** to bring it back early. If it still needs input after ten minutes, it returns to the waiting count. A state change or a different question detected in Agents ends the snooze. Snoozes are local to this window and reset on reload. They don’t answer the prompt or silence Tern’s own notifications.

#### Agent monitor

Each robot keeps its shape for the life of its pane. Color shows status. When an agent has a checklist, the bar and count show how many items are done or dropped. Hover over the robot or its label for the current task, observed working time, model or command, folder path, status and pane ID. Timing starts when the sidebar sees the agent working and resets when work stops or the plugin reloads.

A highlight marks the selected agent in the current tab. For waiting agents, the sidebar previews the current question or approval when OMP exposes it. Click the robot to focus the pane and respond there.

To name a robot, rename its tab in Tern. Otherwise it uses the agent’s folder name, or **Agent** if the folder is unknown. Long names are shortened. Matching labels get numbers in pane ID order across all pages, so **API 1** and **API 2** keep their numbers when they switch between working and idle.

| Robot | Meaning |
| --- | --- |
| Amber, pulsing | Waiting for input |
| Muted amber, still | Snoozed |
| Green | Working. The animation changes for reading, writing, testing, thinking and context compaction when recognized. |
| Blue, breathing | Idle |
| Mint, hopping twice | Turn completed |
| Red, glitching | Turn failed |

The robots and **RUN**, **WAIT**, **LATER** and **IDLE** counts cover the current page. Working robots use OMP’s compaction indicator or a running tool from the latest message. If neither identifies the activity, they use the active checklist item as a hint. Completed and failed turns can stay visible on idle robots until acknowledged. The graph shows the last 16 agent state changes across the window, not CPU usage. The CRT effect requires Tern 0.9.59 or later.

Click the status label to collapse or expand the monitor. **FAULT** takes priority over **INPUT** when the page shows both a failure and an agent waiting for input. Otherwise the label reads **ONLINE** when neither needs attention. Tern remembers the collapse setting locally.

#### Activity and inbox

Below each session, Agents shows up to four running or queued subagents and background jobs from OMP’s live tray, including elapsed time and the current activity when available. **Focus** opens the parent pane for the full tray. Finished work drops off the list. The sidebar doesn’t read job output or scan session files for activity.

**Inbox** keeps the latest 20 completed or failed turns, newest first. Each entry shows the project, pane, elapsed time and a short reply preview when available. Turns that finish outside the focused pane are unread. **Focus** opens a live agent and marks the turn read. **Mark read** keeps the preview; **Dismiss** removes it. Closing an agent leaves its previews available until you reload the plugin or close the window.

On Tern 0.9.58 or later, **Configure OMP agent notifications** sets background notifications for this window. Choose **Needs input and failures** (default), **Also notify on success**, or **Off**. The sidebar skips categories already enabled in **Settings → Agents → Notifications**. Those Tern alerts work independently, even with the sidebar setting off.

Sidebar notifications show the event and pane number, never the prompt or reply. Click to return to the agent. A turn that triggers a sidebar notification is unread even if its pane was selected while Tern was in the background. Focusing the pane marks its current completion read. **Mark read** and **Dismiss** clear the native tab mark and Tern inbox alert without moving focus, only for the current completion of an idle agent.

### History

History shows recent prompts, the last completed reply and available timestamps in UTC. On Tern 0.9.57 and later, relative links and images in Markdown replies resolve from the selected agent’s current working directory. Reply previews don’t offer to run shell code blocks. **Search** matches literal text in the latest 1,000 prompts and replies, newest first. Search again to update results or use **Clear** to return to recent activity.

**Project sessions** lists saved local conversations even when OMP isn’t running. Pinned conversations appear first, then recent ones, newest first in each group. Use **Manage pins…**, **Rename conversation…** or **Edit tags…** at the bottom of the picker, then choose a conversation. Clear a name or tag list to reset it. Pins, names and tags stay in local plugin storage per project. They don’t change OMP journals. Moving or replacing a journal can break the association.

Type to filter names, tags, titles, opening prompt excerpts and project subfolders. Excerpts come from the first 64 KiB after each journal header. The picker follows the selected OMP session, or the workspace terminal if none is selected. It includes subfolders of the same Git root, not nested repositories or other worktrees. Outside Git, it matches the exact folder.

**Search saved** scans prompts and replies across those journals for literal text, ignoring case. It shows the first match in each of the 100 most recently updated matching conversations. It skips tool output and hidden reasoning and keeps no search index.

**Fork** sends `/fork pane` to the selected idle OMP session with an empty draft. To branch from a journal instead, choose **Fork saved conversation…** in the picker. This opens `omp --fork` in a right split, even if the original session is open. Both require an OMP version with native forks.

**Hand off** takes the selected idle agent’s latest completed exchange and asks for an optional next instruction. Choose another idle OMP session on the same host, including one in a different tab. The prompt (up to 4,000 bytes) and reply (up to 8,000 bytes) land in an empty draft for you to review. Tool output isn’t included.

Hover over a saved prompt or reply and choose **Save checkpoint**. Give it a name, then use **Checkpoints** to read the message, fork through it in a new pane or remove the bookmark. Re-bookmark the same message to rename it. If the text appears more than once in the journal, choose a unique nearby message instead.

Checkpoints store names and fingerprints in local plugin data, not message text. They require the original local journal. Appending turns is fine; replacing the journal or changing earlier messages invalidates the bookmark. OMP reads the fork from an anonymous temporary file containing only the journal through that message. Forking doesn’t roll back files or copy separate artifact folders.

Choose a conversation to focus its live pane or resume it in a new tab in its original folder. The sidebar won’t launch a second copy if OMP reports the session is in use or ownership can’t be verified. It reads local journals under `OMP_AGENT_DIR/sessions` when configured, otherwise `~/.omp/agent/sessions` and `~/.pi/agent/sessions`. The list isn’t saved.

Hover over a message to read or copy the full text or save it as a quoted Scratch note. **Reuse** puts a prompt into an empty OMP draft without sending it.

While History is visible, it checks the latest eight messages for idle conversation switches such as `/new` and `/resume`. Changes reset search and expanded messages. Tern doesn’t expose a conversation ID, so conversations with identical recent messages can look the same. History omits timestamps when multiple journal branches match.

### Todo

Todo shows the selected agent’s live checklist and progress. **Add** appends an item. Click the box beside an open item to mark it done. Both actions run OMP’s `/todo` command, so send or clear any draft first. Complete tasks with ambiguous labels or surrounding whitespace directly in OMP.

### Follow-ups

Open **Agents → Follow-ups** to watch a working local agent’s next completion or failure. For GitHub, choose **Changes → PR & worktrees → Watch**. The sidebar checks once a minute for a change in submitted reviews, unresolved threads or completed checks. You can switch tabs or close the sidebar while waiting.

A toast announces the first matching event. Return to **Follow-ups** to draft or dismiss the result, or stop a pending watch. Choose an idle OMP session in the same folder for an agent result, or the same checkout and branch for a PR. Drafts can include an agent reply excerpt or GitHub feedback. Review the text before pressing Enter. The sidebar never sends a follow-up automatically or replaces an existing draft.

Watches belong to this window and disappear on plugin reload. Closing the source pane cancels a pending watch. PR watches stop if the PR changes identity, closes or fails to refresh three times in a row.

### Changes

**PR & worktrees** shows the current checkout first, then up to four other worktrees. On a branch, it asks `gh` for the associated pull request, review decision, check results and unresolved threads. The panel refreshes about once a minute while visible. Use **Refresh** for an immediate update or **Open PR** for the full discussion. Switching branches or commits clears the panel. Local worktrees remain visible if GitHub is unavailable.

Worktrees with live local agents have a shortcut to focus the matching pane. If several agents share a checkout, choose one from the picker. The sidebar checks the agent’s Git root again before moving focus.

**Draft fix** rechecks the PR and puts failed checks and unresolved feedback into an empty OMP composer for the same checkout and branch. Partial GitHub results disable drafting and watching. The sidebar reads at most 100 checks, latest reviews and threads each.

**Tests** opens Test Explorer beside the workspace. To enable it, run `tern plugin install github.com/sneaky-bulgarian/tern-plugins/tern-testview`. Only open trusted projects: test discovery can import project code. Choose a test or suite and press Enter to run it, select a failure to see its trace, or press O to open the source. Test Explorer stores results separately and adds a Python hook through `PYTHONPATH` in new panes to follow pytest and unittest runs, including agent runs. Its **Follow test runs in panes (on/off)** command controls that hook. Run Vitest and Jest from the explorer itself.

Open a filename in the editor or click **Diff** for an inline preview. **Hide** closes the preview. A partially staged file has separate staged and working-tree entries. **Copy patch** copies the full returned patch even when the preview is shortened. If a refresh replaces the row or preview before your click arrives, select it again. **Open Git** opens Tern’s Git block.

**Ask OMP** immediately sends a read-only review request for the file’s full staged or unstaged changes and focuses the agent. Choose an idle OMP session in the same local project with an empty prompt.

**Mark reviewed** tracks that exact patch in this window. Staged and working-tree marks are independent. A changed or removed patch loses its mark when refreshed.

**Comment** opens a searchable list of lines in the preview. Deleted lines use the old line number; additions and context use the new one. Collect up to 12 comments across files in the same repository. **Draft feedback** pastes them into the selected OMP composer without sending. **Send feedback** immediately asks for a read-only response. Both check the patches again and clear the batch after pasting. Remove outdated comments and reselect the lines before sending. Marks and unsent comments disappear when you reload the plugin or close the window.

When a local agent starts working, the sidebar records fingerprints of dirty files in memory. For dirty submodules, it includes the checked-out commit, not the contents of individual files inside the submodule. For the selected agent’s latest turn in the same repository, choose:

| Filter | Current Git changes shown |
| --- | --- |
| All changes | Conflicted, staged and unstaged files |
| Since turn | Files added or changed since capture, including concurrent edits |
| Already modified | Files that were dirty at capture |

A file edited both before and during a turn appears in both filters. Files that become clean disappear. The filters don’t establish authorship or narrow the diff sent for review. Capture runs asynchronously and can miss early edits. Resuming after a request for input keeps the baseline; reloading the plugin clears it.

### Servers

**Workspaces → Save this project** saves one snapshot per local checkout. It includes tiled terminals, their folders and tab splits, saved OMP conversations, selected or managed workspace scripts and references to saved run configurations. Other projects, remote panes, floating windows, drafts and shell commands aren’t saved. The snapshot stays in local plugin storage.

To reopen a workspace, choose its path under **Restore** from any local project. Existing terminals in matching folders and live conversations count toward the snapshot. Missing panes open in new tabs without moving or closing your current ones. Agents resume only if the original journal and session ownership can be verified.

Servers are off by default. Toggle individual scripts or run configurations, then choose **Restore and start**. Review the project before launching. Changed manifests, edited run configurations and unavailable folders are skipped. **Forget snapshot** removes the snapshot, not your sessions or server settings.

Under **Run configurations**, click **Add**, enter a name and an executable (for example `npm`), then set **Arguments** (`run dev`), **Working directory** (`apps/web`, relative to the project root) or **Environment** (`PORT=3000 TITLE="My app"`). Quote spaces in arguments and values. **Save configuration** stores the settings locally for this project. Environment values are plain text, so don’t put secrets here. Click **Run** to launch it in a new terminal tab or select it when restoring a workspace.

**Open** and **Preview** use the listener’s IPv4 or IPv6 address. For wildcard binds they use `127.0.0.1` or `[::1]`. **Open** uses your browser. **Preview** opens a browser split beside the workspace and reuses it for other ports in the same tab and project. If you move it to another tab, close it or navigate away, Preview opens a fresh split.

**Workspace** identifies managed listeners. **OMP** means a listener’s process ancestry leads to OMP. Detached servers and slow terminal lookups may leave a listener without a label. **Stop** rechecks the listener before sending `SIGTERM`. Listeners refresh every five seconds while Servers is open. Scripts refresh every 30 seconds. Use **Refresh** after editing a manifest. A broken manifest produces a warning without hiding other packages or running servers.

To run a single script, use **Search**, expand its package and click **Start**. **Pin** moves the script to Favorites. To launch several services:

1. Choose **Edit selection** and check the scripts you want.
2. Click **Done** and review the selection.
3. Click **Start workspace**. Busy managed terminals are skipped.

Pins and workspace selections are saved separately per project. If the project, selected scripts or their order changes before a click reaches the sidebar, review the selection and click **Start workspace** again. Nothing starts automatically. Only run scripts from projects you trust.

**Server terminals** shows startup errors and exit codes. **Logs** previews recent output. **Show** moves the terminal into a bottom split. **Hide** returns it to a background tab without parking it or stopping the server. **Restart** reruns the command. After you focus a managed terminal or reload the plugin, starting again uses a fresh tab and leaves the old shell alone.

Scripts come from `composer.json`, `package.json` and packages declared in `workspaces` (an array or a `packages` object) or `pnpm-workspace.yaml`. Directory globs include `apps/*`, `packages/**` and `!**/test/**`. Discovery skips symlinked directories and `node_modules`. An explicit `packageManager` takes precedence over lockfiles. Packages inherit the project’s npm, pnpm, Yarn or Bun selection unless they specify their own.

### Project backlog

Use [Tern Board](https://docs.stencil.so/tern/guide/blocks.html#board-blocks) for project tasks. From a project terminal, press **⌥⌘K** (**New board block**) to open the project’s existing board, usually `TODO.md`. “New” refers to the pane. If there’s no task file yet, Tern creates it when you make the first change.

To open a different Markdown file as a board, use **Open board…** or choose a discovered project board under **Scratch → Boards**. Board changes are separate from the selected agent’s live OMP Todo.

### Scratch

Scratch previews your project notepad as Markdown without splitting the workspace. The preview fills the space below the toolbar, which stays visible as you scroll. **Add note** appends a separate paragraph and scrolls to it. For long pads the preview shows the end of the document. **Edit** opens the full note in a floating editor or focuses an existing editor. The preview checks for edits every second while editing in the Scratch float and every five seconds otherwise. It never offers to run code blocks. **Archived** opens an existing archive. To move a task to a board, copy it manually. Nothing copies private notes into the checkout.

Click a Markdown checkbox (`- [ ]` or `- [x]`) to check or uncheck it. Scratch saves the change without sending anything to OMP or updating a board. Scratch ignores checkboxes in fenced code examples, including fences that start on a list item. For more than 160 tasks in the preview, use **Edit** for the rest.

**Run next Scratch task** sends the first unchecked item in the private pad to the selected OMP session in the same project, without checking it off. If Tern reports a disk conflict, use **Compare** in the editor before choosing which version to keep.

**Edit** keeps the visible Files pane on your project while you type in the floating editor. If Files follows the workspace, Scratch temporarily pins that folder and restores following when you return to the workspace. Existing pins stay in place. If Tern’s local control connection is unavailable, Files may follow the editor instead. Select **Scratch** to return to the project.

Switching sidebar views or hiding the sidebar saves and closes the floating editor Scratch opened. If the save fails or more edits arrive during the save, the editor stays open. Return to Scratch and choose **Edit** to resume it. Leaving again retries the save.

## Keyboard shortcuts

| Shortcut | Command palette | Action ID |
| --- | --- | --- |
| ⌃⌘1 | Show OMP History | `plugin.omp-sidebar.history` |
| ⌃⌘2 | Show OMP Todo | `plugin.omp-sidebar.todo` |
| ⌃⌘3 | Show OMP Changes | `plugin.omp-sidebar.changes` |
| ⌃⌘4 | Show OMP Servers | `plugin.omp-sidebar.servers` |
| ⌃⌘5 | Show OMP Scratch | `plugin.omp-sidebar.scratch` |
| ⌃⌘J | Next waiting agent | `plugin.omp-sidebar.next-waiting` |
| ⌃⌘A | Quick-add Scratch note | `plugin.omp-sidebar.quick-add` |
| — | Toggle OMP sidebar | `plugin.omp-sidebar.toggle` |
| — | Show agent control center | `plugin.omp-sidebar.agents` |
| — | Show agent completion inbox | `plugin.omp-sidebar.inbox` |
| — | Show OMP usage and quotas | `plugin.omp-sidebar.usage` |
| — | Show OMP prompt cache | `plugin.omp-sidebar.cache` |
| — | Show project activity timeline | `plugin.omp-sidebar.timeline` |
| — | Save or restore project workspace | `plugin.omp-sidebar.workspaces` |
| — | OMP follow-ups | `plugin.omp-sidebar.follow-ups` |
| — | Open workspace Test Explorer | `plugin.omp-sidebar.tests` |
| — | Configure OMP agent notifications | `plugin.omp-sidebar.notifications` |
| — | Review selection with OMP | `plugin.omp-sidebar.review-selection` |
| — | Hand off OMP context | `plugin.omp-sidebar.handoff` |
| — | Search OMP history | `plugin.omp-sidebar.search-history` |
| — | Copy last OMP reply | `plugin.omp-sidebar.copy-last-reply` |
| — | Reuse last OMP prompt | `plugin.omp-sidebar.reuse-last-prompt` |
| — | Run next Scratch task | `plugin.omp-sidebar.run-next` |
| — | Review current diff with OMP | `plugin.omp-sidebar.review-diff` |
| — | Start workspace | `plugin.omp-sidebar.start-workspace` |
| — | Open project in Zed | `plugin.omp-sidebar.open-zed` |
| — | Open project in VS Code | `plugin.omp-sidebar.open-vscode` |
| — | Open project in GitHub Desktop | `plugin.omp-sidebar.open-github-desktop` |

Hold Control and Command together. View shortcuts open the sidebar if hidden. Quick-add appends a note to the local workspace project’s Scratch pad without switching views or sending anything to OMP. The prompt names the project. Press Enter to save or Escape to cancel.

Select text in a local file, terminal or chat and run **Review selection with OMP**. Choose an idle agent on the same host. The read-only review request opens as an unsent draft. File selections include unsaved edits and can span up to 64,000 bytes. Terminal and chat selections can span up to 64,000 characters. Check the destination and remove sensitive text before sending.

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
# Tern 0.9.60 still declares PaneEvent twice. Rename the duplicate in a temporary copy.
awk '/^export type PaneEvent = /&&seen++{sub(/PaneEvent/,"HostPaneEvent")}1' tern.d.luau > /tmp/tern.d.luau
luau-lsp analyze --platform=standard --definitions=@tern=/tmp/tern.d.luau window.luau lib/*.luau
/usr/bin/python3 -m unittest test_servers test_prompt_times test_sessions \
  test_baseline test_repo_context test_usage test_runs test_session_search test_checkpoints \
  test_cache test_timeline test_workspace
./test_window.sh  # requires the standalone luau interpreter
```

`tern.d.luau` is generated per Tern version and is Git-ignored.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
