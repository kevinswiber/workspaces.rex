# workspaces.rex

A [Rex](https://www.superlogical.com/rex/docs) plugin that launches sessions from workspace files. A workspace is a JSON file in `workspaces/` that describes a session: its tabs and panes, the shell they run, working directories, a startup command, commands to run once in particular panes, services to resume, and how the session uses shell history. **Launch Workspace…** opens one as a new Rex session labelled with its `title`.

## Requirements

- macOS. The plugin uses `lockf`, `lsof`, and `uuidgen` from the base system.
- [fish](https://fishshell.com) or zsh as the shell in workspace panes. Bash 5 works too, on a best-effort basis: it is tested less, and bash 3.2 (macOS's `/bin/bash`) splits multiline history entries.
- [lazy.rex](https://github.com/kevinswiber/lazy.rex) (or a manual `require` in `init.lua`) and its shell hook loaders
- `jq` on the shell's PATH

## Installation

Add a spec in `~/.config/rex/plugins/workspaces.lua`:

```lua
return {
  {
    "kevinswiber/workspaces.rex",
    shell = { fish = true, zsh = true, bash = true },
    opts = { shell = "fish" },
  },
}
```

Run **Plugins: Sync**, then `rex config reload`. The plugin's shell hooks do the history switching, startup, and pane commands in each pane: `shell/fish/conf.d/rex-workspaces.fish`, `shell/zsh/rex-workspaces.zsh`, and `shell/bash/rex-workspaces.bash`. The spec's `shell` table approves them; list only the shells you use, or approve them in **Plugins: Shell Hooks**. lazy.rex loads approved hooks through its loaders, which your shell config must source:

- fish: `source "$HOME/.local/share/rex/lazy/shell/init.fish"` in your fish config
- zsh: `source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/lazy/shell/init.zsh"` in `~/.zshrc`
- bash: `source "${XDG_DATA_HOME:-$HOME/.local/share}/rex/lazy/shell/init.bash"` in `~/.bashrc`

The hooks return at once outside Rex panes, and check one directory at each prompt until a workspace session exists. Panes that were open before a hook was approved need a fresh shell. A workspace pane whose hook isn't loaded prints an error and closes after 10 seconds.

### How panes start

Workspace panes start the shell normally and pass what the pane needs in `REXWS_` environment variables: the history key, the startup command, the pane commands, and, during a reload, the marker to wait for. A small bootstrap checks that the hook loaded and lets it act on them before the first prompt:

- fish: `fish --init-command`, which runs after your config.
- zsh: a login `zsh` with `ZDOTDIR` set to `shell/bootstrap/zsh`. Its `.zshenv` restores your `ZDOTDIR` and sources your `.zshenv`, so the rest of your startup files load as usual. The pane starts from the first prompt's `precmd` hook, so the startup command runs inside a function: `typeset` and `local` in it stay local, so use `export` or `typeset -g`.
- bash: `bash --rcfile shell/bootstrap/bash/bashrc -i`. A login bash ignores `--rcfile`, so the bootstrap reads `/etc/profile` and the first of `~/.bash_profile`, `~/.bash_login`, and `~/.profile` itself, then `~/.bashrc` if those didn't load the hook.

The hooks clear the variables once they've read them, so nested shells don't repeat the pane's startup.

## Options

| Option | Default | Description |
| --- | --- | --- |
| `dir` | `~/.config/rex/workspaces` | Directory of workspace files. |
| `shell` | your login shell (`$SHELL`) if it's fish, zsh, or bash; otherwise fish | Shell for workspace panes. A workspace's `"shell"` field overrides it. |
| `fish`, `zsh`, `bash` | found in the Homebrew and system locations, then the login `PATH` | Each shell's executable. |
| `rex_cli` | the CLI inside `/Applications/Rex.app`, then `rex` on the login `PATH` | Rex CLI that runs the cleanup watcher. |
| `resume_launcher` | none | Program that runs named resume jobs as `<launcher> run <job>`. |
| `jobs` | `{}` | Named resume jobs, keyed by name, each with an optional `ready_port` and `workspace`. |

## Workspace files

Set `"shell"` to `"fish"`, `"zsh"`, or `"bash"` to choose a workspace's shell. Without it, the workspace uses the plugin's `shell` option. The startup command, pane commands, resume commands, and seeded history are written in that shell's syntax.

## History

```json
"history": { "mode": "isolated", "inherit": false, "seed": ["kubectl get pods", "npm run replay"] }
```

- `mode` is `"shared"` (the default when `history` is omitted) or `"isolated"`. Shared panes use your normal shell history, and the hooks leave it alone. Isolated panes share a history of their own, which is deleted when the session closes.
- `seed` lists commands to put in an isolated history at launch. The first entry is what Up recalls first. If `seed` is omitted, a matching `<name>.history.txt` can supply one command per nonblank line. Use the JSON array for multiline commands.
- `inherit: true` starts an isolated history from a copy of your shared history, with the seed on top. Commands typed in the session stay in the copy. The shared history is fish's `fish_history`, zsh's `${ZDOTDIR:-~}/.zsh_history`, or bash's `~/.bash_history`.
- `seed`, `inherit`, and a `.history.txt` file are only valid with `"isolated"`, so nothing a workspace seeds ends up in your shared history.

How each shell switches history:

- fish sets `fish_history`.
- zsh pushes the isolated file with `fc -p` and pops it with `fc -P`. While isolated it turns on `extended_history`, for command times, and `inc_append_history`, so each command reaches the file as it runs, unless `share_history` or `inc_append_history_time` is already on. It restores those options when the pane returns to shared history.
- bash points `HISTFILE` at the isolated file and reloads with `history -c` and `history -r`, then runs `history -a` at each prompt. While isolated it sets an empty `HISTTIMEFORMAT`, if unset, so the file records times, and turns on `histappend`.

**Save History to Workspace…** lists the 200 most recent commands in the session's isolated history, from whichever shell the session uses. Commands typed in the session come first, then the seed, then inherited history, each labelled. The commands you choose become the workspace's `seed`, and a workspace with no `history` becomes isolated. **Reset History from Workspace** switches each pane to a fresh copy of the workspace's history at its next prompt. **Isolate Session History** and **Use Shared History** switch any session's history at the next prompt. `rex do workspace_info --json` shows the workspace, its `history_mode`, and whether isolated history is active.

## Startup and pane commands

Set `"startup_in_new_panes": true` to run the startup command in interactive tabs and splits you open after launch. The command runs from the workspace's `cwd` and uses the same `exit_with_startup` behavior as the initial pane.

Use `pane_commands` to run commands once in selected panes after startup. Each key matches a unique pane `label` in the workspace layout. For example, give a pane the label `Port forward` and add this field:

```json
"pane_commands": {
  "Port forward": ["kubectl port-forward svc/northwind-systems 8080"]
}
```

A pane listed in `pane_commands` runs the workspace's startup from that pane's working directory. Use `shell` for a unique pane with no explicit label. An empty list opens an initialized prompt. The hook prints each command line with a `+ ` prefix before running it and stops at the first failure. In fish, the failed command's exit code is available as `$status` at the first prompt. Rex reports **Working** while the list runs, then **Done** or **Error** when it finishes. Pressing Ctrl+C clears the indicator. Configure these indicators in **Settings → Notifications → Program Activity**. Set `active_tab` to a unique tab label or a 1-based tab number to focus it on launch and reload.

The quick terminal joins the newest running workspace. When a new quick terminal's shell starts in the session Rex labels `quick-terminal`, it takes that workspace's history, if isolated, and runs its startup in the workspace directory, so it can float over other apps as a shell for that workspace. Its first line names the workspace it joined. Launch the workspace before opening the quick terminal; an already-open quick terminal shell is left alone, so type `exit` and reopen it. Each shell keeps its own isolated history files, so the quick terminal shares the workspace's history only when it runs the workspace's shell. Keep it on top with **Settings → Interface → Quick Terminal → Close when focus is lost** turned off.

## Layouts

**Save Layout to Workspace…** captures local terminal tabs, pane labels, tiled splits, floating panes, and working directories. Both save actions offer the session's workspace first and let you choose another or create a new one. **Reload Workspace…** asks before replacing the tabs and rerunning startup in the same Rex session, using the workspace file on disk.

Layouts are saved as `windows`. A window's `layout` has either a `pane` with a `cwd` and optional `label`, or a `split` with `direction`, `ratio`, `before`, and `after`. A window can also have a `floating` array. Each entry has a `layout` and `bounds`, which is `[x, y, width, height]` as fractions of the tab. The last entry opens in front and gets focus. Saved panes reopen in the workspace's shell. An existing workspace's explicit `startup` command runs in the first pane's saved working directory.

## Services

Run **Resume Workspace Services** from the command palette or `rex do resume_workspace_services --json` from the workspace's main tab after a server restart. It checks each configured port, skips services already listening in their designated pane, and reports listeners elsewhere as conflicts. When a service's pane is idle at a prompt, meaning its foreground process is the workspace's shell, Rex types the command into it: a check of the pane's `environment`, a `cd` to the workspace directory, then the command. Check the pane output for the result.

Rex can't see a command you've typed at the prompt but not run, so clear the prompt before resuming; otherwise the resume text is appended to it. The text starts with a space, which keeps it out of fish history, and out of zsh history with `setopt hist_ignore_space` and bash history with `HISTCONTROL=ignorespace`.

Set `resume_services` to an array of objects with `pane` (a unique pane label), `port` (the TCP listener to check), `process` (the expected listener’s executable name), and either `command` or `job`. A `job` names an entry in `resume-jobs.json` with the same port. Named jobs need the `resume_launcher` and `jobs` options. If the job specifies a `workspace`, it must match the current one. An optional `environment` object lists shell variables and values that must match before the pane runs the command from the workspace directory. Values starting with `~/` expand to the home directory.


## State

Session records live in `${XDG_STATE_HOME:-~/.local/state}/rex/workspaces/` (mode 700). Isolated histories live in fish's data directory for fish, and in that state directory's `history/` for zsh and bash. All are named after the Rex session (`ws_<session>`). A background watcher removes them when the session closes. **Preview Workspace History Cleanup** (`rex do workspace_clean_history --json`, add `apply=true` to delete) lists any left behind.

## Tests

```sh
rex do tests/workspaces_spec.lua
```

## License

MIT
