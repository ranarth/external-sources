-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
id       = "novelonline"
name     = "NovelOnline"
version  = "1.0.1"
baseUrl  = "https://novelsonline.org"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/novelonline.png"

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

local function parseItems(body)
    local items, seen = {}, {}
    for _, block in ipairs(html_select(body, ".top-novel-block")) do
        local a = html_select_first(block.html, "h2 a")
        local h2 = html_select_first(block.html, "h2")
        if a and a.href ~= "" and not seen[a.href] then
            seen[a.href] = true
            table.insert(items, {
                title = string_clean(h2 and h2.text or a.text),
                url = absUrl(a.href),
                cover = absUrl(html_attr(block.html, ".top-novel-cover img", "src")),
            })
        end
    end
    return items
end

local function detailedSearch(formBody)
    local r = http_post(baseUrl .. "/detailed-search", formBody .. "&search=1", {
        headers = { ["Content-Type"] = "application/x-www-form-urlencoded" },
    })
    if not r.success then return { items = {}, hasNext = false } end
    return { items = parseItems(r.body), hasNext = false }
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local r = http_get(baseUrl .. "/top-novel/" .. page)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    return detailedSearch("keyword=" .. url_encode(query))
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
    local src = html_attr(body, ".novel-cover a > img", "src")
    if src == "" then src = html_attr(body, ".novel-cover img", "src") end
    if src == "" then src = html_attr(body, "meta[property='og:image']", "content") end
    return src ~= "" and absUrl(src) or nil
end

-- .novel-detail-item rows: <h6>Label</h6> + .novel-detail-body
local function detailBody(body, label)
    for _, item in ipairs(html_select(body, ".novel-detail-item")) do
        local h6 = html_select_first(item.html, "h6")
        if h6 and string_clean(h6.text) == label then
            return html_select_first(item.html, ".novel-detail-body")
        end
    end
    return nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = detailBody(body, "Description")
    return el and string_trim(el.text) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = detailBody(body, "Author(s)")
    if not el then return nil end
    local names = {}
    for _, a in ipairs(html_select(el.html, "li a")) do
        local name = string_clean(a.text)
        if name ~= "" then table.insert(names, name) end
    end
    return #names > 0 and table.concat(names, ", ") or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local el = detailBody(body, "Genre")
    if not el then return {} end
    local genres = {}
    for _, li in ipairs(html_select(el.html, "li")) do
        local g = string_clean(li.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

function getBookRating(bookUrl)
    return nil
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = detailBody(body, "Status")
    return el and string_clean(el.text) or nil
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local chapters, seen = {}, {}
    for _, a in ipairs(html_select(body, "ul.chapter-chs > li > a")) do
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
    local chapters = html_select(r.body, "ul.chapter-chs > li > a")
    if #chapters == 0 then return nil end
    return #chapters .. ":" .. string_clean(chapters[#chapters].text)
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    return cleanText(html, { "#contentall", ".chapter-content", "article" })
end

function getFilterList()
    return {
        { type = "text", key = "keyword", label = "Keyword", defaultValue = "" },
        { type = "checkbox", key = "novel_type", label = "Novel Type", options = {
            { value = "Web Novel", label = "Web Novel" },
            { value = "Light Novel", label = "Light Novel" },
            { value = "Chinese Novel", label = "Chinese Novel" },
            { value = "Korean Novel", label = "Korean Novel" },
        } },
        { type = "checkbox", key = "language", label = "Language", options = {
            { value = "Chinese", label = "Chinese" },
            { value = "Japanese", label = "Japanese" },
            { value = "Korean", label = "Korean" },
        } },
        { type = "checkbox", key = "genre", label = "Genre", options = {
            { value = "4", label = "Action" }, { value = "1", label = "Adventure" },
            { value = "39", label = "Celebrity" }, { value = "12", label = "Comedy" },
            { value = "6", label = "Drama" }, { value = "47", label = "Ecchi" },
            { value = "2", label = "Fantasy" }, { value = "14", label = "Gender Bender" },
            { value = "45", label = "Harem" }, { value = "22", label = "Historical" },
            { value = "31", label = "Horror" }, { value = "21", label = "Josei" },
            { value = "18", label = "Martial Arts" }, { value = "46", label = "Mature" },
            { value = "30", label = "Mecha" }, { value = "7", label = "Mystery" },
            { value = "8", label = "Psychological" }, { value = "9", label = "Romance" },
            { value = "10", label = "School Life" }, { value = "3", label = "Sci-fi" },
            { value = "23", label = "Seinen" }, { value = "35", label = "Shotacon" },
            { value = "11", label = "Shoujo" }, { value = "34", label = "Shoujo Ai" },
            { value = "5", label = "Shounen" }, { value = "32", label = "Shounen Ai" },
            { value = "13", label = "Slice of Life" }, { value = "33", label = "Sports" },
            { value = "25", label = "Supernatural" }, { value = "24", label = "Tragedy" },
            { value = "17", label = "Wuxia" }, { value = "20", label = "Xianxia" },
            { value = "38", label = "Xuanhuan" }, { value = "16", label = "Yaoi" },
            { value = "27", label = "Yuri" },
        } },
        { type = "select", key = "completed", label = "Completed", defaultValue = "", options = {
            { value = "", label = "Any" }, { value = "yes", label = "Yes" },
            { value = "no", label = "No" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local parts = {}
    local keyword = filters["keyword"] or ""
    if keyword ~= "" then table.insert(parts, "keyword=" .. url_encode(keyword)) end
    for _, key in ipairs({ "novel_type", "language", "genre" }) do
        for _, v in ipairs(filters[key .. "_included"] or {}) do
            table.insert(parts, url_encode("include[" .. key .. "][]") .. "=" .. url_encode(v))
        end
    end
    local completed = filters["completed"] or ""
    if completed ~= "" then
        table.insert(parts, url_encode("include[completed][]") .. "=" .. url_encode(completed))
    end
    if #parts == 0 then return getCatalogList(index) end
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    return detailedSearch(table.concat(parts, "&"))
end
