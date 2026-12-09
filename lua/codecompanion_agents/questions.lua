-- Answers an agent's `elicitation/create` (Claude's AskUserQuestion, OpenCode/agy/Codex questions) with
-- popups: a select per choice field (multi-select loops until Done), an input for free text.
-- `<key>_custom` fields (Claude's per-question "Other" box) are offered as "Type my own answer".
-- init.lua routes the request here; tests/modules.sh drives it with scripted popups.
local M = {}

-- params: the request's params; reply(result) gets what to send back to the agent
function M.answer(params, reply)
  if params.mode == "url" then
    return vim.ui.select(
      { "Open " .. tostring(params.url), "Cancel" },
      { prompt = params.message or "Agent" },
      function(_, i)
        if i == 1 then
          vim.ui.open(params.url)
        end
        reply({ action = i == 1 and "accept" or "cancel" })
      end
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
  local function own_answer(key, value, on_done)
    vim.ui.input({ prompt = "Your answer: " }, function(text)
      if text and text ~= "" then
        local custom = props[key .. "_custom"] and key .. "_custom"
        content[custom or key] = text
        if value ~= nil and custom then
          content[key] = value
        end
      end
      on_done()
    end)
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
    local list = prop.type == "array" and prop.items or prop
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
      return vim.ui.input({ prompt = prompt .. " " }, function(text)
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
    end

    local function label(o)
      return o.label .. ((o.desc and o.desc ~= o.label) and ("  — " .. o.desc) or "")
    end
    if prop.type ~= "array" then
      local items = vim.list_extend({}, options)
      if custom then
        table.insert(items, { own = true, label = "✎ Type my own answer" })
      end
      return vim.ui.select(items, { prompt = prompt, format_item = label }, function(choice)
        if not choice then
          return reply({ action = "cancel" })
        end
        if choice.own then
          return own_answer(key, nil, ask)
        end
        content[key] = choice.value
        ask()
      end)
    end

    local picked = {}
    local function pick()
      local items = {}
      for _, o in ipairs(options) do
        table.insert(items, { option = o, label = (picked[o] and "[x] " or "[ ] ") .. o.label, desc = o.desc })
      end
      if custom then
        table.insert(items, { own = true, label = "✎ Type my own answer" })
      end
      table.insert(items, { done = true, label = "✔ Done" })
      vim.ui.select(items, { prompt = prompt .. " (pick several, then Done)", format_item = label }, function(choice)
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
          return own_answer(key, values, ask)
        end
        ask()
      end)
    end
    pick()
  end
  ask()
end

return M
