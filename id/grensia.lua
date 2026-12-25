-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "grensia"
name     = "Grensia"
version  = "1.0.1"
baseUrl  = "https://grensia.blogspot.com"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/grensia.png"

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


-- Blogger site: no per-series page. Catalog comes from the "List Novel"
-- label index; a book URL is baseUrl .. "/search?q=" .. url_encode(name),
-- chapters are posts whose headline belongs to that series (JSON-LD cards).
local function normalize(s)
    return (s:lower():gsub("[^a-z0-9]", ""))
end

local function landingName(title)
    local n = title:gsub("^[Nn]ovel%s+", "")
    n = n:gsub("%s*%([Ll][Nn]%)", ""):gsub("%s*%([Ww][Nn]%)", "")
    n = n:gsub("%s+[Bb]ahasa%s+[Ii]ndonesia.*$", ""):gsub("%s+[Ii]ndonesia.*$", "")
    n = n:gsub("%s+[Bb]ahasa.*$", "")
    return string_trim(n)
end

local function seriesName(title)
    local n = landingName(title)
    n = n:gsub("%s+[Vv]%d+.*$", ""):gsub("%s+[Vv]ol%.?%s*%d+.*$", "")
    n = n:gsub("%s+[Vv]olume%s*%d+.*$", ""):gsub("%s+[Cc]hapter.*$", "")
    n = n:gsub("%s+[Cc]h%.?%s*%d.*$", ""):gsub("%s+[Ee]pilog.*$", "")
    n = n:gsub("%s+[Pp]rolog.*$", ""):gsub("%s+[Pp]art%s*%d.*$", "")
    n = n:gsub("%s+[Ss]ide [Ss]tory.*$", ""):gsub("%s+[Ee]xtra.*$", "")
    n = n:gsub("[%s%-:]+$", "")
    return string_trim(n)
end

local function readPosts(url, maxPages)
    local posts = {}
    local nextUrl = url
    for _ = 1, maxPages do
        if not nextUrl then break end
        local r = http_get(nextUrl)
        if not r.success then break end
        for _, el in ipairs(html_select(r.body, "script[type='application/ld+json']")) do
            local data = json_parse(el.text)
            if data and data.headline and data.mainEntityOfPage and data.mainEntityOfPage["@id"] then
                local cover = data.image and data.image.url or nil
                if cover and cover:find("U2hvZWJveA", 1, true) then cover = nil end
                table.insert(posts, {
                    title = string_trim(data.headline),
                    description = data.description,
                    url = data.mainEntityOfPage["@id"],
                    published = data.datePublished or "",
                    cover = cover,
                })
            end
        end
        local older = html_select_first(r.body, "a.blog-pager-older-link")
        nextUrl = older and older.href ~= "" and absUrl(older.href) or nil
    end
    return posts
end

local _landings = nil
local function landings()
    if _landings then return _landings end
    _landings = {}
    local posts = readPosts(baseUrl .. "/search/label/novel?max-results=150", 3)
    for _, post in ipairs(posts) do
        if not post.url:find("novel-translate-indonesia", 1, true) then
            local name = landingName(post.title)
            if name ~= "" then
                table.insert(_landings, { name = name, url = post.url, cover = post.cover })
            end
        end
    end
    return _landings
end

local function bookUrlFor(name)
    return baseUrl .. "/search?q=" .. url_encode(name)
end

local function nameFromBookUrl(bookUrl)
    local q = bookUrl:match("[?&]q=([^&]+)") or ""
    q = q:gsub("+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    return q
end

function getCatalogList(index)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local items, seen = {}, {}
    for _, landing in ipairs(landings()) do
        local key = normalize(landing.name)
        if not seen[key] then
            seen[key] = true
            table.insert(items, {
                title = landing.name,
                url = bookUrlFor(landing.name),
                cover = landing.cover,
            })
        end
    end
    return { items = items, hasNext = false }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local term = normalize(query)
    local items, seen = {}, {}
    for _, landing in ipairs(landings()) do
        local key = normalize(landing.name)
        if key:find(term, 1, true) and not seen[key] then
            seen[key] = true
            table.insert(items, {
                title = landing.name,
                url = bookUrlFor(landing.name),
                cover = landing.cover,
            })
        end
    end
    return { items = items, hasNext = false }
end

function getBookTitle(bookUrl)
    local name = nameFromBookUrl(bookUrl)
    return name ~= "" and name or nil
end

function getBookCoverImageUrl(bookUrl)
    local key = normalize(nameFromBookUrl(bookUrl))
    for _, landing in ipairs(landings()) do
        if normalize(landing.name) == key then return landing.cover end
    end
    return nil
end

function getBookAuthor(bookUrl)
    local key = normalize(nameFromBookUrl(bookUrl))
    for _, landing in ipairs(landings()) do
        if normalize(landing.name) == key then
            local body = fetchPage(landing.url)
            if not body then return nil end
            local el = html_select_first(body, ".post-body")
            if not el then return nil end
            -- JSON-LD author is the blog poster, not the novel author.
            local author = el.html:match("Author%s*:%s*([^<]+)")
            if not author then return nil end
            author = string_clean((author:gsub("&nbsp;", " ")))
            return author ~= "" and author or nil
        end
    end
    return nil
end

function getBookDescription(bookUrl) return nil end
function getBookGenres(bookUrl) return {} end

local function belongsTo(post, key)
    if normalize(seriesName(post.title)) == key then return true end
    local desc = post.description or ""
    local m = desc:match("^[Nn]ovel%s+(.+)%s+[Ii]ndonesia")
    if m and normalize(m) == key then return true end
    return normalize(desc):gsub("^novel", ""):sub(1, #key) == key
end

function getChapterList(bookUrl)
    local name = nameFromBookUrl(bookUrl)
    if name == "" then return {} end
    local key = normalize(name)
    local indexUrls = {}
    for _, landing in ipairs(landings()) do indexUrls[landing.url] = true end
    local posts = readPosts(baseUrl .. "/search?q=" .. url_encode(name) .. "&max-results=150", 30)
    local matching = {}
    for _, post in ipairs(posts) do
        if not indexUrls[post.url] and belongsTo(post, key) then
            table.insert(matching, post)
        end
    end
    table.sort(matching, function(a, b)
        if a.published ~= b.published then return a.published < b.published end
        local na = tonumber(a.title:match("[Cc]hapter%s*(%d+%.?%d*)")) or 0
        local nb = tonumber(b.title:match("[Cc]hapter%s*(%d+%.?%d*)")) or 0
        return na < nb
    end)
    local chapters = {}
    for _, post in ipairs(matching) do
        table.insert(chapters, { title = post.title, url = post.url })
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local chapters = getChapterList(bookUrl)
    return #chapters > 0 and chapters[#chapters].url or nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    return cleanText(html, { ".post-body", "article", "main" })
end
