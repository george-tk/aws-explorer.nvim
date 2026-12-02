local inline_input = require('aws-explorer.ui.inline_input')

local T = {}

local function eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    error((msg or 'expected equal') .. '\n  got:  ' .. vim.inspect(a) .. '\n  want: ' .. vim.inspect(b), 2)
  end
end

T['inline_input highlights collision live and confirms edited value'] = function()
  local got = nil
  local win, buf = inline_input.open({
    prompt = 'Rename',
    default = 'app.json',
    exists = function(val)
      return val == 'app.json'
    end,
    on_confirm = function(val)
      got = val
    end,
  })

  assert(vim.api.nvim_win_is_valid(win), 'inline input win should be valid')
  assert(
    vim.wo[win].winhighlight:find('DiagnosticWarn', 1, true) ~= nil,
    'colliding default should show DiagnosticWarn border'
  )

  -- Change to non-colliding name and trigger TextChanged
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'app-new.json' })
  vim.api.nvim_exec_autocmds('TextChanged', { buffer = buf })
  assert(
    vim.wo[win].winhighlight:find('DiagnosticWarn', 1, true) == nil,
    'non-colliding name should clear DiagnosticWarn border'
  )

  -- <CR> must be a no-op; <M-l> confirms
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'mx', false)
  assert(got == nil and vim.api.nvim_win_is_valid(win), '<CR> should not confirm inline input')

  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<M-l>', true, false, true), 'mx', false)
  eq(got, 'app-new.json')
  assert(not vim.api.nvim_win_is_valid(win), 'inline input should close on <M-l> confirm')
end

return T
