# workspaces.rex

Open a project in [Rex](https://www.superlogical.com/rex/docs) with your tabs, panes, and commands ready to go.

- **Save a layout** with named tabs, splits, floating panes, and working directories.
- **Run startup commands** for the workspace or individual panes.
- **Keep shell history separate** for each session and save favorite commands for next time.
- **Join a running workspace** from another pane, including the quick terminal.
- **Resume services** after a Rex server restart.

## Install

Use zsh or fish on macOS, bash 5 on a best-effort basis, or PowerShell 7 on Windows. Check the [requirements and setup guide](docs/setup.md) for your shell.

1. Run `rex config check` in a local Rex pane. Look for `path:` to find your config.
2. If [Clutch](https://github.com/kevinswiber/clutch.rex) imports `plugins`, save this as `plugins/workspaces.lua` beside your config.

   ```lua
   return { { "kevinswiber/workspaces.rex", opts = {} } }
   ```

3. Run **Plugins: Sync**, then `rex config reload`. In **Plugins: Shell Hooks**, review and approve the hooks you trust.
4. **Load the hook in your shell.** In **Overview and Setup**, copy your shell's loader line into its startup file. Open a fresh pane and verify the hook on [macOS](docs/setup.md#macos) or [Windows](docs/setup.md#windows).

## Open your first workspace

**Already have a layout you like?** Run **Save Layout to Workspace…** in the command palette and create a new workspace. Use **Open Workspace…** to open it in a new session.

**Prefer to start with a file?** Save this as `dev.json` in your [workspace directory](docs/setup.md#find-your-rex-config). Replace `~/src/my-project` with an existing Git checkout.

```json
{
  "cwd": "~/src/my-project",
  "startup": "git status",
  "history": { "mode": "isolated" }
}
```

Choose **Open Workspace… → dev** or run `rex do open_workspace workspace=dev`. Rex opens a shell in the project, runs `git status`, and keeps the session's commands out of your shared history. The isolated history is deleted when you close the session.

Only open workspace files you trust. They can run commands with your permissions.

## Documentation

- [Setup and shell hooks](docs/setup.md) covers prerequisites, custom paths, and verifying the loader.
- [Workspace files](docs/workspaces.md) includes a two-pane example, JSON fields, history, and startup commands.
- [Actions and usage](docs/usage.md) covers joining sessions, saving layouts, and resuming services.
- [Testing and development](docs/development.md) explains how to run the test suites and update the Rex API types.

## License

MIT
