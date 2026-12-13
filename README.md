# workspaces.rex

A [Rex](https://www.superlogical.com/rex/docs) plugin that opens sessions from workspace files.

A workspace is a JSON file that describes a Rex session: its tabs, splits, and floating panes, the shell they run, a working directory, a startup command, commands to run once in particular panes, services to restart after a server restart, and whether the session uses its own shell history. Run **Open Workspace…** from the command palette and pick a file. The plugin opens a new session named after the workspace's `title`.

The primary shells are zsh and fish on macOS. Bash 5 support is best-effort. PowerShell 7 support on Windows is in alpha. Per-pane behavior (history switching, startup, pane commands) comes from small shell hooks that ship with the plugin.

**Use a local pane for workspace actions.** When Rex reports that the focused session belongs to another server, the plugin asks you to focus a local pane. This keeps local paths and shell commands off the remote host and prevents cleanup from checking local history against the remote session list.

## Requirements

- [Rex](https://www.superlogical.com/rex/docs) and [clutch.rex](https://github.com/kevinswiber/clutch.rex). For manual installation, call `require("workspaces").setup(opts)` in your Rex config and set up the shell hooks separately.
- **macOS** with zsh or fish, plus `jq`, `lockf`, `lsof`, and `uuidgen` on your PATH. Bash 5 is best-effort. See [Shells](#shells).
- **Windows (alpha)** requires PowerShell 7, PSReadLine and the Windows TCP CIM provider for service recovery.

Service resume requires the Rex terminal `input` method. Rex 1.0.1 lacks it. Windows CI uses 1.0.2-snapshot.3210.

## Installation

### Find your Rex config

Run this in a local pane on the machine running your Rex server.

```sh
rex config check
```

Check `path:` for the [Rex config file](https://www.superlogical.com/rex/docs/customize/config) and `exists:` to see whether you need to create it. If your server starts with an explicit `--config` path, check that file with `rex config check PATH`.

| Platform | Default Rex config | Default workspace directory |
| --- | --- | --- |
| macOS | `~/.config/rex/init.lua` | `~/.config/rex/workspaces/` |
| Windows (alpha) | `%APPDATA%\rex\init.lua` | `%APPDATA%\rex\workspaces` |

On macOS, `XDG_CONFIG_HOME` replaces `~/.config` in both defaults. Setting `REX_CONFIG` alone leaves the workspace directory unchanged. To keep your JSON files elsewhere, set `opts.dir`, for example `opts = { dir = "~/projects/workspaces" }`.

### Install with Clutch

If your Clutch setup imports `plugins`, save this as `plugins/workspaces.lua` beside your Rex config. If you set Clutch's `config_dir` or use a different import, put it alongside your other plugin specs.

```lua
return { { "kevinswiber/workspaces.rex", opts = {} } }
```

Run **Plugins: Sync** and then `rex config reload`. Open **Plugins: Shell Hooks**, choose **workspaces.rex**, review the scripts and approve the hooks you trust. Clutch pins approvals by SHA-256. If a hook changes, review it again.

**Approval leaves your shell startup files unchanged.** Add the loader once for each shell you use. **Plugins: Shell Hooks → Overview and Setup** shows the exact lines for your Clutch directory.

### Shell hooks

#### macOS

Workspace panes use your login shell if it is zsh, fish or bash, falling back to fish. To choose one explicitly, use `opts = { shell = "zsh" }` in the plugin spec.

Copy the matching loader from **Overview and Setup** into your shell's startup file. With the default Clutch directory, use the line for your shell below.

| Shell | Startup file | Default loader |
| --- | --- | --- |
| zsh | `~/.zshrc` | `source "$HOME/.local/share/rex/clutch/shell/init.zsh"` |
| fish | `~/.config/fish/config.fish` | `source "$HOME/.local/share/rex/clutch/shell/init.fish"` |
| bash | `~/.bashrc` | `source "$HOME/.local/share/rex/clutch/shell/init.bash"` |

Open a new Rex pane. Run `type __rex_ws_pane_start >/dev/null && echo "Hook loaded"` to verify the function is available, then try the [quick start](#quick-start). If the hook is missing, the pane prints an error and closes after 10 seconds.

#### Windows

<details>
<summary>PowerShell 7 setup (alpha)</summary>

1. Run `$PROFILE` in a PowerShell 7 Rex pane to find your profile. Create the file if needed. If it sources another profile, edit the file that initializes your prompt.
2. Add the PowerShell line from **Overview and Setup** once at the end of your profile, after PSReadLine and any prompt theme such as oh-my-posh. Keep the leading dot and space.

With the default Clutch directory, you can use this guarded block instead of the generated line:

```powershell
if ($env:REX_BLOCK -and (Test-Path -LiteralPath "$env:LOCALAPPDATA\rex\clutch\shell\init.ps1")) {
    . "$env:LOCALAPPDATA\rex\clutch\shell\init.ps1"
}
```

**Verify before opening a workspace.** Open a fresh PowerShell 7 pane in Rex and run:

```powershell
Get-Command Start-RexWorkspacePane
```

The result should show a function. If it doesn't, check that your profile runs in this host and that the loader path matches **Overview and Setup**. You can reload the profile with `. $PROFILE` after changing your theme.

Use `~/src/project`, `C:/src/project`, or escaped backslashes in JSON. Write commands in PowerShell syntax. The hook uses the current PSReadLine history path when returning to shared history. For `history.inherit`, set `opts.shared_history` if you customized the default ConsoleHost history path. PSReadLine files have no timestamps. The history picker uses entry counts to group inherited and seeded commands. Editing or truncating that file can change these groups. A profile that disables history saving with `SaveNothing` keeps that setting.

Workspace state and isolated history inherit permissions under `%LOCALAPPDATA%\rex\state\workspaces`. Keep that directory private. A watcher uses an exclusive file handle and the local Rex named pipe for cleanup. Service recovery queries `MSFT_NetTCPConnection` for the requested port. Use a process name such as `node` or `node.exe`.

If the hook is missing, the pane displays setup instructions and waits for Enter before closing.

</details>

## Quick start

Create `dev.json` in your [workspace directory](#find-your-rex-config). Replace `~/src/my-project` with an existing Git checkout.

```json
{
  "title": "dev",
  "cwd": "~/src/my-project",
  "startup": "git status",
  "windows": [
    {
      "label": "Code",
      "layout": {
        "split": {
          "direction": "horizontal",
          "ratio": 0.6,
          "before": { "pane": { "label": "Editor" } },
          "after": { "pane": { "label": "Server" } }
        }
      }
    }
  ]
}
```

Open the command palette, run **Open Workspace…**, and choose `dev`. Or run `rex do open_workspace workspace=dev --json`. The first pane runs `git status` in `~/src/my-project`.

A file with no `windows` opens one tab with one pane, so `{ "cwd": "~/src/my-project" }` is a valid workspace.

## Options

Pass these in `opts`.

| Option | Default | Description |
| --- | --- | --- |
| `dir` | [Workspace directory for your platform](#find-your-rex-config) | Directory of workspace files. Only `*.json` files directly in it are read. |
| `shell` | On macOS, zsh, fish or bash from `$SHELL`, falling back to fish. On Windows, `powershell` | Shell for workspace panes. A workspace's `shell` field overrides it. |
| `fish`, `zsh`, `bash` | Found in the Homebrew and system locations, then on the login `PATH` | Path to each shell's executable. |
| `powershell` | `pwsh.exe` | PowerShell 7 executable on Windows. |
| `shared_history` | `%APPDATA%\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt` | Windows history file to copy when `history.inherit` is enabled. |
| `rex_cli` | On macOS, the CLI inside `/Applications/Rex.app`, then `rex` on the login `PATH`. On Windows, `rex.exe` in `REX_BIN_DIR`, then PATH | Rex CLI that runs the cleanup watcher. |

## Workspace files

A workspace's name is its file name without `.json`. If any file in the directory fails validation, **Open Workspace…** stops and reports the file and the problem. Unknown top-level fields are ignored.

### Field reference

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `title` | string | The file name | Label of the Rex session, and the name shown in the picker. |
| `cwd` | string | `~` | Working directory for panes. Must be absolute or start with `~/`. |
| `shell` | `"zsh"`, `"fish"`, or `"bash"` on macOS, `"powershell"` on Windows | The plugin's `shell` option | Shell for this workspace's panes. The startup command, pane commands, resume commands, and seeded history are written in this shell's syntax. |
| `startup` | string | none | Command run in the first pane, and in any pane listed in `pane_commands`. Runs from `cwd`. |
| `exit_with_startup` | boolean | `false` | On macOS, replace the shell with `exec`. On Windows, exit PowerShell after startup and any pane commands. A failed native command propagates its exit code. Requires `startup`. |
| `startup_in_new_panes` | boolean | `false` | Also run `startup` in interactive tabs and splits opened after the workspace opens. Requires `startup`. |
| `active_tab` | string or positive integer | The first tab | Tab to focus on open and reload, by unique tab `label` or 1-based number. |
| `windows` | array | One tab with one pane | Tabs. See below. Checked when the workspace opens. |
| `pane_commands` | object | none | Maps a unique pane `label` to an array of command strings run once in that pane after startup. The key `shell` matches a unique pane with no label. |
| `resume_services` | array | none | Services that **Resume Workspace Services** restarts. See below. |
| `history` | object | `{ "mode": "shared" }` | Shell history behavior. See [History](#history). |

Each `windows` entry:

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `label` | string | none | Tab label. |
| `layout` | node | required | A `pane` or a `split` (below). |
| `floating` | array | none | Floating panes. Each has `bounds` and `layout`. |

A layout node is an object with exactly one of:

| Key | Fields | Meaning |
| --- | --- | --- |
| `pane` | `label` (string, optional), `cwd` (string, optional, defaults to the workspace's `cwd`) | A terminal pane. |
| `split` | `direction` (`"horizontal"` or `"vertical"`), `ratio` (number above 0 and below 1), `before` (node), `after` (node) | Two nodes side by side. |

A `floating` entry's `bounds` is `[x, y, width, height]` as fractions of the tab, each between 0 and 1. The box must fit inside the tab. The last entry opens in front and gets focus.

Each `resume_services` entry:

| Field | Type | Meaning |
| --- | --- | --- |
| `pane` | string | Label of the pane that runs the service. Must be unique. |
| `port` | integer, 1 to 65535 | TCP port the service listens on. Must be unique. |
| `process` | string | Executable name of the expected listener. Letters, digits, `_`, `.`, and `-`. |
| `command` | string | Command that starts the service. |
| `environment` | object | Optional. Shell variables and values that must match in the pane before the command runs. Values starting with `~/` expand to the home directory. |

## History

```json
"history": { "mode": "isolated", "inherit": false, "seed": ["kubectl get pods", "npm run replay"] }
```

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `mode` | `"shared"` or `"isolated"` | `"shared"` | `shared` uses your normal shell history and the hooks leave it alone. `isolated` gives the session's panes a history of their own, deleted when the session closes. |
| `inherit` | boolean | `false` | Start the isolated history from a copy of your shared history, with the seed on top. Commands typed in the session stay in the copy. |
| `seed` | array of strings | `[]` | Commands to put in the isolated history when the workspace opens. The first entry is what Up recalls first. |

- `seed`, `inherit`, and a `<name>.history.txt` file are only valid with `"isolated"`, so nothing a workspace seeds ends up in your shared history.
- If `seed` is omitted, `<name>.history.txt` next to the workspace file can supply one command per nonblank line. Use the JSON array for multiline commands.
- The shared history is fish's `fish_history`, zsh's `${ZDOTDIR:-~}/.zsh_history`, or bash's `~/.bash_history`.

How each shell switches history:

- fish sets `fish_history`.
- zsh pushes the isolated file with `fc -p` and pops it with `fc -P`. While isolated it turns on `extended_history`, for command times, and `inc_append_history`, so each command reaches the file as it runs, unless `share_history` or `inc_append_history_time` is already on. It restores those options when the pane returns to shared history.
- bash points `HISTFILE` at the isolated file and reloads with `history -c` and `history -r`, then runs `history -a` at each prompt. While isolated it sets an empty `HISTTIMEFORMAT`, if unset, so the file records times, and turns on `histappend`.

## Startup and pane commands

The startup command runs from the workspace's `cwd` in the first pane. Set `startup_in_new_panes` to run it in interactive tabs and splits you open later, with the same `exit_with_startup` behavior.

Use `pane_commands` to run commands once in selected panes after startup. Each key matches a unique pane `label`. For example, give a pane the label `Port forward` and add:

```json
"pane_commands": {
  "Port forward": ["kubectl port-forward svc/api 8080"]
}
```

A pane listed in `pane_commands` runs the workspace's startup from that pane's working directory. An empty list opens an initialized prompt. The hook prints each command line with a `+ ` prefix before running it and stops at the first failure. In fish, the failed command's exit code is available as `$status` at the first prompt. Rex reports **Working** while the list runs, then **Done** or **Error** when it finishes. Pressing Ctrl+C clears the indicator. Configure these indicators in **Settings → Notifications → Program Activity**.

## Joining a workspace

**Join Workspace…** lets a pane outside a workspace session work in a running workspace. Run it from the pane and pick a workspace session (the newest are listed first). If the pane's shell is idle at a prompt, Rex presses Enter in it so the join takes effect at once. If a program is running, nothing is sent and the join takes effect at the next prompt, so press Enter when it finishes. Rex can't see text you've typed at the prompt but not run, so that Enter runs it. Clear the prompt first. On joining, the pane prints `Joined the workspace <name>.`, takes the workspace's history if it is isolated, and runs its startup in the workspace directory when the workspace sets `startup_in_new_panes`. The same `exit_with_startup` rules apply as in a new pane. `rex do workspace_join workspace=<name> -s <session> -b <block>` joins the newest running session of that workspace without the picker.

**Leave Workspace** undoes it, pressing Enter the same way: the pane prints `Left the workspace.` and returns to its own history. A pane also leaves when the workspace session closes. It can't join the workspace session it's already in.

This is how to use a workspace from the quick terminal: open it and run **Join Workspace…**. Each shell keeps its own isolated history files, so a joined pane shares the workspace's history only when it runs the workspace's shell. To keep the quick terminal on top, turn off **Settings → Interface → Quick Terminal → Close when focus is lost**.

## Layouts

**Save Layout to Workspace…** captures local terminal tabs, pane labels, tiled splits, floating panes, and working directories into the workspace's `windows`. Both save actions offer the session's workspace first and let you choose another or create a new one. **Reload Workspace…** asks before replacing the tabs and rerunning startup in the same Rex session, using the workspace file on disk.

Saved panes reopen in the workspace's shell. An existing workspace's explicit `startup` command runs in the first pane's saved working directory.

## Services

Run **Resume Workspace Services** from the command palette, or `rex do resume_workspace_services --json`, from the workspace's session after a server restart. For each entry in `resume_services` it checks the port, skips services already listening in their designated pane, and reports listeners elsewhere as conflicts. When a service's pane is idle at a prompt, meaning its foreground process is the workspace's shell, Rex types the command into it: a check of the pane's `environment`, a `cd` to the workspace directory, then the command. Check the pane output for the result.

Rex can't see a command you've typed at the prompt but not run, so clear the prompt before resuming. Otherwise the resume text is appended to it. The PowerShell hook filters marked resume commands through PSReadLine. The text starts with a space, which keeps it out of fish history, out of zsh history with `setopt hist_ignore_space`, and out of bash history with `HISTCONTROL=ignorespace`.

## Actions

Every action is in the command palette under the **Workspace** category and runs with `rex do <name> --json`.

| Palette title | `rex do` name | What it does |
| --- | --- | --- |
| Open Workspace… | `open_workspace` | Opens a workspace as a new session. Takes `workspace=<name>` to skip the picker. |
| Save Layout to Workspace… | `save_workspace_layout` | Writes the session's tabs and panes into a workspace file. |
| Save History to Workspace… | `save_workspace_history` | Lists the 200 most recent commands in the session's isolated history. The workspace's saved `seed` commands start checked, and the commands you leave checked become the new `seed`. Unchecking a saved command removes it. A workspace with no `history` becomes isolated. |
| Join Workspace… | `workspace_join` | Uses a running workspace's history and startup in this pane, pressing Enter if the shell is idle. Works from any pane, including the quick terminal. Takes `workspace=<name>` to skip the picker. See [Joining a workspace](#joining-a-workspace). |
| Leave Workspace | `workspace_leave` | Returns a joined pane to its own history, pressing Enter if the shell is idle. |
| Show Workspace | `workspace_info` | Shows the session's workspace, its `history_mode`, and whether isolated history is active. |
| Isolate Session History | `workspace_isolate_history` | Switches any session's panes to isolated history at their next prompt. |
| Use Shared History | `workspace_share_history` | Switches the panes back to their previous history at their next prompt. |
| Reset History from Workspace | `reset_workspace_history` | Switches each pane to a fresh copy of the workspace's seeded history at its next prompt. |
| Reload Workspace… | `reload_workspace` | Replaces the session's tabs with the workspace layout and reruns startup, after a confirmation. |
| Resume Workspace Services | `resume_workspace_services` | Restarts missing services in their panes. |
| Start Workspace History Cleanup Watcher | `workspace_ensure_history_watcher` | Starts the background watcher that deletes a closed session's files, if the session has any. |
| Preview Workspace History Cleanup | `workspace_clean_history` | Lists files left behind by closed sessions and panes. Add `apply=true` to delete them. |

**Save History to Workspace…** works with any of the three shells. Its list shows commands typed in the session first, then the seed, then inherited history, each labelled. A saved command that has fallen out of the 200 shown is added at the end, checked, as "Saved in the workspace". Saved commands keep their order and come first, then newly checked ones in list order.

## Shells

- fish and zsh are the primary macOS targets.
- bash 5 works on a best-effort basis. It is tested less, and bash 3.2 (macOS's `/bin/bash`) splits multiline history entries. Set the plugin's `bash` option to a newer bash if you use bash workspaces.
- Windows uses PowerShell 7 and PSReadLine. The hook follows history changes at the next prompt.

Set `shell` in a workspace file, or the plugin's `shell` option, to choose which one panes run. If the shell's executable can't be found, opening the workspace fails with a message naming the option to set.

### How panes start

Workspace panes start the shell normally and pass what the pane needs in `REXWS_` environment variables: the history key, the startup command, the pane commands, and, during a reload, the marker to wait for. A small bootstrap checks that the hook loaded and lets it act on them before the first prompt:

- fish: `fish --init-command`, which runs after your config.
- zsh: a login `zsh` with `ZDOTDIR` set to `shell/bootstrap/zsh`. Its `.zshenv` restores your `ZDOTDIR` and sources your `.zshenv`, so the rest of your startup files load as usual. The startup command runs inside a function, so `typeset` and `local` in it stay local. Use `export` or `typeset -g`.
- bash: `bash --rcfile shell/bootstrap/bash/bashrc -i`. A login bash ignores `--rcfile`, so the bootstrap reads `/etc/profile` and the first of `~/.bash_profile`, `~/.bash_login`, and `~/.profile` itself, then `~/.bashrc` if those didn't load the hook.
- PowerShell: `pwsh.exe -NoExit -Command` loads the profile and calls the approved hook. PowerShell runs startup in the interactive scope. A new or joined pane uses a one-time `PSConsoleHostReadLine` override to run startup with the console attached. With `exit_with_startup`, the first interactive PowerShell child that loads the hook in the same pane can claim the commands. Otherwise the parent runs them after successful startup and exits.

The hooks clear the variables once they've read them, so nested shells don't repeat the pane's startup.

## State and cleanup

On macOS, session records and history markers live in `${XDG_STATE_HOME:-~/.local/state}/rex/workspaces/`. Isolated histories live in fish's data directory (`${XDG_DATA_HOME:-~/.local/share}/fish`) for fish, and in the state directory's `history/` subdirectory for zsh and bash. All are named after the Rex session (`ws_<session>`). Join files live in the state directory's `joins/` subdirectory, one per joined pane, named after the pane's block ID and holding the joined session's `ws_<session>`. A background watcher removes a session's files, and the join files that point at it, when the session closes. **Preview Workspace History Cleanup** lists any left behind.

On Windows, the watcher removes records, joins and PSReadLine history from `%LOCALAPPDATA%\rex\state\workspaces`. The hook switches files at the next prompt. It uses PSReadLine’s internal file reader to restore Up recall, with an in-memory fallback. For `SaveAtExit` it flushes pending history before switching. If the installed PSReadLine lacks the save method, the hook warns and leaves the current history in place.

A pane still using a closed session's isolated history, such as one that joined it, stops writing that history at once, so the deleted file stays deleted. A command typed before the pane's next prompt stays in memory only, and the prompt returns the pane to its own history. fish 4 does this through `fish_should_add_to_history`, wrapping your own definition if you have one. bash does it with an `EXIT` trap, which is skipped if the shell already has one.

## Security and trust

- **Workspace files run shell commands.** `startup`, `pane_commands`, and `resume_services` commands are run by your shell, or typed into it, with your permissions. Treat a workspace file like a shell script, and only use files you trust. Seeded history is not run, but a seeded command is one Up away from running.
- **Hooks act only in Rex panes.** Each hook returns at once unless the shell is interactive and inside a Rex pane (`REX_BLOCK` is set). Even then it changes behavior only in a session opened from a workspace, or in a pane you joined to one with **Join Workspace…**. Shells outside Rex, and other Rex sessions, are left alone.
- **State permissions.** On macOS, records, history markers, join files, and the `history/` and `joins/` subdirectories live under `${XDG_STATE_HOME:-~/.local/state}/rex/workspaces` with mode 700. The plugin and the zsh and bash hooks set that mode each time they use the directory. Isolated history files for zsh and bash, and join files, are mode 600. Isolated fish history is kept by fish in its own data directory, under fish's permissions.
- **Service resume types text into a pane.** It only types when the pane's foreground process is the workspace's shell. It can't see text already typed at the prompt, so clear the prompt first.
- **Join and Leave press Enter in the pane.** Rex only sends it when the pane's foreground process is PowerShell, fish, zsh, or bash. It can't see a half-typed command at the prompt, and the Enter would run it, so clear the prompt first.

## Tests

The spec runs standalone, with a small stand-in for the parts of Rex's API it uses:

```sh
luajit tests/workspaces_spec.lua
lua5.4 tests/workspaces_spec.lua
```

It also runs inside Rex, against the real API:

```sh
rex do tests/workspaces_spec.lua
```

On Windows, run `pwsh -NoProfile -File tests/windows.ps1` with Rex on PATH. This starts a temporary server on a unique named pipe, loads the checkout hook in clean PowerShell panes and exercises layout, startup, service recovery, history switching, and cleanup. It does not edit your profile or Clutch approvals.

Windows CI parses the PowerShell scripts and runs `tests/windows_hook.ps1`. The Windows job downloads a pinned Rex server ZIP, verifies its SHA-256 checksum, then runs `tests/windows.ps1` on a scratch server. Linux CI runs the standalone spec under LuaJIT and Lua 5.4 and checks the Unix hooks and bootstrap files with `fish -n`, `zsh -n`, and `bash -n`.

### Rex API types

CI type-checks the Lua with [lua-language-server](https://github.com/LuaLS/lua-language-server) (`lua-language-server --check . --checklevel=Warning`). The check reads Rex's Lua API from the stubs in `meta/`, which are never loaded at runtime. `meta/rex_api.lua` is written by hand from the [Lua reference](https://www.superlogical.com/rex/docs/reference/lua). `meta/rex_methods.lua` holds the arguments and result of each `rex.session.<method>` and `rex.client.<method>`, generated from the API description of the `rex` on your `PATH`. After a Rex update, regenerate it:

```sh
tools/update-rex-meta.sh
```

The script starts a scratch Rex server and never talks to your own. Run `tests/rex_meta_spec.lua` with LuaJIT or Lua 5.4 to test the generator. Run `python3 tests/ci/test-rex-types.py` to check which calls LuaLS accepts and rejects, and `python3 tests/ci/test-meta-cleanup.py` to check scratch server cleanup on a closed pipe.

## License

MIT
