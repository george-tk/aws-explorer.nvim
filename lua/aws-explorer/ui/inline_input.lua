local M = {}

---@class AwsExplorerInlineInputOpts
---@field prompt string
---@field default? string
---@field win? integer
---@field row_offset? integer
---@field exists? fun(value: string): boolean
---@field on_confirm fun(value: string)
---@field on_cancel? fun()

--- Open a 1-line floating input anchored to the current row of the sidebar tree,
--- with live sibling collision detection (DiagnosticWarn border + overwrite footer).
---@param opts AwsExplorerInlineInputOpts
---@return integer win
---@return integer buf
function M.open(opts)
  local anchor = (opts.win and vim.api.nvim_win_is_valid(opts.win)) and opts.win or vim.api.nvim_get_current_win()
  local anchor_w = vim.api.nvim_win_get_width(anchor)
  local anchor_h = vim.api.nvim_win_get_height(anchor)
  local winline = vim.api.nvim_win_call(anchor, function()
    return vim.fn.winline()
  end)

  local width = math.max(24, anchor_w - 2)
  local row = math.max(0, math.min(anchor_h - 2, (winline - 1) + (opts.row_offset or 0)))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false

  local default = opts.default or ''
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { default })

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'win',
    win = anchor,
    row = row,
    col = 0,
    width = width,
    height = 1,
    style = 'minimal',
    border = 'rounded',
    title = ' ' .. (opts.prompt or 'Name') .. ' ',
    title_pos = 'left',
    zindex = 60,
  })
  vim.wo[win].wrap = false

  local closed = false
  local function close(notify_cancel)
    if closed then
      return
    end
    closed = true
    pcall(vim.cmd, 'stopinsert')
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    if notify_cancel and opts.on_cancel then
      opts.on_cancel()
    end
  end

  local function current_value()
    if not vim.api.nvim_buf_is_valid(buf) then
      return ''
    end
    return vim.trim(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or '')
  end

  local function update_collision()
    if closed or not vim.api.nvim_win_is_valid(win) then
      return
    end
    local val = current_value()
    local collides = opts.exists and val ~= '' and opts.exists(val) == true
    if collides then
      vim.wo[win].winhighlight = 'FloatBorder:DiagnosticWarn,FloatTitle:DiagnosticWarn,FloatFooter:DiagnosticWarn'
      pcall(vim.api.nvim_win_set_config, win, {
        footer = ' ⚠ OVERWRITES! · <M-l> ok ',
        footer_pos = 'right',
      })
    else
      vim.wo[win].winhighlight = 'FloatBorder:FloatBorder,FloatTitle:Title,FloatFooter:Comment'
      pcall(vim.api.nvim_win_set_config, win, {
        footer = ' <M-l> ok · <Esc> cancel ',
        footer_pos = 'right',
      })
    end
  end

  local function confirm()
    local val = current_value()
    close(false)
    if val ~= '' then
      opts.on_confirm(val)
    elseif opts.on_cancel then
      opts.on_cancel()
    end
  end

  vim.keymap.set({ 'i', 'n' }, '<CR>', '<Nop>', { buffer = buf, silent = true, nowait = true })
  vim.keymap.set({ 'i', 'n' }, '<M-l>', confirm, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set({ 'i', 'n' }, '<Esc>', function()
    close(true)
  end, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set('n', 'q', function()
    close(true)
  end, { buffer = buf, silent = true, nowait = true })

  local group = vim.api.nvim_create_augroup('AwsExplorerInlineInput_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    group = group,
    buffer = buf,
    callback = update_collision,
  })
  vim.api.nvim_create_autocmd('BufLeave', {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      close(true)
    end,
  })

  update_collision()

  -- Place cursor before extension (e.g. app|.json) or at end of string
  local stem = default:match('^(.+)%.[^./]+$')
  local col = stem and #stem or #default
  pcall(vim.api.nvim_win_set_cursor, win, { 1, col })
  vim.cmd('startinsert')
  if col == #default and #default > 0 then
    vim.cmd('startinsert!')
  end

  return win, buf
end

return M
