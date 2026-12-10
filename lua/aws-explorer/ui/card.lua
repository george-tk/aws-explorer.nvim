local M = {}

local NS = vim.api.nvim_create_namespace('aws_explorer_card')

local function setup_highlights()
  local links = {
    AwsCardKey = 'Comment',
    AwsCardVal = 'Normal',
    AwsCardSection = 'Title',
    AwsCardChip = 'Special',
    AwsCardOk = 'DiagnosticOk',
    AwsCardWarn = 'DiagnosticWarn',
    AwsCardErr = 'DiagnosticError',
    AwsCardMuted = 'Comment',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

--- Compute extmark highlight spans for a plain-text metadata card.
---@param lines string[]
---@return { line: integer, start_col: integer, end_col: integer, hl: string }[]
function M.highlight_spans(lines)
  local spans = {}
  for idx, line in ipairs(lines or {}) do
    local lnum = idx - 1
    if line:match('^%s*[─%-]+%s*$') then
      table.insert(spans, { line = lnum, start_col = 0, end_col = #line, hl = 'AwsCardMuted' })
    elseif line:match('^%s*[A-Z][%w%s/%-_]+:%s*$') then
      -- Section header like `Tags:`, `Inbound Rules:`, `Reason:`
      table.insert(spans, { line = lnum, start_col = 0, end_col = #line, hl = 'AwsCardSection' })
    elseif line:match('^%s*Keys:') or line:match('^%s*Inside:') or line:match('^%s*Press ') then
      table.insert(spans, { line = lnum, start_col = 0, end_col = #line, hl = 'AwsCardMuted' })
      local pos = 1
      while true do
        local s, e = line:find('%[[^%]]+%]', pos)
        if not s then
          break
        end
        table.insert(spans, { line = lnum, start_col = s - 1, end_col = e, hl = 'AwsCardChip' })
        pos = e + 1
      end
      pos = 1
      while true do
        local s, e = line:find('`[^`]+`', pos)
        if not s then
          break
        end
        table.insert(spans, { line = lnum, start_col = s - 1, end_col = e, hl = 'AwsCardChip' })
        pos = e + 1
      end
    else
      local ks, ke = line:find('^%s*([%w%s/%-%._]+:)')
      if ks and ke then
        table.insert(spans, { line = lnum, start_col = ks - 1, end_col = ke, hl = 'AwsCardKey' })
        local rest = line:sub(ke + 1)
        local hl_val = nil
        if rest:find('● running', 1, true) or rest:find('● OK', 1, true) or rest:find('Active', 1, true) then
          hl_val = 'AwsCardOk'
        elseif rest:find('● ALARM', 1, true) or rest:find('✕ terminated', 1, true) then
          hl_val = 'AwsCardErr'
        elseif rest:find('◐ ', 1, true) or rest:find('Deleted', 1, true) or rest:find('Pending deletion', 1, true) then
          hl_val = 'AwsCardWarn'
        elseif rest:find('○ stopped', 1, true) then
          hl_val = 'AwsCardMuted'
        end
        if hl_val then
          table.insert(spans, { line = lnum, start_col = ke, end_col = #line, hl = hl_val })
        end
      else
        local s_al, e_al = line:find('● ALARM', 1, true)
        if s_al then
          table.insert(spans, { line = lnum, start_col = s_al - 1, end_col = e_al, hl = 'AwsCardErr' })
        end
        local s_ok, e_ok = line:find('● OK', 1, true)
        if s_ok then
          table.insert(spans, { line = lnum, start_col = s_ok - 1, end_col = e_ok, hl = 'AwsCardOk' })
        end
        local s_run, e_run = line:find('● running', 1, true)
        if s_run then
          table.insert(spans, { line = lnum, start_col = s_run - 1, end_col = e_run, hl = 'AwsCardOk' })
        end
        local s_stp, e_stp = line:find('○ stopped', 1, true)
        if s_stp then
          table.insert(spans, { line = lnum, start_col = s_stp - 1, end_col = e_stp, hl = 'AwsCardMuted' })
        end
        local s_dlq, e_dlq = line:find('DLQ:%d+')
        if s_dlq then
          table.insert(spans, { line = lnum, start_col = s_dlq - 1, end_col = e_dlq, hl = 'AwsCardWarn' })
        end
      end
    end
  end
  return spans
end

--- Paint a syntax-highlighted metadata card into a Snacks preview context.
---@param ctx table
---@param title string
---@param lines string[]
function M.paint(ctx, title, lines)
  if not (ctx and ctx.preview) then
    return
  end
  setup_highlights()
  pcall(function()
    -- Disable csvview if it was previously active on the reused preview buffer
    local pbuf = ctx.preview.win and ctx.preview.win.buf
    if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
      local ok_csv, csvview = pcall(require, 'csvview')
      if ok_csv and csvview.is_enabled and csvview.is_enabled(pbuf) then
        pcall(csvview.disable, pbuf)
      end
    end
    local padded = {}
    for _, l in ipairs(lines or {}) do
      if l == '' or vim.startswith(l, ' ') then
        table.insert(padded, l)
      else
        table.insert(padded, ' ' .. l)
      end
    end
    ctx.preview:reset()
    ctx.preview:set_title(title)
    ctx.preview:set_lines(padded)
    pbuf = ctx.preview.win and ctx.preview.win.buf
    if pbuf and vim.api.nvim_buf_is_valid(pbuf) then
      vim.api.nvim_buf_clear_namespace(pbuf, NS, 0, -1)
      for _, sp in ipairs(M.highlight_spans(padded)) do
        pcall(vim.api.nvim_buf_set_extmark, pbuf, NS, sp.line, sp.start_col, {
          end_col = sp.end_col,
          hl_group = sp.hl,
        })
      end
    end
  end)
end

return M
