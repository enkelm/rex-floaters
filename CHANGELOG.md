# Changelog

## 0.3.1 - 2026-12-21

- Optimize `$HOME` Git repository discovery (`lib/git.lua`, `lib/util.lua`) by ~28x (15.2 s → ~550 ms on `$HOME`, 9.1 ms for the full 3-level walk) while finding all repos without 1,500-directory truncation:
  - Fix case-sensitive macOS `ENOENT` detection (`U.is_enoent`), restoring the pure-Lua zero-subprocess worktree metadata fast path (`git_group_fast`) and fast `U.real_many`/`U.exists`.
  - Skip trash/cache/package-store directories universally (`.Trash`, `.cache`, `.tmp`, `.npm`, `.yarn`, `.pnpm-store`, `.nuget`, `.cargo`, `.rustup`, `.nvm`, `.bun`, `.gradle`, `.m2`, `__pycache__`, etc.), skip OS/media/credential folders (`Library`, `Applications`, `Movies`, `Music`, `Pictures`, etc.) as depth-1 children when scanning `$HOME`, and prune descent into already-discovered repositories.
  - Ignore dead/orphaned/prunable worktree pointers cleanly without spawning failing `git` processes.
  - Default Git discovery to direct Lua metadata + overlapped parallel `git status` (keeping Worktrunk opt-in via `{ worktrunk = true }`), and enable status prefetching under `dirty_if_multiple` as soon as ≥ 2 repo groups are discovered.

## 0.3.0 - 2026-12-21

- Optimize Git repository discovery (`lib/git.lua`) by ~10x on medium/large directory trees (and ~14x when hitting the 1,500-directory cap) using chunked parallel BFS `find`, pure-Lua `.git` / worktree metadata fast paths, batched `realpath`, and overlapped status checks.
- Cut floater toggle/launch RPC overhead (`init.lua`, `dismiss.lua`) by removing `session.describe_block` (~78 KB schema RPC) and caching verified server version/ID; speed up Rex tab preview rendering (~2.8x) and Pluck capture/token scanning.
- Add multi-action support to Pluck: openable URLs and existing regular files open an `fzf` picker to **Copy** (default on Enter), **Open** (URLs via `rex open`; files in `$REX_FLOATERS_EDITOR`/`$VISUAL`/`$EDITOR`/`nvim` in a new floating pane, jumping to `:line[:col]`), or **Paste** into the invoking pane via `com.superlogical.terminal.input`; plain tokens still copy immediately without `fzf`.
- Update for Rex 1.0+ / 1.0.2-preview.3 (API revision 41):
  - Stop requiring `REX_SESSION` in Pluck's picker verification now that Rex terminals set `REX_BLOCK` only (still rejecting a mismatched `REX_SESSION` if set), and update CLI docs to match.
  - Support Rex 1.0+ dual zoom (`tiled_zoomed_block_id` alongside `zoomed_block_id`) in `ctx.origin`, `dismiss.lua`, and Pluck's visibility planner so a zoomed tiled pane behind visible floaters is captured accurately without leaking hidden tiled neighbors.
  - Use `com.superlogical.terminal.format` `area` (`active` screen) in the Rex tab picker preview to avoid formatting full scrollback on Rex 1.0.2+, with a fallback for older servers.
  - Normalize key mode prefixes (`mode/key`) and all Rex modifier aliases (`super`, `meta`, `win`, `opt`) during duplicate-binding checks.
  - Update Remote Control guidance to **Settings > General > Client Info**.
- Bundle Pluck on `cmd+shift+y` to copy hinted tokens from visible panes, using the normal floater lifecycle.
- Group Pluck's capture and token code under `collect/`, and its UI and clipboard code under `executor/`; keep `execute.lua` as the entry point.
- Speed up fresh Pluck launches without caching: walk tokens alongside screen cells, handle ASCII
  directly, lay out only the visible tail, and use native string scans for VT cleanup. Avoid duplicate
  token decoding and nested path rescans.
- Add an opt-in cold-start benchmark with fresh Rex/Lua processes and complete-frame timing.
- Add a `zoom` definition option for full-tab floaters and expose the original pane, zoom, and server identity to scripts.
- Include Pluck's snapshot, Unicode, and real-PTY coverage; exclude minimized floaters from captures.
- Keep the README focused on setup and use, with separate configuration and Pluck guides.

## 0.2.0 - 2026-11-01

- Rename the extension and module to `rex-floaters`; replace `bindings.open` with named definitions.
- Discover definitions from a configurable directory, or accept a named `entries` array in setup.
- Add optional Lua collectors, configurable fzf/Television selection, and Lua/shell/argv executors.
- Pass selected values without shell interpolation; expose terminal-aware `ctx.exec` to Lua executors.
- Move Lazygit into this definition format and include a collector-free, unbound btop example.
- Add an unbound Rex tab picker using Television, with truecolor full-screen snapshots of every tiled split and remembered-pane focus across sessions; originating-app navigation uses the pane owner and Rex Remote Control.
- Show/hide specific floating layers without restarting their processes, including after reload.
- Require a Rex server/CLI with API revision 9 and `session.set_layer_state`.
- Close on executor completion or failure, including while hidden; remove the old error acknowledgement.
- Restore focus from native layer history instead of a stale launch-time pane.
- Replace mocked lifecycle fixtures with real-server lifecycle and collector/executor integration checks.

## 0.1.1 - 2026-11-01

- Accept one optional setup table with `bindings.open`, shortcut disabling, and popup `bounds`.
- Reject invalid options before registration and replace old shortcuts on reconfiguration.
- Verify custom bindings in the actual Rex keymap and bounds in the actual floating layout.
- Reorganize the README around installation, configuration, usage, troubleshooting, and contributing.

## 0.1.0

- Extract the floating Lazygit toggle into an independent MIT-licensed Rex extension.
- Configure with `require("rex-lazygit").setup()`; require is inert and setup can run again on reload.
- Include local Git/fzf helpers without requiring the Hunk, Pi, or Worktrunk extensions.
- Preserve direct launch inside checkouts and umbrella-only multi-repository selection.
- Keep window-scoped toggling, guarded focus/zoom restoration, and visible launch errors.
- Migrate config, Git discovery, actual popup, and real-PTY regressions to Lua; no Node test runner.
- Add additive installation docs, shell checks, and Lua config CI.

This release has not been published to a remote.
