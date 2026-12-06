local M = {}

---@param title string
---@param lines string[]
---@param opts? { filetype?: string, max_width?: integer, max_height?: integer }
---@return integer win
---@return integer buf
function M.show(title, lines, opts)
  opts = opts or {}
  local prev_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local ft = opts.filetype or opts.ft
  if ft and ft ~= '' then
    vim.bo[buf].filetype = ft
  end

  local max_w = opts.max_width or math.floor(vim.o.columns * 0.7)
  local max_h = opts.max_height or math.floor(vim.o.lines * 0.7)
  local width = math.min(max_w, math.max(36, #title + 6))
  for _, line in ipairs(lines) do
    width = math.min(max_w, math.max(width, vim.fn.strdisplaywidth(line) + 4))
  end
  local height = math.min(max_h, math.max(3, #lines))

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
    title = ' ' .. title .. ' ',
    title_pos = 'center',
    zindex = opts.zindex or 200,
  })
  vim.wo[win].wrap = true
  vim.wo[win].cursorline = true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if prev_win and vim.api.nvim_win_is_valid(prev_win) then
      vim.api.nvim_set_current_win(prev_win)
    end
  end

  for _, k in ipairs({ 'q', '<Esc>', 'K', 'h', '<M-h>' }) do
    vim.keymap.set('n', k, close, { buffer = buf, silent = true, nowait = true })
  end
  return win, buf
end

return M
