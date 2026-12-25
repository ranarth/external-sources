-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "novelgratis"
name     = "NovelGratis"
version  = "1.0.1"
baseUrl  = "https://novelgratis.com"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/novelgratis.png"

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


local function parseItems(body)
    local items, seen = {}, {}
    for _, a in ipairs(html_select(body, ".novel-grid a[href^='/daftar-pustaka/']")) do
        local slug = a.href:match("^/daftar%-pustaka/([^/]+)$")
        if slug and not seen[slug] then
            seen[slug] = true
            local t = html_select_first(a.html, ".novel-title")
            table.insert(items, {
                title = t and string_clean(t.text) or slug,
                url = baseUrl .. "/daftar-pustaka/" .. slug,
                cover = absUrl(html_attr(a.html, "img", "src")),
            })
        end
    end
    return items
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/daftar-pustaka"
    if page > 1 then url = url .. "?page=" .. page end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local r = http_get(baseUrl .. "/search?q=" .. url_encode(query))
    if not r.success then return { items = {}, hasNext = false } end
    return { items = parseItems(r.body), hasNext = false }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".novel-detail-info h1")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = html_attr(body, ".novel-detail-cover img", "src")
    if src == "" then src = html_attr(body, "meta[property='og:image']", "content") end
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".detail-meta-row a[href^='/author/']")
    if not el then return nil end
    local author = string_clean(el.text)
    return author ~= "" and author or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".synopsis")
    return el and string_trim(el.text) or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres = {}
    for _, a in ipairs(html_select(body, ".detail-genre-row a")) do
        local g = string_trim(a.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

function getBookRating(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".rating-score")
    return el and string_clean(el.text) or nil
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".novel-status-text")
    return el and string_clean(el.text) or nil
end

local function parseChapters(body, seen, out)
    local found = 0
    for _, a in ipairs(html_select(body, ".chapter-item")) do
        local path = a.href:gsub("^/", "")
        if path:match("^[^/]+/chapter%-%d+$") and not seen[path] then
            seen[path] = true
            found = found + 1
            local t = html_select_first(a.html, ".chapter-item-title")
            table.insert(out, {
                title = t and string_clean(t.text) or path,
                url = baseUrl .. "/" .. path,
                num = tonumber(path:match("chapter%-(%d+)$")) or 0,
            })
        end
    end
    return found
end

function getChapterList(bookUrl)
    local slug = bookUrl:match("/daftar%-pustaka/([^/?#]+)")
    if not slug then return {} end
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local total = 0
    local head = html_select_first(body, ".chapter-list-head strong")
    if head then total = tonumber((head.text:gsub("[^%d]", ""))) or 0 end
    local pages = math.min(60, math.max(1, math.ceil(total / 100)))
    local seen, chapters = {}, {}
    parseChapters(body, seen, chapters)
    for cp = 2, pages do
        local r = http_get(baseUrl .. "/daftar-pustaka/" .. slug .. "?cp=" .. cp)
        if not r.success then break end
        if parseChapters(r.body, seen, chapters) == 0 then break end
    end
    table.sort(chapters, function(a, b) return a.num < b.num end)
    for _, ch in ipairs(chapters) do ch.num = nil end
    return chapters
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local head = html_select_first(r.body, ".chapter-list-head strong")
    return head and string_clean(head.text) or nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local text = cleanText(html, { "article.reader-fallback", "article", "main" })
    if text:find("Konten chapter ini belum tersedia", 1, true) then return "" end
    return text
end

function getFilterList()
    return {
        { type = "select", key = "sort", label = "Sort", defaultValue = "", options = {
            { value = "", label = "Latest" }, { value = "rating", label = "Rating" },
            { value = "chapters", label = "Most chapters" }, { value = "title", label = "Title A-Z" },
        } },
        { type = "select", key = "status", label = "Status", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "OnGoing", label = "Ongoing" },
            { value = "Completed", label = "Completed" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/daftar-pustaka?sort=" .. url_encode(filters["sort"] or "")
        .. "&status=" .. url_encode(filters["status"] or "")
    if page > 1 then url = url .. "&page=" .. page end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end
