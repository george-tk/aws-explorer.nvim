local config = require('aws-explorer.config')
local state = require('aws-explorer.state')
local cli = require('aws-explorer.cli')
local icons = require('aws-explorer.ui.icons')
local popup = require('aws-explorer.ui.popup')
local services = require('aws-explorer.services')

local M = {}

local NS = vim.api.nvim_create_namespace('aws_explorer_drawer')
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

local buf = nil
local win = nil
local expanded = {}
local cache = {}
local loading = {}
local errors = {}
local line_nodes = {}
local filter_query = ''

local function setup_highlights()
  local defs = {
    AwsExplorerHeader = { link = 'Title', default = true },
    AwsExplorerSubheader = { link = 'Comment', default = true },
    AwsExplorerLocalBadge = { link = 'DiagnosticOk', default = true },
    AwsExplorerReadOnlyBadge = { link = 'DiagnosticWarn', default = true },
    AwsExplorerSeparator = { link = 'WinSeparator', default = true },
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

function M.is_open()
  return win ~= nil and vim.api.nvim_win_is_valid(win) and buf ~= nil and vim.api.nvim_buf_is_valid(buf)
end

function M.win()
  return M.is_open() and win or nil
end

function M.buf()
  return (buf and vim.api.nvim_buf_is_valid(buf)) and buf or nil
end

--- Find a suitable non-drawer editing window for opening previews or s3:// buffers.
---@return integer
function M.editing_window()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= win and vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      local b = vim.api.nvim_win_get_buf(w)
      if cfg.relative == '' and vim.bo[b].buftype == '' then
        return w
      end
    end
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= win and vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if cfg.relative == '' then
        return w
      end
    end
  end
  vim.cmd('topleft vsplit')
  return vim.api.nvim_get_current_win()
end

---@return table|nil
function M.current_node()
  if not M.is_open() then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(win)[1]
  return line_nodes[lnum]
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

function M.clear_all_cache()
  cache = {}
  loading = {}
  errors = {}
end

local function fetch_node(node)
  local svc = services.get(node.service)
  if not svc or not svc.fetch_children then
    return
  end
  if loading[node.id] then
    return
  end
  loading[node.id] = true
  errors[node.id] = nil
  M.render()

  svc.fetch_children(node, function(err, children)
    loading[node.id] = nil
    if err then
      errors[node.id] = err.message or tostring(err)
    else
      cache[node.id] = children or {}
      errors[node.id] = nil
    end
    M.render()
  end)
end

---@param node_id string
function M.refresh_node_id(node_id)
  cache[node_id] = nil
  errors[node_id] = nil
  if not expanded[node_id] then
    M.render()
    return
  end
  for _, n in pairs(line_nodes) do
    if n.id == node_id then
      fetch_node(n)
      return
    end
  end
  for _, svc in ipairs(services.all()) do
    local root = svc.root_node()
    if root.id == node_id then
      fetch_node(root)
      return
    end
  end
  M.render()
end

local function matches_filter(node)
  if filter_query == '' or node.kind == 'service' or node.kind == 'load_more' then
    return true
  end
  local hay = ((node.label or node.name or '') .. ' ' .. (node.key or node.prefix or '')):lower()
  if hay:find(filter_query, 1, true) then
    return true
  end
  -- Keep expanded containers visible if any cached descendant matches
  if node.expandable and expanded[node.id] and cache[node.id] then
    for _, child in ipairs(cache[node.id]) do
      if matches_filter(child) then
        return true
      end
    end
  end
  return false
end

---@param lines string[]
---@param highlights table[]
---@param virt_texts table[]
---@param node table
---@param depth integer
---@param parent_line? integer
local function append_node(lines, highlights, virt_texts, node, depth, parent_line)
  local indent = string.rep('  ', depth)
  local chevron = '  '
  if node.expandable then
    chevron = (expanded[node.id] and icons.glyphs.expanded or icons.glyphs.collapsed) .. ' '
  end

  local icon = node.icon or ''
  local icon_part = icon ~= '' and (icon .. ' ') or ''
  local label = node.label or node.name or ''
  local text = indent .. chevron .. icon_part .. label

  table.insert(lines, text)
  local lnum = #lines
  line_nodes[lnum] = vim.tbl_extend('force', {}, node, {
    depth = depth,
    parent_line = parent_line,
  })

  local col = #indent
  if node.expandable then
    table.insert(highlights, { lnum - 1, col, col + #chevron, 'AwsExplorerChevron' })
  end
  col = col + #chevron
  if icon_part ~= '' and node.icon_hl then
    table.insert(highlights, { lnum - 1, col, col + #icon, node.icon_hl })
  end
  col = col + #icon_part
  if node.hl then
    table.insert(highlights, { lnum - 1, col, col + #label, node.hl })
  end

  if node.meta and node.meta ~= '' then
    table.insert(virt_texts, { lnum - 1, node.meta, node.meta_hl or 'AwsExplorerMeta' })
  end

  if not (node.expandable and expanded[node.id]) then
    return
  end

  if loading[node.id] then
    local ltext = string.rep('  ', depth + 1) .. icons.glyphs.loading .. ' loading...'
    table.insert(lines, ltext)
    table.insert(highlights, { #lines - 1, 0, #ltext, 'AwsExplorerLoading' })
    line_nodes[#lines] = { id = node.id .. '::loading', kind = 'loading', parent_line = lnum, depth = depth + 1 }
    return
  end

  if errors[node.id] then
    local etext = string.rep('  ', depth + 1) .. icons.glyphs.error .. ' ' .. errors[node.id]:gsub('\n', ' ')
    table.insert(lines, etext)
    table.insert(highlights, { #lines - 1, 0, #etext, 'AwsExplorerError' })
    line_nodes[#lines] = { id = node.id .. '::error', kind = 'error', parent_line = lnum, depth = depth + 1 }
    return
  end

  local children = cache[node.id]
  if not children then
    return
  end

  if #children == 0 then
    local empty_text = string.rep('  ', depth + 1) .. icons.glyphs.empty .. ' (empty)'
    table.insert(lines, empty_text)
    table.insert(highlights, { #lines - 1, 0, #empty_text, 'AwsExplorerMeta' })
    line_nodes[#lines] = { id = node.id .. '::empty', kind = 'empty', parent_line = lnum, depth = depth + 1 }
    return
  end

  for _, child in ipairs(children) do
    if matches_filter(child) then
      append_node(lines, highlights, virt_texts, child, depth + 1, lnum)
    end
  end
end

function M.render()
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end

  services.load_defaults()
  local ctx = state.context()
  local width = M.is_open() and vim.api.nvim_win_get_width(win) or (config.get().ui.drawer.width or 38)

  local lines = {}
  local highlights = {}
  local virt_texts = {}
  line_nodes = {}

  -- Header
  local title = ' ' .. icons.glyphs.aws .. ' AWS Explorer'
  table.insert(lines, title)
  table.insert(highlights, { 0, 0, #title, 'AwsExplorerHeader' })
  if ctx.endpoint_url and ctx.endpoint_url ~= '' then
    table.insert(virt_texts, { 0, icons.glyphs.local_badge .. ' LOCAL', 'AwsExplorerLocalBadge' })
  elseif ctx.read_only then
    table.insert(virt_texts, { 0, 'RO', 'AwsExplorerReadOnlyBadge' })
  end

  local sub = (' %s %s  %s %s'):format(
    icons.glyphs.profile,
    ctx.profile or 'default',
    icons.glyphs.region,
    ctx.region or 'unset'
  )
  table.insert(lines, sub)
  table.insert(highlights, { 1, 0, #sub, 'AwsExplorerSubheader' })
  if filter_query ~= '' then
    table.insert(virt_texts, { 1, '/' .. filter_query, 'AwsExplorerMore' })
  end

  local sep = string.rep('─', math.max(10, width - 2))
  table.insert(lines, sep)
  table.insert(highlights, { 2, 0, #sep, 'AwsExplorerSeparator' })

  for _, svc in ipairs(services.all()) do
    local root = svc.root_node()
    append_node(lines, highlights, virt_texts, root, 0, nil)
  end

  local cursor = M.is_open() and vim.api.nvim_win_get_cursor(win) or nil

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, hl in ipairs(highlights) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS, hl[1], hl[2], {
      end_col = hl[3],
      hl_group = hl[4],
    })
  end
  for _, vt in ipairs(virt_texts) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS, vt[1], 0, {
      virt_text = { { vt[2] .. ' ', vt[3] } },
      virt_text_pos = 'right_align',
    })
  end

  if cursor and M.is_open() then
    local max_line = math.max(1, #lines)
    local target = math.min(cursor[1], max_line)
    pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
  end
end

M.actions = {}

function M.actions.toggle()
  local node = M.current_node()
  if not node then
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
      M.render()
    else
      expanded[node.id] = true
      if cache[node.id] then
        M.render()
      else
        fetch_node(node)
      end
    end
    return
  end

  local svc = services.get(node.service)
  if svc and svc.open then
    svc.open(node, M)
  end
end

function M.actions.collapse_or_parent()
  local node = M.current_node()
  if not node then
    return
  end
  if node.expandable and expanded[node.id] then
    expanded[node.id] = nil
    M.render()
  elseif node.parent_line and M.is_open() then
    vim.api.nvim_win_set_cursor(win, { node.parent_line, 0 })
  end
end

function M.actions.refresh()
  local node = M.current_node()
  if not node then
    return M.actions.refresh_all()
  end
  local target = node
  if not target.expandable and target.parent_line and line_nodes[target.parent_line] then
    target = line_nodes[target.parent_line]
  end
  if target.expandable then
    cache[target.id] = nil
    expanded[target.id] = true
    fetch_node(target)
  end
end

function M.actions.refresh_all()
  M.clear_all_cache()
  M.render()
  for _, svc in ipairs(services.all()) do
    local root = svc.root_node()
    if expanded[root.id] then
      fetch_node(root)
    end
  end
end

local function dispatch(method)
  return function()
    local node = M.current_node()
    local svc = node and services.get(node.service)
    if svc and svc[method] then
      svc[method](node, M)
    end
  end
end

M.actions.preview = dispatch('preview')
M.actions.edit = dispatch('edit')
M.actions.inspect = dispatch('inspect')
M.actions.create = dispatch('create')
M.actions.create_file = dispatch('create_file')
M.actions.upload = dispatch('upload')
M.actions.download = dispatch('download')
M.actions.delete = dispatch('delete')
M.actions.move = dispatch('move')
M.actions.copy = dispatch('copy')

function M.actions.filter()
  vim.ui.input({ prompt = 'Filter explorer (empty clears): ', default = filter_query }, function(input)
    if input == nil then
      return
    end
    filter_query = vim.trim(input):lower()
    M.render()
  end)
end

function M.actions.clear_filter()
  if filter_query ~= '' then
    filter_query = ''
    M.render()
  end
end

function M.actions.yank_uri()
  local node = M.current_node()
  local svc = node and services.get(node.service)
  if svc and svc.yank_uri then
    svc.yank_uri(node)
  end
end

function M.actions.yank_arn()
  local node = M.current_node()
  local svc = node and services.get(node.service)
  if svc and svc.yank_arn then
    svc.yank_arn(node)
  end
end

function M.actions.switch_profile()
  local profiles = cli.list_profiles()
  if #profiles == 0 then
    vim.notify('No AWS profiles or presets found', vim.log.levels.WARN, { title = 'AWS Explorer' })
    return
  end
  vim.ui.select(profiles, { prompt = 'Select AWS Profile / Preset' }, function(choice)
    if not choice then
      return
    end
    state.set_profile(choice)
    M.actions.refresh_all()
    vim.notify('Switched AWS profile to ' .. choice, vim.log.levels.INFO, { title = 'AWS Explorer' })
  end)
end

function M.actions.switch_region()
  vim.ui.select(COMMON_REGIONS, { prompt = 'Select AWS Region' }, function(choice)
    if not choice then
      return
    end
    if choice == 'Custom...' then
      vim.ui.input({ prompt = 'AWS Region: ', default = state.context().region or 'us-east-1' }, function(input)
        if input and vim.trim(input) ~= '' then
          state.set_region(vim.trim(input))
          M.actions.refresh_all()
        end
      end)
      return
    end
    state.set_region(choice)
    M.actions.refresh_all()
  end)
end

function M.actions.help()
  popup.show('AWS Explorer Keymaps', {
    ' <CR> / o / l   Expand/collapse node, or preview S3 object',
    ' h              Collapse node, or jump to parent',
    ' p              Read-only preview of S3 object',
    ' e              Open S3 object in editable s3:// buffer',
    ' K              Show bucket/object metadata popup',
    ' a              Create bucket (on S3) or folder/prefix',
    ' A              Create new file and open in buffer',
    ' u              Upload local file or directory',
    ' x              Download object, prefix, or bucket',
    ' d              Delete object, prefix, or bucket',
    ' m / c          Move/rename or copy S3 object',
    ' y / Y          Yank s3:// URI / Yank ARN',
    ' / / <Esc>      Filter tree / Clear filter',
    ' r / R          Refresh current node / Refresh all',
    ' P / G          Switch AWS profile / Switch region',
    ' ?              Show this help',
    ' q              Close explorer',
  })
end

local function bind_keymaps(b)
  local function map(lhs, fn, desc)
    for _, key in ipairs(type(lhs) == 'table' and lhs or { lhs }) do
      vim.keymap.set('n', key, fn, { buffer = b, silent = true, nowait = true, desc = desc })
    end
  end

  map({ '<CR>', 'o', 'l' }, M.actions.toggle, 'Expand / Open')
  map('h', M.actions.collapse_or_parent, 'Collapse / Parent')
  map('p', M.actions.preview, 'Preview S3 Object')
  map('e', M.actions.edit, 'Edit S3 Object')
  map('K', M.actions.inspect, 'Inspect Metadata')
  map('a', M.actions.create, 'Create Bucket / Folder')
  map('A', M.actions.create_file, 'Create New File')
  map('u', M.actions.upload, 'Upload File / Directory')
  map('x', M.actions.download, 'Download Object / Prefix')
  map('d', M.actions.delete, 'Delete Resource')
  map('m', M.actions.move, 'Move / Rename')
  map('c', M.actions.copy, 'Copy Object')
  map('y', M.actions.yank_uri, 'Yank S3 URI')
  map('Y', M.actions.yank_arn, 'Yank ARN')
  map('/', M.actions.filter, 'Filter Explorer')
  map('<Esc>', M.actions.clear_filter, 'Clear Filter')
  map('r', M.actions.refresh, 'Refresh Node')
  map('R', M.actions.refresh_all, 'Refresh All')
  map('P', M.actions.switch_profile, 'Switch AWS Profile')
  map('G', M.actions.switch_region, 'Switch AWS Region')
  map('?', M.actions.help, 'Help')
  map('q', M.close, 'Close AWS Explorer')
end

function M.open()
  setup_highlights()
  services.load_defaults()

  if M.is_open() then
    vim.api.nvim_set_current_win(win)
    M.render()
    return win
  end

  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = 'nofile'
    vim.bo[buf].bufhidden = 'hide'
    vim.bo[buf].swapfile = false
    vim.bo[buf].buflisted = false
    vim.bo[buf].filetype = 'aws-explorer'
    pcall(vim.api.nvim_buf_set_name, buf, 'aws-explorer://drawer')
    bind_keymaps(buf)
  end

  local drawer_cfg = config.get().ui.drawer
  local side = drawer_cfg.position == 'left' and 'topleft' or 'botright'
  local width = drawer_cfg.width or 38
  vim.cmd(('%s vertical %dsplit'):format(side, width))
  win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)

  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = 'no'
  vim.wo[win].foldcolumn = '0'
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true
  vim.wo[win].winfixwidth = true
  if vim.fn.exists('&winfixbuf') == 1 then
    vim.wo[win].winfixbuf = true
  end

  -- Auto-expand S3 on first open for immediate feedback
  local s3 = services.get('s3')
  if s3 then
    local root = s3.root_node()
    if not expanded[root.id] and not cache[root.id] then
      expanded[root.id] = true
      fetch_node(root)
    else
      M.render()
    end
  else
    M.render()
  end

  pcall(vim.api.nvim_win_set_cursor, win, { 4, 0 })
  return win
end

function M.close()
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
  win = nil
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
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  buf = nil
  expanded = {}
  cache = {}
  loading = {}
  errors = {}
  line_nodes = {}
  filter_query = ''
end

return M
