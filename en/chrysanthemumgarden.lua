-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
id       = "chrysanthemumgarden"
name     = "Chrysanthemum Garden"
version  = "1.0.1"
baseUrl  = "https://chrysanthemumgarden.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/chrysanthemumgarden.png"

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

local function coverOf(html, selector)
    local src = html_attr(html, selector, "data-breeze")
    if src == "" then src = html_attr(html, selector, "src") end
    if src == "" then src = html_attr(html, selector, "data-src") end
    return absUrl(src)
end

local function parseItems(body)
    local items, seen = {}, {}
    for _, article in ipairs(html_select(body, "article")) do
        local skip = false
        for _, g in ipairs(html_select(article.html, "div.series-genres > a")) do
            if string_clean(g.text):find("Manhua", 1, true) then skip = true break end
        end
        local a = html_select_first(article.html, "h2.novel-title > a")
        if not skip and a and a.href ~= "" and not seen[a.href] then
            seen[a.href] = true
            table.insert(items, {
                title = string_clean(a.text),
                url = absUrl(a.href),
                cover = coverOf(article.html, "div.novel-cover > img"),
            })
        end
    end
    return items
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/books/"
    if page > 1 then url = baseUrl .. "/books/page/" .. page .. "/" end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local r = http_get(baseUrl .. "/wp-json/cg/novels")
    if not r.success then return { items = {}, hasNext = false } end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" then return { items = {}, hasNext = false } end
    local needle = query:lower()
    local items = {}
    for _, novel in ipairs(data) do
        if type(novel) == "table" and novel.name and novel.link
            and novel.name:lower():find(needle, 1, true) then
            table.insert(items, {
                title = string_clean(novel.name),
                url = absUrl(novel.link),
                cover = "",
            })
        end
    end
    return { items = items, hasNext = false }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local cleaned = html_remove(body, "h1.novel-title span.novel-raw-title")
    local el = html_select_first(cleaned, "h1.novel-title")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = coverOf(body, "div.novel-cover > img")
    if src == "" then src = absUrl(html_attr(body, "meta[property='og:image']", "content")) end
    return src ~= "" and src or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local parts = {}
    for _, p in ipairs(html_select(body, "div.entry-content > p")) do
        local text = string_trim(p.text)
        if text ~= "" then table.insert(parts, text) end
    end
    if #parts > 0 then return table.concat(parts, "\n\n") end
    local text = cleanText(body, { "div.entry-content" })
    return text ~= "" and text or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres, seen = {}, {}
    local function add(g)
        g = string_clean(g)
        if g ~= "" and not seen[g] then
            seen[g] = true
            table.insert(genres, g)
        end
    end
    for _, a in ipairs(html_select(body, "div.series-genres > a")) do add(a.text) end
    for _, a in ipairs(html_select(body, "a.series-tag")) do
        add((a.text:match("^[^%(]+") or a.text))
    end
    return genres
end

function getBookRating(bookUrl)
    return nil
end

local function novelInfoField(body, label)
    local el = html_select_first(body, "div.novel-info")
    if not el then return nil end
    local value = el.html:match(label .. ":%s*([^<]+)<br")
    return value and string_clean(value) or nil
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    return novelInfoField(body, "Status")
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local author = novelInfoField(body, "Author")
    if author and author ~= "" then return author end
    -- novelInfoField expects plain text before <br>; the author may be
    -- wrapped in an <a> tag instead.
    local el = html_select_first(body, "div.novel-info")
    if not el then return nil end
    author = el.html:match("Author:%s*<a[^>]*>([^<]+)</a>")
        or el.html:match("Author:%s*([^<]+)")
    if not author then return nil end
    author = string_clean(author)
    return author ~= "" and author or nil
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local chapters, seen = {}, {}
    for _, a in ipairs(html_select(body, "div.chapter-item > a")) do
        if a.href ~= "" and not seen[a.href] then
            seen[a.href] = true
            table.insert(chapters, {
                title = string_clean(a.text),
                url = absUrl(a.href),
            })
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local chapters = html_select(r.body, "div.chapter-item > a")
    if #chapters == 0 then return nil end
    return #chapters .. ":" .. string_clean(chapters[#chapters].text)
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    return cleanText(html, { "div#novel-content", "div.entry-content", "article" })
end
