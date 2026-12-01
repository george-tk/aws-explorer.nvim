local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)

local files = vim.fn.glob(root .. '/tests/test_*.lua', false, true)
table.sort(files)

local passed, failed = 0, 0
for _, file in ipairs(files) do
  local cases = dofile(file)
  local names = vim.tbl_keys(cases)
  table.sort(names)
  for _, name in ipairs(names) do
    local ok, err = pcall(cases[name])
    if ok then
      passed = passed + 1
      print('PASS  ' .. vim.fn.fnamemodify(file, ':t') .. ' :: ' .. name)
    else
      failed = failed + 1
      print('FAIL  ' .. vim.fn.fnamemodify(file, ':t') .. ' :: ' .. name .. '\n  ' .. tostring(err))
    end
  end
end

print(('\nTotal: %d passed, %d failed'):format(passed, failed))
if failed > 0 then
  vim.cmd('cquit 1')
end
