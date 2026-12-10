local M = {}

local COL_GAP = 2

local function display_width(str)
  return vim.fn.strdisplaywidth(str or '')
end

local function truncate_str(str, max_w)
  str = tostring(str or '')
  if max_w <= 0 then
    return ''
  end
  if display_width(str) <= max_w then
    return str
  end
  if max_w == 1 then
    return '…'
  end
  local out = {}
  local w = 0
  local chars = vim.fn.strchars(str)
  for i = 0, chars - 1 do
    local ch = vim.fn.strcharpart(str, i, 1)
    local cw = display_width(ch)
    if w + cw > max_w - 1 then
      break
    end
    table.insert(out, ch)
    w = w + cw
  end
  table.insert(out, '…')
  return table.concat(out)
end

local function pad_cell(str, width, align)
  local clipped = truncate_str(str, width)
  local pad = math.max(0, width - display_width(clipped))
  if align == 'right' then
    return string.rep(' ', pad) .. clipped
  end
  return clipped .. string.rep(' ', pad)
end

--- Compute column widths for a given total list width.
--- Columns without `width` share the remaining space equally (min 18 cols).
---@param columns table[]
---@param total_width integer
---@return integer[]
function M.compute_widths(columns, total_width)
  local gaps = math.max(0, (#columns - 1) * COL_GAP) + 2
  local fixed_sum = 0
  local flex_count = 0
  for _, col in ipairs(columns) do
    if col.width then
      fixed_sum = fixed_sum + col.width
    else
      flex_count = flex_count + 1
    end
  end
  local avail = math.max(18, (total_width or 100) - gaps - fixed_sum)
  local flex_w = flex_count > 0 and math.max(18, math.floor(avail / flex_count)) or 0
  local widths = {}
  for i, col in ipairs(columns) do
    widths[i] = col.width or flex_w
  end
  return widths
end

--- Sort rows according to `sort_state`, respecting optional `pin_top(row)` tier.
---@param rows table[]
---@param columns table[]
---@param sort_state { id: string, desc: boolean }
---@param pin_top? fun(row: table): integer
---@return table[]
function M.sort_rows(rows, columns, sort_state, pin_top)
  local col_def = nil
  for _, c in ipairs(columns) do
    if c.id == (sort_state and sort_state.id) then
      col_def = c
      break
    end
  end
  col_def = col_def or columns[1]

  local out = {}
  for i, r in ipairs(rows) do
    out[i] = r
  end

  local desc = sort_state and sort_state.desc == true
  table.sort(out, function(a, b)
    if pin_top then
      local pa, pb = pin_top(a) or 50, pin_top(b) or 50
      if pa ~= pb then
        return pa < pb
      end
    end
    local va = col_def.sort_key and col_def.sort_key(a) or a[col_def.id]
    local vb = col_def.sort_key and col_def.sort_key(b) or b[col_def.id]
    if va == vb then
      return tostring(a.name or a.id or '') < tostring(b.name or b.id or '')
    end
    if va == nil then
      return false
    end
    if vb == nil then
      return true
    end
    if type(va) == 'number' and type(vb) == 'number' then
      if desc then
        return va > vb
      end
      return va < vb
    end
    local sa, sb = tostring(va):lower(), tostring(vb):lower()
    if sa == sb then
      return tostring(va) < tostring(vb)
    end
    if desc then
      return sa > sb
    end
    return sa < sb
  end)

  return out
end

--- Build aligned winbar column header with active sort arrow and optional right hint.
---@param columns table[]
---@param widths integer[]
---@param sort_state { id: string, desc: boolean }
---@param right_hint? string
---@return string
function M.format_header(columns, widths, sort_state, right_hint)
  local parts = {}
  for i, col in ipairs(columns) do
    local label = col.label or col.id
    local w = widths[i] or 10
    if sort_state and sort_state.id == col.id then
      local arrow = sort_state.desc and ' ↓' or ' ↑'
      local clipped = truncate_str(label, math.max(1, w - 2))
      label = clipped .. arrow
    end
    table.insert(parts, pad_cell(label, w, col.align))
  end
  local left = table.concat(parts, string.rep(' ', COL_GAP)):gsub('%%', '%%%%')
  if right_hint and right_hint ~= '' then
    local safe_r = right_hint:gsub('%%', '%%%%')
    return ('%%#AwsExplorerWinbar# %s %%<%%=%%#AwsExplorerMeta#%s %%*'):format(left, safe_r)
  end
  return ('%%#AwsExplorerWinbar# %s %%*'):format(left)
end

--- Format a single table row into Snacks.picker chunks and searchable text.
---@param row table
---@param columns table[]
---@param widths integer[]
---@return table[] chunks
---@return string text
function M.format_row(row, columns, widths)
  local chunks = {}
  local text_parts = {}
  local gap = string.rep(' ', COL_GAP)

  for i, col in ipairs(columns) do
    local val, hl, icon, icon_hl
    if col.format then
      val, hl, icon, icon_hl = col.format(row)
    else
      val = row[col.id]
      hl = col.hl
    end
    val = tostring(val or '')
    if val ~= '' then
      table.insert(text_parts, val)
    end

    local w = widths[i]
    if icon and icon ~= '' then
      local icon_prefix = icon .. ' '
      local iw = display_width(icon_prefix)
      table.insert(chunks, { icon_prefix, icon_hl or hl or 'Normal' })
      table.insert(chunks, { pad_cell(val, math.max(1, w - iw), col.align), hl or col.hl or 'Normal' })
    else
      table.insert(chunks, { pad_cell(val, w, col.align), hl or col.hl or 'Normal' })
    end

    if i < #columns then
      table.insert(chunks, { gap, 'Normal' })
    end
  end

  return chunks, table.concat(text_parts, ' ')
end

---@param opts table
---@return table|nil ctrl
function M.open(opts)
  local ok_snacks, Snacks = pcall(require, 'snacks')
  if not (ok_snacks and Snacks and Snacks.picker) then
    vim.notify('aws-explorer.nvim requires folke/snacks.nvim', vim.log.levels.ERROR, { title = 'AWS Explorer' })
    return nil
  end

  local columns = opts.columns or {}
  local sort_state = {
    id = (opts.default_sort and opts.default_sort.id) or (columns[1] and columns[1].id) or 'name',
    desc = (opts.default_sort and opts.default_sort.desc) == true,
  }

  local picker_ref = nil
  local keep_focus_elsewhere = false
  local ctrl = {}

  local function resolve_title()
    if type(opts.title) == 'function' then
      return opts.title()
    end
    return tostring(opts.title or 'Table')
  end

  local function resolve_winbar_right()
    if type(opts.winbar_right) == 'function' then
      return opts.winbar_right()
    end
    return opts.winbar_right
  end

  local function current_list_width()
    if picker_ref and picker_ref.list and picker_ref.list.win and vim.api.nvim_win_is_valid(picker_ref.list.win.win) then
      return math.max(60, vim.api.nvim_win_get_width(picker_ref.list.win.win) - 2)
    end
    return math.max(80, math.floor(vim.o.columns * 0.88) - 4)
  end

  local function update_chrome()
    if not (picker_ref and not picker_ref.closed) then
      return
    end
    local title = resolve_title()
    pcall(function()
      picker_ref.title = title
      picker_ref:update_titles()
    end)
    if picker_ref.list and picker_ref.list.win and vim.api.nvim_win_is_valid(picker_ref.list.win.win) then
      local widths = M.compute_widths(columns, current_list_width())
      vim.wo[picker_ref.list.win.win].winbar = M.format_header(columns, widths, sort_state, resolve_winbar_right())
    end
  end

  function ctrl.list_win()
    if picker_ref and picker_ref.list and picker_ref.list.win and vim.api.nvim_win_is_valid(picker_ref.list.win.win) then
      return picker_ref.list.win.win
    end
    return vim.api.nvim_get_current_win()
  end

  function ctrl.is_open()
    return picker_ref ~= nil and not picker_ref.closed
  end

  function ctrl.current_row()
    if not ctrl.is_open() then
      return nil
    end
    local item = picker_ref:current()
    return item and item.row or nil
  end

  function ctrl.sort_state()
    return sort_state
  end

  function ctrl.set_sort(col_id, desc)
    if sort_state.id == col_id and desc == nil then
      sort_state.desc = not sort_state.desc
    else
      local col_def
      for _, c in ipairs(columns) do
        if c.id == col_id then
          col_def = c
          break
        end
      end
      sort_state.id = col_id
      if desc ~= nil then
        sort_state.desc = desc
      else
        sort_state.desc = col_def and col_def.default_desc == true or false
      end
    end
    ctrl.refresh()
  end

  function ctrl.open_sort_menu()
    local choices = {}
    for i, col in ipairs(columns) do
      local arrow = ''
      if sort_state.id == col.id then
        arrow = sort_state.desc and ' (currently ↓, flip to ↑)' or ' (currently ↑, flip to ↓)'
      end
      table.insert(choices, {
        id = col.id,
        label = ('[%d] %s%s'):format(i, col.label or col.id, arrow),
      })
    end
    vim.ui.select(choices, {
      prompt = 'Sort by column',
      format_item = function(it)
        return it.label
      end,
    }, function(choice)
      if choice then
        ctrl.set_sort(choice.id)
      end
    end)
  end

  function ctrl.refresh(focus_id)
    if not ctrl.is_open() then
      return
    end
    update_chrome()
    picker_ref:find({
      refresh = true,
      on_done = function()
        if not focus_id then
          return
        end
        vim.schedule(function()
          if not ctrl.is_open() then
            return
          end
          for item, idx in picker_ref:iter() do
            if item.row and item.row.id == focus_id then
              picker_ref.list:view(idx, nil, true)
              break
            end
          end
        end)
      end,
    })
  end

  function ctrl.close(leave_focus)
    if leave_focus then
      keep_focus_elsewhere = true
    end
    if ctrl.is_open() then
      picker_ref:close()
    end
  end

  local actions = {
    tp_back = function()
      if opts.on_back and opts.on_back(ctrl) then
        return
      end
      ctrl.close(false)
    end,
    tp_search_enter = function(picker)
      if opts.on_search_enter then
        opts.on_search_enter(ctrl)
      end
      picker:focus('input')
    end,
    tp_search_exit = function(picker)
      pcall(function()
        picker.input:set('', '')
      end)
      if opts.on_search_exit then
        opts.on_search_exit(ctrl)
      end
      picker:focus('list')
    end,
    tp_sort_menu = function()
      ctrl.open_sort_menu()
    end,
  }

  local list_keys = {
    ['l'] = 'confirm',
    ['<M-l>'] = 'confirm',
    ['h'] = 'tp_back',
    ['<M-h>'] = 'tp_back',
    ['/'] = 'tp_search_enter',
    ['i'] = 'tp_search_enter',
    ['s'] = 'tp_sort_menu',
  }

  for i, col in ipairs(columns) do
    if i <= 9 then
      local act = 'tp_sort_' .. tostring(i)
      actions[act] = function()
        ctrl.set_sort(col.id)
      end
      list_keys[tostring(i)] = act
    end
  end

  for name, fn in pairs(opts.actions or {}) do
    actions[name] = function(_, item)
      fn(ctrl, item and item.row or nil)
    end
  end
  for k, act in pairs(opts.keys or {}) do
    list_keys[k] = act
  end

  picker_ref = Snacks.picker.pick({
    source = opts.source or 'aws_table_picker',
    title = resolve_title(),
    focus = 'list',
    preview = false,
    layout = {
      preview = false,
      layout = {
        box = 'vertical',
        width = 0.88,
        min_width = 84,
        height = 0.84,
        border = 'rounded',
        title = '{title} {live} {flags}',
        title_pos = 'center',
        { win = 'input', height = 1, border = 'bottom' },
        { win = 'list', border = 'none' },
      },
    },
    finder = function()
      local raw = opts.get_rows() or {}
      local sorted = M.sort_rows(raw, columns, sort_state, opts.pin_top)
      local widths = M.compute_widths(columns, current_list_width())
      local items = {}
      for i, row in ipairs(sorted) do
        local chunks, text = M.format_row(row, columns, widths)
        table.insert(items, {
          idx = i,
          text = text,
          chunks = chunks,
          row = row,
        })
      end
      return items
    end,
    format = function(item)
      return item.chunks
    end,
    on_show = function()
      update_chrome()
      vim.schedule(update_chrome)
    end,
    on_close = function()
      if not keep_focus_elsewhere and opts.on_close then
        opts.on_close()
      end
    end,
    confirm = function(_, item)
      if opts.on_confirm then
        opts.on_confirm(ctrl, item and item.row or nil)
      end
    end,
    actions = actions,
    win = {
      input = {
        keys = {
          ['<Esc>'] = { 'tp_search_exit', mode = { 'i', 'n' } },
          ['<M-j>'] = { 'list_down', mode = { 'i', 'n' } },
          ['<M-k>'] = { 'list_up', mode = { 'i', 'n' } },
          ['<M-l>'] = { 'confirm', mode = { 'i', 'n' } },
          ['<M-h>'] = { 'tp_back', mode = { 'i', 'n' } },
        },
      },
      list = {
        keys = list_keys,
      },
    },
  })

  return ctrl
end

return M
