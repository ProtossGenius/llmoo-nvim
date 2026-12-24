# llmoo-nvim

Neovim plugin for the strongly-typed **`.oom`** neural network architecture DSL and **`oom-lsp`** language server from [`llmoo`](https://github.com/ProtossGenius/llmoo).

## Features

- **Filetype & Syntax Highlighting**: Full `.oom` syntax highlighting (`#!/usr/bin/env llmoo` shebang, `#` & `//` & `/* ... */` comments, `@use("...")`, `@use(forward)`, `@arch`, `@optimize`, `ComputeSchedule`, `MoeSchedule`, `ServingSchedule`, `Layer`, `topk`, `dispatch_experts`, `import ... as ...`, `block ... mapping { ... };`, all built-in + 27 mainstream tensor ops, dtypes, caches, initializers).
- **Zero-Config `oom-lsp` Integration**:
  - Automatically resolves `oom-lsp` (`build/oom-lsp` when newer than `~/.local/bin/oom-lsp`, `~/.local/bin/oom-lsp`, `PATH`, `build_mlx/oom-lsp`, `build_cpu/oom-lsp`, or custom `cmd`).
  - Supports native Neovim 0.11+ `vim.lsp.config` / `vim.lsp.enable` with `< 0.11` fallback.
  - Immediate `nvim-cmp` registration with concrete domain-type badges (`[2D Tensor]`, `[3D Tensor]`, `[N-D Tensor]`, `[KV Cache]`, `[Op]`, etc.) and live inlay hints.
- **Persistent `@use("...")` & `@use(forward)` Auto-Sync & Conflict Diff Preview**:
  - Never deletes `@use("...")` or `@use(forward)` (keeps `@use(...)` directly above `fn arch`).
  - Automatically syncs model headers or reverse-inferred `fn forward` declarations on `InsertLeave`, debounced `TextChanged` (400ms), `BufWritePre`, or `:OomSyncUse` (`:OomExpandUse`).
  - Missing `@use` targets are ignored cleanly when `fn arch` is already present.
  - Missing/empty `fn arch` is synthesized automatically right below `@use("...")`.
  - On `E056` conflict between current `fn arch` and the `@use` model header, opens a floating unified-diff preview window with interactive choices:
    - `a` / `<CR>`: Apply latest `@use` to `fn arch` (keeps `@use`)
    - `k`: Keep current `fn arch` (leaves `E056` diagnostic without re-popping until edited)
    - `q` / `<Esc>`: Close preview
  - Use `:OomSyncUse!` to apply a conflict immediately without opening the diff preview.
- **Cursor-Only Relational `arch` Color Highlighting (`oom/archHighlights`)**:
  - Zero resting/idle background tint: when the cursor is not on an `arch` parameter, weight, cache, prefix, layer, or `block` symbol, **0** highlight extmarks are rendered in the buffer.
  - Only when the cursor rests on an `arch` parameter, weight, cache, prefix, layer, or `block` symbol, illuminates all occurrences of that symbol and all dimensionally related symbols (`relatedIds`) in vivid per-symbol Golden-Angle colors in pure Lua (< 0.1 ms, zero LSP roundtrip).
  - Resists `:colorscheme` changes and can be toggled anytime via `:OomToggleArchHighlight`.
- **Format-on-Save & New File Skeleton**:
  - Synchronous `oom-lsp` formatting on `BufWritePre`.
  - Auto-populates a 3-function `.oom` skeleton (`@arch`, `fn arch`, `fn forward`, `fn train`) when opening a brand-new empty `*.oom` file.

## Installation (`lazy.nvim`)

```lua
{
  'ProtossGenius/llmoo-nvim',
  lazy = false,
  config = function()
    require('llmoo_nvim').setup({
      -- All options below are defaults and can be omitted:
      cmd = nil,                 -- e.g. { '/path/to/oom-lsp' }
      auto_sync_use = true,      -- auto-sync @use(...) via oom/syncUse
      debounce_ms = 400,         -- TextChanged debounce interval
      format_on_save = true,     -- format *.oom via oom-lsp on save
      inlay_hints = true,        -- enable LSP inlay hints
      arch_highlight = true,     -- cursor-only per-symbol relational arch highlights
      skeleton_on_new_file = true,
      on_attach = nil,           -- optional function(client, bufnr)
    })
  end,
}
```

## Commands

| Command | Description |
| :--- | :--- |
| `:OomSyncUse` | Sync `@use("...")` with `fn arch` (opens floating unified-diff preview on `E056` conflict) |
| `:OomSyncUse!` | Sync `@use("...")` and immediately overwrite `fn arch` on conflict (preserving `@use`) |
| `:OomExpandUse` | Alias for `:OomSyncUse` |
| `:OomToggleArchHighlight` | Toggle cursor-only per-symbol relational highlighting for `arch` parameters, weights & blocks |
