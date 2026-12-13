# Actions and usage

[workspaces.rex](../README.md)

**Use a local pane for workspace actions.** When Rex reports that the focused session belongs to another server, the plugin asks you to focus a local pane. This keeps local paths and shell commands off the remote host and prevents cleanup from checking local history against the remote session list.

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

**Save History to Workspace…** works with all supported shells. Its list shows commands typed in the session first, then the seed, then inherited history, each labelled. A saved command that has fallen out of the 200 shown is added at the end, checked, as "Saved in the workspace". Saved commands keep their order and come first, then newly checked ones in list order.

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
