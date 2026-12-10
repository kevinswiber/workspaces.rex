# workspaces.rex

A [Rex](https://www.superlogical.com/rex/docs) plugin that launches sessions from workspace files. A workspace is a JSON file in `workspaces/` that describes a session: its tabs and panes, working directories, a startup command, commands to run once in particular panes, services to resume, and how the session uses fish history. **Launch Workspace…** opens one as a new Rex session labelled with its `title`.

## Requirements

- macOS. The plugin uses `lockf`, `lsof`, and `uuidgen` from the base system.
- [fish](https://fishshell.com) as the shell in workspace panes
- [lazy.rex](https://github.com/kevinswiber/lazy.rex) (or a manual `require` in `init.lua`)
- `jq` on the fish PATH

## Installation

Add a spec in `~/.config/rex/plugins/workspaces.lua`:

```lua
return {
  {
    "kevinswiber/workspaces.rex",
    shell = { fish = true },
    opts = {},
  },
}
```

Run **Plugins: Sync**, then `rex config reload`. The plugin's fish hook in `shell/fish/conf.d/rex-workspaces.fish` does the history switching, startup, and pane commands in each pane. `shell = { fish = true }` approves it; without that, approve it in **Plugins: Shell Hooks**. lazy.rex loads approved hooks through `source "$HOME/.local/share/rex/lazy/shell/init.fish"` in your fish config. Fish panes that were open before the hook was approved need a fresh shell.

## Options

| Option | Default | Description |
| --- | --- | --- |
| `dir` | `~/.config/rex/workspaces` | Directory of workspace files. |
| `fish` | found in the Homebrew and system locations, then the login `PATH` | Fish executable for workspace panes. |
| `rex_cli` | the CLI inside `/Applications/Rex.app`, then `rex` on the login `PATH` | Rex CLI that runs the cleanup watcher. |
| `resume_launcher` | none | Program that runs named resume jobs as `<launcher> run <job>`. |
| `jobs` | `{}` | Named resume jobs, keyed by name, each with an optional `ready_port` and `workspace`. |

## Workspace files

## History

```json
"history": { "mode": "isolated", "inherit": false, "seed": ["kubectl get pods", "npm run replay"] }
```

- `mode` is `"shared"` (the default when `history` is omitted) or `"isolated"`. Shared panes use your normal fish history. Isolated panes share a history of their own, which is deleted when the session closes.
- `seed` lists commands to put in an isolated history at launch. The first entry is what Up recalls first. If `seed` is omitted, a matching `<name>.history.txt` can supply one command per nonblank line. Use the JSON array for multiline commands.
- `inherit: true` starts an isolated history from a copy of your shared history, with the seed on top. Commands typed in the session stay in the copy.
- `seed`, `inherit`, and a `.history.txt` file are only valid with `"isolated"`, so nothing a workspace seeds ends up in your shared history.

**Save History to Workspace…** lists the 200 most recent commands in the session's isolated history. Commands typed in the session come first, then the seed, then inherited history, each labelled. The commands you choose become the workspace's `seed`, and a workspace with no `history` becomes isolated. **Reset History from Workspace** switches each fish pane to a fresh copy of the workspace's history at its next prompt. **Isolate Session History** and **Use Shared History** switch any session's fish history at the next prompt. `rex do workspace_info --json` shows the workspace, its `history_mode`, and whether isolated history is active.

## Startup and pane commands

Set `"startup_in_new_panes": true` to run the startup command in interactive fish tabs and splits you open after launch. The command runs from the workspace's `cwd` and uses the same `exit_with_startup` behavior as the initial pane.

Use `pane_commands` to run commands once in selected panes after startup. Each key matches a unique pane `label` in the workspace layout. For example, give a pane the label `Port forward` and add this field:

```json
"pane_commands": {
  "Port forward": ["kubectl port-forward svc/northwind-systems 8080"]
}
```

A pane listed in `pane_commands` runs the workspace's startup from that pane's working directory. Use `shell` for a unique pane with no explicit label. An empty list opens an initialized fish prompt. Fish prefixes each printed command line with `+ ` before running it and stops at the first failure. The failed command's exit code is available as `$status` at the first prompt. Rex reports **Working** while the list runs, then **Done** or **Error** when it finishes. Pressing Ctrl+C clears the indicator. Configure these indicators in **Settings → Notifications → Program Activity**. Set `active_tab` to a unique tab label or a 1-based tab number to focus it on launch and reload.

The quick terminal joins the newest running workspace. When a new quick terminal's fish starts in the session Rex labels `quick-terminal`, it takes that workspace's history, if isolated, and runs its startup in the workspace directory, so it can float over other apps as a shell for that workspace. Its first line names the workspace it joined. Launch the workspace before opening the quick terminal; an already-open quick terminal shell is left alone, so type `exit` and reopen it. Keep it on top with **Settings → Interface → Quick Terminal → Close when focus is lost** turned off.

## Layouts

**Save Layout to Workspace…** captures local terminal tabs, pane labels, tiled splits, floating panes, and working directories. Both save actions offer the session's workspace first and let you choose another or create a new one. **Reload Workspace…** asks before replacing the tabs and rerunning startup in the same Rex session, using the workspace file on disk.

Layouts are saved as `windows`. A window's `layout` has either a `pane` with a `cwd` and optional `label`, or a `split` with `direction`, `ratio`, `before`, and `after`. A window can also have a `floating` array. Each entry has a `layout` and `bounds`, which is `[x, y, width, height]` as fractions of the tab. The last entry opens in front and gets focus. Saved panes reopen as fish shells. An existing workspace's explicit `startup` command runs in the first pane's saved working directory.

## Services

Run **Resume Workspace Services** from the command palette or `rex do resume_workspace_services --json` from the workspace's main tab after a server restart. It checks each configured port, skips services already listening in their designated pane, and reports listeners elsewhere as conflicts. Missing services start at an empty fish prompt in their existing pane. Check the pane output or Rex’s activity indicator for the command’s result. Service panes already open when the hook was installed need a fresh fish shell.

Set `resume_services` to an array of objects with `pane` (a unique pane label), `port` (the TCP listener to check), `process` (the expected listener’s executable name), and either `command` or `job`. A `job` names an entry in `resume-jobs.json` with the same port. Named jobs need the `resume_launcher` and `jobs` options. If the job specifies a `workspace`, it must match the current one. An optional `environment` object lists shell variables and values that must match before fish runs the command from the workspace directory. Values starting with `~/` expand to the home directory.


## State

Session records live in `${XDG_STATE_HOME:-~/.local/state}/rex/workspaces/` (mode 700), and isolated histories in fish's data directory, both named after the Rex session (`ws_<session>`). A background watcher removes them when the session closes. **Preview Workspace History Cleanup** (`rex do workspace_clean_history --json`, add `apply=true` to delete) lists any left behind.

## Tests

```sh
rex do tests/workspaces_spec.lua
```

## License

MIT
