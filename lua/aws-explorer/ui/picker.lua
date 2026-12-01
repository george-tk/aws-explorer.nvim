local M = {}

---@class AwsExplorerPickerItem
---@field label string
---@field value any
---@field is_dir? boolean
---@field is_current? boolean
---@field existing_name? string

---@class AwsExplorerPickerOpts
---@field title string
---@field start_path string
---@field format_title? fun(path: string): string
---@field load fun(path: string, cb: fun(err?: string, items?: AwsExplorerPickerItem[]))
---@field parent_path fun(path: string): string|nil
---@field on_select fun(item: AwsExplorerPickerItem, current_path: string)
---@field on_create_dir? fun(current_path: string, refresh: fun(next_path?: string))
---@field select_current_label? fun(path: string): string|nil

--- Unified floating browser picker using one-hand h/l navigation:
---   l / <Right>   Enter folder/bucket, OR select file / `[✓] Select this folder`
---   h / <Left>/-  Go up to parent folder (or bucket list)
---   a             Create new folder (when on_create_dir is provided)
---   q / <Esc>     Cancel
---   <CR>          Disabled (<Nop>) by design
---@param opts AwsExplorerPickerOpts
function M.browse(opts)
  local current_path = opts.start_path
  local items = {}
  local loading = false

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false

  local width = math.min(math.max(58, math.floor(vim.o.columns * 0.58)), 96)
  local height = math.min(math.max(12, math.floor(vim.o.lines * 0.5)), 24)
  local row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1)
  local col = math.max(0, math.floor((vim.o.columns - width) / 2))

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = row,
    col = col,
    width = width,
    height = height,
    style = 'minimal',
    border = 'rounded',
    title = ' ' .. opts.title .. ' ',
    title_pos = 'center',
    footer = opts.on_create_dir and ' l enter/select │ h up │ a new dir │ q close '
      or ' l enter/select │ h up │ q close ',
    footer_pos = 'center',
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local function render(status_line)
    if not (vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(win)) then
      return
    end
    local lines = {}
    if status_line then
      table.insert(lines, ' ' .. status_line)
    elseif #items == 0 then
      table.insert(lines, ' (empty)')
    else
      for _, it in ipairs(items) do
        table.insert(lines, ' ' .. it.label)
      end
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    local display_path = opts.format_title and opts.format_title(current_path)
      or (current_path ~= '' and current_path or '/')
    pcall(vim.api.nvim_win_set_config, win, {
      title = (' %s: %s '):format(opts.title, display_path),
      title_pos = 'center',
    })
    pcall(vim.api.nvim_win_set_cursor, win, { 1, 0 })
  end

  local function current_item()
    if not vim.api.nvim_win_is_valid(win) then
      return nil
    end
    local lnum = vim.api.nvim_win_get_cursor(win)[1]
    return items[lnum]
  end

  local function load_dir(path)
    current_path = path
    loading = true
    items = {}
    render('Loading...')

    opts.load(path, function(err, loaded)
      loading = false
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      if err then
        render('Error: ' .. tostring(err))
        return
      end
      items = {}
      local sel_label = opts.select_current_label and opts.select_current_label(current_path) or nil
      if sel_label then
        table.insert(items, {
          label = sel_label,
          value = current_path,
          is_dir = true,
          is_current = true,
        })
      end
      vim.list_extend(items, loaded or {})
      render()
    end)
  end

  local function map(lhs, fn)
    for _, k in ipairs(type(lhs) == 'table' and lhs or { lhs }) do
      vim.keymap.set('n', k, fn, { buffer = buf, silent = true, nowait = true })
    end
  end

  -- Explicitly disable <CR> so all navigation/selection goes through l
  map('<CR>', '<Nop>')

  map({ 'l', '<Right>' }, function()
    if loading then
      return
    end
    local item = current_item()
    if not item then
      return
    end
    if item.is_dir and not item.is_current then
      load_dir(item.value)
    else
      close()
      opts.on_select(item, current_path)
    end
  end)

  map({ 'h', '<Left>', '-' }, function()
    if loading then
      return
    end
    local parent = opts.parent_path(current_path)
    if parent ~= nil and parent ~= current_path then
      load_dir(parent)
    end
  end)

  if opts.on_create_dir then
    map('a', function()
      if loading then
        return
      end
      opts.on_create_dir(current_path, function(next_path)
        load_dir(next_path or current_path)
      end)
    end)
  end

  map({ 'q', '<Esc>' }, close)

  load_dir(current_path)
  return win, buf
end

return M
