local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local inline_input = require('aws-explorer.ui.inline_input')
local profiles_ui = require('aws-explorer.ui.profiles')
local identity = require('aws-explorer.identity')
local sso = require('aws-explorer.sso')
local aws_config = require('aws-explorer.aws_config')
local services = require('aws-explorer.services')
local table_picker = require('aws-explorer.ui.table_picker')

local M = {}

local COMMON_REGIONS = {
  'us-east-1',
  'us-east-2',
  'us-west-1',
  'us-west-2',
  'eu-west-1',
  'eu-west-2',
  'eu-central-1',
  'ap-southeast-1',
  'ap-northeast-1',
  'Custom...',
}

local main_picker = nil
local active_picker = nil
local pick_session = nil
local profile_mode = false
local active_service = nil
local bound_mode_keys = {}
local sort_states = {}
local zoom_mode = nil
local preview_pref = nil
local expanded = {}
local cache = {}
local loading = {}
local errors = {}
local search_index = nil
local search_scope = nil
local search_truncated = false
local search_loading = false
local search_mode = false
local search_has_query = false
local refresh_picker_view

local function setup_highlights()
  local defs = {
    AwsExplorerWinbar = { link = 'Title', default = true },
    AwsExplorerEnvProd = { link = 'DiagnosticError', default = true },
    AwsExplorerEnvStaging = { link = 'DiagnosticWarn', default = true },
    AwsExplorerEnvDev = { link = 'DiagnosticOk', default = true },
    AwsExplorerLocalBadge = { link = 'DiagnosticOk', default = true },
    AwsExplorerReadOnlyBadge = { link = 'DiagnosticWarn', default = true },
    AwsExplorerPickWinbar = { link = 'DiagnosticWarn', default = true },
    AwsExplorerChevron = { link = 'Comment', default = true },
    AwsExplorerService = { link = 'Function', default = true },
    AwsExplorerBucket = { link = 'Directory', default = true },
    AwsExplorerFolder = { link = 'Directory', default = true },
    AwsExplorerFile = { link = 'Normal', default = true },
    AwsExplorerMeta = { link = 'Comment', default = true },
    AwsExplorerLoading = { link = 'DiagnosticInfo', default = true },
    AwsExplorerError = { link = 'DiagnosticError', default = true },
    AwsExplorerMore = { link = 'Special', default = true },
    AwsExplorerIconJson = { link = 'Number', default = true },
    AwsExplorerIconConfig = { link = 'Type', default = true },
    AwsExplorerIconDoc = { link = 'String', default = true },
    AwsExplorerIconLog = { link = 'Comment', default = true },
    AwsExplorerIconData = { link = 'Constant', default = true },
    AwsExplorerIconCode = { link = 'Function', default = true },
    AwsExplorerIconArchive = { link = 'Special', default = true },
    AwsExplorerIconMedia = { link = 'Identifier', default = true },
    AwsExplorerIconFile = { link = 'Normal', default = true },
  }
  for name, opts in pairs(defs) do
    vim.api.nvim_set_hl(0, name, opts)
  end
end

local function require_snacks()
  local ok, Snacks = pcall(require, 'snacks')
  if not ok or not Snacks or not Snacks.picker then
    vim.notify('aws-explorer.nvim requires folke/snacks.nvim', vim.log.levels.ERROR, { title = 'AWS Explorer' })
    return nil
  end
  return Snacks
end

local target_panel_width

local function sidebar_layout()
  local drawer_cfg = config.get().ui.drawer or {}
  return {
    hidden = { 'input', 'preview' },
    layout = {
      backdrop = false,
      width = target_panel_width(),
      min_width = 28,
      height = 0,
      position = drawer_cfg.position == 'left' and 'left' or 'right',
      border = 'none',
      box = 'vertical',
      { win = 'list', border = 'none' },
      { win = 'input', height = 1, border = 'top', title = ' Search ', title_pos = 'left' },
      { win = 'preview', height = 0.45, border = 'top', title = '{preview}', title_pos = 'left' },
    },
  }
end

local function picker_alive(p)
  return p ~= nil and not p.closed
end

local function active_columns_service()
  if profile_mode or not active_service then
    return nil
  end
  local svc = services.get(active_service)
  if svc and type(svc.columns) == 'table' and #svc.columns > 0 then
    return svc
  end
  return nil
end

local function get_sort_state(svc)
  if not (svc and svc.columns and #svc.columns > 0) then
    return nil
  end
  if not sort_states[svc.id] then
    local def = svc.default_sort
    sort_states[svc.id] = {
      id = (def and def.id) or svc.columns[1].id,
      desc = (def and def.desc) == true,
    }
  end
  return sort_states[svc.id]
end

target_panel_width = function()
  local drawer_cfg = config.get().ui.drawer or {}
  local narrow = drawer_cfg.width or 38
  if zoom_mode == 'narrow' then
    return narrow
  end
  local cols = vim.o.columns
  if zoom_mode == 'full' then
    return math.max(narrow, math.min(cols - 12, math.floor(cols * 0.84)))
  end
  local ww = drawer_cfg.wide_width or 0.55
  local computed = ww < 1 and math.floor(cols * ww) or ww
  return math.max(math.min(84, cols - 16), math.min(cols - 12, computed))
end

M.target_width = target_panel_width

local function current_panel_width(picker)
  local p = picker or active_picker or main_picker
  if p and p.list and p.list.win and type(p.list.win.win) == 'number' and vim.api.nvim_win_is_valid(p.list.win.win) then
    return vim.api.nvim_win_get_width(p.list.win.win)
  end
  return target_panel_width()
end

local function apply_panel_width(picker)
  local p = picker or main_picker
  if not picker_alive(p) then
    return
  end
  local w = target_panel_width()
  if p.layout and p.layout.root and p.layout.root.opts then
    p.layout.root.opts.width = w
  end
  if p.layout and p.layout.opts and p.layout.opts.layout then
    p.layout.opts.layout.width = w
  end
  if p.opts and p.opts.layout and p.opts.layout.layout then
    p.opts.layout.layout.width = w
  end
  local root_win = p.layout and p.layout.root and p.layout.root.win
  if type(root_win) == 'number' and vim.api.nvim_win_is_valid(root_win) then
    local was_fix = vim.wo[root_win].winfixwidth
    vim.wo[root_win].winfixwidth = false
    pcall(vim.api.nvim_win_set_width, root_win, w)
    vim.wo[root_win].winfixwidth = was_fix
  end
  if p.layout and p.layout.update then
    pcall(function()
      p.layout:update()
    end)
  end
end

--- Classify the active AWS target into a Prod / Staging / Dev winbar highlight.
---@param ctx table
---@return string hl
---@return string|nil tag
function M.env_badge_hl(ctx)
  ctx = ctx or {}
  if ctx.is_local or (ctx.endpoint_url and ctx.endpoint_url ~= '') then
    return 'AwsExplorerEnvDev', 'LOCAL'
  end
  local name = tostring(ctx.sso_account_name or ctx.display_name or ctx.profile or ''):lower()
  if name:find('nonprod', 1, true) or name:find('non%-prod') or name:find('preprod', 1, true) or name:find('pre%-prod') then
    return 'AwsExplorerEnvStaging', 'STG'
  end
  if name:find('prod', 1, true) or name:find('production', 1, true) then
    return 'AwsExplorerEnvProd', 'PROD'
  end
  if name:find('stag', 1, true) or name:find('uat', 1, true) or name:find('qa', 1, true) then
    return 'AwsExplorerEnvStaging', 'STG'
  end
  if name:find('dev', 1, true) or name:find('sandbox', 1, true) or name:find('test', 1, true) then
    return 'AwsExplorerEnvDev', 'DEV'
  end
  return 'AwsExplorerWinbar', nil
end

local function build_winbar(override_title, picker)
  local cur_w = current_panel_width(picker)
  local tgt_w = target_panel_width()
  local width = (zoom_mode == 'narrow') and cur_w or math.max(cur_w, tgt_w)
  if type(override_title) == 'string' and override_title ~= '' then
    local max_len = math.max(14, width - 12)
    local label = override_title
    if #label > max_len then
      local verb, rest = label:match('^(%S+%s+)(.+)$')
      if verb and rest and #verb < max_len - 2 then
        local keep = max_len - #verb - 1
        label = verb .. '…' .. rest:sub(-keep)
      else
        label = '…' .. label:sub(-(max_len - 1))
      end
    end
    local safe = label:gsub('%%', '%%%%')
    return ('%%#AwsExplorerPickWinbar# %s %%<%%= l / CR · Esc %%*'):format(safe)
  end
  local ctx = state.context()
  if search_mode then
    local label = (search_scope and search_scope.label or (ctx.profile or 'default')):gsub('%%', '%%%%')
    local count
    if search_loading then
      count = 'indexing... '
    elseif search_index then
      count = tostring(#search_index) .. (search_truncated and '+ ' or ' ')
    else
      count = ''
    end
    return ('%%#AwsExplorerWinbar# 󰍉 %s %%=%%#AwsExplorerMeta#%s%%*'):format(label, count)
  end
  local col_svc = active_columns_service()
  if col_svc and width >= 64 then
    local widths = table_picker.compute_widths(col_svc.columns, width - 2)
    local ss = get_sort_state(col_svc)
    local hdr_cols = vim.deepcopy(col_svc.columns)
    local raw_name = ctx.display_name or ctx.profile or 'default'
    local region = ctx.region or 'unset'
    local badge = ''
    if ctx.endpoint_url and ctx.endpoint_url ~= '' then
      badge = ' ' .. icons.glyphs.local_badge
    elseif ctx.read_only then
      badge = ' 󰌾'
    end
    local env_hl = M.env_badge_hl(ctx)
    hdr_cols[1].label = ('%s %s (%s · %s%s)'):format(
      col_svc.root_node().icon or icons.glyphs.aws,
      col_svc.name,
      raw_name,
      region,
      badge
    )
    local hdr = table_picker.format_header(hdr_cols, widths, ss)
    if env_hl ~= 'AwsExplorerWinbar' then
      return hdr:gsub('%%#AwsExplorerWinbar#', '%%#' .. env_hl .. '#', 1)
    end
    return hdr
  end
  local badge = ''
  if ctx.endpoint_url and ctx.endpoint_url ~= '' then
    badge = ' %#AwsExplorerLocalBadge#' .. icons.glyphs.local_badge .. '%*'
  elseif ctx.read_only then
    badge = ' %#AwsExplorerReadOnlyBadge#󰌾%*'
  end
  local env_hl = M.env_badge_hl(ctx)
  local raw_name = ctx.display_name or ctx.profile or 'default'
  local region = ctx.region or 'unset'
  local svc = active_service and services.get(active_service) or nil
  local left_icon = svc and (svc.root_node().icon or icons.glyphs.aws) or icons.glyphs.aws
  local left_text = svc and (svc.name .. ' · ' .. raw_name) or raw_name
  local max_left = math.max(10, width - #region - 7)
  if #left_text > max_left then
    left_text = '…' .. left_text:sub(-(max_left - 1))
  end
  local prof = left_text:gsub('%%', '%%%%')
  local safe_region = region:gsub('%%', '%%%%')
  return ('%%#%s# %s %s %%<%%=%%#AwsExplorerMeta#%s%%*%s '):format(
    env_hl,
    left_icon,
    prof,
    safe_region,
    badge
  )
end

local function set_list_winbar(picker, override_title)
  if not (picker and picker.list and picker.list.win and vim.api.nvim_win_is_valid(picker.list.win.win)) then
    return
  end
  local wb = build_winbar(override_title, picker)
  vim.wo[picker.list.win.win].winbar = wb
  if picker.list.win.opts and picker.list.win.opts.wo then
    picker.list.win.opts.wo.winbar = wb
  end
end

local function warm_search_index(picker, scope)
  if search_index and search_scope and scope and search_scope.key == scope.key then
    return
  end
  if search_loading then
    return
  end
  services.load_defaults()
  local s3 = services.get('s3')
  if not (s3 and s3.fetch_search_index) then
    return
  end
  search_scope = scope
  search_index = nil
  search_truncated = false
  search_loading = true
  s3.fetch_search_index(scope, function(items, truncated)
    search_loading = false
    search_index = items or {}
    search_truncated = truncated == true
    if search_truncated then
      vim.notify(
        ('Search in %s capped at 1000 keys; narrow to a subfolder for full results'):format(scope.label),
        vim.log.levels.WARN,
        { title = 'AWS Explorer' }
      )
    end
    if picker_alive(picker) then
      set_list_winbar(picker, pick_session and pick_session.title or nil)
      if search_has_query then
        picker:find({ refresh = true })
      end
    end
  end)
end

local function attach_search_watcher(picker)
  local ibuf = picker and picker.input and picker.input.win and picker.input.win.buf
  if not (ibuf and vim.api.nvim_buf_is_valid(ibuf)) then
    return
  end
  local grp = vim.api.nvim_create_augroup('AwsExplorerSearchWatch_' .. ibuf, { clear = true })
  vim.api.nvim_create_autocmd({ 'TextChangedI', 'TextChanged' }, {
    group = grp,
    buffer = ibuf,
    callback = function()
      if not search_mode or not picker_alive(picker) then
        return
      end
      local line = vim.api.nvim_buf_get_lines(ibuf, 0, 1, false)[1] or ''
      local now_has = vim.trim(line) ~= ''
      if now_has ~= search_has_query then
        search_has_query = now_has
        picker:find({ refresh = true })
      end
    end,
  })
end

local function open_search(picker, override_title)
  if not picker_alive(picker) then
    return
  end
  local is_main = (picker == main_picker) and not profile_mode
  if is_main and active_service == 's3' then
    services.load_defaults()
    local s3 = services.get('s3')
    local cur = picker:current()
    local scope = (s3 and s3.search_scope) and s3.search_scope(cur and cur.node) or nil
    if scope and scope.broad then
      local bucket_count = cache['s3::root'] and #cache['s3::root'] or 0
      local msg = bucket_count > 0
          and ('Search across ALL %d S3 buckets? (May scan many objects)'):format(bucket_count)
        or 'Search across ALL S3 buckets? (May scan many objects)'
      if vim.fn.confirm(msg, '&Yes\n&No', 2) ~= 1 then
        return
      end
    end
    search_mode = true
    if scope then
      warm_search_index(picker, scope)
    end
  end
  apply_panel_width(picker)
  if picker.layout and picker.layout:is_hidden('input') then
    picker:toggle('input', { enable = true, focus = true })
  else
    picker:focus('input')
  end
  attach_search_watcher(picker)
  apply_panel_width(picker)
  if is_main and search_has_query and search_index then
    picker:find({ refresh = true })
  end
  vim.schedule(function()
    if picker_alive(picker) then
      apply_panel_width(picker)
      local title = override_title
        or (profile_mode and 'PROFILES')
        or (pick_session and pick_session.title or nil)
      set_list_winbar(picker, title)
      vim.cmd('startinsert!')
    end
  end)
end

local function close_search(picker, override_title)
  if not picker_alive(picker) then
    return
  end
  pcall(vim.cmd, 'stopinsert')
  local is_main = (picker == main_picker) and not profile_mode
  if is_main then
    search_mode = false
    search_has_query = false
  end
  if picker.input and picker.input.set then
    pcall(function()
      picker.input:set('', '')
    end)
  end
  apply_panel_width(picker)
  if picker.layout and not picker.layout:is_hidden('input') then
    picker:toggle('input', { enable = false })
  end
  apply_panel_width(picker)
  if is_main then
    picker:find({ refresh = true })
  end
  picker:focus('list')
  vim.schedule(function()
    if picker_alive(picker) then
      apply_panel_width(picker)
      local title = override_title
        or (profile_mode and 'PROFILES')
        or (pick_session and pick_session.title or nil)
      set_list_winbar(picker, title)
      if is_main then
        picker:find({ refresh = true })
      end
    end
  end)
end

local function focus_search_results(picker)
  if not picker_alive(picker) then
    return
  end
  pcall(vim.cmd, 'stopinsert')
  if not search_has_query then
    close_search(picker)
    return
  end
  picker:focus('list')
end

local function tag_panel_buffers(picker)
  for _, part in ipairs({ picker.list, picker.input, picker.preview }) do
    if part and part.win and part.win.buf and vim.api.nvim_buf_is_valid(part.win.buf) then
      vim.b[part.win.buf].panel_zone = 'right'
      vim.b[part.win.buf].panel_type = 'aws'
    end
  end
end

local function style_preview_win(picker)
  local pw = picker and picker.preview and picker.preview.win
  if not (pw and type(pw.win) == 'number' and vim.api.nvim_win_is_valid(pw.win)) then
    return
  end
  vim.wo[pw.win].wrap = true
  vim.wo[pw.win].linebreak = true
  vim.wo[pw.win].number = false
  vim.wo[pw.win].relativenumber = false
  vim.wo[pw.win].signcolumn = 'no'
  vim.wo[pw.win].cursorline = true
end

local sync_preview_nav
local preview_expanded = false

local function toggle_preview_height(picker)
  local p = picker or main_picker
  if not (picker_alive(p) and p.layout) then
    return
  end
  if p.layout:is_hidden('preview') then
    preview_pref = true
    p:toggle('preview', { enable = true })
    tag_panel_buffers(p)
  end
  preview_expanded = not preview_expanded
  local pw = p.layout.wins and p.layout.wins.preview
  if pw and pw.opts then
    pw.opts.height = preview_expanded and 0.78 or 0.45
  end
  pcall(function()
    p.layout:update()
  end)
  sync_preview_nav(p)
end

--- Focus the bottom preview pane (auto-showing it if hidden).
---@param picker? table
---@return boolean
function M.focus_preview(picker)
  local p = picker or main_picker
  if not (picker_alive(p) and p.layout) then
    return false
  end
  if p.layout:is_hidden('preview') then
    preview_pref = true
    apply_panel_width(p)
    p:toggle('preview', { enable = true })
    tag_panel_buffers(p)
    apply_panel_width(p)
    sync_preview_nav(p)
    pcall(function()
      p.preview:show(p, { force = true })
    end)
  end
  local pw = p.preview and p.preview.win
  if pw and type(pw.win) == 'number' and vim.api.nvim_win_is_valid(pw.win) then
    vim.api.nvim_set_current_win(pw.win)
    return true
  end
  return false
end

--- Render arbitrary content directly inside the bottom preview pane (with h/q to restore normal preview).
---@param picker? table
---@param title string
---@param lines string[]
---@param opts? { ft?: string, wrap?: boolean, focus?: boolean }
---@return boolean
function M.show_in_preview(picker, title, lines, opts)
  opts = opts or {}
  local p = picker or main_picker
  if not (picker_alive(p) and p.preview and p.preview.win) then
    return false
  end
  if p.layout and p.layout:is_hidden('preview') then
    preview_pref = true
    apply_panel_width(p)
    p:toggle('preview', { enable = true })
    tag_panel_buffers(p)
    apply_panel_width(p)
    sync_preview_nav(p)
  end
  pcall(function()
    p.preview:reset()
    p.preview:set_title(title)
    p.preview:set_lines(lines)
    if opts.ft and opts.ft ~= '' then
      p.preview:highlight({ ft = opts.ft })
    end
  end)
  local pw = p.preview.win
  if pw and type(pw.win) == 'number' and vim.api.nvim_win_is_valid(pw.win) then
    if opts.wrap ~= nil then
      pcall(function()
        vim.wo[pw.win].wrap = opts.wrap
      end)
    end
    if opts.focus ~= false then
      vim.api.nvim_set_current_win(pw.win)
    end
  end
  local pbuf = pw and pw.buf
  if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
    local function restore()
      pcall(function()
        p.preview:show(p, { force = true })
        if p.update_titles then
          p:update_titles()
        end
      end)
      local lw = p.list and p.list.win
      if lw and type(lw.win) == 'number' and vim.api.nvim_win_is_valid(lw.win) then
        vim.api.nvim_set_current_win(lw.win)
      end
      sync_preview_nav(p)
    end
    vim.keymap.set('n', 'h', restore, { buffer = pbuf, silent = true, nowait = true })
    vim.keymap.set('n', '<M-h>', restore, { buffer = pbuf, silent = true, nowait = true })
    vim.keymap.set('n', 'q', restore, { buffer = pbuf, silent = true, nowait = true })
  end
  return true
end

sync_preview_nav = function(picker)
  local p = picker or main_picker
  if not picker_alive(p) then
    return
  end
  local lbuf = p.list and p.list.win and p.list.win.buf
  local prev_visible = p.layout and not p.layout:is_hidden('preview')
  if lbuf and vim.api.nvim_buf_is_valid(lbuf) then
    if prev_visible then
      vim.keymap.set('n', '<C-j>', function()
        local pw = p.preview and p.preview.win
        if pw and type(pw.win) == 'number' and vim.api.nvim_win_is_valid(pw.win) then
          vim.api.nvim_set_current_win(pw.win)
        end
      end, { buffer = lbuf, silent = true, nowait = true, desc = 'Focus Preview Pane' })
    else
      pcall(vim.keymap.del, 'n', '<C-j>', { buffer = lbuf })
    end
  end
  local pbuf = p.preview and p.preview.win and p.preview.win.buf
  if prev_visible and pbuf and vim.api.nvim_buf_is_valid(pbuf) then
    vim.keymap.set('n', '<C-k>', function()
      local lw = p.list and p.list.win
      if lw and type(lw.win) == 'number' and vim.api.nvim_win_is_valid(lw.win) then
        vim.api.nvim_set_current_win(lw.win)
      end
    end, { buffer = pbuf, silent = true, nowait = true, desc = 'Return to Explorer List' })
    local function hide_preview()
      preview_pref = false
      if p.layout and not p.layout:is_hidden('preview') then
        apply_panel_width(p)
        p:toggle('preview', { enable = false })
        apply_panel_width(p)
        sync_preview_nav(p)
      end
      local lw = p.list and p.list.win
      if lw and type(lw.win) == 'number' and vim.api.nvim_win_is_valid(lw.win) then
        vim.api.nvim_set_current_win(lw.win)
      end
    end
    local function return_to_list()
      local lw = p.list and p.list.win
      if lw and type(lw.win) == 'number' and vim.api.nvim_win_is_valid(lw.win) then
        vim.api.nvim_set_current_win(lw.win)
      end
    end
    vim.keymap.set('n', 'p', hide_preview, { buffer = pbuf, silent = true, nowait = true, desc = 'Hide Preview' })
    vim.keymap.set('n', 'q', return_to_list, { buffer = pbuf, silent = true, nowait = true, desc = 'Return to Explorer List' })
    vim.keymap.set('n', 'h', return_to_list, { buffer = pbuf, silent = true, nowait = true, desc = 'Return to Explorer List' })
    vim.keymap.set('n', '<M-h>', return_to_list, { buffer = pbuf, silent = true, nowait = true, desc = 'Return to Explorer List' })
    vim.keymap.set('n', 'Z', function()
      toggle_preview_height(p)
    end, { buffer = pbuf, silent = true, nowait = true, desc = 'Toggle Preview Height (45% / 78%)' })
    style_preview_win(p)
  end
end

local function sync_preview_visibility(picker)
  local p = picker or main_picker
  if not (picker_alive(p) and p.layout) then
    return
  end
  local svc = (not profile_mode and active_service) and services.get(active_service) or nil
  local want = svc ~= nil
    and svc.preview_in_pane ~= nil
    and (preview_pref == true or (preview_pref == nil and svc.default_preview == true))
  local is_hidden = p.layout:is_hidden('preview')
  if want and is_hidden then
    apply_panel_width(p)
    p:toggle('preview', { enable = true })
    tag_panel_buffers(p)
    apply_panel_width(p)
  elseif not want and not is_hidden then
    apply_panel_width(p)
    p:toggle('preview', { enable = false })
    apply_panel_width(p)
  end
  sync_preview_nav(p)
  if want then
    vim.schedule(function()
      if picker_alive(p) and p.layout and not p.layout:is_hidden('preview') then
        tag_panel_buffers(p)
        apply_panel_width(p)
        sync_preview_nav(p)
        set_list_winbar(p, pick_session and pick_session.title or nil)
        pcall(function()
          p:show_preview()
        end)
      end
    end)
  end
end

local function build_title()
  local ctx = state.context()
  local badge = ''
  if ctx.endpoint_url and ctx.endpoint_url ~= '' then
    badge = ' ' .. icons.glyphs.local_badge .. ' LOCAL'
  elseif ctx.read_only then
    badge = ' [RO]'
  end
  local svc = active_service and services.get(active_service) or nil
  local prefix = svc and (svc.name .. ' ') or 'AWS '
  return ('%s %s[%s · %s]%s'):format(
    svc and (svc.root_node().icon or icons.glyphs.aws) or icons.glyphs.aws,
    prefix,
    ctx.profile or 'default',
    ctx.region or 'unset',
    badge
  )
end

function M.active_service()
  return active_service
end

function M.is_open()
  return picker_alive(main_picker)
end

function M.is_picking()
  return pick_session ~= nil
end

local function apply_picker_chrome(picker)
  if not picker_alive(picker) then
    return
  end
  apply_panel_width(picker)
  local override = profile_mode and 'PROFILES' or (pick_session and pick_session.title or nil)
  local title = override or build_title()
  pcall(function()
    picker.title = title
    picker:update_titles()
  end)
  set_list_winbar(picker, override)
end

local function exit_pick_mode(picker)
  if not pick_session then
    return
  end
  pick_session = nil
  local p = picker or main_picker
  apply_picker_chrome(p)
  refresh_picker_view(p)
end

function M.list_win(picker)
  local p = picker or active_picker or main_picker
  if p and p.list and p.list.win and type(p.list.win.win) == 'number' and vim.api.nvim_win_is_valid(p.list.win.win) then
    return p.list.win.win
  end
  return vim.api.nvim_get_current_win()
end

--- Find a suitable non-sidebar editing window for opening previews or s3:// buffers.
---@return integer
function M.editing_window()
  local skip = {}
  for _, p in ipairs({ main_picker, active_picker }) do
    if p then
      if p.list and p.list.win and p.list.win.win then
        skip[p.list.win.win] = true
      end
      if p.input and p.input.win and p.input.win.win then
        skip[p.input.win.win] = true
      end
      if p.preview and p.preview.win and p.preview.win.win then
        skip[p.preview.win.win] = true
      end
    end
  end

  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not skip[w] and vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      local b = vim.api.nvim_win_get_buf(w)
      if cfg.relative == '' and vim.bo[b].buftype == '' then
        return w
      end
    end
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not skip[w] and vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if cfg.relative == '' then
        return w
      end
    end
  end
  vim.cmd('topleft vsplit')
  return vim.api.nvim_get_current_win()
end

---@param node_id string
---@return table[]|nil
function M.get_cached(node_id)
  return cache[node_id]
end

---@param node_id string
---@param children table[]|nil
function M.set_cached(node_id, children)
  cache[node_id] = children
  errors[node_id] = nil
end

---@param node_id string
function M.invalidate(node_id)
  cache[node_id] = nil
  errors[node_id] = nil
end

---@param node_id string
---@return boolean
function M.is_expanded(node_id)
  return expanded[node_id] == true
end

function M.clear_all_cache()
  cache = {}
  loading = {}
  errors = {}
  search_index = nil
  search_scope = nil
  search_truncated = false
  search_loading = false
  search_mode = false
  search_has_query = false
end

refresh_picker_view = function(picker, focus_node_id)
  local p = picker or active_picker or main_picker
  if not picker_alive(p) then
    return
  end
  local target_id = focus_node_id
  if not target_id then
    local cur = p:current()
    target_id = cur and cur.node and cur.node.id or nil
  end
  local saved_top = p.list and p.list.top or nil
  if p.list and p.list.set_target then
    p.list:set_target()
  end
  p:find({
    refresh = true,
    on_done = function()
      vim.schedule(function()
        if not target_id or not picker_alive(p) then
          return
        end
        for item, idx in p:iter() do
          if item.node and item.node.id == target_id then
            p.list:view(idx, saved_top, true)
            break
          end
        end
      end)
    end,
  })
end

function M.render(picker, focus_node_id)
  refresh_picker_view(picker, focus_node_id)
end

local function fetch_node(node, picker, on_done)
  local svc = services.get(node.service)
  if not svc or not svc.fetch_children then
    if on_done then
      on_done()
    end
    return
  end
  if loading[node.id] then
    return
  end
  loading[node.id] = true
  errors[node.id] = nil
  refresh_picker_view(picker, node.id)

  svc.fetch_children(node, function(err, children)
    loading[node.id] = nil
    if err then
      errors[node.id] = err.message or tostring(err)
    else
      cache[node.id] = children or {}
      errors[node.id] = nil
    end
    refresh_picker_view(picker, node.id)
    if on_done then
      on_done()
    end
  end)
end

local function find_node_by_id(node_id)
  services.load_defaults()
  for _, svc in ipairs(services.all()) do
    local root = svc.root_node()
    if root.id == node_id then
      return root
    end
  end
  for _, children in pairs(cache) do
    for _, child in ipairs(children) do
      if child.id == node_id then
        return child
      end
    end
  end
  return nil
end

---@param node_id string
function M.refresh_node_id(node_id)
  cache[node_id] = nil
  errors[node_id] = nil
  search_index = nil
  if not expanded[node_id] then
    refresh_picker_view()
    return
  end
  local node = find_node_by_id(node_id)
  if node then
    fetch_node(node, active_picker or main_picker)
  else
    refresh_picker_view()
  end
end

--- Build flat Snacks.picker items representing the currently expanded AWS tree.
---@return table[]
function M.build_items()
  services.load_defaults()
  local items = {}

  local function append(node, depth, parent_id)
    local search_text = table.concat({
      node.bucket or '',
      node.key or node.prefix or '',
      node.label or node.name or '',
    }, ' ')

    table.insert(items, {
      text = vim.trim(search_text),
      node = node,
      depth = depth,
      parent_id = parent_id,
    })

    if not (node.expandable and expanded[node.id]) then
      return
    end

    if loading[node.id] then
      table.insert(items, {
        text = 'loading',
        node = {
          id = node.id .. '::loading',
          kind = 'loading',
          label = 'loading...',
          icon = icons.glyphs.loading,
          icon_hl = 'AwsExplorerLoading',
          hl = 'AwsExplorerLoading',
        },
        depth = depth + 1,
        parent_id = node.id,
      })
      return
    end

    if errors[node.id] then
      table.insert(items, {
        text = 'error ' .. errors[node.id],
        node = {
          id = node.id .. '::error',
          kind = 'error',
          label = errors[node.id]:gsub('\n', ' '),
          icon = icons.glyphs.error,
          icon_hl = 'AwsExplorerError',
          hl = 'AwsExplorerError',
        },
        depth = depth + 1,
        parent_id = node.id,
      })
      return
    end

    local children = cache[node.id]
    if not children then
      return
    end

    if #children == 0 then
      table.insert(items, {
        text = '(empty)',
        node = {
          id = node.id .. '::empty',
          kind = 'empty',
          label = '(empty)',
          icon = icons.glyphs.empty,
          icon_hl = 'AwsExplorerMeta',
          hl = 'AwsExplorerMeta',
        },
        depth = depth + 1,
        parent_id = node.id,
      })
      return
    end

    local sorted_children = children
    local col_svc = active_columns_service()
    if col_svc and node.service == col_svc.id then
      sorted_children = table_picker.sort_rows(children, col_svc.columns, get_sort_state(col_svc), col_svc.pin_top)
    end

    for _, child in ipairs(sorted_children) do
      append(child, depth + 1, node.id)
    end
  end

  if not active_service then
    local SERVICE_DESCS = {
      s3 = 'Buckets, objects, live edit & batch transfers',
      sqs = 'Queues, messages, history, templates & DLQ',
      secretsmanager = 'Hierarchical secrets, masked reveal & versions',
      ec2 = 'Instances, live Braille metrics & SSM shells',
      cloudwatch = 'Structured log tables, live tail & alarms',
    }
    for _, svc in ipairs(services.all()) do
      local root = svc.root_node()
      local desc = SERVICE_DESCS[svc.id] or root.meta or icons.glyphs.collapsed
      local entry = vim.tbl_extend('force', {}, root, {
        kind = 'service_entry',
        expandable = false,
        meta = desc,
      })
      table.insert(items, {
        text = (svc.name or svc.id) .. ' ' .. (svc.id or '') .. ' ' .. desc,
        node = entry,
        depth = 0,
        parent_id = nil,
      })
    end
    return items
  end

  local svc = services.get(active_service)
  if not svc then
    return items
  end
  local root = svc.root_node()

  if loading[root.id] then
    table.insert(items, {
      text = 'loading',
      node = {
        id = root.id .. '::loading',
        service = active_service,
        kind = 'loading',
        label = 'loading...',
        icon = icons.glyphs.loading,
        icon_hl = 'AwsExplorerLoading',
        hl = 'AwsExplorerLoading',
      },
      depth = 0,
      parent_id = root.id,
    })
    return items
  end

  if errors[root.id] then
    table.insert(items, {
      text = 'error ' .. errors[root.id],
      node = {
        id = root.id .. '::error',
        service = active_service,
        kind = 'error',
        label = errors[root.id]:gsub('\n', ' '),
        icon = icons.glyphs.error,
        icon_hl = 'AwsExplorerError',
        hl = 'AwsExplorerError',
      },
      depth = 0,
      parent_id = root.id,
    })
    return items
  end

  local children = cache[root.id]
  if not children then
    table.insert(items, {
      text = 'loading',
      node = {
        id = root.id .. '::loading',
        service = active_service,
        kind = 'loading',
        label = 'loading...',
        icon = icons.glyphs.loading,
        icon_hl = 'AwsExplorerLoading',
        hl = 'AwsExplorerLoading',
      },
      depth = 0,
      parent_id = root.id,
    })
    return items
  end

  if #children == 0 then
    table.insert(items, {
      text = '(empty)',
      node = {
        id = root.id .. '::empty',
        service = active_service,
        kind = 'empty',
        label = '(empty)',
        icon = icons.glyphs.empty,
        icon_hl = 'AwsExplorerMeta',
        hl = 'AwsExplorerMeta',
      },
      depth = 0,
      parent_id = root.id,
    })
    return items
  end

  local top_children = children
  local col_svc = active_columns_service()
  if col_svc and col_svc.id == active_service then
    top_children = table_picker.sort_rows(children, col_svc.columns, get_sort_state(col_svc), col_svc.pin_top)
  end

  for _, child in ipairs(top_children) do
    append(child, 0, root.id)
  end

  return items
end

local function truncate_display(str, max_w)
  str = tostring(str or '')
  if max_w <= 0 then
    return ''
  end
  if vim.fn.strdisplaywidth(str) <= max_w then
    return str
  end
  if max_w == 1 then
    return '…'
  end
  local out, w = {}, 0
  for i = 0, vim.fn.strchars(str) - 1 do
    local ch = vim.fn.strcharpart(str, i, 1)
    local cw = vim.fn.strdisplaywidth(ch)
    if w + cw > max_w - 1 then
      break
    end
    table.insert(out, ch)
    w = w + cw
  end
  table.insert(out, '…')
  return table.concat(out)
end

local function pad_display(str, width, align)
  local clipped = truncate_display(str, width)
  local pad = math.max(0, width - vim.fn.strdisplaywidth(clipped))
  if align == 'right' then
    return string.rep(' ', pad) .. clipped
  end
  return clipped .. string.rep(' ', pad)
end

local function format_tree_item(item)
  local node = item.node
  local ret = {}
  local indent = string.rep('  ', item.depth or 0)
  local col_svc = active_columns_service()
  local cur_w = current_panel_width()
  local width = (zoom_mode == 'narrow') and cur_w or math.max(cur_w, target_panel_width())
  local use_cols = col_svc and node.service == col_svc.id and width >= 64
    and node.kind ~= 'loading' and node.kind ~= 'error' and node.kind ~= 'empty'

  if use_cols then
    local widths = table_picker.compute_widths(col_svc.columns, width - 2)
    local used_w = 0
    if indent ~= '' then
      table.insert(ret, { indent, 'SnacksPickerTree' })
      used_w = used_w + vim.fn.strdisplaywidth(indent)
    end
    if node.expandable then
      local is_open = expanded[node.id] or profiles_ui.is_expanded(node.id) or item.search_open
      local chev = (is_open and icons.glyphs.expanded or icons.glyphs.collapsed) .. ' '
      table.insert(ret, { chev, 'AwsExplorerChevron' })
      used_w = used_w + vim.fn.strdisplaywidth(chev)
    else
      table.insert(ret, { '  ', 'SnacksPickerTree' })
      used_w = used_w + 2
    end
    if node.icon and node.icon ~= '' then
      local icon = node.icon
      if node.kind == 'prefix' and (expanded[node.id] or item.search_open) then
        icon = icons.glyphs.folder_open
      end
      local ip = icon .. ' '
      table.insert(ret, { ip, node.icon_hl or 'AwsExplorerFile' })
      used_w = used_w + vim.fn.strdisplaywidth(ip)
    end
    local name_w = math.max(8, widths[1] - used_w)
    table.insert(ret, { pad_display(node.label or node.name or '', name_w, 'left'), node.hl or 'AwsExplorerFile' })

    for i = 2, #col_svc.columns do
      local col = col_svc.columns[i]
      local val, hl = '', col.hl or 'AwsExplorerMeta'
      if col.format then
        val, hl = col.format(node)
      else
        val = node[col.id]
      end
      table.insert(ret, { '  ', 'Normal' })
      table.insert(ret, { pad_display(val or '', widths[i], col.align), hl or col.hl or 'AwsExplorerMeta' })
    end
    return ret
  end

  if indent ~= '' then
    table.insert(ret, { indent, 'SnacksPickerTree' })
  end

  if node.expandable then
    local is_open = expanded[node.id] or profiles_ui.is_expanded(node.id) or item.search_open
    local chev = (is_open and icons.glyphs.expanded or icons.glyphs.collapsed) .. ' '
    table.insert(ret, { chev, 'AwsExplorerChevron' })
  else
    table.insert(ret, { '  ', 'SnacksPickerTree' })
  end

  if node.icon and node.icon ~= '' then
    local icon = node.icon
    if node.kind == 'prefix' and (expanded[node.id] or item.search_open) then
      icon = icons.glyphs.folder_open
    end
    table.insert(ret, { icon .. ' ', node.icon_hl or 'AwsExplorerFile' })
  end

  table.insert(ret, { node.label or node.name or '', node.hl or 'AwsExplorerFile' })

  if node.meta and node.meta ~= '' then
    table.insert(ret, {
      col = 0,
      virt_text = { { node.meta .. ' ', node.meta_hl or 'AwsExplorerMeta' } },
      virt_text_pos = 'right_align',
    })
  end

  return ret
end

local function jump_to_parent(picker)
  local item = picker:current()
  if not item or not item.parent_id then
    return
  end
  for it, idx in picker:iter() do
    if it.node and it.node.id == item.parent_id then
      picker.list:view(idx)
      return
    end
  end
end

local function collapse_or_parent(picker)
  local item = picker:current()
  local node = item and item.node
  if not node then
    return
  end
  if profile_mode then
    if node.expandable and profiles_ui.collapse(node.id) then
      refresh_picker_view(picker, node.id)
    else
      jump_to_parent(picker)
    end
    return
  end
  if active_service then
    local svc = services.get(active_service)
    if svc and svc.on_collapse and svc.on_collapse(node, M, picker) then
      return
    end
  end
  if node.expandable and expanded[node.id] then
    expanded[node.id] = nil
    refresh_picker_view(picker, node.id)
  elseif item.depth and item.depth > 0 then
    jump_to_parent(picker)
  elseif active_service and not pick_session then
    M.leave_service(picker)
  elseif not active_service and not pick_session then
    M.actions.switch_profile(picker)
  else
    jump_to_parent(picker)
  end
end

local function dispatch_service(method)
  return function(picker)
    local item = picker:current()
    local node = item and item.node
    local svc_id = (node and node.service) or active_service
    local svc = svc_id and services.get(svc_id) or nil
    if not svc or not svc[method] then
      return
    end
    if not node or node.kind == 'empty' or node.kind == 'error' or node.kind == 'loading' then
      if method == 'create' then
        node = svc.root_node()
      else
        return
      end
    end
    svc[method](node, M, picker)
  end
end

local function clear_mode_keymaps(picker)
  local p = picker or main_picker
  local buf = p and p.list and p.list.win and p.list.win.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    bound_mode_keys = {}
    return
  end
  for _, key in ipairs(bound_mode_keys) do
    pcall(vim.keymap.del, 'n', key, { buffer = buf })
  end
  bound_mode_keys = {}
end

local function sync_mode_keymaps(picker)
  local p = picker or main_picker
  clear_mode_keymaps(p)
  local buf = p and p.list and p.list.win and p.list.win.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end

  local function bind(key, desc, fn)
    vim.keymap.set('n', key, fn, { buffer = buf, silent = true, nowait = true, desc = desc })
    table.insert(bound_mode_keys, key)
  end

  if profile_mode then
    bind('M', 'Toggle read-only lock', function()
      local item = p:current()
      local node = item and item.node
      if node and (node.kind == 'profile' or node.kind == 'sso_role') and node.target_key then
        local ro = state.toggle_read_only(node.target_key)
        vim.notify(
          ('%s is now %s'):format(node.name, ro and 'read-only (󰌾)' or 'writable'),
          vim.log.levels.INFO,
          { title = 'AWS Explorer' }
        )
        refresh_picker_view(p, node.id)
      end
    end)
    bind('s', 'Toggle account sort', function()
      local mode = state.toggle_account_sort()
      vim.notify(
        'Account sort: ' .. (mode == 'recent' and 'Recently Used' or 'Alphabetical (A-Z)'),
        vim.log.levels.INFO,
        { title = 'AWS Explorer' }
      )
      refresh_picker_view(p)
    end)
    bind('n', 'Rename SSO portal', function()
      local item = p:current()
      profiles_ui.rename_portal(item and item.node, M.list_win(p), function(fid)
        refresh_picker_view(p, fid)
      end)
    end)
    return
  end

  if active_service then
    local svc = services.get(active_service)
    for _, km in ipairs((svc and svc.keymaps) or {}) do
      bind(km.key, km.desc or km.fn, function()
        dispatch_service(km.fn)(p)
      end)
    end
    if svc and type(svc.columns) == 'table' and #svc.columns > 0 then
      local function set_col_sort(col_id)
        local ss = get_sort_state(svc)
        if ss.id == col_id then
          ss.desc = not ss.desc
        else
          local col_def
          for _, c in ipairs(svc.columns) do
            if c.id == col_id then
              col_def = c
              break
            end
          end
          ss.id = col_id
          ss.desc = col_def and col_def.default_desc == true or false
        end
        apply_picker_chrome(p)
        refresh_picker_view(p)
      end

      for i, col in ipairs(svc.columns) do
        if i <= 9 then
          bind(tostring(i), 'Sort by ' .. (col.label or col.id), function()
            set_col_sort(col.id)
          end)
        end
      end
      bind('S', 'Sort by column', function()
        local ss = get_sort_state(svc)
        local choices = {}
        for i, col in ipairs(svc.columns) do
          local arrow = ''
          if ss.id == col.id then
            arrow = ss.desc and ' (currently ↓, flip to ↑)' or ' (currently ↑, flip to ↓)'
          end
          table.insert(choices, {
            id = col.id,
            label = ('[%d] %s%s'):format(i, col.label or col.id, arrow),
          })
        end
        vim.ui.select(choices, {
          prompt = 'Sort by column',
          format_item = function(it)
            return it.label
          end,
        }, function(choice)
          if choice then
            set_col_sort(choice.id)
          end
        end)
      end)
    end
  end
end

---@param service_id string
---@param picker? table
function M.enter_service(service_id, picker)
  services.load_defaults()
  local svc = services.get(service_id)
  if not svc then
    vim.notify('Unknown AWS service: ' .. tostring(service_id), vim.log.levels.WARN, { title = 'AWS Explorer' })
    return
  end
  local p = picker or main_picker
  active_service = service_id
  profile_mode = false
  pick_session = nil
  search_mode = false
  search_index = nil
  preview_pref = nil
  local root = svc.root_node()
  expanded[root.id] = true
  if picker_alive(p) then
    sync_mode_keymaps(p)
    sync_preview_visibility(p)
    apply_picker_chrome(p)
    if cache[root.id] then
      refresh_picker_view(p)
    else
      fetch_node(root, p)
    end
  end
end

---@param picker? table
function M.sync_preview_nav(picker)
  sync_preview_nav(picker)
end

function M.leave_service(picker)
  local prev = active_service
  if prev then
    local svc = services.get(prev)
    if svc and svc.clear_preview_cache then
      svc.clear_preview_cache()
    end
  end
  active_service = nil
  search_mode = false
  search_index = nil
  pick_session = nil
  local p = picker or main_picker
  if picker_alive(p) then
    sync_mode_keymaps(p)
    sync_preview_visibility(p)
    apply_picker_chrome(p)
    refresh_picker_view(p, prev and (prev .. '::root') or nil)
  end
end

M.actions = {}

function M.actions.refresh_all(picker)
  M.clear_all_cache()
  for _, svc in ipairs(services.all()) do
    if svc.clear_preview_cache then
      svc.clear_preview_cache()
    end
  end
  local p = picker or active_picker or main_picker
  if picker_alive(p) then
    apply_picker_chrome(p)
  end
  refresh_picker_view(p)
  if active_service then
    local svc = services.get(active_service)
    if svc then
      local root = svc.root_node()
      expanded[root.id] = true
      fetch_node(root, p)
    end
  end
end

function M.actions.switch_profile(picker)
  local p = picker or main_picker
  if not picker_alive(p) then
    p = M.open()
  end
  if not picker_alive(p) then
    return
  end
  profile_mode = not profile_mode
  pick_session = nil
  search_mode = false
  sync_mode_keymaps(p)
  sync_preview_visibility(p)
  apply_picker_chrome(p)
  if profile_mode then
    profiles_ui.on_open(function(fid)
      refresh_picker_view(p, fid)
    end)
  end
  refresh_picker_view(p)
end

function M.actions.whoami()
  local ctx = state.context()
  identity.get(function(err, info)
    if err then
      vim.notify(err.message or tostring(err), vim.log.levels.ERROR, { title = 'AWS Explorer' })
      return
    end
    local lines = {
      'Target:      ' .. tostring(ctx.display_name or ctx.profile or 'default'),
      'Region:      ' .. tostring(ctx.region or 'unset'),
      'Read-Only:   ' .. (ctx.read_only and 'yes (󰌾)' or 'no'),
    }
    if ctx.is_local then
      table.insert(lines, 'Mode:        Local (' .. tostring(ctx.endpoint_url) .. ')')
    else
      if ctx.sso_account_name then
        table.insert(lines, 'Account:     ' .. ctx.sso_account_name)
      end
      table.insert(lines, 'Account ID:  ' .. tostring((info and info.account_id) or ctx.sso_account_id or 'unknown'))
      table.insert(lines, 'Role:        ' .. tostring((info and info.role) or ctx.sso_role_name or 'unknown'))
      if info and info.arn then
        table.insert(lines, 'ARN:         ' .. info.arn)
      end
      if ctx.sso_session then
        local disk = aws_config.load()
        local sess = disk.sso_sessions[ctx.sso_session]
        local tok = sess and sso.find_cached_token(sess.sso_start_url) or nil
        table.insert(lines, 'SSO Portal:  ' .. ctx.sso_session)
        table.insert(lines, 'Portal Tok:  ' .. (tok and sso.format_remaining(tok.remaining_secs) or 'expired / not logged in'))
        if ctx.kind == 'sso_role' and ctx.sso_account_id and ctx.sso_role_name then
          local rc = sso.peek_role_credentials(ctx.sso_session, ctx.sso_account_id, ctx.sso_role_name)
          table.insert(lines, 'Role Creds:  ' .. (rc and sso.format_remaining(rc.remaining_secs) or 'will refresh on demand'))
        end
      end
    end
    popup.show('AWS Identity (Whoami)', lines)
  end, { force = true })
end

function M.actions.sso_login(picker)
  local p = picker or main_picker
  if profile_mode and picker_alive(p) then
    local item = p:current()
    profiles_ui.force_login(item and item.node, function(fid)
      refresh_picker_view(p, fid)
    end)
    return
  end
  local ctx = state.context()
  if ctx.is_local then
    vim.notify('Local profile does not require SSO login', vim.log.levels.INFO, { title = 'AWS Explorer' })
    return
  end
  sso.login({ profile = ctx.aws_profile, session = ctx.sso_session }, function(ok, err)
    if not ok then
      vim.notify(err or 'SSO login failed', vim.log.levels.ERROR, { title = 'AWS Explorer' })
      return
    end
    M.actions.refresh_all(p)
  end)
end

function M.actions.switch_region(picker)
  vim.ui.select(COMMON_REGIONS, { prompt = 'Select AWS Region' }, function(choice)
    if not choice then
      return
    end
    if choice == 'Custom...' then
      inline_input.open({
        prompt = 'AWS Region',
        default = state.context().region or 'us-east-1',
        win = M.list_win(picker),
        on_confirm = function(val)
          state.set_region(val)
          M.actions.refresh_all(picker)
        end,
      })
      return
    end
    state.set_region(choice)
    M.actions.refresh_all(picker)
  end)
end

---@param service_id? string
---@return table[]
function M.action_items(service_id)
  services.load_defaults()
  local sid = service_id or active_service
  local svc = sid and services.get(sid) or nil
  if not svc then
    return {}
  end
  local ro = state.context().read_only
  local out = {}
  local function add(key, desc, fn, mutating)
    if svc[fn] then
      local label = ('[%s] %s%s'):format(key, desc, (mutating and ro) and ' [read-only]' or '')
      table.insert(out, { key = key, desc = desc, fn = fn, mutating = mutating == true, label = label })
    end
  end

  add('p', 'Preview', 'preview', false)
  add('e', 'Edit in buffer', 'edit', true)
  add('K', 'Inspect metadata', 'inspect', false)
  add('a', 'Create', 'create', true)
  add('D', 'Delete', 'delete', true)
  add('y', 'Yank URI / URL / ID', 'yank_uri', false)
  add('Y', 'Yank ARN', 'yank_arn', false)

  for _, km in ipairs(svc.keymaps or {}) do
    add(km.key, km.desc or km.fn, km.fn, km.mutating)
  end
  return out
end

function M.actions.palette(picker)
  if profile_mode or not active_service then
    return
  end
  local items = M.action_items(active_service)
  if #items == 0 then
    return
  end
  local svc = services.get(active_service)
  vim.ui.select(items, {
    prompt = (svc and svc.name or active_service) .. ' Actions',
    format_item = function(it)
      return it.label
    end,
  }, function(choice)
    if choice then
      dispatch_service(choice.fn)(picker)
    end
  end)
end

---@return string[]
function M.help_lines()
  if profile_mode then
    return {
      ' l / <M-l> / <CR>       Expand portal / Activate profile or role',
      ' h / <M-h>              Collapse portal / Jump to parent',
      ' a                      Add SSO portal or local endpoint wizard',
      ' n                      Rename SSO portal display alias',
      ' K                      Inspect profile / portal details',
      ' M                      Toggle read-only lock (󰌾)',
      ' s                      Toggle Recently Used vs A-Z account sort',
      ' L                      Force aws sso login for portal',
      ' Esc / P / q            Return to AWS Explorer',
    }
  end

  if not active_service then
    return {
      ' l / <M-l> / <CR>       Enter selected AWS service',
      ' h / <M-h>              Accounts & Profiles menu',
      ' / / i                  Filter services',
      ' P / G                  Profiles & SSO Accounts / Switch region',
      ' W / L                  Whoami identity / Force SSO login',
      ' R                      Refresh all caches',
      ' ? / q                  Show help / Close explorer',
    }
  end

  local svc = services.get(active_service)
  local lines = {
    ' l / <M-l> / <CR> / o   Expand/collapse node or open primary view',
    ' h / <M-h>              Collapse / parent / back to Services Home',
    ' x                      Service Action Palette (fuzzy menu)',
    ' p / K                  Toggle bottom preview / Inspect metadata',
  }
  if svc and svc.edit then
    table.insert(lines, ' e                      Edit in buffer (:w to save)')
  end
  if svc and (svc.create or svc.delete) then
    table.insert(lines, ' a / D                  Create / Delete')
  end
  if svc and (svc.yank_uri or svc.yank_arn) then
    table.insert(lines, ' y / Y                  Yank URI/URL/ID / Yank ARN')
  end
  for _, km in ipairs((svc and svc.keymaps) or {}) do
    table.insert(lines, string.format(' %-22s %s', km.key, km.desc or km.fn))
  end
  if svc and type(svc.columns) == 'table' and #svc.columns > 0 then
    local labels = {}
    for i, c in ipairs(svc.columns) do
      table.insert(labels, ('%d:%s'):format(i, c.label or c.id))
    end
    table.insert(lines, ' 1-' .. tostring(#svc.columns) .. ' / S                Sort columns (' .. table.concat(labels, ', ') .. ')')
    table.insert(lines, ' z / Z                  Cycle panel width / Toggle preview height (45% / 78%)')
  end
  vim.list_extend(lines, {
    ' <C-x>                  Multi-select item (S3 batch u/d/D/m/c)',
    ' / / i                  Fuzzy search loaded tree',
    ' r / R                  Refresh current node / Refresh all',
    ' P / G / W / L          Profiles / Region / Whoami / SSO Login',
    ' ? / q                  Show help / Close explorer',
  })
  return lines
end

function M.actions.help()
  local title = 'AWS Explorer Keymaps'
  if profile_mode then
    title = 'Profiles & SSO Keymaps'
  elseif active_service then
    local svc = services.get(active_service)
    title = (svc and svc.name or active_service) .. ' Keymaps'
  else
    title = 'Services Home Keymaps'
  end
  popup.show(title, M.help_lines())
end

---@param service_id? string
function M.open(service_id)
  local Snacks = require_snacks()
  if not Snacks then
    return nil
  end
  setup_highlights()
  services.load_defaults()

  if picker_alive(main_picker) then
    if service_id then
      M.enter_service(service_id, main_picker)
    end
    main_picker:focus('list')
    return main_picker
  end

  if service_id and services.get(service_id) then
    active_service = service_id
  end

  local need_initial_fetch = false
  if active_service then
    local svc = services.get(active_service)
    if svc then
      local root = svc.root_node()
      if not cache[root.id] then
        expanded[root.id] = true
        need_initial_fetch = true
      end
    end
  end

  local function toggle_or_open(picker, from_cr)
    if profile_mode then
      local item = picker:current()
      profiles_ui.handle_select(item and item.node, {
        list_win = M.list_win(picker),
        refresh = function(fid)
          refresh_picker_view(picker, fid)
        end,
        activate_profile = function(profile_name)
          profile_mode = false
          state.set_profile(profile_name)
          identity.invalidate()
          sync_mode_keymaps(picker)
          M.actions.refresh_all(picker)
          vim.notify('Switched AWS target to ' .. profile_name, vim.log.levels.INFO, { title = 'AWS Explorer' })
        end,
        activate_sso_role = function(opts)
          profile_mode = false
          state.set_sso_role(opts)
          identity.invalidate()
          sync_mode_keymaps(picker)
          M.actions.refresh_all(picker)
          vim.notify(
            ('Connected to %s · %s'):format(opts.account_name or opts.account_id, opts.role_name),
            vim.log.levels.INFO,
            { title = 'AWS Explorer' }
          )
        end,
      })
      return
    end

    if pick_session then
      local item = picker:current()
      local node = item and item.node
      if not node or node.kind == 'loading' or node.kind == 'error' or node.kind == 'empty' then
        return
      end
      if node.kind == 'load_more' then
        local svc = services.get(node.service)
        if svc and svc.load_more then
          svc.load_more(node, M)
        end
        return
      end
      if node.kind == 'service' then
        if expanded[node.id] then
          expanded[node.id] = nil
          refresh_picker_view(picker, node.id)
        else
          expanded[node.id] = true
          if cache[node.id] then
            refresh_picker_view(picker, node.id)
          else
            fetch_node(node, picker)
          end
        end
        return
      end
      if node.expandable and not expanded[node.id] then
        expanded[node.id] = true
        if cache[node.id] then
          refresh_picker_view(picker, node.id)
        else
          fetch_node(node, picker)
        end
        return
      end
      pick_session.on_select(node, M.list_win(picker), function()
        exit_pick_mode(picker)
      end)
      return
    end

    local item = picker:current()
    local node = item and item.node
    if not node then
      return
    end
    if node.kind == 'service_entry' and node.service then
      M.enter_service(node.service, picker)
      return
    end
    if node.kind == 'load_more' then
      local svc = services.get(node.service)
      if svc and svc.load_more then
        svc.load_more(node, M)
      end
      return
    end
    if node.expandable then
      if expanded[node.id] then
        expanded[node.id] = nil
        refresh_picker_view(picker, node.id)
      else
        expanded[node.id] = true
        if cache[node.id] then
          refresh_picker_view(picker, node.id)
        else
          fetch_node(node, picker)
        end
      end
      return
    end
    local svc = services.get(node.service)
    if svc and svc.open then
      svc.open(node, M, picker)
    end
  end

  local function refresh_node(picker)
    if active_service then
      local svc = services.get(active_service)
      if svc and svc.clear_preview_cache then
        svc.clear_preview_cache()
      end
    end
    local item = picker:current()
    local node = item and item.node
    if not node then
      return M.actions.refresh_all(picker)
    end
    local target = node
    if not target.expandable and item.parent_id then
      target = find_node_by_id(item.parent_id) or target
    end
    if target and target.expandable then
      cache[target.id] = nil
      expanded[target.id] = true
      fetch_node(target, picker)
    end
  end

  main_picker = Snacks.picker.pick({
    source = 'aws_explorer',
    title = build_title(),
    finder = function()
      if profile_mode then
        return profiles_ui.build_items()
      end
      if search_mode and search_has_query and search_index then
        return search_index
      end
      return M.build_items()
    end,
    format = format_tree_item,
    preview = function(ctx)
      local p = ctx.picker
      if not p or (p.layout and p.layout:is_hidden('preview')) then
        return
      end
      local node = ctx.item and ctx.item.node
      local svc = node and node.service and services.get(node.service) or nil
      if svc and svc.preview_in_pane then
        svc.preview_in_pane(node, ctx, M)
        return
      end
      ctx.preview:reset()
      ctx.preview:set_title('Preview')
      ctx.preview:set_lines({ 'No preview available' })
    end,
    layout = sidebar_layout(),
    focus = 'list',
    auto_close = false,
    jump = { close = false },
    sort = { fields = { 'sort', 'idx' } },
    matcher = { sort_empty = false, fuzzy = true, keep_parents = true },
    on_show = function(picker)
      active_picker = picker
      tag_panel_buffers(picker)
      sync_mode_keymaps(picker)
      sync_preview_visibility(picker)
      apply_picker_chrome(picker)
      vim.schedule(function()
        sync_mode_keymaps(picker)
        sync_preview_visibility(picker)
        apply_picker_chrome(picker)
      end)
      if need_initial_fetch and active_service then
        local svc = services.get(active_service)
        if svc then
          need_initial_fetch = false
          fetch_node(svc.root_node(), picker)
        end
      end
    end,
    on_close = function(picker)
      for _, svc in ipairs(services.all()) do
        if svc.clear_preview_cache then
          pcall(svc.clear_preview_cache)
        end
      end
      if main_picker == picker then
        main_picker = nil
        pick_session = nil
        profile_mode = false
        preview_pref = nil
        bound_mode_keys = {}
      end
      if active_picker == picker then
        active_picker = nil
      end
    end,
    actions = {
      aws_search = function(picker)
        open_search(picker)
      end,
      aws_focus_search_list = function(picker)
        focus_search_results(picker)
      end,
      aws_close_search = function(picker)
        close_search(picker)
      end,
      aws_toggle = function(picker)
        toggle_or_open(picker, false)
      end,
      aws_cr = function(picker)
        toggle_or_open(picker, true)
      end,
      aws_close_or_cancel = function(picker)
        if search_mode then
          close_search(picker)
          return
        end
        if profile_mode then
          profile_mode = false
          sync_mode_keymaps(picker)
          apply_picker_chrome(picker)
          refresh_picker_view(picker)
          return
        end
        if pick_session then
          exit_pick_mode(picker)
          return
        end
        if active_service then
          M.leave_service(picker)
          return
        end
        picker:close()
      end,
      aws_close = function(picker)
        if profile_mode then
          profile_mode = false
          sync_mode_keymaps(picker)
          apply_picker_chrome(picker)
          refresh_picker_view(picker)
          return
        end
        if pick_session then
          exit_pick_mode(picker)
          return
        end
        picker:close()
      end,
      aws_palette = function(picker)
        M.actions.palette(picker)
      end,
      aws_collapse = collapse_or_parent,
      aws_cycle_zoom = function(picker)
        if zoom_mode == nil or zoom_mode == 'wide' then
          zoom_mode = 'full'
        elseif zoom_mode == 'full' then
          zoom_mode = 'narrow'
        else
          zoom_mode = 'wide'
        end
        apply_picker_chrome(picker)
        refresh_picker_view(picker)
      end,
      aws_toggle_preview_height = function(picker)
        toggle_preview_height(picker)
      end,
      aws_toggle_preview = function(picker)
        if profile_mode or not active_service then
          return
        end
        local svc = services.get(active_service)
        if not (svc and svc.preview_in_pane) then
          dispatch_service('preview')(picker)
          return
        end
        apply_panel_width(picker)
        local will_show = picker.layout and picker.layout:is_hidden('preview')
        preview_pref = will_show == true
        picker:toggle('preview')
        tag_panel_buffers(picker)
        apply_panel_width(picker)
        sync_preview_nav(picker)
        vim.schedule(function()
          if picker_alive(picker) then
            tag_panel_buffers(picker)
            apply_panel_width(picker)
            sync_preview_nav(picker)
            set_list_winbar(picker, pick_session and pick_session.title or nil)
            if picker.layout and not picker.layout:is_hidden('preview') then
              pcall(function()
                picker:show_preview()
              end)
            end
          end
        end)
      end,
      aws_edit = dispatch_service('edit'),
      aws_inspect = function(picker)
        if profile_mode then
          local item = picker:current()
          profiles_ui.inspect(item and item.node)
          return
        end
        dispatch_service('inspect')(picker)
      end,
      aws_create = function(picker)
        if profile_mode then
          profiles_ui.add_sso_wizard(M.list_win(picker), function()
            refresh_picker_view(picker)
          end)
          return
        end
        if pick_session and pick_session.on_create then
          local item = picker:current()
          if item and item.node then
            pick_session.on_create(item.node, picker)
          end
          return
        end
        dispatch_service('create')(picker)
      end,
      aws_whoami = function()
        M.actions.whoami()
      end,
      aws_login = function(picker)
        M.actions.sso_login(picker)
      end,
      aws_delete = dispatch_service('delete'),
      aws_yank_uri = dispatch_service('yank_uri'),
      aws_yank_arn = dispatch_service('yank_arn'),
      aws_refresh = refresh_node,
      aws_refresh_all = function(picker)
        M.actions.refresh_all(picker)
      end,
      aws_profile = function(picker)
        M.actions.switch_profile(picker)
      end,
      aws_region = function(picker)
        M.actions.switch_region(picker)
      end,
      aws_help = function()
        M.actions.help()
      end,
    },
    win = {
      input = {
        keys = {
          ['<Esc>'] = { 'aws_focus_search_list', mode = { 'i', 'n' } },
          ['<M-j>'] = { 'list_down', mode = { 'i', 'n' } },
          ['<M-k>'] = { 'list_up', mode = { 'i', 'n' } },
          ['<M-l>'] = { 'aws_toggle', mode = { 'i', 'n' } },
          ['<M-h>'] = { 'aws_collapse', mode = { 'i', 'n' } },
          ['<CR>'] = { 'aws_cr', mode = { 'i', 'n' } },
        },
      },
      preview = {
        keys = {
          ['<C-j>'] = false,
          ['<C-k>'] = false,
          ['<C-h>'] = false,
          ['<C-l>'] = false,
        },
      },
      list = {
        wo = {
          winbar = build_winbar(),
        },
        keys = {
          ['/'] = 'aws_search',
          ['i'] = 'aws_search',
          ['<C-x>'] = 'select_and_next',
          ['<CR>'] = 'aws_cr',
          ['o'] = 'aws_toggle',
          ['l'] = 'aws_toggle',
          ['<M-l>'] = 'aws_toggle',
          ['h'] = 'aws_collapse',
          ['<M-h>'] = 'aws_collapse',
          ['<M-j>'] = 'list_down',
          ['<M-k>'] = 'list_up',
          ['x'] = 'aws_palette',
          ['p'] = 'aws_toggle_preview',
          ['z'] = 'aws_cycle_zoom',
          ['Z'] = 'aws_toggle_preview_height',
          ['<C-d>'] = 'preview_scroll_down',
          ['<C-u>'] = 'preview_scroll_up',
          ['e'] = 'aws_edit',
          ['K'] = 'aws_inspect',
          ['a'] = 'aws_create',
          ['D'] = 'aws_delete',
          ['y'] = 'aws_yank_uri',
          ['Y'] = 'aws_yank_arn',
          ['r'] = 'aws_refresh',
          ['R'] = 'aws_refresh_all',
          ['P'] = 'aws_profile',
          ['G'] = 'aws_region',
          ['W'] = 'aws_whoami',
          ['L'] = 'aws_login',
          ['?'] = 'aws_help',
          ['q'] = 'aws_close',
          ['<Esc>'] = 'aws_close_or_cancel',
        },
      },
    },
  })

  return main_picker
end

--- Enter in-place S3 pick mode inside the existing right sidebar (zero flicker).
--- Rules: <CR> is disabled; l / <M-l> expands closed folders/buckets, or selects
--- already-open folders/buckets or files; q / <Esc> cancels pick mode.
---@param opts { title: string, focus_id?: string, expand_ids?: string[], on_select: fun(node: table, list_win: integer, done: fun()), on_create?: fun(node: table, picker: table) }
function M.pick_s3_destination(opts)
  if not M.is_open() then
    M.open()
  end
  if not picker_alive(main_picker) then
    return
  end

  for _, id in ipairs(opts.expand_ids or {}) do
    expanded[id] = true
  end

  pick_session = {
    title = opts.title,
    on_select = opts.on_select,
    on_create = opts.on_create,
  }
  apply_picker_chrome(main_picker)
  refresh_picker_view(main_picker, opts.focus_id)
end

--- Return all `<C-x>`-selected real tree nodes, or `{ fallback_node }` if nothing is marked.
---@param picker? table
---@param fallback_node? table
---@return table[]
function M.selected_nodes(picker, fallback_node)
  local p = picker or main_picker
  local out, seen = {}, {}
  if picker_alive(p) and p.selected then
    local ok, sel = pcall(p.selected, p)
    if ok and type(sel) == 'table' then
      for _, it in ipairs(sel) do
        local n = it and it.node
        if
          n
          and n.id
          and not seen[n.id]
          and n.kind ~= 'loading'
          and n.kind ~= 'error'
          and n.kind ~= 'empty'
          and n.kind ~= 'load_more'
        then
          seen[n.id] = true
          table.insert(out, n)
        end
      end
    end
  end
  if #out == 0 and fallback_node then
    table.insert(out, fallback_node)
  end
  return out
end

--- Clear all `<C-x>` selections in the picker.
---@param picker? table
function M.clear_selected(picker)
  local p = picker or main_picker
  if picker_alive(p) and p.list and p.list.set_selected then
    pcall(p.list.set_selected, p.list)
  end
end

--- Open a docked right-sidebar Snacks.picker.explorer for local Upload/Download.
--- Rules: <CR> is disabled; l / <M-l> expands closed folders, or selects already-open
--- folders (whole folder upload / download dir) or files.
---@param opts { title: string, cwd?: string, allow_mkdir?: boolean, on_select: fun(selection: { path: string, is_dir: boolean }, list_win: integer, done: fun()) }
function M.pick_local(opts)
  local Snacks = require_snacks()
  if not Snacks then
    return
  end
  local Tree = require('snacks.explorer.tree')
  local Actions = require('snacks.explorer.actions')

  local reopen_main = M.is_open()
  if reopen_main then
    M.close()
  end

  local local_p = nil
  local restored = false
  local function restore_main()
    if restored then
      return
    end
    restored = true
    if picker_alive(local_p) then
      local_p:close()
    end
    if reopen_main then
      vim.schedule(function()
        M.open()
      end)
    end
  end

  local function expand_or_select(picker)
    if opts.multi and picker.selected then
      local ok_sel, sel_items = pcall(picker.selected, picker)
      if ok_sel and type(sel_items) == 'table' and #sel_items > 0 then
        local selections, seen = {}, {}
        for _, sit in ipairs(sel_items) do
          if sit and sit.file and not seen[sit.file] then
            seen[sit.file] = true
            local snode = Tree:node(sit.file)
            local sis_dir = sit.dir == true or (snode and snode.dir == true)
            table.insert(selections, { path = sit.file, is_dir = sis_dir })
          end
        end
        if #selections > 0 then
          opts.on_select(selections, M.list_win(picker), restore_main)
          return
        end
      end
    end

    local item = picker:current()
    if not item or not item.file then
      return
    end
    local node = Tree:node(item.file)
    local is_dir = item.dir == true or (node and node.dir == true)
    if is_dir then
      local is_open = item.open == true or (node and node.open == true) or item.file == picker:cwd()
      if not is_open then
        Tree:toggle(picker:cwd(), item.file)
        Actions.update(picker, { target = item.file, refresh = true })
        return
      end
      local payload = { path = item.file, is_dir = true }
      opts.on_select(opts.multi and { payload } or payload, M.list_win(picker), restore_main)
      return
    end
    local payload = { path = item.file, is_dir = false }
    opts.on_select(opts.multi and { payload } or payload, M.list_win(picker), restore_main)
  end

  local function mkdir_here(picker)
    if not opts.allow_mkdir then
      return
    end
    local item = picker:current()
    local base_dir = picker:cwd()
    if item and item.file then
      base_dir = item.dir and item.file or vim.fn.fnamemodify(item.file, ':h')
    end
    inline_input.open({
      prompt = 'New local folder',
      win = M.list_win(picker),
      row_offset = 1,
      exists = function(val)
        return vim.uv.fs_stat(base_dir .. '/' .. val) ~= nil
      end,
      on_confirm = function(name)
        local clean = name:gsub('^/+', ''):gsub('/+$', '')
        if clean == '' then
          return
        end
        local created = base_dir .. '/' .. clean
        vim.fn.mkdir(created, 'p')
        Tree:open(created)
        Actions.update(picker, { target = created, refresh = true })
      end,
    })
  end

  -- Schedule open after main_picker finishes closing so WinResized never sees a half-closed picker
  vim.schedule(function()
    local_p = Snacks.picker.explorer({
      title = opts.title,
      cwd = opts.cwd or vim.fn.getcwd(),
      hidden = true,
      ignored = true,
      follow_file = false,
      watch = false,
      git_status = false,
      diagnostics = false,
      -- Keep root cwd visible at line 1 (overrides any user explorer transform that hides cwd)
      transform = function(item)
        return item
      end,
      layout = sidebar_layout(),
      focus = 'list',
      auto_close = false,
      jump = { close = false },
      confirm = 'local_l',
      on_show = function(picker)
        active_picker = picker
        tag_panel_buffers(picker)
        set_list_winbar(picker, opts.title)
        vim.schedule(function()
          set_list_winbar(picker, opts.title)
        end)
      end,
      on_close = function(picker)
        if active_picker == picker then
          active_picker = nil
        end
        if not restored and reopen_main then
          restored = true
          vim.schedule(function()
            M.open()
          end)
        end
      end,
      actions = {
        local_noop = function() end,
        local_l = expand_or_select,
        local_mkdir = mkdir_here,
        local_search = function(picker)
          open_search(picker, opts.title)
        end,
        local_close_search = function(picker)
          close_search(picker, opts.title)
        end,
      },
      win = {
        input = {
          keys = {
            ['<Esc>'] = { 'local_close_search', mode = { 'i', 'n' } },
            ['<CR>'] = { 'local_l', mode = { 'i', 'n' } },
            ['<C-x>'] = { 'select_and_next', mode = { 'i', 'n' } },
            ['<M-j>'] = { 'list_down', mode = { 'i', 'n' } },
            ['<M-k>'] = { 'list_up', mode = { 'i', 'n' } },
            ['<M-l>'] = { 'local_l', mode = { 'i', 'n' } },
            ['<M-h>'] = { 'explorer_close', mode = { 'i', 'n' } },
          },
        },
        preview = {
        keys = {
          ['<C-j>'] = false,
          ['<C-k>'] = false,
          ['<C-h>'] = false,
          ['<C-l>'] = false,
        },
      },
      list = {
          wo = {
            winbar = build_winbar(opts.title),
          },
          keys = {
            ['/'] = 'local_search',
            ['i'] = 'local_search',
            ['<C-x>'] = 'select_and_next',
            ['<CR>'] = 'local_l',
            ['l'] = 'local_l',
            ['<M-l>'] = 'local_l',
            ['h'] = 'explorer_close',
            ['<M-h>'] = 'explorer_close',
            ['<M-j>'] = 'list_down',
            ['<M-k>'] = 'list_up',
            ['a'] = 'local_mkdir',
            ['q'] = 'close',
            ['<Esc>'] = 'close',
          },
        },
      },
    })
  end)
end

function M.close()
  if picker_alive(main_picker) then
    main_picker:close()
  end
  main_picker = nil
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

function M.reset()
  M.close()
  if picker_alive(active_picker) then
    active_picker:close()
  end
  active_picker = nil
  pick_session = nil
  profile_mode = false
  active_service = nil
  bound_mode_keys = {}
  sort_states = {}
  zoom_mode = nil
  preview_pref = nil
  profiles_ui.reset()
  expanded = {}
  cache = {}
  loading = {}
  errors = {}
  search_index = nil
  search_scope = nil
  search_truncated = false
  search_loading = false
  search_mode = false
  search_has_query = false
end

return M
