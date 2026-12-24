-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english/cotereader).
-- JSON API site: catalog/search/meta are /api/novels*, chapters are whole
-- volumes (canonical cache JSON, volume API JSON, or per-chapter JSON for
-- the ORV/World webnovels). Chapter URLs point straight at those JSON
-- endpoints, so getChapterText receives the JSON as its "html" argument.
id       = "cotereader"
name     = "COTE Reader"
version  = "1.0.0"
baseUrl  = "https://cote-reader.me"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/cotereader.png"

local libErr = nil
local HAS_LIBS = type(require_lib) == "function"
local function tryLib(n)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, n)
    if not ok then libErr = tostring(res) return nil end
    return res
end
local CATLIB = tryLib("catalog") or {
    nextIndex = function(index) return (index or 0) + 1 end,
    hasNextPage = function(items) return type(items) == "table" and #items > 0 end,
}

local function absUrl(href)
    if not href or href == "" then return "" end
    if string_starts_with(href, "http") then return href end
    if string_starts_with(href, "//") then return "https:" .. href end
    return url_resolve(baseUrl, href)
end

-- Numeric ids the site also serves under a canonical slug (from the TS port).
local ALIAS = {
    ["4557"] = "cote", ["3336"] = "mushoku-tensei", ["3486"] = "bunny-girl",
    ["1014"] = "monogatari", ["3343"] = "rezero", ["6547"] = "eightysix",
    ["3580"] = "tensura", ["3768"] = "apothecary-diaries", ["10839"] = "lotm",
    ["200298"] = "2958",
}
-- Series whose volumes live in the static cache instead of the volume API.
local CANONICAL = {
    cote = true, lotm = true, rezero = true, ["bunny-girl"] = true,
    ["mushoku-tensei"] = true, orv = true, world = true,
    ["reverend-insanity"] = true, ["apothecary-diaries"] = true,
    tensura = true, tbate = true, eightysix = true, monogatari = true,
}

local _jsonCache = {}
local function fetchJson(url, fresh)
    if not fresh and _jsonCache[url] then return _jsonCache[url] end
    local r = http_get(url)
    if not r.success or not r.body or r.body == "" then return nil end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" then return nil end
    if not fresh then _jsonCache[url] = data end
    return data
end

local function bookId(bookUrl)
    local raw = tostring(bookUrl or ""):match("/novel/([^/?#]+)")
        or tostring(bookUrl or ""):match("([^/?#]+)$")
    if not raw then return nil end
    return ALIAS[raw] or raw
end

local function fetchMeta(bookUrl, fresh)
    local id = bookId(bookUrl)
    if not id then return nil, nil end
    return fetchJson(baseUrl .. "/api/novels/" .. id, fresh), id
end

local function parseItems(data)
    local items, seenPath, seenTitle = {}, {}, {}
    local raw = (data and type(data.items) == "table") and data.items or {}
    for _, novel in ipairs(raw) do
        if type(novel) == "table" and novel.id and novel.title then
            local targetId = ALIAS[tostring(novel.id)] or tostring(novel.id)
            local norm = tostring(novel.title):lower():gsub("[^a-z0-9]", "")
            if not seenPath[targetId] and not seenTitle[norm] then
                seenPath[targetId] = true
                seenTitle[norm] = true
                table.insert(items, {
                    title = tostring(novel.title),
                    url = baseUrl .. "/novel/" .. targetId,
                    cover = absUrl(novel.cover),
                })
            end
        end
    end
    return items, #raw
end

local function catalogPage(url)
    local data = fetchJson(url, true)
    if not data then return { items = {}, hasNext = false } end
    local items, rawCount = parseItems(data)
    return { items = items, hasNext = rawCount >= 20 }
end

function getCatalogList(index)
    return catalogPage(baseUrl .. "/api/novels?page=" .. CATLIB.nextIndex(index) .. "&limit=20")
end

function getCatalogSearch(index, query)
    return catalogPage(baseUrl .. "/api/novels?q=" .. url_encode(query)
        .. "&page=" .. CATLIB.nextIndex(index) .. "&limit=20")
end

function getBookTitle(bookUrl)
    local data = fetchMeta(bookUrl)
    return data and data.title or nil
end

function getBookCoverImageUrl(bookUrl)
    local data = fetchMeta(bookUrl)
    local cover = data and absUrl(data.cover) or ""
    return cover ~= "" and cover or nil
end

function getBookDescription(bookUrl)
    local data = fetchMeta(bookUrl)
    return data and data.description or nil
end

function getBookAuthor(bookUrl)
    local data = fetchMeta(bookUrl)
    return data and data.author or nil
end

function getBookGenres(bookUrl)
    local data = fetchMeta(bookUrl)
    if not data then return {} end
    local src = type(data.tags) == "table" and data.tags or data.genres
    local genres = {}
    if type(src) == "table" then
        for _, g in ipairs(src) do
            if type(g) == "string" and string_trim(g) ~= "" then
                table.insert(genres, string_trim(g))
            end
        end
    end
    return genres
end

function getBookStatus(bookUrl)
    -- The TS port reports every series as ongoing; the API has no status.
    return fetchMeta(bookUrl) and "Ongoing" or nil
end

-- ORV/World keep a per-chapter summary file instead of volumes.
local function summaryChapters(id)
    local summary = fetchJson(baseUrl .. "/assets/" .. id .. "/summary.json", true)
    if not summary then return nil end
    local chapters = {}
    for _, key in ipairs({ "mainChapters", "contChapters", "sideChapters" }) do
        if type(summary[key]) == "table" then
            for _, ch in ipairs(summary[key]) do
                if type(ch) == "table" and ch.id then
                    table.insert(chapters, {
                        title = tostring(ch.title or ch.id),
                        url = baseUrl .. "/assets/" .. id .. "/chapters/" .. tostring(ch.id) .. ".json",
                    })
                end
            end
        end
    end
    return #chapters > 0 and chapters or nil
end

function getChapterList(bookUrl)
    local data, id = fetchMeta(bookUrl)
    if not data or not id then return {} end
    if id == "orv" or id == "world" then
        local chapters = summaryChapters(id)
        if chapters then return chapters end
    end
    local chapters = {}
    local volumes = type(data.volumes) == "table" and data.volumes or {}
    for i, volume in ipairs(volumes) do
        if type(volume) == "table" and volume.id then
            local url
            if CANONICAL[id:lower()] then
                url = baseUrl .. "/assets/cache/" .. id .. "/" .. tostring(volume.id) .. ".json"
            else
                url = baseUrl .. "/api/novels/" .. id .. "/volume/" .. tostring(volume.id)
            end
            table.insert(chapters, {
                title = string.format("Vol. %02d: %s", i, tostring(volume.title or ("Volume " .. i))),
                url = url,
            })
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local data, id = fetchMeta(bookUrl, true)
    if not data or not id then return nil end
    if id == "orv" or id == "world" then
        local chapters = summaryChapters(id)
        if chapters then return id .. ":" .. #chapters .. ":" .. chapters[#chapters].url end
    end
    local volumes = type(data.volumes) == "table" and data.volumes or {}
    local last = volumes[#volumes]
    return id .. ":" .. #volumes .. ":" .. tostring(last and last.id or "")
end

local function htmlToText(html)
    if not html or html == "" then return "" end
    local fixed = tostring(html):gsub("src=\"(/assets/[^\"]+)\"", "src=\"" .. baseUrl .. "%1\"")
    local cleaned = html_remove(fixed, "script", "style", "ins", "noscript", "iframe")
    return string_trim(html_text(cleaned))
end

-- JSON objects keyed by chapter number: keys may arrive as strings or
-- numbers depending on the engine's parser, so collect and sort numerically.
local function sortedEntries(obj)
    local entries = {}
    if type(obj) ~= "table" then return entries end
    for k, v in pairs(obj) do
        if type(v) == "table" then
            table.insert(entries, { key = k, num = tonumber(k) or 0, value = v })
        end
    end
    table.sort(entries, function(a, b)
        if a.num ~= b.num then return a.num < b.num end
        return tostring(a.key) < tostring(b.key)
    end)
    return entries
end

local function volumeText(data)
    -- Volume API shape: { toc = {{title, chapterIndex}}, chapters = {n = {...}} }
    if type(data.chapters) == "table" then
        local parts = {}
        if type(data.toc) == "table" and #data.toc > 0 then
            for _, item in ipairs(data.toc) do
                local ch = data.chapters[item.chapterIndex]
                    or data.chapters[tostring(item.chapterIndex)]
                local text = ch and htmlToText(ch.content) or ""
                if text ~= "" then
                    table.insert(parts, tostring(item.title or "") .. "\n\n" .. text)
                end
            end
        else
            for _, entry in ipairs(sortedEntries(data.chapters)) do
                local text = htmlToText(entry.value.content)
                if text ~= "" then
                    local title = entry.value.title
                    table.insert(parts, title and (tostring(title) .. "\n\n" .. text) or text)
                end
            end
        end
        return table.concat(parts, "\n\n")
    end
    -- Canonical cache shape: { n = { title, content }, ... }
    local parts = {}
    for _, entry in ipairs(sortedEntries(data)) do
        local text = htmlToText(entry.value.content)
        if text ~= "" then
            local title = entry.value.title or ("Chapter " .. tostring(entry.key))
            table.insert(parts, tostring(title) .. "\n\n" .. text)
        end
    end
    return table.concat(parts, "\n\n")
end

function getChapterText(html, url)
    local data = nil
    if html and html ~= "" then
        local ok, parsed = pcall(json_parse, html)
        if ok and type(parsed) == "table" then data = parsed end
    end
    if not data and url and url ~= "" then
        data = fetchJson(url, true)
    end
    if not data then return "" end
    -- Per-chapter JSON (ORV/World): { contentHtml } or { content }
    if data.contentHtml or data.content then
        return htmlToText(data.contentHtml or data.content)
    end
    return volumeText(data)
end

function getFilterList()
    return {
        { type = "select", key = "tag", label = "Genre / Tag", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "Action", label = "Action" },
            { value = "Adventure", label = "Adventure" }, { value = "Comedy", label = "Comedy" },
            { value = "Dark Fantasy", label = "Dark Fantasy" }, { value = "Drama", label = "Drama" },
            { value = "Fantasy", label = "Fantasy" }, { value = "Historical", label = "Historical" },
            { value = "Isekai", label = "Isekai" }, { value = "Mystery", label = "Mystery" },
            { value = "Psychological", label = "Psychological" }, { value = "Romance", label = "Romance" },
            { value = "School", label = "School" }, { value = "Sci-Fi", label = "Sci-Fi" },
            { value = "Slice of Life", label = "Slice of Life" },
            { value = "Supernatural", label = "Supernatural" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local url = baseUrl .. "/api/novels?page=" .. CATLIB.nextIndex(index) .. "&limit=20"
    local tag = filters and filters["tag"] or ""
    if tag ~= "" then url = url .. "&tag=" .. url_encode(tag) end
    return catalogPage(url)
end
