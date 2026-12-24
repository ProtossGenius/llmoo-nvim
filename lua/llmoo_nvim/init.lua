-- llmoo-nvim: Strongly-typed `.oom` DSL IDE & `oom-lsp` integration for Neovim
-- Repository: https://github.com/ProtossGenius/llmoo-nvim

local M = {}

local uv = vim.uv or vim.loop

local default_opts = {
  cmd = nil,
  auto_sync_use = true,
  debounce_ms = 400,
  format_on_save = true,
  inlay_hints = true,
  arch_highlight = true,
  skeleton_on_new_file = true,
  on_attach = nil,
}

M._opts = vim.deepcopy(default_opts)
M._setup_done = false
M._debounce_timers = {}
M._dismissed_conflicts = {}
M._active_diff_win = nil
M._syncing = {}
M._arch_hl_ns = {
  dim = vim.api.nvim_create_namespace('llmoo_oom_arch_hl_dim'),
  bright = vim.api.nvim_create_namespace('llmoo_oom_arch_hl_bright'),
}
M._arch_hl_state = {}
M._arch_hl_timers = {}
M._arch_hl_defs = {}

local function file_mtime_ns(path)
  if not path or path == '' then
    return 0
  end
  local st = uv.fs_stat(path)
  if not st or not st.mtime then
    return 0
  end
  return (st.mtime.sec or 0) * 1e9 + (st.mtime.nsec or 0)
end

local function find_workspace_build_bin(dir)
  local base = dir and dir ~= '' and dir or vim.fn.getcwd()
  local direct = base .. '/build/oom-lsp'
  if vim.fn.executable(direct) == 1 then
    return direct
  end
  local found = vim.fs.find('build/oom-lsp', { upward = true, path = base })
  if found and found[1] and vim.fn.executable(found[1]) == 1 then
    return found[1]
  end
  return nil
end

function M.resolve_oom_lsp_bin(root_dir)
  if type(M._opts.cmd) == 'table' and M._opts.cmd[1] and M._opts.cmd[1] ~= '' then
    return M._opts.cmd[1]
  end
  if type(M._opts.cmd) == 'string' and M._opts.cmd ~= '' then
    return M._opts.cmd
  end

  local home_bin = vim.fn.expand('~/.local/bin/oom-lsp')
  local has_home = vim.fn.executable(home_bin) == 1
  local ws_bin = find_workspace_build_bin(root_dir)

  -- Prefer workspace build/oom-lsp when executable and newer than ~/.local/bin/oom-lsp
  if ws_bin then
    if not has_home or file_mtime_ns(ws_bin) > file_mtime_ns(home_bin) then
      return ws_bin
    end
  end

  if has_home then
    return home_bin
  end

  local in_path = vim.fn.exepath('oom-lsp')
  if in_path and in_path ~= '' then
    return in_path
  end

  local cwd = root_dir and root_dir ~= '' and root_dir or vim.fn.getcwd()
  local fallbacks = {
    cwd .. '/build_mlx/oom-lsp',
    cwd .. '/build_cpu/oom-lsp',
  }
  for _, p in ipairs(fallbacks) do
    if vim.fn.executable(p) == 1 then
      return p
    end
  end
  return 'oom-lsp'
end

local function resolve_cmd(root_dir)
  if type(M._opts.cmd) == 'table' and #M._opts.cmd > 0 then
    return M._opts.cmd
  end
  return { M.resolve_oom_lsp_bin(root_dir) }
end

local function build_capabilities()
  local ok_cmp, cmp_lsp = pcall(require, 'cmp_nvim_lsp')
  if ok_cmp and cmp_lsp.default_capabilities then
    return cmp_lsp.default_capabilities()
  end
  return vim.lsp.protocol.make_client_capabilities()
end

local function ensure_cmp_lsp_registered(client)
  local ok_cmp, cmp = pcall(require, 'cmp')
  local ok_cmp_lsp, cmp_lsp = pcall(require, 'cmp_nvim_lsp')
  if not (ok_cmp and ok_cmp_lsp) then
    return
  end

  if cmp_lsp.setup then
    pcall(cmp_lsp.setup)
  end

  cmp_lsp.client_source_map = cmp_lsp.client_source_map or {}
  if client and not cmp_lsp.client_source_map[client.id] then
    local ok_src, cmp_lsp_source = pcall(require, 'cmp_nvim_lsp.source')
    if ok_src and client.server_capabilities and client.server_capabilities.completionProvider then
      local s = cmp_lsp_source.new(client)
      cmp_lsp.client_source_map[client.id] = cmp.register_source('nvim_lsp', s)
    end
  end

  if cmp_lsp._on_insert_enter then
    pcall(cmp_lsp._on_insert_enter)
  end
end

local function on_oom_attach(client, bufnr)
  if type(M._opts.on_attach) == 'function' then
    pcall(M._opts.on_attach, client, bufnr)
  else
    local ok_lsp, user_lsp = pcall(require, 'user.lsp')
    if ok_lsp and user_lsp.on_attach then
      pcall(user_lsp.on_attach, client, bufnr)
    end
  end
  if M._opts.inlay_hints and vim.lsp.inlay_hint and vim.lsp.inlay_hint.enable then
    pcall(vim.lsp.inlay_hint.enable, true, { bufnr = bufnr })
  end
  -- Immediately register nvim_lsp source on the very first .oom buffer without waiting for InsertEnter
  ensure_cmp_lsp_registered(client)
end

local function get_oom_client(bufnr)
  local get_clients = vim.lsp.get_clients or vim.lsp.get_active_clients
  local clients = get_clients({ bufnr = bufnr, name = 'oom_lsp' })
  return clients and clients[1] or nil
end

-- ============================================================================
-- Arch Parameter & Weight Per-Symbol Dark/Bright Relational Highlighting
-- ============================================================================

local function ensure_arch_dim_hl(hex)
  if type(hex) ~= 'string' or hex == '' then
    return nil
  end
  local name = 'OomArchDim_' .. hex:gsub('^#', ''):lower()
  if not M._arch_hl_defs[name] then
    local spec = { bg = hex }
    M._arch_hl_defs[name] = spec
    pcall(vim.api.nvim_set_hl, 0, name, spec)
  end
  return name
end

local function ensure_arch_bright_hl(bg_hex, fg_hex)
  if type(bg_hex) ~= 'string' or bg_hex == '' then
    return nil
  end
  local fg = (type(fg_hex) == 'string' and fg_hex ~= '') and fg_hex or '#ffffff'
  local name = 'OomArchBright_' .. bg_hex:gsub('^#', ''):lower()
  local spec = M._arch_hl_defs[name]
  if not spec or spec.fg ~= fg then
    spec = { bg = bg_hex, fg = fg, bold = true }
    M._arch_hl_defs[name] = spec
    pcall(vim.api.nvim_set_hl, 0, name, spec)
  end
  return name
end

local function reapply_arch_hl_groups()
  for name, spec in pairs(M._arch_hl_defs) do
    pcall(vim.api.nvim_set_hl, 0, name, spec)
  end
end

local function stop_arch_hl_timer(bufnr)
  local t = M._arch_hl_timers[bufnr]
  if t then
    pcall(t.stop, t)
    pcall(t.close, t)
    M._arch_hl_timers[bufnr] = nil
  end
end

local function clamp_range_to_lines(lines, r)
  if type(r) ~= 'table' or type(r.start) ~= 'table' or type(r['end']) ~= 'table' then
    return nil
  end
  local sr = tonumber(r.start.line)
  local sc = tonumber(r.start.character)
  local er = tonumber(r['end'].line)
  local ec = tonumber(r['end'].character)
  local line_count = #lines
  if not (sr and sc and er and ec) or line_count <= 0 then
    return nil
  end
  if sr < 0 or er < sr or sr >= line_count or er >= line_count then
    return nil
  end
  local sline = lines[sr + 1] or ''
  local eline = lines[er + 1] or ''
  sc = math.max(0, math.min(sc, #sline))
  ec = math.max(0, math.min(ec, #eline))
  if er == sr and ec <= sc then
    return nil
  end
  return sr, sc, er, ec
end

local function range_contains_pos(r, row0, col0, inclusive_end)
  if type(r) ~= 'table' or type(r.start) ~= 'table' or type(r['end']) ~= 'table' then
    return false, 0
  end
  local sr = r.start.line or 0
  local sc = r.start.character or 0
  local er = r['end'].line or 0
  local ec = r['end'].character or 0
  if row0 < sr or row0 > er then
    return false, 0
  end
  if row0 == sr and col0 < sc then
    return false, 0
  end
  if row0 == er then
    if inclusive_end then
      if col0 > ec then
        return false, 0
      end
    else
      if col0 >= ec then
        return false, 0
      end
    end
  end
  local sz = (er - sr) * 10000 + math.max(0, ec - sc)
  return true, sz
end

local function find_arch_symbol_at_cursor(st, row0, col0, is_insert)
  local best_id = nil
  local best_sz = 1e9
  for _, sym in ipairs(st.symbols or {}) do
    local trigs = (type(sym.triggerRanges) == 'table' and #sym.triggerRanges > 0) and sym.triggerRanges or sym.ranges
    for _, r in ipairs(trigs or {}) do
      local ok, sz = range_contains_pos(r, row0, col0, false)
      if ok and sz < best_sz then
        best_sz = sz
        best_id = sym.id
      end
    end
  end
  if best_id or not is_insert then
    return best_id
  end
  for _, sym in ipairs(st.symbols or {}) do
    local trigs = (type(sym.triggerRanges) == 'table' and #sym.triggerRanges > 0) and sym.triggerRanges or sym.ranges
    for _, r in ipairs(trigs or {}) do
      local ok, sz = range_contains_pos(r, row0, col0, true)
      if ok and sz < best_sz then
        best_sz = sz
        best_id = sym.id
      end
    end
  end
  return best_id
end

local function clear_arch_highlights(bufnr)
  stop_arch_hl_timer(bufnr)
  M._arch_hl_state[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.dim, 0, -1)
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.bright, 0, -1)
  end
end

local function update_arch_bright_for_buf(bufnr, force)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if not M._opts.arch_highlight then
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.bright, 0, -1)
    return
  end
  local st = M._arch_hl_state[bufnr]
  if not st or not st.symbols then
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.bright, 0, -1)
    return
  end
  if vim.api.nvim_get_current_buf() ~= bufnr then
    return
  end

  local ok_cur, pos = pcall(vim.api.nvim_win_get_cursor, 0)
  if not ok_cur or not pos then
    return
  end
  local row0 = pos[1] - 1
  local col0 = pos[2]
  local mode = (vim.api.nvim_get_mode().mode or 'n'):sub(1, 1)
  local hit_id = find_arch_symbol_at_cursor(st, row0, col0, mode == 'i')

  if not force and hit_id == st.active_id then
    return
  end
  st.active_id = hit_id

  pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.bright, 0, -1)
  if not hit_id then
    return
  end

  local sym = st.by_id and st.by_id[hit_id]
  if not sym then
    return
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local rel_ids = (type(sym.relatedIds) == 'table' and #sym.relatedIds > 0) and sym.relatedIds or { hit_id }
  for _, rid in ipairs(rel_ids) do
    local rsym = st.by_id[rid]
    if rsym then
      local hl = ensure_arch_bright_hl(rsym.brightBg, rsym.brightFg)
      if hl then
        for _, r in ipairs(rsym.ranges or {}) do
          local sr, sc, er, ec = clamp_range_to_lines(lines, r)
          if sr then
            pcall(vim.api.nvim_buf_set_extmark, bufnr, M._arch_hl_ns.bright, sr, sc, {
              end_row = er,
              end_col = ec,
              hl_group = hl,
              priority = 220,
            })
          end
        end
      end
    end
  end
end

local function apply_arch_highlights(bufnr, symbols)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if not M._opts.arch_highlight then
    clear_arch_highlights(bufnr)
    return
  end

  local prev = M._arch_hl_state[bufnr]
  local seq = prev and prev.seq or 0
  local by_id = {}
  local syms = type(symbols) == 'table' and symbols or {}
  for _, sym in ipairs(syms) do
    if type(sym) == 'table' and type(sym.id) == 'string' and sym.id ~= '' then
      by_id[sym.id] = sym
    end
  end

  M._arch_hl_state[bufnr] = {
    seq = seq,
    symbols = syms,
    by_id = by_id,
    active_id = nil,
  }

  pcall(vim.api.nvim_buf_clear_namespace, bufnr, M._arch_hl_ns.dim, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for _, sym in ipairs(syms) do
    local hl = ensure_arch_dim_hl(sym.darkBg)
    if hl then
      for _, r in ipairs(sym.ranges or {}) do
        local sr, sc, er, ec = clamp_range_to_lines(lines, r)
        if sr then
          pcall(vim.api.nvim_buf_set_extmark, bufnr, M._arch_hl_ns.dim, sr, sc, {
            end_row = er,
            end_col = ec,
            hl_group = hl,
            priority = 120,
            hl_mode = 'combine',
          })
        end
      end
    end
  end

  update_arch_bright_for_buf(bufnr, true)
end

local function request_arch_highlights(bufnr)
  if not M._opts.arch_highlight or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local client = get_oom_client(bufnr)
  if not client then
    return
  end

  local st = M._arch_hl_state[bufnr]
  local next_seq = (st and st.seq or 0) + 1
  if st then
    st.seq = next_seq
  else
    M._arch_hl_state[bufnr] = { seq = next_seq, symbols = {}, by_id = {}, active_id = nil }
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local src = table.concat(lines, '\n') .. '\n'
  local params = {
    textDocument = { uri = vim.uri_from_bufnr(bufnr) },
    text = src,
  }

  local function on_resp(err, result)
    if err or type(result) ~= 'table' then
      return
    end
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(bufnr) or not M._opts.arch_highlight then
        return
      end
      local cur = M._arch_hl_state[bufnr]
      if cur and cur.seq ~= next_seq then
        return
      end
      apply_arch_highlights(bufnr, result.symbols or {})
    end)
  end

  if vim.fn.has('nvim-0.11') == 1 then
    pcall(client.request, client, 'oom/archHighlights', params, on_resp, bufnr)
  else
    pcall(client.request, 'oom/archHighlights', params, on_resp, bufnr)
  end
end

local function schedule_arch_highlights(bufnr, delay_ms)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if not M._opts.arch_highlight then
    clear_arch_highlights(bufnr)
    return
  end
  stop_arch_hl_timer(bufnr)
  local delay = tonumber(delay_ms) or 0
  if delay <= 0 then
    request_arch_highlights(bufnr)
    return
  end
  local timer = uv.new_timer()
  if not timer then
    request_arch_highlights(bufnr)
    return
  end
  M._arch_hl_timers[bufnr] = timer
  timer:start(delay, 0, vim.schedule_wrap(function()
    if M._arch_hl_timers[bufnr] == timer then
      M._arch_hl_timers[bufnr] = nil
    end
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
    if vim.api.nvim_buf_is_valid(bufnr) then
      request_arch_highlights(bufnr)
    end
  end))
end

function M.refresh_arch_highlights(bufnr)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  schedule_arch_highlights(bufnr, 0)
end

function M.toggle_arch_highlights()
  M._opts.arch_highlight = not M._opts.arch_highlight
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == 'oom' then
      if M._opts.arch_highlight then
        schedule_arch_highlights(bufnr, 0)
      else
        clear_arch_highlights(bufnr)
      end
    end
  end
  vim.notify(
    'llmoo-nvim: arch parameter/weight relational highlights ' .. (M._opts.arch_highlight and 'enabled' or 'disabled'),
    vim.log.levels.INFO
  )
end

local function has_complete_use_directive(src)
  return src:find('@use%s*%(%s*"[^"]+"%s*%)') ~= nil
end

local function extract_arch_fingerprint(src, use_path)
  local arch_slice = src:match('(fn%s+arch%s*%b()%s*%->%s*Arch%s*%b{})') or src
  local key = (use_path or '') .. '\n' .. arch_slice
  if vim.fn.exists('*sha256') == 1 then
    return vim.fn.sha256(key)
  end
  return key
end

local function apply_new_text_to_buf(bufnr, new_text)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local normalized = new_text:gsub('\r\n', '\n'):gsub('\n$', '')
  local new_lines = vim.split(normalized, '\n', { plain = true })

  local is_cur = (bufnr == vim.api.nvim_get_current_buf())
  local cursor = is_cur and vim.api.nvim_win_get_cursor(0) or nil

  M._syncing[bufnr] = true
  local ok_set = pcall(vim.api.nvim_buf_set_lines, bufnr, 0, -1, false, new_lines)
  M._syncing[bufnr] = nil

  if ok_set and cursor and #new_lines > 0 then
    local row = math.min(cursor[1], #new_lines)
    local col = math.min(cursor[2], #new_lines[row])
    pcall(vim.api.nvim_win_set_cursor, 0, { row, col })
  end
  if ok_set and M._opts.arch_highlight then
    schedule_arch_highlights(bufnr, 0)
  end
end

local function close_active_diff_win()
  if M._active_diff_win and vim.api.nvim_win_is_valid(M._active_diff_win) then
    pcall(vim.api.nvim_win_close, M._active_diff_win, true)
  end
  M._active_diff_win = nil
end

local function open_conflict_diff_popup(bufnr, res, conflict_key)
  close_active_diff_win()

  local diff_text = (type(res.unifiedDiff) == 'string' and res.unifiedDiff ~= '')
    and res.unifiedDiff
    or ('--- current fn arch\n+++ @use("' .. tostring(res.usePath or '') .. '")\n(diff unavailable)')

  local diff_lines = vim.split(diff_text:gsub('\r\n', '\n'):gsub('\n$', ''), '\n', { plain = true })
  local header_lines = {
    '# @use("' .. tostring(res.usePath or '') .. '") differs from current fn arch (E056)',
    '# [a] Apply latest @use (keep @use)   [k] Keep current fn arch   [q/<Esc>] Close',
    '',
  }
  local lines = {}
  for _, l in ipairs(header_lines) do
    table.insert(lines, l)
  end
  for _, l in ipairs(diff_lines) do
    table.insert(lines, l)
  end

  local diff_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(diff_buf, 0, -1, false, lines)
  vim.bo[diff_buf].buftype = 'nofile'
  vim.bo[diff_buf].bufhidden = 'wipe'
  vim.bo[diff_buf].swapfile = false
  vim.bo[diff_buf].modifiable = false
  vim.bo[diff_buf].filetype = 'diff'

  local ui = vim.api.nvim_list_uis()[1]
  local max_w = ui and ui.width or vim.o.columns
  local max_h = ui and ui.height or vim.o.lines
  local width = math.max(56, math.min(math.floor(max_w * 0.82), 116))
  local height = math.max(8, math.min(#lines + 1, math.floor(max_h * 0.72)))
  local row = math.max(1, math.floor((max_h - height) / 2) - 1)
  local col = math.max(0, math.floor((max_w - width) / 2))

  local win_opts = {
    relative = 'editor',
    width = width,
    height = height,
    row = row,
    col = col,
    style = 'minimal',
    border = 'rounded',
    title = ' @use("' .. tostring(res.usePath or '') .. '") Conflict (E056) ',
    title_pos = 'center',
  }
  if vim.fn.has('nvim-0.10') == 1 then
    win_opts.footer = ' [a] Apply latest @use   [k] Keep current   [q/<Esc>] Close '
    win_opts.footer_pos = 'center'
  end

  local ok_win, win = pcall(vim.api.nvim_open_win, diff_buf, true, win_opts)
  if not ok_win then
    -- Fallback for older Neovim without title/footer
    win_opts.title = nil
    win_opts.title_pos = nil
    win_opts.footer = nil
    win_opts.footer_pos = nil
    ok_win, win = pcall(vim.api.nvim_open_win, diff_buf, true, win_opts)
  end
  if not ok_win then
    return
  end

  M._active_diff_win = win
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true

  local function close_and_dismiss(notify_keep)
    M._dismissed_conflicts[bufnr] = conflict_key
    close_active_diff_win()
    if notify_keep then
      vim.notify(
        'llmoo-nvim: kept current fn arch (E056 remains; run :OomSyncUse to review/apply)',
        vim.log.levels.INFO
      )
    end
  end

  local function apply_latest()
    M._dismissed_conflicts[bufnr] = nil
    close_active_diff_win()
    if type(res.newText) == 'string' and res.newText ~= '' then
      apply_new_text_to_buf(bufnr, res.newText)
      vim.notify(
        'llmoo-nvim: applied latest @use("' .. tostring(res.usePath or '') .. '") to fn arch (kept @use)',
        vim.log.levels.INFO
      )
    else
      M.sync_use(bufnr, { apply_conflict = true, force_prompt = true, notify_noop = true })
    end
  end

  local kopts = { buffer = diff_buf, silent = true, nowait = true }
  vim.keymap.set('n', 'a', apply_latest, vim.tbl_extend('force', kopts, { desc = 'Apply latest @use to fn arch' }))
  vim.keymap.set('n', '<CR>', apply_latest, vim.tbl_extend('force', kopts, { desc = 'Apply latest @use to fn arch' }))
  vim.keymap.set('n', 'k', function() close_and_dismiss(true) end, vim.tbl_extend('force', kopts, { desc = 'Keep current fn arch' }))
  vim.keymap.set('n', 'q', function() close_and_dismiss(false) end, vim.tbl_extend('force', kopts, { desc = 'Close diff preview' }))
  vim.keymap.set('n', '<Esc>', function() close_and_dismiss(false) end, vim.tbl_extend('force', kopts, { desc = 'Close diff preview' }))
end

--- Synchronize persistent `@use("...")` directive with `fn arch` via `oom/syncUse`.
--- Never removes `@use("...")`.
--- @param bufnr number|nil
--- @param opts table|nil { apply_conflict=bool, force_prompt=bool, notify_noop=bool, interactive=bool }
function M.sync_use(bufnr, opts)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}

  if not vim.api.nvim_buf_is_valid(bufnr) or M._syncing[bufnr] then
    return false
  end

  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local src = table.concat(lines, '\n') .. '\n'
  if not has_complete_use_directive(src) then
    if opts.notify_noop then
      vim.notify('llmoo-nvim: no @use("...") directive found in buffer', vim.log.levels.INFO)
    end
    return false
  end

  local client = get_oom_client(bufnr)
  if not client then
    if opts.notify_noop then
      vim.notify('llmoo-nvim: no attached oom_lsp client for current buffer', vim.log.levels.WARN)
    end
    return false
  end

  local params = {
    textDocument = { uri = vim.uri_from_bufnr(bufnr) },
    text = src,
    applyConflict = opts.apply_conflict == true,
  }

  local resp
  if client.request_sync then
    resp = client:request_sync('oom/syncUse', params, 5000, bufnr)
  else
    local all = vim.lsp.buf_request_sync(bufnr, 'oom/syncUse', params, 5000)
    resp = all and all[client.id]
  end

  if not resp or resp.err then
    if opts.notify_noop then
      local msg = resp and resp.err and resp.err.message or 'request timed out'
      vim.notify('llmoo-nvim: oom/syncUse failed: ' .. tostring(msg), vim.log.levels.WARN)
    end
    return false
  end

  local res = resp.result
  if type(res) ~= 'table' then
    return false
  end

  local status = res.status or ''

  if status == 'inserted' and res.changed and type(res.newText) == 'string' then
    M._dismissed_conflicts[bufnr] = nil
    apply_new_text_to_buf(bufnr, res.newText)
    vim.notify(
      'llmoo-nvim: synthesized fn arch from @use("' .. tostring(res.usePath or '') .. '") (kept @use)',
      vim.log.levels.INFO
    )
    return true
  end

  if status == 'applied' and res.changed and type(res.newText) == 'string' then
    M._dismissed_conflicts[bufnr] = nil
    apply_new_text_to_buf(bufnr, res.newText)
    vim.notify(
      'llmoo-nvim: applied latest @use("' .. tostring(res.usePath or '') .. '") to fn arch (kept @use)',
      vim.log.levels.INFO
    )
    return true
  end

  if status == 'conflict' then
    local conflict_key = extract_arch_fingerprint(src, res.usePath)
    if opts.force_prompt or (opts.interactive ~= false and M._dismissed_conflicts[bufnr] ~= conflict_key) then
      -- Only pop floating UI when Neovim has an interactive UI (skip in --headless)
      if #vim.api.nvim_list_uis() > 0 then
        vim.schedule(function()
          if vim.api.nvim_buf_is_valid(bufnr) then
            open_conflict_diff_popup(bufnr, res, conflict_key)
          end
        end)
      elseif opts.notify_noop then
        vim.notify('llmoo-nvim: E056 conflict on @use("' .. tostring(res.usePath or '') .. '")', vim.log.levels.WARN)
      end
    end
    return false
  end

  if status == 'in_sync' then
    M._dismissed_conflicts[bufnr] = nil
    if opts.notify_noop then
      vim.notify('llmoo-nvim: fn arch is already in sync with @use("' .. tostring(res.usePath or '') .. '")', vim.log.levels.INFO)
    end
    return false
  end

  if status == 'missing_target' then
    if opts.notify_noop then
      vim.notify(
        'llmoo-nvim: @use("' .. tostring(res.usePath or '') .. '") target not found on disk (ignored; using existing fn arch)',
        vim.log.levels.INFO
      )
    end
    return false
  end

  if (status == 'invalid_placement' or status == 'inspect_error') and opts.notify_noop then
    vim.notify('llmoo-nvim: ' .. tostring(res.error or status), vim.log.levels.WARN)
  end

  return false
end

-- Legacy alias (never deletes `@use(...)`)
M.expand_use = M.sync_use

local function schedule_debounced_sync(bufnr)
  if not M._opts.auto_sync_use or not vim.api.nvim_buf_is_valid(bufnr) or M._syncing[bufnr] then
    return
  end

  local prev = M._debounce_timers[bufnr]
  if prev then
    pcall(prev.stop, prev)
    pcall(prev.close, prev)
    M._debounce_timers[bufnr] = nil
  end

  local timer = uv.new_timer()
  if not timer then
    return
  end
  M._debounce_timers[bufnr] = timer
  local delay = tonumber(M._opts.debounce_ms) or 400
  timer:start(delay, 0, vim.schedule_wrap(function()
    if M._debounce_timers[bufnr] == timer then
      M._debounce_timers[bufnr] = nil
    end
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
    if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_get_mode().mode == 'n' then
      M.sync_use(bufnr, { interactive = true, notify_noop = false })
    end
  end))
end

function M.insert_default_skeleton(bufnr)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local existing = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  if #existing > 1 or (#existing == 1 and existing[1] ~= '') then
    return false
  end

  local fname = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ':t:r')
  local clean_arch = (fname and fname ~= '') and fname:gsub('["\\]', '_') or 'custom_model'

  local lines = {
    '@arch("' .. clean_arch .. '")',
    '',
    'fn arch(cfg: Config) -> Arch {',
    '    let in_dim  = cfg.int("in_dim", 128);',
    '    let hidden  = cfg.int("hidden", 256);',
    '    let out_dim = cfg.int("out_dim", 10);',
    '',
    '    weight w1("fc1.weight"): f32[in_dim, hidden]  init(he_normal);',
    '    weight b1("fc1.bias"):   f32[hidden]          init(zeros);',
    '    weight w2("fc2.weight"): f32[hidden, out_dim] init(xavier_uniform);',
    '    weight b2("fc2.bias"):   f32[out_dim]         init(zeros);',
    '}',
    '',
    'fn forward(a: Arch, x: f32[B, a.in_dim]) -> f32[B, a.out_dim] {',
    '    let h = x >> linear(a.w1, a.b1) >> relu();',
    '    return h >> linear(a.w2, a.b2);',
    '}',
    '',
    'fn train(a: Arch, cfg: Config) -> TrainSpec {',
    '    let data = dataset(',
    '        format="csv",',
    '        path="data/train.csv",',
    '        num_classes=a.out_dim',
    '    );',
    '    let opt = optimizer(',
    '        type="adamw",',
    '        lr=0.001,',
    '        weight_decay=0.0001',
    '    );',
    '    let ckpt = checkpoint(',
    '        path="' .. clean_arch .. '.gguf",',
    '        format="gguf",',
    '        save_best=true',
    '    );',
    '    return train_spec(',
    '        data=data,',
    '        optimizer=opt,',
    '        checkpoint=ckpt,',
    '        loss="cross_entropy",',
    '        epochs=5,',
    '        batch_size=32,',
    '        metrics=["loss", "accuracy"]',
    '    );',
    '}',
  }
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  return true
end

function M.setup(opts)
  M._opts = vim.tbl_deep_extend('force', vim.deepcopy(default_opts), opts or {})

  vim.filetype.add({
    extension = {
      oom = 'oom',
    },
  })

  -- Ensure cmp_nvim_lsp autocmds are active before any .oom buffer opens
  local ok_cmp_lsp, cmp_lsp = pcall(require, 'cmp_nvim_lsp')
  if ok_cmp_lsp and cmp_lsp.setup then
    pcall(cmp_lsp.setup)
  end

  local caps = build_capabilities()

  if vim.lsp.config and vim.lsp.enable then
    vim.lsp.config('oom_lsp', {
      cmd = resolve_cmd(),
      filetypes = { 'oom' },
      root_dir = function(bufnr, on_dir)
        local root = vim.fs.root(bufnr, { 'CMakeLists.txt', '.git', 'arch' })
          or vim.fs.root(vim.fn.getcwd(), { 'CMakeLists.txt', '.git', 'arch' })
          or vim.fn.getcwd()
        on_dir(root)
      end,
      capabilities = caps,
      on_attach = on_oom_attach,
    })
    vim.lsp.enable('oom_lsp')
  else
    vim.api.nvim_create_autocmd('FileType', {
      group = vim.api.nvim_create_augroup('LlmooNvimLspAttach', { clear = true }),
      pattern = 'oom',
      callback = function(args)
        local root = vim.fs.root(args.buf, { 'CMakeLists.txt', '.git', 'arch' })
          or vim.fs.root(vim.fn.getcwd(), { 'CMakeLists.txt', '.git', 'arch' })
          or vim.fn.getcwd()
        vim.lsp.start({
          name = 'oom_lsp',
          cmd = resolve_cmd(root),
          root_dir = root,
          capabilities = caps,
          on_attach = on_oom_attach,
        })
      end,
    })
  end

  local aug = vim.api.nvim_create_augroup('LlmooNvimAuto', { clear = true })

  vim.api.nvim_create_autocmd('LspAttach', {
    group = aug,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data and args.data.client_id)
      if client and client.name == 'oom_lsp' then
        ensure_cmp_lsp_registered(client)
        if M._opts.arch_highlight then
          schedule_arch_highlights(args.buf, 0)
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd('LspDetach', {
    group = aug,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data and args.data.client_id)
      if client and client.name == 'oom_lsp' then
        clear_arch_highlights(args.buf)
      end
    end,
  })

  vim.api.nvim_create_autocmd('BufEnter', {
    group = aug,
    pattern = '*.oom',
    callback = function(args)
      if M._opts.arch_highlight then
        update_arch_bright_for_buf(args.buf, true)
        schedule_arch_highlights(args.buf, 0)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    group = aug,
    pattern = '*.oom',
    callback = function(args)
      if M._opts.arch_highlight then
        schedule_arch_highlights(args.buf, 60)
      end
    end,
  })

  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
    group = aug,
    pattern = '*.oom',
    callback = function(args)
      if M._opts.arch_highlight then
        update_arch_bright_for_buf(args.buf, false)
      end
    end,
  })

  vim.api.nvim_create_autocmd('ColorScheme', {
    group = aug,
    callback = function()
      reapply_arch_hl_groups()
    end,
  })

  if M._opts.skeleton_on_new_file then
    vim.api.nvim_create_autocmd('BufNewFile', {
      group = aug,
      pattern = '*.oom',
      callback = function(args)
        M.insert_default_skeleton(args.buf)
      end,
    })
  end

  if M._opts.auto_sync_use then
    vim.api.nvim_create_autocmd('InsertLeave', {
      group = aug,
      pattern = '*.oom',
      callback = function(args)
        M.sync_use(args.buf, { interactive = true, notify_noop = false })
      end,
    })

    vim.api.nvim_create_autocmd('TextChanged', {
      group = aug,
      pattern = '*.oom',
      callback = function(args)
        schedule_debounced_sync(args.buf)
      end,
    })
  end

  vim.api.nvim_create_autocmd('BufWritePre', {
    group = aug,
    pattern = '*.oom',
    callback = function(args)
      if M._opts.auto_sync_use then
        M.sync_use(args.buf, { interactive = true, notify_noop = false })
      end
      if M._opts.format_on_save then
        local client = get_oom_client(args.buf)
        if client then
          vim.lsp.buf.format({
            bufnr = args.buf,
            filter = function(c)
              return c.name == 'oom_lsp'
            end,
            async = false,
            timeout_ms = 2000,
          })
          if M._opts.arch_highlight then
            schedule_arch_highlights(args.buf, 0)
          end
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd('BufWipeout', {
    group = aug,
    pattern = '*.oom',
    callback = function(args)
      local t = M._debounce_timers[args.buf]
      if t then
        pcall(t.stop, t)
        pcall(t.close, t)
        M._debounce_timers[args.buf] = nil
      end
      M._dismissed_conflicts[args.buf] = nil
      M._syncing[args.buf] = nil
      clear_arch_highlights(args.buf)
    end,
  })

  if not M._setup_done then
    M._setup_done = true
    vim.api.nvim_create_user_command('OomSyncUse', function(cmd_opts)
      M.sync_use(0, {
        apply_conflict = cmd_opts.bang == true,
        force_prompt = true,
        notify_noop = true,
      })
    end, {
      bang = true,
      desc = 'Sync @use("...") model header with fn arch via oom-lsp (! applies conflict immediately, keeps @use)',
    })

    vim.api.nvim_create_user_command('OomExpandUse', function(cmd_opts)
      M.sync_use(0, {
        apply_conflict = cmd_opts.bang == true,
        force_prompt = true,
        notify_noop = true,
      })
    end, {
      bang = true,
      desc = 'Alias for :OomSyncUse (syncs @use("...") with fn arch while keeping @use)',
    })

    vim.api.nvim_create_user_command('OomToggleArchHighlight', function()
      M.toggle_arch_highlights()
    end, {
      desc = 'Toggle per-symbol dark/bright relational highlighting for arch parameters and weights',
    })
  end
end

return M
