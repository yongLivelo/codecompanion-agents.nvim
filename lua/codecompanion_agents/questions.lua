-- Answers an agent's `elicitation/create` (Claude's AskUserQuestion, OpenCode/agy/Codex questions) with
-- popups: a select per choice field (multi-select loops until Done), an input for free text.
-- `<key>_custom` fields (Claude's per-question "Other" box) are offered as "Type my own answer".
-- init.lua routes the request here; tests/modules.sh drives it with scripted popups.
local M = {}

-- vim.ui popups draw the prompt as a one-line title cut at the popup's width: while one is open,
-- show a long question (and long choices) in full, wrapped, in a float at the bottom of the screen
local function long(text)
  return vim.api.nvim_strwidth(text) > 50 or text:find("\n") ~= nil
end

-- the popup's title: a long question's start (the float shows all of it)
local function title(text)
  if not long(text) then
    return text
  end
  local short = vim.fn.strcharpart(text:match("[^\n]*"), 0, 45)
  while vim.api.nvim_strwidth(short) > 45 do
    short = vim.fn.strcharpart(short, 0, vim.fn.strchars(short) - 1)
  end
  return short .. "…"
end

-- opens the float for a long question; returns its closer
local function show_question(text)
  if not long(text) then
    return function() end
  end
  local width = math.max(math.min(100, vim.o.columns - 4), 1)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
  vim.bo[buf].bufhidden = "wipe"
  local win = vim.api.nvim_open_win(buf, false, {
    relative = "editor",
    anchor = "SW",
    row = vim.o.lines - 2, -- above the statusline and command line
    col = math.floor((vim.o.columns - width - 2) / 2),
    width = width,
    height = 1,
    style = "minimal",
    border = "rounded",
    title = " Question ",
    title_pos = "center",
    focusable = false,
    -- default zindex: the picker, opened after it, draws on top, so a tall float never hides it
    noautocmd = true,
  })
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  local rows = vim.api.nvim_win_text_height(win, {}).all
  vim.api.nvim_win_set_height(win, math.max(math.min(rows, vim.o.lines - 4), 1))
  return function()
    pcall(vim.api.nvim_win_close, win, true)
  end
end

-- shows `question` now; the returned popup callback closes it before running on_choice
local function with_question(question, on_choice)
  local close = show_question(question)
  return function(...)
    close()
    return on_choice(...)
  end
end

local function option_lines(options, custom)
  local lines = {}
  for i, o in ipairs(options) do
    local line = ("  %d. %s"):format(i, o.label)
    if o.desc and o.desc ~= o.label then
      line = line .. " — " .. o.desc
    end
    table.insert(lines, line)
  end
  if custom then
    table.insert(lines, "  " .. (#lines + 1) .. ". Type my own answer")
  end
  return lines
end

-- the float's text: the question, plus every answer in full when the question or an answer is too
-- long for the picker
local function question_text(prompt, options, custom)
  local lines = option_lines(options, custom)
  local limit = math.max(math.floor(vim.o.columns * 0.5), 30)
  local cut = vim.iter(lines):any(function(line)
    return vim.api.nvim_strwidth(line) > limit or line:find("\n") ~= nil
  end)
  if #options == 0 or not (long(prompt) or cut) then
    return prompt
  end
  return table.concat(vim.list_extend({ prompt, "", "Answers:" }, lines), "\n")
end

-- JSON null (vim.NIL) anywhere in the request (a description, `required`…) reads as absent
local function drop_nulls(value)
  if type(value) == "table" then
    for k, v in pairs(value) do
      if v == vim.NIL then
        value[k] = nil
      else
        drop_nulls(v)
      end
    end
  end
  return value
end

-- params: the request's params; reply(result) gets what to send back to the agent
function M.answer(params, reply)
  params = type(params) == "table" and drop_nulls(params) or {}
  if type(params.message) ~= "string" then -- absent, or not text
    params.message = nil
  end
  if params.mode == "url" then
    return vim.ui.select(
      { "Open " .. tostring(params.url), "Cancel" },
      { prompt = title(params.message or "Agent") },
      with_question(params.message or "", function(_, i)
        if i == 1 then
          vim.ui.open(params.url)
        end
        reply({ action = i == 1 and "accept" or "cancel" })
      end)
    )
  end

  local schema = params.requestedSchema or {}
  local props = schema.properties or {}
  local required = {}
  for _, key in ipairs(schema.required or {}) do
    required[key] = true
  end
  local keys = vim.tbl_filter(function(key)
    return not (key:match("_custom$") and props[key:gsub("_custom$", "")])
  end, vim.tbl_keys(props))
  local function natural(key) -- JSON object order is lost in Lua: question_2 before question_10
    return (key:gsub("%d+", function(d)
      return ("%08d"):format(tonumber(d))
    end))
  end
  table.sort(keys, function(a, b)
    return natural(a) < natural(b)
  end)

  local content, index = vim.empty_dict(), 0 -- {} would go out as [] when every field is skipped
  local ask
  local function own_answer(key, value, question, on_done)
    vim.ui.input(
      { prompt = "Your answer: " },
      with_question(question, function(text)
        if text and text ~= "" then
          local custom = props[key .. "_custom"] and key .. "_custom"
          content[custom or key] = text
          if value ~= nil and custom then
            content[key] = value
          end
        end
        on_done()
      end)
    )
  end
  ask = function()
    index = index + 1
    local key = keys[index]
    if not key then
      return reply({ action = "accept", content = content })
    end
    local prop = props[key]
    local prompt = (prop.title and prop.title ~= "Other" and prop.title .. ": " or "")
      .. (prop.description or (#keys == 1 and params.message) or params.message or key)
    local list = prop.type == "array" and (prop.items or {}) or prop -- no items: asked as free text
    local options = {}
    for _, o in ipairs(list.oneOf or list.anyOf or {}) do
      table.insert(options, { value = o.const, label = o.title or tostring(o.const), desc = o.description })
    end
    for _, v in ipairs(list.enum or {}) do
      table.insert(options, { value = v, label = tostring(v) })
    end
    if prop.type == "boolean" then
      options = { { value = true, label = "Yes" }, { value = false, label = "No" } }
    end
    local custom = props[key .. "_custom"] ~= nil

    if #options == 0 then -- free text or number
      return vim.ui.input(
        { prompt = title(prompt) .. " " },
        with_question(prompt, function(text)
          if text == nil then
            return reply({ action = "cancel" })
          end
          local numeric = prop.type == "number" or prop.type == "integer"
          local value = numeric and tonumber(text) or (not numeric and text) or nil
          if text ~= "" and value ~= nil then
            content[key] = value
          elseif text ~= "" or required[key] then
            index = index - 1 -- not a number, or required and empty: ask again
          end
          ask()
        end)
      )
    end

    local function label(o)
      return o.label .. ((o.desc and o.desc ~= o.label) and ("  — " .. o.desc) or "")
    end
    if prop.type ~= "array" then
      local items = vim.list_extend({}, options)
      if custom then
        table.insert(items, { own = true, label = "✎ Type my own answer" })
      end
      local q = question_text(prompt, options, custom)
      return vim.ui.select(
        items,
        { prompt = title(prompt), format_item = label },
        with_question(q, function(choice)
          if not choice then
            return reply({ action = "cancel" })
          end
          if choice.own then
            return own_answer(key, nil, q, ask)
          end
          content[key] = choice.value
          ask()
        end)
      )
    end

    local picked = {}
    local q = question_text(prompt, options, custom)
    local function pick()
      local items = {}
      for _, o in ipairs(options) do
        table.insert(items, { option = o, label = (picked[o] and "[x] " or "[ ] ") .. o.label, desc = o.desc })
      end
      if custom then
        table.insert(items, { own = true, label = "✎ Type my own answer" })
      end
      table.insert(items, { done = true, label = "✔ Done" })
      vim.ui.select(
        items,
        { prompt = title(prompt) .. " (pick several, then Done)", format_item = label },
        with_question(q, function(choice)
          if not choice then
            return reply({ action = "cancel" })
          end
          if choice.option then
            picked[choice.option] = not picked[choice.option] or nil
            return pick()
          end
          local values = {}
          for _, o in ipairs(options) do
            if picked[o] then
              table.insert(values, o.value)
            end
          end
          content[key] = values
          if choice.own then
            return own_answer(key, values, q, ask)
          end
          ask()
        end)
      )
    end
    pick()
  end
  ask()
end

return M
