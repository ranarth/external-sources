-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "novelringan"
name     = "NovelRingan"
version  = "1.0.1"
baseUrl  = "https://novelringan.com"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/novelringan.png"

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
    local cleaned = html_remove(html, "script", "style", "ins", "noscript", "iframe", ".ads", ".advertisement")
    for _, sel in ipairs(selectors) do
        local el = html_select_first(cleaned, sel)
        if el then
            local text = string_trim(html_text(el.html))
            if text ~= "" then return text end
        end
    end
    return ""
end

local function reversed(t)
    local out = {}
    for i = #t, 1, -1 do table.insert(out, t[i]) end
    return out
end


-- Site redesigned since the LNReader plugin: catalog uses .series-list,
-- book pages are /series/<slug>/, chapter list is JSON at
-- /series/<slug>/chapters/, chapter body is .reader-body.
local function parseItems(body)
    local items = {}
    for _, li in ipairs(html_select(body, ".series-list li")) do
        local a = html_select_first(li.html, ".list-title a")
        if a and a.href ~= "" then
            local cover = html_attr(li.html, "img.list-cover", "data-cover")
            if cover == "" then cover = html_attr(li.html, "img.list-cover", "src") end
            local score = html_select_first(li.html, ".list-score")
            table.insert(items, {
                title = string_clean(a.text),
                url = absUrl(a.href),
                cover = absUrl(cover),
                rating = score and string_clean(score.text) or nil,
            })
        end
    end
    return items
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/advanced-search/?title=&status=&order=popular"
    if page > 1 then url = baseUrl .. "/advanced-search/page/" .. page .. "/?title=&status=&order=popular" end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local r = http_get(baseUrl .. "/?s=" .. url_encode(query))
    if not r.success then return { items = {}, hasNext = false } end
    return { items = parseItems(r.body), hasNext = false }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "h1")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = html_attr(body, "meta[property='og:image']", "content")
    if src == "" then src = html_attr(body, "img.cover", "data-cover") end
    if src == "" then src = html_attr(body, "img.cover", "src") end
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".synopsis")
    if not el then return nil end
    for _, label in ipairs({ "Penulis", "Pengarang" }) do
        local init = 1
        while true do
            local s, e, author = el.html:find(label .. "%s*:%s*([^<]+)", init)
            if not s then break end
            -- Skip "Catatan Penulis:" (author's note), not an author credit.
            local before = el.html:sub(math.max(1, s - 20), s - 1):lower()
            if not before:find("catatan%s*$") then
                author = string_clean((author:gsub("&nbsp;", " ")))
                if author ~= "" then return author end
            end
            init = e + 1
        end
    end
    return nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".synopsis")
    if el then return string_trim(el.text) end
    local meta = html_attr(body, "meta[name='description']", "content")
    return meta ~= "" and meta or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres = {}
    for _, a in ipairs(html_select(body, "a[href*='/genre/']")) do
        local g = string_trim(a.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

local function chaptersUrl(bookUrl)
    local slug = bookUrl:match("/series/([^/]+)")
    if not slug then return nil end
    return baseUrl .. "/series/" .. slug .. "/chapters/"
end

function getChapterList(bookUrl)
    local url = chaptersUrl(bookUrl)
    if not url then return {} end
    local r = http_get(url)
    if not r.success then return {} end
    local data = json_parse(r.body)
    if not data or not data.chapters then return {} end
    local chapters = {}
    for _, ch in ipairs(data.chapters) do
        if ch[1] and ch[1] ~= "" then
            table.insert(chapters, {
                title = ch[2] or ch[1],
                url = baseUrl .. "/" .. ch[1] .. "/",
            })
        end
    end
    return reversed(chapters)
end

function getChapterListHash(bookUrl)
    local url = chaptersUrl(bookUrl)
    if not url then return nil end
    local r = http_get(url)
    if not r.success then return nil end
    local data = json_parse(r.body)
    if data and data.chapters and data.chapters[1] then
        return data.chapters[1][1]
    end
    return nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local cleaned = html_remove(html, "script", "style", "ins", "noscript", "iframe", ".ad", ".nrln")
    local el = html_select_first(cleaned, ".reader-body")
        or html_select_first(cleaned, "#nr-nv-content")
        or html_select_first(cleaned, ".entry-content")
    if not el then return "" end
    return string_trim(html_text(el.html))
end
