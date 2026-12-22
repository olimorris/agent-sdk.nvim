--=============================================================================
-- Turns the docs site's MDX pages into Markdown that panvimdoc can read. The
-- pages and their order come from docs.json, less the ones in SKIP
--=============================================================================
local pandoc = _G.pandoc

local PROJECT = "agentsdk"
local SITE = "https://agentsdk.olimorris.dev"

-- Help is for looking things up, so what's read once stays on the site. An entry is a group in
-- docs.json, a page, or a page's `##` section
local SKIP = {
  ["Build a plugin"] = true,
  ["Walkthroughs"] = true,
  ["configure/supported"] = true,
  ["index#what-you-can-build"] = true,
  ["index#where-to-start"] = true,
  ["index#why-use-it"] = true,
  ["reference/acp"] = true,
  ["reference/mcp"] = true,
  ["transports#a-short-history"] = true,
}

---@param path string
---@return string
local function read(path)
  local file = assert(io.open(path, "r"), "Cannot open " .. path)
  local text = file:read("*a")
  file:close()
  return text
end

---The anchor Mintlify gives a heading
---@param heading string
---@return string
local function slug(heading)
  return (heading:lower():gsub("[^%w%s_-]", ""):gsub("%s", "-"))
end

---The tag panvimdoc gives a heading, without the project's name
---@param heading string
---@return string
local function tag(heading)
  return (heading:gsub("`", ""):lower():gsub("%s", "-"))
end

---Call back with each line, and whether it's inside a code fence
---@param text string
---@param callback fun(line: string, in_code: boolean)
local function each_line(text, callback)
  local fence
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local ticks = line:match("^%s*(```+)")
    local was_open = fence ~= nil
    if ticks and not fence then
      fence = ticks
    elseif ticks and #ticks >= #fence and line:match("^%s*`+%s*$") then
      fence = nil
    end
    callback(line, was_open or ticks ~= nil)
  end
end

---@param route string
---@return { anchors: table<string, boolean>, body: string, tags: table<string, string>, title: string }
local function load_page(route)
  local path = "doc/" .. route .. ".mdx"
  local front, body = read(path):match("^%-%-%-\n(.-)\n%-%-%-\n(.*)$")
  assert(front, path .. " has no front matter")
  local title = front:match('sidebarTitle: "(.-)"') or front:match('title: "(.-)"')

  -- Only pages and their `##` sections get a tag, so a deeper heading uses its section's
  local tags = { [""] = tag(title) }
  local anchors, kept = { [""] = true }, {}
  local section, skipping
  each_line(body, function(line, in_code)
    local level, heading = line:match("^(#+)%s+(.+)$")
    if level and not in_code then
      if #level == 2 then
        section = tag(title) .. "-" .. tag(heading)
        skipping = SKIP[route .. "#" .. slug(heading)]
      end
      anchors[slug(heading)] = true
      tags[slug(heading)] = not skipping and section or nil
    end
    if not skipping then
      table.insert(kept, line)
    end
  end)
  return { anchors = anchors, body = table.concat(kept, "\n"), tags = tags, title = title }
end

---@param line string
---@param name string
---@return string|nil
local function attribute(line, name)
  return line:match(name .. '="(.-)"')
end

---Replace the components with plain Markdown, and links to pages with their tags or web addresses
---@param opts { page: table, pages: table<string, table>, redirects: table<string, string>, route: string }
---@return string
local function to_markdown(opts)
  local page, pages, redirects, route = opts.page, opts.pages, opts.redirects, opts.route

  local function link(target)
    local to, anchor = (redirects[target] or target):match("^([^#]*)#?(.*)$")
    local found = pages[to == "" and route or to:sub(2)]
    if not found or not found.anchors[anchor] then
      io.stderr:write(("%s links to %s, which doesn't exist\n"):format(route, target))
    elseif not found.skipped and found.tags[anchor] then
      return "](#" .. PROJECT .. "-" .. found.tags[anchor] .. ")"
    end
    return "](" .. SITE .. (to == "" and "/" .. route or to) .. (anchor ~= "" and "#" .. anchor or "") .. ")"
  end

  local out, depth, level = { "# " .. page.title, "" }, 0, 1
  each_line(page.body, function(line, in_code)
    -- A component's content is indented to match it, which Markdown reads as code
    local indent = math.min(#line:match("^ *"), depth * 2)
    local text = line:sub(indent + 1)
    local closing, component = text:match("^ *<(/?)(%u%a*)")
    if in_code or not component then
      if in_code then
        return table.insert(out, text)
      end
      local hashes = text:match("^(#+)%s")
      level = hashes and #hashes or level
      return table.insert(out, (text:gsub("%]%(([/#][^)]*)%)", link)))
    end

    if closing == "/" then
      depth = depth - 1
      return table.insert(out, component == "Prompt" and "```" or "")
    end
    depth = depth + 1
    table.insert(out, "")
    local title = attribute(text, "title")
    if component == "Step" then
      table.insert(out, ("#"):rep(level + 1) .. " " .. title)
    elseif component == "Card" and attribute(text, "href") then
      table.insert(out, ("**[%s%s**"):format(title, link(attribute(text, "href"))))
    elseif component == "Prompt" then
      table.insert(out, "```text")
    elseif component == "Note" or component == "Warning" then
      table.insert(out, "**" .. component .. ":**")
    elseif title then
      table.insert(out, "**" .. title .. "**")
    end
    if component ~= "Prompt" then
      table.insert(out, "")
    end
  end)
  return table.concat(out, "\n")
end

---Swap docs.json for its pages, which include-files then reads from the mediabag
local function include(block)
  if not block.classes:includes("include") then
    return
  end
  local docs = pandoc.json.decode(read(block.text), false)
  local pages, routes = {}, {}
  for _, group in ipairs(docs.navigation.groups) do
    for _, route in ipairs(group.pages) do
      pages[route] = load_page(route)
      pages[route].skipped = SKIP[group.group] or SKIP[route]
      if not pages[route].skipped then
        table.insert(routes, route)
      end
    end
  end

  local redirects = {}
  for _, redirect in ipairs(docs.redirects or {}) do
    redirects[redirect.source] = redirect.destination
  end

  local paths = {}
  for _, route in ipairs(routes) do
    local path = "doc/" .. route .. ".mdx"
    pandoc.mediabag.insert(
      path,
      "text/markdown",
      to_markdown({
        page = pages[route],
        pages = pages,
        redirects = redirects,
        route = route,
      })
    )
    table.insert(paths, path)
  end
  block.text = table.concat(paths, "\n")
  return block
end

return { { CodeBlock = include } }
