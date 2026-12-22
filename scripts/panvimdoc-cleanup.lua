-- Adapted from CodeCompanion's scripts/panvimdoc-cleanup.lua
local pandoc = _G.pandoc

local M = {}

local QUOTES = {
  ["\226\128\152"] = "'",
  ["\226\128\153"] = "'",
  ["\226\128\156"] = '"',
  ["\226\128\157"] = '"',
  ["\194\160"] = " ",
}

---Keep a link's words, and follow them with the help tag
function M.Link(el)
  local tag = el.target:match("^#(.+)$")
  if not tag then
    return el
  end
  el.content:extend({ pandoc.Space(), pandoc.Str("(|" .. pandoc.text.lower(tag) .. "|)") })
  return el.content
end

function M.Str(el)
  for from, to in pairs(QUOTES) do
    el.text = el.text:gsub(from, to)
  end
  return el
end

return { M }
