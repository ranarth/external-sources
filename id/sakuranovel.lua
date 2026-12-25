-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "sakuranovel"
name     = "SakuraNovel"
version  = "1.0.1"
baseUrl  = "https://sakuranovel.id/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/sakuranovel.png"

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
    local items = {}
    for _, el in ipairs(html_select(body, ".flexbox2-item")) do
        local a = html_select_first(el.html, ".flexbox2-content > a")
        local t = html_select_first(el.html, ".flexbox2-title span")
        if a and a.href ~= "" and t then
            table.insert(items, {
                title = string_clean(t.text),
                url = absUrl(a.href),
                cover = absUrl(html_attr(el.html, "img", "src")),
            })
        end
    end
    return items
end

local function searchUrl(page, params)
    local url = baseUrl .. "advanced-search/page/" .. page .. "/?title=" .. url_encode(params.title or "")
        .. "&author=&yearx=&status=" .. url_encode(params.status or "")
        .. "&type=" .. url_encode(params.typ or "")
        .. "&order=" .. url_encode(params.order or "rating")
    for _, c in ipairs(params.countries or { "china", "jepang", "korea", "unknown" }) do
        url = url .. "&country%5B%5D=" .. url_encode(c)
    end
    for _, g in ipairs(params.genres or {}) do
        url = url .. "&genre%5B%5D=" .. url_encode(g)
    end
    return url
end

function getCatalogList(index)
    local r = http_get(searchUrl(CATLIB.nextIndex(index), {}))
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    local page = CATLIB.nextIndex(index)
    local r = http_get(baseUrl .. "page/" .. page .. "/?s=" .. url_encode(query))
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".series-title h2")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = html_attr(body, ".series-thumb img", "src")
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    for _, li in ipairs(html_select(body, ".series-infolist li")) do
        local b = html_select_first(li.html, "b")
        if b and (string_clean(b.text):gsub(":%s*$", "")) == "Author" then
            local span = html_select_first(li.html, "span")
            if span then
                local author = string_clean(span.text)
                if author ~= "" then return author end
            end
        end
    end
    local author = body:match("<b>Author</b>%s*<span>%s*([^<]+)")
    if author then
        author = string_clean(author)
        if author ~= "" then return author end
    end
    return nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".series-synops")
    return el and string_trim(el.text) or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres = {}
    for _, a in ipairs(html_select(body, ".series-genres a")) do
        local g = string_trim(a.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".status")
    return el and string_clean(el.text) or nil
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local chapters = {}
    for _, li in ipairs(html_select(body, ".series-flexright li")) do
        local a = html_select_first(li.html, "a")
        local t = html_select_first(li.html, "a span")
        if a and a.href ~= "" then
            table.insert(chapters, {
                title = t and string_clean(t.text) or string_clean(a.text),
                url = absUrl(a.href),
            })
        end
    end
    return reversed(chapters)
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local el = html_select_first(r.body, ".series-flexright li:first-child a")
    return el and el.href ~= "" and el.href or nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local text = cleanText(html, {
        ".tldariinggrissendiribrojangancopy .entry-content",
        ".entry-content",
        "main",
    })
    text = regex_replace(text, "(?im)^\\s*Baca novel lain di sakuranovel[^\\n\\r]*(\\r?\\n|$)", "")
    return string_trim(text)
end

function getFilterList()
    return {
        { type = "select", key = "order", label = "Order by", defaultValue = "rating", options = {
            { value = "rating", label = "Rating" }, { value = "popular", label = "Popular" },
            { value = "update", label = "Latest Update" }, { value = "latest", label = "Latest Added" },
            { value = "title", label = "A-Z" }, { value = "titlereverse", label = "Z-A" },
        } },
        { type = "select", key = "status", label = "Status", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "ongoing", label = "Ongoing" },
            { value = "completed", label = "Completed" },
        } },
        { type = "select", key = "type", label = "Type", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "Web Novel", label = "Web Novel" },
            { value = "Light Novel", label = "Light Novel" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local r = http_get(searchUrl(CATLIB.nextIndex(index), {
        order = filters["order"] or "rating",
        status = filters["status"] or "",
        typ = filters["type"] or "",
        genres = filters["genre_included"] or {},
    }))
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end
