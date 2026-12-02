local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)

local snacks_dir = vim.fn.expand('~/.local/share/nvim/lazy/snacks.nvim')
if vim.fn.isdirectory(snacks_dir) == 1 then
  vim.opt.runtimepath:append(snacks_dir)
end

vim.opt.swapfile = false
