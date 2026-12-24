-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
-- Laravel + Inertia app: the initial HTML embeds page data JSON in
-- #app[data-page]. A novel's chapter list comes from series/<slug>/chapters
-- (JSON: chapters + unlockedChapterIds). A chapter is locked while
-- is_premium is true (or price > 0 when absent) and its id is not in
-- unlockedChapterIds; locked chapters are marked 🔒.
id       = "brightnovels"
name     = "Bright Novels"
version  = "1.0.0"
baseUrl  = "https://brightnovels.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/brightnovels.png"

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

local function fetchJson(url)
    local r = http_get(url, { headers = {
        ["Accept"] = "application/json",
        ["X-Requested-With"] = "XMLHttpRequest",
    } })
    if not r.success then return nil end
    local ok, data = pcall(json_parse, r.body)
    if ok and type(data) == "table" then return data end
    return nil
end

-- Inertia props from the #app[data-page] JSON embedded in the HTML.
local function pageProps(body)
    if not body then return nil end
    local raw = html_attr(body, "#app", "data-page")
    if raw == "" then raw = html_attr(body, "[data-page]", "data-page") end
    if raw == "" then return nil end
    local ok, page = pcall(json_parse, raw)
    if ok and type(page) == "table" and type(page.props) == "table" then
        return page.props
    end
    return nil
end

local function clean(s)
    return type(s) == "string" and string_clean(s) or ""
end

local function coverUrl(novel)
    if type(novel.coverImage) == "string" and novel.coverImage ~= "" then
        return absUrl(novel.coverImage)
    end
    if type(novel.cover) == "table" and type(novel.cover.path) == "string" then
        return baseUrl .. "/storage/" .. novel.cover.path
    end
    return ""
end

local function toItem(novel)
    return {
        title = clean(novel.title),
        url = baseUrl .. "/series/" .. tostring(novel.slug or ""),
        cover = coverUrl(novel),
    }
end

local function browse(query)
    local body = fetchPage(baseUrl .. "/series?" .. query)
    local props = pageProps(body)
    local list = props and type(props.seriesList) == "table" and props.seriesList or nil
    if not list or type(list.data) ~= "table" then
        return { items = {}, hasNext = false }
    end
    local items = {}
    for _, novel in ipairs(list.data) do
        if type(novel) == "table" and novel.slug then
            table.insert(items, toItem(novel))
        end
    end
    local hasNext = type(list.next_page_url) == "string" and list.next_page_url ~= ""
    if not hasNext and tonumber(list.last_page) and tonumber(list.current_page) then
        hasNext = tonumber(list.current_page) < tonumber(list.last_page)
    end
    return { items = items, hasNext = hasNext }
end

function getCatalogList(index)
    return browse("page=" .. CATLIB.nextIndex(index) .. "&sort=trending")
end

function getCatalogSearch(index, query)
    -- The site's search has one page.
    if CATLIB.nextIndex(index) > 1 then return { items = {}, hasNext = false } end
    local data = fetchJson(baseUrl .. "/api/search?query=" .. url_encode(query))
    local series = data and type(data.data) == "table" and data.data.series or nil
    if type(series) ~= "table" then return { items = {}, hasNext = false } end
    local items = {}
    for _, novel in ipairs(series) do
        if type(novel) == "table" and novel.slug then
            table.insert(items, toItem(novel))
        end
    end
    return { items = items, hasNext = false }
end

local function slugOf(bookUrl)
    return bookUrl:match("/series/([^/?#]+)")
end

local function seriesProps(bookUrl)
    local slug = slugOf(bookUrl)
    if not slug then return nil end
    local props = pageProps(fetchPage(baseUrl .. "/series/" .. slug))
    return props
end

local function series(bookUrl)
    local props = seriesProps(bookUrl)
    local s = props and props.series or nil
    return type(s) == "table" and s or nil
end

function getBookTitle(bookUrl)
    local s = series(bookUrl)
    return s and clean(s.title) ~= "" and clean(s.title) or nil
end

function getBookCoverImageUrl(bookUrl)
    local s = series(bookUrl)
    if not s then return nil end
    local cover = coverUrl(s)
    return cover ~= "" and cover or nil
end

function getBookAuthor(bookUrl)
    local s = series(bookUrl)
    if s and type(s.user) == "table" and clean(s.user.name) ~= "" then
        return clean(s.user.name)
    end
    return nil
end

function getBookDescription(bookUrl)
    local s = series(bookUrl)
    if not s or type(s.description) ~= "string" then return nil end
    local cleaned = html_remove(s.description, "script", "style")
    local text = string_trim(html_text(cleaned))
    return text ~= "" and text or nil
end

function getBookGenres(bookUrl)
    local s = series(bookUrl)
    local genres = {}
    if s and type(s.genres) == "table" then
        for _, g in ipairs(s.genres) do
            if type(g) == "table" and clean(g.name) ~= "" then
                table.insert(genres, clean(g.name))
            end
        end
    end
    return genres
end

function getBookStatus(bookUrl)
    local s = series(bookUrl)
    if not s then return nil end
    local state = clean(s.story_state):lower()
    if state == "ongoing" then return "Ongoing" end
    if state == "completed" then return "Completed" end
    if state == "hiatus" then return "Hiatus" end
    if state == "dropped" or state == "cancelled" or state == "canceled" then
        return "Cancelled"
    end
    return nil
end

local function chapterData(bookUrl)
    local slug = slugOf(bookUrl)
    if not slug then return nil, nil end
    local data = fetchJson(baseUrl .. "/series/" .. slug .. "/chapters")
    if not data or type(data.chapters) ~= "table" then return nil, nil end
    local unlocked = {}
    if type(data.unlockedChapterIds) == "table" then
        for _, id in ipairs(data.unlockedChapterIds) do
            unlocked[tostring(id)] = true
        end
    end
    return data.chapters, unlocked
end

function getChapterList(bookUrl)
    local slug = slugOf(bookUrl)
    local raw, unlocked = chapterData(bookUrl)
    if not raw then return {} end
    local chapters = {}
    for _, c in ipairs(raw) do
        if type(c) == "table" then
            local isPremium
            if c.is_premium ~= nil then
                isPremium = c.is_premium == true
            else
                isPremium = (tonumber(c.price) or 0) > 0
            end
            local locked = isPremium and (c.id == nil or not unlocked[tostring(c.id)])
            local title = clean(c.name)
            if title == "" then title = clean(c.title) end
            if title == "" then title = "Chapter " .. tostring(c.number or "") end
            if locked then title = "🔒 " .. title end
            table.insert(chapters, {
                title = title,
                url = baseUrl .. "/series/" .. slug .. "/" .. tostring(c.slug or c.number or ""),
                num = tonumber(c.number) or 0,
            })
        end
    end
    table.sort(chapters, function(a, b) return a.num < b.num end)
    for _, ch in ipairs(chapters) do ch.num = nil end
    return chapters
end

function getChapterListHash(bookUrl)
    local slug = slugOf(bookUrl)
    if not slug then return nil end
    local data = fetchJson(baseUrl .. "/series/" .. slug .. "/chapters")
    if not data or type(data.chapters) ~= "table" then return nil end
    local maxNum = 0
    for _, c in ipairs(data.chapters) do
        if type(c) == "table" and (tonumber(c.number) or 0) > maxNum then
            maxNum = tonumber(c.number)
        end
    end
    return #data.chapters .. ":" .. maxNum
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local props = pageProps(html)
    local chapter = props and props.chapter or nil
    if type(chapter) ~= "table" then return "" end
    local content = type(chapter.content) == "string" and chapter.content or ""
    if props.isUnlocked == false or (content == "" and chapter.is_premium == true) then
        return "This chapter is locked on Bright Novels. Unlock it on the site to read it."
    end
    if content == "" then return "" end
    local cleaned = html_remove(content, "script", "style", "ins", "noscript", "iframe")
    return string_trim(html_text(cleaned))
end

-- Tag names to the site's slugs: lowercase, "/" and apostrophes dropped,
-- other runs of non-alphanumerics to "-".
local function tagSlugs(text)
    local slugs = {}
    for tag in tostring(text or ""):gmatch("[^,]+") do
        local slug = tag:lower():gsub("’", ""):gsub("['/]", ""):gsub("[^a-z0-9]+", "-")
            :gsub("^-+", ""):gsub("-+$", "")
        if slug ~= "" then table.insert(slugs, slug) end
    end
    return slugs
end

function getFilterList()
    return {
        { type = "select", key = "sort", label = "Sort", defaultValue = "trending", options = {
            { value = "trending", label = "Trending" }, { value = "", label = "Newest" },
            { value = "updated", label = "Recently updated" },
            { value = "title:asc", label = "Title A-Z" },
            { value = "title:desc", label = "Title Z-A" },
        } },
        { type = "select", key = "status", label = "Status", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "ongoing", label = "Ongoing" },
            { value = "completed", label = "Completed" }, { value = "hiatus", label = "Hiatus" },
        } },
        { type = "checkbox", key = "genres", label = "Genres (any of)", options = {
            { value = "action", label = "Action" }, { value = "adult", label = "Adult" },
            { value = "adventure", label = "Adventure" }, { value = "comedy", label = "Comedy" },
            { value = "drama", label = "Drama" }, { value = "ecchi", label = "Ecchi" },
            { value = "fantasy", label = "Fantasy" },
            { value = "gender-bender", label = "Gender Bender" },
            { value = "harem", label = "Harem" }, { value = "historical", label = "Historical" },
            { value = "horror", label = "Horror" }, { value = "josei", label = "Josei" },
            { value = "martial-arts", label = "Martial Arts" },
            { value = "mature", label = "Mature" }, { value = "mecha", label = "Mecha" },
            { value = "mystery", label = "Mystery" },
            { value = "psychological", label = "Psychological" },
            { value = "romance", label = "Romance" },
            { value = "school-life", label = "School Life" },
            { value = "sci-fi", label = "Sci-fi" }, { value = "seinen", label = "Seinen" },
            { value = "shoujo", label = "Shoujo" }, { value = "shoujo-ai", label = "Shoujo Ai" },
            { value = "shounen", label = "Shounen" },
            { value = "shounen-ai", label = "Shounen Ai" },
            { value = "slice-of-life", label = "Slice of Life" },
            { value = "smut", label = "Smut" }, { value = "sports", label = "Sports" },
            { value = "supernatural", label = "Supernatural" },
            { value = "tragedy", label = "Tragedy" }, { value = "wuxia", label = "Wuxia" },
            { value = "xianxia", label = "Xianxia" }, { value = "xuanhuan", label = "Xuanhuan" },
            { value = "yaoi", label = "Yaoi" }, { value = "yuri", label = "Yuri" },
        } },
        { type = "text", key = "tags", label = "Tags (names, comma-separated, any of)",
            defaultValue = "" },
    }
end

function getCatalogFiltered(index, filters)
    local query = { "page=" .. CATLIB.nextIndex(index) }
    local sort = filters["sort"] or "trending"
    if sort ~= "" then
        local by, order = sort:match("^([^:]+):?(.*)$")
        table.insert(query, "sort=" .. url_encode(by))
        if order and order ~= "" then
            table.insert(query, "order=" .. url_encode(order))
        end
    end
    if filters["status"] and filters["status"] ~= "" then
        table.insert(query, "status=" .. url_encode(filters["status"]))
    end
    local genres = filters["genres_included"] or {}
    if #genres > 0 then
        local encoded = {}
        for _, g in ipairs(genres) do table.insert(encoded, url_encode(g)) end
        table.insert(query, "genres=" .. table.concat(encoded, ","))
    end
    local tags = tagSlugs(filters["tags"] or "")
    if #tags > 0 then
        local encoded = {}
        for _, t in ipairs(tags) do table.insert(encoded, url_encode(t)) end
        table.insert(query, "tags=" .. table.concat(encoded, ","))
    end
    return browse(table.concat(query, "&"))
end
