-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
id       = "dragonholic"
name     = "Dragonholic"
version  = "1.0.1"
baseUrl  = "https://dragonholictranslations.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/dragonholic.png"

local libErr = nil
local HAS_LIBS = type(require_lib) == "function"
local function tryLib(n)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, n)
    if not ok then libErr = tostring(res) return nil end
    return res
end
local CATLIB = tryLib("catalog")

local function absUrl(href)
    if not href or href == "" then return "" end
    if string_starts_with(href, "http") then return href end
    if string_starts_with(href, "//") then return "https:" .. href end
    return url_resolve(baseUrl, href)
end

local _pageCache = {}
local function fetchPage(url)
    if _pageCache[url] then return _pageCache[url] end
    local r = http_get(url)
    if r.success then _pageCache[url] = r.body return r.body end
    return nil
end

local function cleanText(html, selectors)
    local cleaned = html_remove(html, "script", "style", "ins", "noscript", "iframe",
        ".ads", ".advertisement", ".ad-container", "[data-lumina-ad-code]")
    for _, sel in ipairs(selectors) do
        local el = html_select_first(cleaned, sel)
        if el then
            local text = string_trim(html_text(el.html))
            if text ~= "" then return text end
        end
    end
    return ""
end

local function utf8Char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000),
        0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local function decodeEntities(text)
    if not text then return "" end
    text = text:gsub("&#(%d+);", function(n) return utf8Char(tonumber(n) or 63) end)
    text = text:gsub("&#x([%da-fA-F]+);", function(n) return utf8Char(tonumber(n, 16) or 63) end)
    text = text:gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&#039;", "'")
        :gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " "):gsub("&amp;", "&")
    -- zero-width spaces are sprinkled through titles/subtitles
    text = text:gsub("\226\128\139", "")
    return text
end

local function seriesSlug(url)
    return url and url:match("/series/([^/%?#]+)") or nil
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/"
    if page > 1 then url = baseUrl .. "/?updates_page=" .. page end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items, seen = {}, {}
    for _, card in ipairs(html_select(r.body, "[data-latest-updates-content] div.rounded-lg")) do
        local a = html_select_first(card.html, "h3 a")
        local slug = a and seriesSlug(a.href) or nil
        if slug and not seen[slug] then
            seen[slug] = true
            table.insert(items, {
                title = string_clean(decodeEntities(a.text)),
                url = baseUrl .. "/series/" .. slug .. "/",
                cover = absUrl(html_attr(card.html, "img", "src")),
            })
        end
    end
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local r = http_get(baseUrl .. "/api/search?q=" .. url_encode(query), {
        headers = {
            ["Accept"] = "application/json",
            ["X-Requested-With"] = "XMLHttpRequest",
        },
    })
    if not r.success then return { items = {}, hasNext = false } end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" or type(data.results) ~= "table" then
        return { items = {}, hasNext = false }
    end
    local items, seen = {}, {}
    for _, item in ipairs(data.results) do
        local slug = type(item) == "table" and seriesSlug(item.url or "") or nil
        if slug and item.title and not seen[slug] then
            seen[slug] = true
            table.insert(items, {
                title = string_clean(decodeEntities(item.title)),
                url = baseUrl .. "/series/" .. slug .. "/",
                cover = absUrl(item.thumbnail or ""),
            })
        end
    end
    return { items = items, hasNext = false }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "h1")
    return el and string_clean(decodeEntities(el.text)) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = html_attr(body, "[x-data='coverModal()'] img", "src")
    if src == "" then src = html_attr(body, "meta[property='og:image']", "content") end
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "a[href*='/author/']")
    if not el then return nil end
    local author = string_clean(decodeEntities(el.text))
    return author ~= "" and author or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local parts = {}
    for _, p in ipairs(html_select(body, "[x-ref='synopsis'] p")) do
        local text = string_clean(decodeEntities(p.text))
        if text ~= "" and text:lower() ~= "synopsis" and text:lower() ~= "synopsis:" then
            table.insert(parts, text)
        end
    end
    return #parts > 0 and table.concat(parts, "\n\n") or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres, seen = {}, {}
    for _, a in ipairs(html_select(body, "a[href*='/genre/']")) do
        local g = string_clean(a.text)
        if g ~= "" and not seen[g] then
            seen[g] = true
            table.insert(genres, g)
        end
    end
    return genres
end

function getBookRating(bookUrl)
    return nil
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    for _, pill in ipairs(html_select(body, "div.rounded-full")) do
        local text = string_clean(pill.text):lower()
        if text:find("ongoing", 1, true) then return "Ongoing" end
        if text:find("completed", 1, true) then return "Completed" end
        if text:find("hiatus", 1, true) then return "Hiatus" end
        if text:find("cancelled", 1, true) then return "Cancelled" end
        if text:find("dropped", 1, true) then return "Dropped" end
    end
    return nil
end

local function fetchChapters(bookUrl)
    local slug = seriesSlug(bookUrl)
    local body = fetchPage(bookUrl)
    if not slug or not body then return {} end
    local seriesId = body:match("seriesId:%s*(%d+)")
    if not seriesId then return {} end
    local r = http_get(baseUrl .. "/api/chapters?series_id=" .. seriesId
        .. "&load_all=1&sort_order=asc", {
        headers = {
            ["Accept"] = "application/json",
            ["X-Requested-With"] = "XMLHttpRequest",
        },
    })
    if not r.success then return {} end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" then return {} end
    local list = (type(data.data) == "table" and data.data.chapters) or data.chapters
    if type(list) ~= "table" then return {} end
    local chapters = {}
    for _, item in ipairs(list) do
        if type(item) == "table" and item.slug then
            local heading = string_clean(decodeEntities(item.heading or item.name or ""))
            local subtitle = string_clean(decodeEntities(item.subtitle or ""))
            local title = heading
            if subtitle ~= "" then
                title = title ~= "" and (title .. " - " .. subtitle) or subtitle
            end
            if title == "" then title = item.slug end
            if item.is_premium then title = "🔒 " .. title end
            table.insert(chapters, {
                title = title,
                url = baseUrl .. "/series/" .. slug .. "/" .. item.slug .. "/",
            })
        end
    end
    return chapters
end

function getChapterList(bookUrl)
    return fetchChapters(bookUrl)
end

function getChapterListHash(bookUrl)
    local chapters = fetchChapters(bookUrl)
    if #chapters == 0 then return nil end
    return #chapters .. ":" .. chapters[#chapters].title
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    return cleanText(html, { ".chapter-content", "article" })
end
