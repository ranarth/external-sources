-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
-- Custom Laravel site: /novels embeds the whole catalog as a JSON array
-- (`allBooks: [...]`) filtered/sorted client-side, so browsing, search and
-- filters all work on that one array. Premium chapters (data-premium="1")
-- redirect to login, so they are listed as locked.
id       = "beastnovels"
name     = "Beast Novels"
version  = "1.0.0"
baseUrl  = "https://beastnovels.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/beastnovels.png"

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

-- Extract the embedded allBooks JSON array, skipping brackets inside
-- strings so the parse does not depend on what follows the array.
local _catalog = nil
local function fetchCatalog()
    if _catalog then return _catalog end
    local body = fetchPage(baseUrl .. "/novels")
    if not body then return {} end
    local marker = body:find("allBooks", 1, true)
    if not marker then return {} end
    local start = body:find("[", marker, true)
    if not start then return {} end
    local depth, inString, i = 0, false, start
    while i <= #body do
        local ch = body:sub(i, i)
        if inString then
            if ch == "\\" then i = i + 1
            elseif ch == '"' then inString = false end
        elseif ch == '"' then
            inString = true
        elseif ch == "[" or ch == "{" then
            depth = depth + 1
        elseif ch == "]" or ch == "}" then
            depth = depth - 1
            if depth == 0 then
                local ok, data = pcall(json_parse, body:sub(start, i))
                if ok and type(data) == "table" then
                    _catalog = data
                    return data
                end
                return {}
            end
        end
        i = i + 1
    end
    return {}
end

local function toItem(book)
    return {
        title = book.bookname or "",
        url = baseUrl .. "/series/" .. (book.bookslug or ""),
        cover = type(book.image_url) == "string" and absUrl(book.image_url) or "",
    }
end

local function catalogItems(sort, status, genreIds)
    local books = {}
    for _, book in ipairs(fetchCatalog()) do
        local keep = true
        if status and status ~= "all" and book.novel_status ~= status then
            keep = false
        end
        if keep and genreIds and #genreIds > 0 then
            local have = {}
            for _, g in ipairs(book.genres or {}) do have[tostring(g)] = true end
            for _, g in ipairs(genreIds) do
                if not have[tostring(g)] then keep = false break end
            end
        end
        if keep then table.insert(books, book) end
    end
    if sort == "popular" then
        table.sort(books, function(a, b)
            return (tonumber(a.totalview) or 0) > (tonumber(b.totalview) or 0)
        end)
    else
        local key = sort == "updated" and "updated_at" or "created_at"
        table.sort(books, function(a, b)
            return tostring(a[key] or "") > tostring(b[key] or "")
        end)
    end
    local items = {}
    for _, book in ipairs(books) do table.insert(items, toItem(book)) end
    return items
end

function getCatalogList(index)
    -- The whole catalog is served on one page.
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    return { items = catalogItems("popular", "all", {}), hasNext = false }
end

function getCatalogSearch(index, query)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    -- The site's /search/books endpoint caps results at 7, so search the
    -- full catalog by title or author instead.
    local term = string_clean(query):lower()
    local items = {}
    for _, book in ipairs(fetchCatalog()) do
        local title = tostring(book.bookname or ""):lower()
        local author = type(book.author) == "string" and book.author:lower() or ""
        if title:find(term, 1, true) or author:find(term, 1, true) then
            table.insert(items, toItem(book))
        end
    end
    return { items = items, hasNext = false }
end

local function catalogEntry(bookUrl)
    local slug = bookUrl:match("/series/([^/?#]+)")
    if not slug then return nil end
    for _, book in ipairs(fetchCatalog()) do
        if book.bookslug == slug then return book end
    end
    return nil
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
    local src = html_attr(body, "#heroImg", "src")
    if src == "" then src = html_attr(body, "meta[property='og:image']", "content") end
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local body = fetchPage(bookUrl)
    if body then
        -- "by <span>Author</span>" in the paragraph right after the h1.
        local author = body:match("by%s*<span[^>]*>(.-)</span>")
        if author then
            author = string_clean(html_text(author))
            if author ~= "" then return author end
        end
    end
    local book = catalogEntry(bookUrl)
    return book and type(book.author) == "string" and book.author or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    -- Synopsis heading, then the block after it holding a <p>.
    for _, h2 in ipairs(html_select(body, "h2")) do
        if string_clean(h2.text) == "Synopsis" then
            local after = body:sub(body:find("Synopsis", 1, true) or 1)
            local p = html_select_first(after, "p")
            if p then return string_trim(p.text) end
        end
    end
    local book = catalogEntry(bookUrl)
    return book and type(book.synopsis) == "string" and string_trim(book.synopsis) or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres = {}
    for _, a in ipairs(html_select(body, "a[href*='/novels?genre=']")) do
        local g = string_trim(a.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

function getBookStatus(bookUrl)
    -- The status badge on the novel page is commented out; the catalog
    -- entry is the source.
    local book = catalogEntry(bookUrl)
    if not book then return nil end
    if book.novel_status == "ongoing" then return "Ongoing" end
    if book.novel_status == "completed" then return "Completed" end
    if book.novel_status == "hiatus" then return "Hiatus" end
    return nil
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local chapters = {}
    for _, a in ipairs(html_select(body, "a.chapter-row")) do
        if a.href ~= "" then
            local t = html_select_first(a.html, ".chapter-card__title")
            local n = html_select_first(a.html, ".chapter-card__num")
            local title = t and string_clean(t.text) or (n and string_clean(n.text) or a.href)
            if a:attr("data-premium") == "1" then
                title = "🔒 " .. title
            end
            table.insert(chapters, { title = title, url = absUrl(a.href) })
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local rows = html_select(r.body, "a.chapter-row")
    local last = #rows > 0 and rows[#rows].href or ""
    return #rows .. ":" .. last
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local text = cleanText(html, { ".chapter-content" })
    if text ~= "" then return text end
    -- Premium chapters redirect to the login page.
    if html_select_first(html, "input[type='password']") then
        return "This chapter is locked. Unlock it on Beast Novels to read it."
    end
    return ""
end

function getFilterList()
    return {
        { type = "select", key = "sort", label = "Sort By", defaultValue = "popular", options = {
            { value = "popular", label = "Popular" }, { value = "latest", label = "Latest" },
            { value = "updated", label = "Updated" },
        } },
        { type = "select", key = "status", label = "Status", defaultValue = "all", options = {
            { value = "all", label = "All" }, { value = "ongoing", label = "Ongoing" },
            { value = "completed", label = "Completed" }, { value = "hiatus", label = "Hiatus" },
        } },
        { type = "checkbox", key = "genres", label = "Genres", options = {
            { value = "3", label = "Action" }, { value = "6", label = "Adventure" },
            { value = "8", label = "Comedy" }, { value = "5", label = "Fantasy" },
            { value = "7", label = "Shounen" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local items = catalogItems(filters["sort"] or "popular",
        filters["status"] or "all", filters["genres_included"] or {})
    return { items = items, hasNext = false }
end
