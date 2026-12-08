local M = {}

---@param opts {
---  name: string,
---  filetype?: string,
---  lines: string[],
---  sensitive?: boolean,
---  close_on_save?: boolean,
---  win?: integer,
---  hint?: string,
---  title?: string,
---  on_save: fun(content: string, done: fun(ok: boolean, err?: string)),
---}
---@return integer buf
---@return integer win
function M.open(opts)
  local win = opts.win
  if not (win and vim.api.nvim_win_is_valid(win)) then
    local ok, drawer = pcall(require, 'aws-explorer.ui.drawer')
    win = ok and drawer.editing_window() or vim.api.nvim_get_current_win()
  end

  local existing = vim.fn.bufnr(opts.name)
  local buf
  if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
    buf = existing
  else
    buf = vim.api.nvim_create_buf(true, false)
    pcall(vim.api.nvim_buf_set_name, buf, opts.name)
  end

  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].swapfile = false
  if opts.sensitive then
    vim.bo[buf].undofile = false
    vim.bo[buf].bufhidden = 'wipe'
  else
    vim.bo[buf].bufhidden = 'hide'
  end
  if opts.filetype and opts.filetype ~= '' then
    vim.bo[buf].filetype = opts.filetype
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, opts.lines or { '' })
  vim.bo[buf].modified = false

  vim.api.nvim_set_current_win(win)
  vim.api.nvim_win_set_buf(win, buf)
  if opts.hint and opts.hint ~= '' then
    local safe = opts.hint:gsub('%%', '%%%%')
    vim.wo[win].winbar = ('%%#AwsExplorerWinbar# %s %%*'):format(safe)
  end

  local saving = false
  local group = vim.api.nvim_create_augroup('AwsExplorerBufferEditor_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group,
    buffer = buf,
    callback = function()
      if saving then
        return
      end
      saving = true
      local content = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
      opts.on_save(content, function(ok, err)
        vim.schedule(function()
          saving = false
          if not vim.api.nvim_buf_is_valid(buf) then
            return
          end
          if ok then
            vim.bo[buf].modified = false
            if opts.close_on_save then
              if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
                vim.api.nvim_win_close(win, true)
              elseif vim.api.nvim_buf_is_valid(buf) then
                pcall(vim.api.nvim_buf_delete, buf, { force = true })
              end
            end
          elseif err and err ~= '' then
            vim.notify(err, vim.log.levels.ERROR, { title = opts.title or 'AWS Explorer' })
          end
        end)
      end)
    end,
  })

  vim.keymap.set('n', 'q', function()
    if vim.bo[buf].modified then
      local choice = vim.fn.confirm('Discard unsaved changes and close?', '&Yes\n&No', 2)
      if choice ~= 1 then
        return
      end
      vim.bo[buf].modified = false
    end
    if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(win, true)
    else
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end, { buffer = buf, silent = true, nowait = true })

  return buf, win
end

return M
