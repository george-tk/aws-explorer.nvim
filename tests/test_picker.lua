local picker = require('aws-explorer.ui.picker')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

local function feed(keys)
  local term = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(term, 'mx', false)
end

T['picker supports l to enter folder, h to go up, and <CR> to select highlighted folder'] = function()
  local tree = {
    [''] = {
      { label = 'alpha/', value = 'alpha/', is_dir = true },
      { label = 'beta/', value = 'beta/', is_dir = true },
    },
    ['alpha/'] = {
      { label = 'nested/', value = 'alpha/nested/', is_dir = true },
    },
  }

  local selected = nil
  local win, buf = picker.browse({
    title = 'Test',
    start_path = '',
    select_current_label = function(p)
      return '[✓] Select ' .. (p ~= '' and p or '/')
    end,
    load = function(path, cb)
      cb(nil, tree[path] or {})
    end,
    parent_path = function(path)
      if path == '' then
        return nil
      end
      local trimmed = path:gsub('/$', '')
      return trimmed:match('^(.*/)') or ''
    end,
    on_select = function(item)
      selected = item
    end,
  })

  -- Line 1 = select current, Line 2 = alpha/, Line 3 = beta/
  vim.api.nvim_win_set_cursor(win, { 2, 0 })
  feed('l') -- enter alpha/
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[2] and lines[2]:find('nested/', 1, true), 'l should drill into alpha/')

  feed('h') -- back to root
  lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[3] and lines[3]:find('beta/', 1, true), 'h should return to root')

  vim.api.nvim_win_set_cursor(win, { 3, 0 }) -- highlight beta/
  feed('<CR>') -- select beta/ directly without entering it
  assert(selected ~= nil, '<CR> should select highlighted folder')
  eq(selected.value, 'beta/')
  assert(not vim.api.nvim_win_is_valid(win), 'picker window should close after <CR>')
end

return T
