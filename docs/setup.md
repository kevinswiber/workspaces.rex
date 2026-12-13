# Setup and shell hooks

[workspaces.rex](../README.md)

## Requirements

- [Rex](https://www.superlogical.com/rex/docs) and [clutch.rex](https://github.com/kevinswiber/clutch.rex). For manual installation, call `require("workspaces").setup(opts)` in your Rex config and set up the shell hooks separately.
- **macOS** with zsh or fish, plus `jq`, `lockf`, `lsof`, and `uuidgen` on your PATH. Bash 5 is best-effort. See [Shells](#shells).
- **Windows** requires PowerShell 7, PSReadLine and the Windows TCP CIM provider for service recovery.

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
| Windows | `%APPDATA%\rex\init.lua` | `%APPDATA%\rex\workspaces` |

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

Open a new Rex pane. Run `type __rex_ws_pane_start >/dev/null && echo "Hook loaded"` to verify the function is available, then try the [quick start](../README.md#open-your-first-workspace). If the hook is missing, the pane prints an error and closes after 10 seconds.

#### Windows

<details>
<summary>PowerShell 7 setup</summary>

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
