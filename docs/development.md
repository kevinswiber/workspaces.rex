# Testing and development

[workspaces.rex](../README.md)

Run these commands from the repository root.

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
