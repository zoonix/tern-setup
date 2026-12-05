# Personal Tern setup

OMP History adds a resizable right-hand pane to Tern. It follows the active tab’s OMP conversation and shows recent prompts, the last completed reply, and saved prompt timestamps in UTC. It leaves Tern’s built-in Files pane alone.

## Install

From this checkout, with Tern installed:

```sh
tern plugin install .
```

Use **Toggle OMP History sidebar** in the command palette. To add the button, open **Edit widgets…** and put **OMP History** last in the widget bar. The plugin aligns that button to the right. Tern keeps the widget selection and sidebar width locally.

Verified on Tern 0.9.43 on macOS. Prompt timestamps require `/usr/bin/python3` and a local, saved OMP session. History still shows prompts and replies if timestamps aren’t available. No Herdr extension is required.

## Develop

To work directly from this checkout, use `tern plugin link .` instead of installing a copy. If a copy is already installed, back it up and move it out of Tern’s plugin directory before linking. Tern reloads linked plugin files when they change. For a copied install, update with `tern plugin install . --force`.

This repository contains plugin code only. It doesn’t include Tern preferences, tokens, OMP session files, or prompt history.
