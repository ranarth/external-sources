-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "novelid"
name     = "NovelID"
version  = "1.0.1"
baseUrl  = "https://novelid.org"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/novelid.png"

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
    for _, a in ipairs(html_select(body, "a[href]")) do
        local slug = a.href:match("/novel/([^/]+)/?$")
        if slug and not seen[slug] then
            local title = a.title
            if not title or title == "" then
                local t = html_select_first(a.html, ".novel-title, .book-title, .title, h3, h4")
                title = t and t.text or a.text
            end
            title = string_clean(title or "")
            if title ~= "" then
                seen[slug] = true
                local cover = html_attr(a.html, "img", "data-src")
                if cover == "" then cover = html_attr(a.html, "img", "src") end
                table.insert(items, {
                    title = title,
                    url = baseUrl .. "/novel/" .. slug,
                    cover = absUrl(cover),
                })
            end
        end
    end
    return items
end

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = page == 1 and (baseUrl .. "/") or (baseUrl .. "/?page=" .. page)
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "/?s=" .. url_encode(query)
    if page > 1 then url = url .. "&page=" .. page end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".detail-title")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local style = html_attr(body, ".detail-top", "style")
    local src = style:match("url%((.+)%)") or ""
    src = src:gsub("^['\"]", ""):gsub("['\"]$", "")
    if src == "" then src = html_attr(body, ".detail-top img", "src") end
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".detail-author.web-author")
    if not el then return nil end
    local text = string_clean(el.text)
    local author = text:match("：%s*(.+)$") or text:match(":%s*(.+)$")
    if not author then return nil end
    author = string_clean(author)
    return author ~= "" and author or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".detail-desc-info")
    return el and string_trim(el.text) or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres = {}
    for _, el in ipairs(html_select(body, ".detail-tag-item")) do
        local g = string_trim(el.text)
        local low = g:lower()
        if g ~= "" and low ~= "tamat" and low ~= "ongoing" and low ~= "berjalan" and low ~= "completed" then
            table.insert(genres, g)
        end
    end
    return genres
end

function getBookRating(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, ".detail-score")
    if not el then return nil end
    local score = tonumber(el.text:match("(%d+%.?%d*)"))
    if not score then return nil end
    return tostring(math.min(5, score / 2))
end

local function chapterPage(bookUrl, page, seen, out)
    local sep = bookUrl:find("?", 1, true) and "&" or "?"
    local r = http_get(bookUrl .. sep .. "page=" .. page)
    if not r.success then return 0 end
    local found = 0
    for _, a in ipairs(html_select(r.body, ".episodes-info-a-item")) do
        local href = a.href:gsub("//+", "/"):gsub("https:/", "https://")
        if href ~= "" and not seen[href] then
            seen[href] = true
            found = found + 1
            local t = html_select_first(a.html, ".episode-item-title")
            local n = html_select_first(a.html, ".episode-item-num")
            table.insert(out, {
                title = t and string_clean(t.text) or string_clean(a.text),
                url = absUrl(href),
                num = n and tonumber(string_clean(n.text)) or found,
            })
        end
    end
    return found
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local totalPages = 1
    for _, el in ipairs(html_select(body, ".pagination-number")) do
        local n = tonumber(string_clean(el.text))
        if n and n > totalPages then totalPages = n end
    end
    local seen, chapters = {}, {}
    for page = 1, math.min(totalPages, 100) do
        if chapterPage(bookUrl, page, seen, chapters) == 0 then break end
    end
    table.sort(chapters, function(a, b) return (a.num or 0) < (b.num or 0) end)
    for _, ch in ipairs(chapters) do ch.num = nil end
    return chapters
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local el = html_select_first(r.body, ".episodes-info-a-item")
    return el and el.href ~= "" and el.href or nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    return cleanText(html, { ".watch-chapter-detail", "article", "main" })
end
