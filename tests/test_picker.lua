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

T['picker uses l to enter folders or select current/file, h to go up, and disables <CR>'] = function()
  local tree = {
    [''] = {
      { label = 'alpha/', value = 'alpha/', is_dir = true },
    },
    ['alpha/'] = {
      { label = 'nested/', value = 'alpha/nested/', is_dir = true },
      { label = 'app.json', value = 'alpha/', is_dir = false, existing_name = 'app.json' },
    },
  }

  local selected = nil
  local win, buf = picker.browse({
    title = 'Test',
    start_path = '',
    select_current_label = function(p)
      return p ~= '' and ('[✓] Select ' .. p) or nil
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

  -- At root (''), select_current_label is nil, so line 1 is alpha/
  feed('<CR>') -- must be a no-op
  assert(vim.api.nvim_win_is_valid(win), '<CR> should not close picker')
  assert(selected == nil, '<CR> should not select')

  feed('l') -- enter alpha/
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[1] and lines[1]:find('Select alpha/', 1, true), 'select-current row missing in alpha/')
  assert(lines[3] and lines[3]:find('app.json', 1, true), 'file row missing in alpha/')

  -- Test h goes up to root, then l back into alpha/
  feed('h')
  lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  assert(lines[1] and lines[1]:find('alpha/', 1, true), 'h should return to root')

  feed('l') -- back into alpha/
  vim.api.nvim_win_set_cursor(win, { 3, 0 }) -- app.json
  feed('l') -- l on file selects it
  assert(selected ~= nil, 'l on file should select it')
  eq(selected.value, 'alpha/')
  eq(selected.existing_name, 'app.json')
  assert(not vim.api.nvim_win_is_valid(win), 'picker should close on selection')
end

return T
