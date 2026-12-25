-- Reads a usage-limit error from an AI agent (used by init.lua to send "continue"
-- after the reset). Plain Lua (os.date/os.time only), so tests/modules.sh runs it without Neovim.
-- The reset is read as local time: Claude's "...limit · resets 7pm (Asia/Manila)", "resets Dec 9,
-- 3am" or, for next year, "resets Jan 2, 2027, 3am"; Codex's "...usage limit... try again at 3:45 PM."
-- or "try again at Dec 10th, 2026 3:45 PM.".
local M = {}

local MONTHS =
  { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }

-- seconds from `now` until the reset the error names, or nil when it names none
function M.reset_in(text, now)
  local s = text:lower()
  local when = s:match("limit.-resets%s+([^%(]-)%s*%(")
    or s:match("limit.-resets%s+(.-)%s*$")
    or s:match("limit.-try again at%s+(.-)%.?%s*$")
  if not when then
    return nil
  end
  local mon, day, rest = when:match("^(%a+)%s+(%d%d?)%a*,%s*(.*)$") -- a date first: "dec 10th, 2026 3:45 pm"
  local year = rest and rest:match("^(%d%d%d%d),?%s")
  if year then
    rest = rest:gsub("^%d+,?%s+", "")
  end
  local h, m, ampm = (rest or when):match("^(%d%d?):?(%d*)%s*([ap]m)$")
  if not h or (mon and not MONTHS[mon:sub(1, 3)]) then
    return nil
  end
  local t = os.date("*t", now)
  t.isdst = nil -- let os.time work out DST for the reset time, not copy today's (an hour off across a change)
  t.hour, t.min, t.sec = tonumber(h) % 12 + (ampm == "pm" and 12 or 0), tonumber(m) or 0, 0
  if not mon then
    local wait = (os.time(t) - now) % 86400 -- a time already past today means tomorrow
    return wait > 86400 - 600 and 0 or wait -- but one just past (under 10 min) is that reset: try now
  end
  t.month, t.day, t.year = MONTHS[mon:sub(1, 3)], tonumber(day), tonumber(year) or t.year
  local at = os.time(t)
  if not year and at < now - 86400 then -- "Jan 2" read in December is next year's
    t.year = t.year + 1
    at = os.time(t)
  end
  return math.max(at - now, 0)
end

-- a usage-limit error, with or without a reset time in it (agy's "You have exhausted your quota on
-- this model." gives none)
function M.is_limit(text)
  local s = text:lower()
  return (
    s:find("hit your .*limit")
    or s:find("usage limit")
    or s:find("limit.-resets")
    or s:find("out of quota")
    or s:find("exhausted your quota")
  ) ~= nil
end

return M
