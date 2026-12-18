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
| Servers | `/usr/bin/python3`, macOS `lsof` and the project’s package manager to run scripts. Reading `pnpm-workspace.yaml` also requires `/usr/bin/ruby`. |

### Widgets

Open **Edit widgets…** to add any of these controls:

- **OMP Sidebar** toggles the pane. Place it last to keep it on the right. The header button hides the pane.
- **Agent attention** cycles through waiting agents. If nobody is waiting, it opens the inbox when there are unread turns, otherwise the live overview.
- **Inbox** shows the unread count. Click it for the three latest completions without opening the sidebar. You can **Focus** a live agent, **Mark read**, or **Dismiss** from the card. Choose **Open full inbox** for all retained turns and longer previews.
- **OMP usage** shows the lowest reported percentage left across local accounts, not the selected pane’s context window. Open **Show OMP usage and quotas** for provider limits and local reset times. The widget checks every five minutes while displayed and retries failures after 30 seconds. The sidebar keeps readings in memory and omits account identifiers.
- **OMP cache** shows the share of input tokens reused on the last saved request in the selected local session. Click it or run **Show OMP prompt cache** for token counts, estimated savings or extra cost compared with uncached input, and estimated expiry. Cost uses OMP’s reported rates, including cache writes, not your bill. The widget reads only the last 1 MiB of the journal and refreshes every 30 seconds while displayed.
- **Open in Zed**, **Open in VS Code** and **Open in GitHub Desktop** open the focused project’s Git root in the installed app. Zed and VS Code also accept a folder outside Git. Place these widgets before **OMP Sidebar** to group them, or use the **Open project in …** palette commands.

**OMP cache** warns in the last minute of an estimated retention window and after it passes. OMP’s reported 5-minute or 1-hour cache writes take precedence. Otherwise the meter estimates 5 minutes for Anthropic and 30 minutes for direct OpenAI GPT-5.5 and newer. Reuse can extend retention. Direct Codex and unknown providers don’t get a countdown without a reported deadline.

## Using the sidebar

The header shows the workspace project and host. Click the project name to collapse or expand the branch, ahead/behind counts and staged plus unstaged line totals. When the project has local TCP listeners, click their count to open Servers. The expanded header reserves space for these details while they load. Sidebar width is relative to the whole tab, subject to Tern’s minimum pane sizes.

The bottom bar shows the selected OMP session’s state and model. **Focus** jumps to that session. **Stop** interrupts its current turn. History and Todo follow that selection. Changes, Servers and Scratch follow the workspace terminal.

Each tab remembers its view. Each window remembers whether the sidebar is enabled. When you move a tab to another window or share a session, select a sidebar view in the new window to take over the existing sidebar. Only the controlling window refreshes it. Tern also saves the sidebar width, header collapse state and widget selection locally.

Tern persists the sidebar canvas and shares it with clients viewing the same session. They can see whatever the sidebar shows, including History prompts and replies, completion previews, Git patches, server logs and the Scratch preview.

### Agents

Open **Agents** or run **Show agent control center** to see live sessions in this window. Unacknowledged **Failed** turns come first, followed by **Needs attention**, **Working**, **Idle** and **Snoozed**. Focus a failed agent or mark its latest turn read to return it to Idle. Click a group heading to collapse or expand its cards.

The selected card is highlighted. Each card shows the robot’s name, model or command, current task or latest message, and available checklist counts and observed working time. Hover over the name for session and pane details. **Focus** and **Respond** jump to the pane without sending an answer or approving a request. **New agent** opens Tern’s configured agent in the current tab.

**By project** groups the list by local Git checkout, including agents in subfolders. Worktrees stay separate. Outside Git the folder is the group, and remote folders are grouped by host and path without a local lookup. Within each project, agents needing attention come first. Turn **By project** off to return to status groups. Tern remembers this choice.

**Later · 10m** moves a waiting agent to **Snoozed** and skips it in the attention widget and **Next waiting agent**. Click **Resume** to bring it back early. If it still needs input after ten minutes, it returns to the waiting count. A state change or a different question detected in Agents ends the snooze. Snoozes are local to this window and reset on reload. They don’t answer the prompt or silence Tern’s own notifications.

#### Agent monitor

Each robot keeps its shape for the life of its pane. Color shows status. The bar and count show completed tasks out of all tasks still in the plan, just like Todo. Dropped tasks are listed separately. Hover over the robot or its label for the current task, observed working time, model or command, folder path, status and pane ID. Timing starts when the sidebar sees the agent working and resets when work stops or the plugin reloads.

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

Click a **RUN**, **WAIT**, **FAULT**, **LATER** or **IDLE** count to filter robots and cards. Click the same count again to clear the filter. Counts cover the whole window, even when the list spans several pages. Robots represent the current page.

Working robots use OMP’s compaction indicator or a running tool from the latest message. If neither identifies the activity, they use the active checklist item as a hint. Completed and failed turns can stay visible on idle robots until acknowledged. The graph shows the last 16 agent state changes across the window, not CPU usage. The CRT effect requires Tern 0.9.59 or later.

Click the status label to collapse or expand the monitor. Counts stay visible and checklist bars move to the cards. **FAULT** takes priority over **INPUT** across the window. The label reads **ONLINE** when neither needs attention. Tern remembers the monitor’s collapse setting locally.

#### Activity and inbox

Expand **Activity** on a card to see up to four running or queued subagents and background jobs from OMP’s live tray, including elapsed time and the current activity when available. **Focus** opens the parent pane for the full tray. Finished work drops off the list. The sidebar doesn’t read job output or scan session files for activity.

**Inbox** keeps the latest 20 completed or failed turns, newest first. Each entry shows the agent’s name at completion, age, project, pane and a short reply preview when available. **More** expands the preview. Turns that finish outside the focused pane are unread. **Focus** opens a live agent and marks the turn read. **Mark read** keeps the preview; **Dismiss** removes it. Closing an agent leaves its previews available until you reload the plugin or close the window.

Use **Unread only** to filter the list. **Mark all read** keeps the previews. **Clear read** removes only read entries from the inbox, not the original conversations. Neither bulk action affects turns arriving after you click.

On Tern 0.9.58 or later, **Configure OMP agent notifications** sets background notifications for this window. Choose **Needs input and failures** (default), **Also notify on success**, or **Off**. The sidebar skips categories already enabled in **Settings → Agents → Notifications**. Those Tern alerts work independently, even with the sidebar setting off.

Sidebar notifications show the event and pane number, never the prompt or reply. Click to return to the agent. A turn that triggers a sidebar notification is unread even if its pane was selected while Tern was in the background. Focusing the pane marks its current completion read. **Mark read** and **Dismiss** clear the native tab mark and Tern inbox alert without moving focus, only for the current completion of an idle agent.

### History

History shows up to ten turns at a time, newest first. New prompts don’t move the page while you browse older turns. The latest completed reply starts open. Use **Show reply** or **Hide reply** on individual turns, and **Older turns** or **Newer turns** to browse up to 1,000 messages. When local journal timestamps are available, History groups prompts by local date and shows local time. Markdown links and images in replies resolve from the conversation’s working directory. Code blocks don’t offer to run shell commands.

**Search** → **Current** matches literal text in the latest 1,000 messages. **Prompts only** skips replies. Open a highlighted result to read the full message and switch between prompt and reply. **Back** returns to the same results page. Search again to refresh the results or use **Clear** to return to the timeline.

**Sessions** lists saved local conversations even when OMP isn’t running. Pinned conversations appear first, then recent ones, newest first in each group. Use **Manage pins…**, **Rename conversation…** or **Edit tags…** at the bottom of the picker, then choose a conversation. Clear a name or tag list to reset it. Pins, names and tags stay in local plugin storage per project. They don’t change OMP journals. Moving or replacing a journal can break the association.

Type to filter names, tags, titles, opening prompt excerpts and project subfolders. Excerpts come from the first 64 KiB after each journal header. The picker follows the selected OMP session, or the workspace terminal if none is selected. It includes subfolders of the same Git root, not nested repositories or other worktrees. Outside Git, it matches the exact folder.

**Search** → **Project** scans saved local prompts and replies for literal text, ignoring case. Without a live session, **Search** opens project search directly. The picker shows the first match in each of the 100 most recently updated matching conversations. Choose a result to read the exchange, then **Back** for the results or **Open session** to focus or resume it. Search skips tool output and hidden reasoning and keeps no search index.

**Checkpoints** opens the project’s bookmarks directly. **Bookmarked** identifies unique matches in the current saved journal. If a prompt or reply repeats, the badge disappears but the original message stays available in **Checkpoints**. **More** offers **Hand off** and **Fork** when the selected OMP session is idle.

**Fork** sends `/fork pane` to the selected idle OMP session with an empty draft. To branch from a journal instead, choose **Fork saved conversation…** in the picker. This opens `omp --fork` in a right split, even if the original session is open. Both require an OMP version with native forks.

**Hand off** takes the selected idle agent’s latest completed exchange and asks for an optional next instruction. Choose another idle OMP session on the same host, including one in a different tab. The prompt (up to 4,000 bytes) and reply (up to 8,000 bytes) land in an empty draft for you to review. Tool output isn’t included.

Hover over a saved prompt or reply and choose **Save checkpoint**. Give it a name, then use **Checkpoints** to read the message, fork through it in a new pane or remove the bookmark. Re-bookmark the same message to rename it. If the text appears more than once in the journal, choose a unique nearby message instead.

Checkpoints store names and fingerprints in local plugin data, not message text. They require the original local journal. Appending turns is fine; replacing the journal or changing earlier messages invalidates the bookmark. OMP reads the fork from an anonymous temporary file containing only the journal through that message. Forking doesn’t roll back files or copy separate artifact folders.

Choose a conversation to focus its live pane or resume it in a new tab in its original folder. The sidebar won’t launch a second copy if OMP reports the session is in use or ownership can’t be verified. It reads local journals under `OMP_AGENT_DIR/sessions` when configured, otherwise `~/.omp/agent/sessions` and `~/.pi/agent/sessions`. The list isn’t saved.

Hover over a message to read or copy the full text or save it as a quoted Scratch note. **Reuse** puts a prompt into an empty OMP draft without sending it.

History checks the latest eight messages for idle conversation switches such as `/new` and `/resume`. It keeps the reader and search results open when it can verify that new messages were appended. Replaced or unrecognized history resets the view. Tern doesn’t expose a conversation ID, so conversations with identical recent messages can look the same. History omits timestamps when multiple journal branches match.

### Todo

Todo follows the selected OMP session. Click the agent name to switch sessions. If OMP hides the checklist, **Show plan** runs `/todo expand`. The progress bar counts completed tasks out of all tasks still in the plan. Dropped tasks are shown separately. **Jump to task** clears filters and opens the page containing the current task.

Use **All**, **Open** or **Done** and **Search** to filter by task or phase. Finished phases start collapsed in All. Toggle a phase with its arrow, or expand or collapse all phases. **Copy plan** copies the full checklist as Markdown, regardless of filters. Open **…** beside a task to read or copy its full text.

**Add task** appends an item. If the plan is empty or hidden, the sidebar reports that it sent the command. Check the live plan before retrying. Check an open task to mark it done. Under **…**, **Start** changes the active task and **Drop** asks for confirmation before abandoning it. These actions run OMP’s `/todo` commands, so send or clear any draft first. Update ambiguous or whitespace-padded labels directly in OMP.

### Changes

The summary counts distinct files and shows additions, deletions and review progress for the current turn filter. A partially staged file counts once but has two patches to review. **Refresh** updates Git status. **Search** filters paths, including old names after a rename. **Unreviewed** hides marked patches. Click a section heading to collapse or expand it. These controls don’t change the summary.

File status uses Git initials such as **M** for modified, **A** for added and **D** for deleted. **?** marks untracked files and **!** marks conflicts. Hover over the indicator for the full status.

**PR & worktrees** shows the current checkout first, then up to four other worktrees. On a branch, it asks `gh` for the associated pull request, review decision, check results and unresolved threads. Collapse the panel to keep the last PR number and check status visible. Expand it to refresh. The panel refreshes about once a minute while open. Use **Refresh** for an immediate update or **Open PR** for the full discussion. Switching branches or commits clears the panel. Local worktrees remain visible if GitHub is unavailable.

Worktrees with live local agents have a shortcut to focus the matching pane. If several agents share a checkout, choose one from the picker. The sidebar checks the agent’s Git root again before moving focus.

**Draft fix** rechecks the PR and puts failed checks and unresolved feedback into an empty OMP composer for the same checkout and branch. Partial GitHub results disable drafting. The sidebar reads at most 100 checks, latest reviews and threads each.

Click a filename to open it or **Diff** for an inline preview. **Previous file** and **Next file** move through expanded sections in the filtered list. Large patches have separate **Previous** and **Next** page controls. **Comment** lists lines on the current page. **Copy patch** copies the entire returned patch. **Hide** closes the preview. If a refresh replaces the row or preview before your click arrives, select it again. **Open Git** opens Tern’s Git block.

**Ask OMP** shows the selected OMP pane and whether you’re reviewing staged or working-tree changes. Choose **Draft review** to fill the composer or **Send review** to request a read-only review of the full comparison. Both recheck the patch and require an idle OMP session in the same local project with an empty prompt.

**Mark reviewed** tracks that exact patch in this window. Staged and working-tree marks are independent. A changed or removed patch loses its mark when refreshed.

**Comment** opens a searchable list of lines in the preview. Deleted lines use the old line number; additions and context use the new one. Collect up to 12 comments across files in the same repository. Collapse **Feedback** to keep reviewing without losing comments. **Draft feedback** pastes them into the selected OMP composer without sending. **Send feedback** immediately asks for a read-only response. Both check the patches again and clear the batch after pasting. Remove outdated comments and reselect the lines before sending. Marks and unsent comments disappear when you reload the plugin or close the window.

When a local agent starts working, the sidebar records fingerprints of dirty files in memory. For dirty submodules, it includes the checked-out commit, not the contents of individual files inside the submodule. For the selected agent’s latest turn in the same repository, choose:

| Filter | Current Git changes shown |
| --- | --- |
| All changes | Conflicted, staged and unstaged files |
| Since turn | Files added or changed since capture, including concurrent edits |
| Already modified | Files that were dirty at capture |

A file edited both before and during a turn appears in both filters. Files that become clean disappear. The filters don’t establish authorship or narrow the diff sent for review. Capture runs asynchronously and can miss early edits. Resuming after a request for input keeps the baseline; reloading the plugin clears it.

### Servers

Running servers and favorite scripts come first. **Run configurations** and **Workspace** start collapsed. **Scripts** also starts collapsed while a server is running. Search or edit the workspace selection to expand it.

Expand **Run configurations** and click **Add**. Enter a name and an executable (for example `npm`), then set **Arguments** (`run dev`), **Working directory** (`apps/web`, relative to the project root) or **Environment** (`PORT=3000 TITLE="My app"`). Quote spaces in arguments and values. **Save configuration** stores the settings locally for this project. Environment values are plain text, so don’t put secrets here. Click **Run** to launch it in a new terminal tab.

**Open** uses your browser. **Preview** opens a browser split beside the workspace and reuses it for other ports in the same tab and project. **× Close Preview** closes that split without stopping the server. If you move it to another tab or navigate away, the sidebar leaves it alone. Both Open and Preview use the listener’s address, substituting `127.0.0.1` or `[::1]` for wildcard binds.

**Workspace** identifies managed listeners. **OMP** means a listener’s process ancestry leads to OMP. Detached servers and slow terminal lookups may leave a listener without a label. **Stop** asks for confirmation and rechecks the listener before sending `SIGTERM`. Listeners refresh every five seconds while Servers is open. Scripts refresh every 30 seconds. Use **Refresh** after editing a manifest. A broken manifest produces a warning without hiding other packages or running servers.

To run a single script, use **Search**, expand its package and click **Start**. **Pin** moves the script to Favorites. To launch several services:

1. Expand **Workspace**, choose **Edit selection** and check the scripts you want.
2. Click **Done** and review the selection.
3. Click **Start workspace**. Busy managed terminals are skipped. An unrelated command in a managed terminal doesn’t count as a running script.

Pins and workspace selections are saved separately per project. If the project, selected scripts or their order changes before a click reaches the sidebar, review the selection and click **Start workspace** again. Nothing starts automatically. Only run scripts from projects you trust.

Managed terminals appear on their listener’s card, or under **Server terminals** before they start listening and after they exit. **Logs** previews recent output. **Show** moves the terminal into a bottom split. Click **× Hide** on the card to return it to a background tab without stopping the server. **Restart** reruns the command. After you focus a managed terminal or reload the plugin, starting again uses a fresh tab and leaves the old shell alone.

Scripts come from `composer.json`, `package.json` and packages declared in `workspaces` (an array or a `packages` object) or `pnpm-workspace.yaml`. Directory globs include `apps/*`, `packages/**` and `!**/test/**`. Discovery skips symlinked directories and `node_modules`. An explicit `packageManager` takes precedence over lockfiles. Packages inherit the project’s npm, pnpm, Yarn or Bun selection unless they specify their own.

### Project backlog

Use [Tern Board](https://docs.stencil.so/tern/guide/blocks.html#board-blocks) for project tasks. From a project terminal, press **⌥⌘K** (**New board block**) to open the project’s existing board, usually `TODO.md`. “New” refers to the pane. If there’s no task file yet, Tern creates it when you make the first change.

To open a different Markdown file as a board, use **Open board…** or choose a discovered project board under **Scratch → Boards**. Board changes are separate from the selected agent’s live OMP Todo.

### Scratch

Scratch previews your project notepad as Markdown without splitting the workspace. **Add note** appends a paragraph. **Add task** appends an unchecked Markdown item. The preview scrolls to the new entry. **Search** finds matching lines throughout the note, including older text outside the preview. **Clear** returns to the note.

**Edit** opens the full note in a floating editor or focuses an existing editor. **Done** saves and closes the float Scratch opened. The header shows save status. The preview checks for edits every second while editing in the Scratch float and every five seconds otherwise. It never offers to run code blocks. **More → Archived** opens an existing archive. To move a task to a board, copy it manually. Nothing copies private notes into the checkout.

Click a Markdown checkbox (`- [ ]` or `- [x]`) to check or uncheck it. Scratch saves the change without sending anything to OMP or updating a board. Scratch ignores checkboxes in fenced code examples, including fences that start on a list item. For more than 160 tasks in the preview, use **Edit** for the rest.

Progress counts tasks throughout the note. **Run next task with OMP** and the **Run next Scratch task** command show the first unchecked item and the selected OMP pane. Review the text, then choose **Send to OMP** or **Cancel**. Sending requires a session in the same project and leaves the task unchecked. If Tern reports a disk conflict, use **Compare** in the editor before choosing which version to keep.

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

From any view, search the selected session, copy its last completed reply, or reuse its latest prompt as an unsent draft. **Run next Scratch task** opens a review in Scratch. **Review current diff with OMP** offers draft and send options for the expanded diff in Changes. **Start workspace** launches the selected scripts from Servers.

Tern skips shortcuts already used by a preset. To customize them, use the action IDs in [Tern’s `keybinds` settings](https://docs.stencil.so/tern/guides/commands.md#plugin-actions-in-settingsjson).

## Local data

Scratch autosaves outside the checkout in Tern’s `plugin-data/omp-sidebar/scratch/<project-hash>/scratch.md`. These files are **plain text, not encrypted**. Moving the Git root or project folder leaves the old pad under the previous path’s hash. In an empty pad, **More → Import scratch.md** copies the project note without changing the original.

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
  test_cache
./test_window.sh  # requires the standalone luau interpreter
```

`tern.d.luau` is generated per Tern version and is Git-ignored.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
