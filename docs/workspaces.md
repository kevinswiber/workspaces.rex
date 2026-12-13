# Workspace files

[workspaces.rex](../README.md)

## Two-pane example

Create `dev.json` in your [workspace directory](setup.md#find-your-rex-config). Replace `~/src/my-project` with an existing Git checkout.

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

## File names and validation

A workspace's name is its file name without `.json`. If any file in the directory fails validation, **Open Workspace…** stops and reports the file and the problem. Unknown top-level fields are ignored.

## Field reference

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
{
  "history": {
    "mode": "isolated",
    "inherit": false,
    "seed": ["git status", "git log -5 --oneline"]
  }
}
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

Use `pane_commands` to run commands once in selected panes after startup. Each key matches a unique pane `label`. For example, this workspace shows the latest commits when the History pane opens.

```json
{
  "cwd": "~/src/my-project",
  "windows": [
    { "label": "Code", "layout": { "pane": { "label": "History" } } }
  ],
  "pane_commands": {
    "History": ["git --no-pager log -5 --oneline"]
  }
}
```

A pane listed in `pane_commands` runs the workspace's startup from that pane's working directory. An empty list opens an initialized prompt. The hook prints each command line with a `+ ` prefix before running it and stops at the first failure. In fish, the failed command's exit code is available as `$status` at the first prompt. Rex reports **Working** while the list runs, then **Done** or **Error** when it finishes. Pressing Ctrl+C clears the indicator. Configure these indicators in **Settings → Notifications → Program Activity**.
