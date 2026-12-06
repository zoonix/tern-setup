# Personal Tern setup

OMP Sidebar adds a resizable right-hand pane to Tern and leaves the built-in Files pane alone. Select a view at the top:

- **History** follows the active tab’s OMP conversation and shows recent prompts, the last completed reply, and saved prompt timestamps in UTC.
- **Todo** shows the selected OMP agent’s live todo list and progress. It’s read-only.
- **Servers** lists local TCP listeners and project scripts. **Open** opens localhost and **Stop** rechecks the listener before sending `SIGTERM`. **Start** runs a script in a dedicated Tern terminal. For sidebar-started scripts, **Restart** reruns the script in that terminal. **Show** brings its live output into a bottom split; **Hide** collapses the split without stopping the server. The list refreshes while Servers is selected.
- **Scratch** opens the project’s Markdown note in Tern’s own editor right in the sidebar, focused so you can type or paste at once. Each project keeps its note as `scratch.md` at its Git root (or its folder outside Git), listed in the repository’s `.git/info/exclude` so Git ignores it without touching `.gitignore`. Switching views or hiding the sidebar saves the note and closes the editor. To save while you type, set Tern’s file auto-save to a delay: `"files": { "auto_save": { "after_delay": 1000 } }` in `settings.json`.

Clicking the sidebar hands focus back to the pane you were working in, so the Files pane stays on your project.

## Install

From this checkout, with Tern installed:

```sh
tern plugin install .
```

Use **Toggle OMP sidebar** in the command palette. To add the button, open **Edit widgets…** and put **OMP Sidebar** last in the widget bar. The plugin aligns it to the right. Use the header button to hide the pane and the widget to bring it back. Tern keeps the widget selection and sidebar width locally. For a **Zed** button beside it, put **Open in Zed** just before **OMP Sidebar**; it, and the **Open project in Zed** palette command, open the focused project’s Git root in Zed, or its folder when it isn’t a repository.

Verified on Tern 0.9.43 on macOS. Prompt timestamps require `/usr/bin/python3` and a local, saved OMP session. History still shows prompts and replies if timestamps aren’t available. Servers also requires Python 3 and macOS `lsof`; starting a script requires its package manager.

### Upgrading from `omp-history`

Versions before 0.4.0 used the plugin id `omp-history`. After installing this version, remove the old copy or link from `tern plugin dir`, move `plugin-data/omp-history` to `plugin-data/omp-sidebar` in Tern’s data folder to keep the sidebar width and server records, and put the **OMP Sidebar** widget back in the widget bar.

## Develop

To work directly from this checkout, use `tern plugin link .` instead of installing a copy. If a copy is already installed, back it up and move it out of Tern’s plugin directory before linking. Tern reloads linked plugin files when they change. For a copied install, update with `tern plugin install . --force`.

Check the Lua against the API your Tern ships, and run the helper tests. [`luau-lsp`](https://github.com/JohnnyMorganz/luau-lsp/releases) is a separate install:

```sh
tern plugin types .
luau-lsp analyze --platform=standard --definitions=@tern=tern.d.luau window.luau
python3 -m unittest test_servers
```

`tern.d.luau` is generated per Tern version and is Git-ignored.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
