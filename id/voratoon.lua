id       = "voratoon"
name     = "VoraToon"
version  = "1.0.4"
baseUrl  = "https://14.voratoon.com/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/voratoon.webp"
content_type = "manga"

-- ── Guard: old app builds without require_lib ────────────────────────────────
local libErr = nil
local HAS_LIBS = type(require_lib) == "function"

local function tryLib(name)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, name)
    if not ok then libErr = tostring(res) return nil end
    return res
end

local CATLIB = tryLib("catalog") or { nextIndex = function(index) return (index or 0) + 1 end }

-- ── Helpers ───────────────────────────────────────────────────────────────────
-- api.voratoon.com now returns an encrypted payload (x-payload-encrypted: v1)
-- that only the site's server can decrypt, so this plugin parses the SSR HTML
-- of 14.voratoon.com instead (browse / series / chapter pages are server-side
-- rendered with all data inline).

local function decodeEntities(s)
    if not s then return s end
    s = s:gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#x27;", "'")
         :gsub("&#39;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">")
    return s
end

local function fetchHtml(url)
    local r = http_get(url, { headers = { ["Referer"] = baseUrl } })
    if not r or not r.success or not r.body or r.body == "" then return nil end
    return r.body
end

local function slugFromUrl(bookUrl)
    return bookUrl and bookUrl:match("/series/([^/]+)") or nil
end

-- ── Catalog ───────────────────────────────────────────────────────────────────

local function parseCards(html)
    local items, seen = {}, {}
    if not html then return items end
    -- Card: <a class="card-image-wrapper" href="/series/SLUG"><img alt="TITLE" ... src="COVER"/>
    for slug, alt, cover in html:gmatch('class="card%-image%-wrapper" href="/series/([^"]+)">.-<img alt="([^"]*)"[^>]-src="([^"]+)"') do
        if not seen[slug] then
            seen[slug] = true
            table.insert(items, {
                title = decodeEntities(alt),
                url   = baseUrl .. "series/" .. slug,
                cover = decodeEntities(cover),
            })
        end
    end
    -- Fallback: title links without covers
    if #items == 0 then
        for slug, title in html:gmatch('class="card%-title" href="/series/([^"]+)">([^<]+)</a>') do
            if not seen[slug] then
                seen[slug] = true
                table.insert(items, {
                    title = decodeEntities(title),
                    url   = baseUrl .. "series/" .. slug,
                    cover = "",
                })
            end
        end
    end
    return items
end

local function browsePage(page, params)
    local qs = { "page=" .. tostring(page) }
    for _, p in ipairs(params or {}) do table.insert(qs, p) end
    local html = fetchHtml(baseUrl .. "browse?" .. table.concat(qs, "&"))
    local items = parseCards(html)
    -- Pagination links look like /browse?page=365 (last page); hasNext when a
    -- link to a higher page exists, or a full page of cards came back.
    local hasNext = false
    if html then
        for p in html:gmatch('href="/browse%?page=(%d+)"') do
            if tonumber(p) > page then hasNext = true break end
        end
    end
    if #items == 0 then hasNext = false end
    return { items = items, hasNext = hasNext }
end

function getCatalogList(index)
    return browsePage(CATLIB.nextIndex(index), { "sort=latest" })
end

function getCatalogSearch(index, query)
    return browsePage(CATLIB.nextIndex(index), { "q=" .. url_encode(query or "") })
end

-- ── Filters ───────────────────────────────────────────────────────────────────

function getFilterList()
    return {
        { key = "sort", label = "Sort", type = "select", options = {
            { value = "latest", label = "Latest Update" },
            { value = "newseries", label = "New Series" },
            { value = "bookmark", label = "Most Bookmark" },
            { value = "popular", label = "Popular" },
            { value = "rating", label = "Rating" },
            { value = "az", label = "A-Z" },
        }, defaultValue = "latest" },
        { key = "status", label = "Status", type = "select", options = {
            { value = "", label = "Any" },
            { value = "ongoing", label = "Ongoing" },
            { value = "completed", label = "Completed" },
            { value = "hiatus", label = "Hiatus" },
            { value = "cancelled", label = "Cancelled" },
        }, defaultValue = "" },
        { key = "format", label = "Format", type = "select", options = {
            { value = "", label = "Any" },
            { value = "manhwa", label = "Manhwa" },
            { value = "manhua", label = "Manhua" },
            { value = "manga", label = "Manga" },
            { value = "mangatoon", label = "Mangatoon" },
        }, defaultValue = "" },
        { key = "type", label = "Type", type = "select", options = {
            { value = "", label = "Any" },
            { value = "project", label = "Project" },
            { value = "mirror", label = "Mirror" },
        }, defaultValue = "" },
        { key = "genres", label = "Genres", type = "checkbox", options = {
            { value = "4-Koma", label = "4-Koma" },
            { value = "Action", label = "Action" },
            { value = "Adventure", label = "Adventure" },
            { value = "Comedy", label = "Comedy" },
            { value = "Cooking", label = "Cooking" },
            { value = "Demons", label = "Demons" },
            { value = "Drama", label = "Drama" },
            { value = "Fantasy", label = "Fantasy" },
            { value = "Game", label = "Game" },
            { value = "Gender Bender", label = "Gender Bender" },
            { value = "Gore", label = "Gore" },
            { value = "Harem", label = "Harem" },
            { value = "Historical", label = "Historical" },
            { value = "Horror", label = "Horror" },
            { value = "Isekai", label = "Isekai" },
            { value = "Josei", label = "Josei" },
            { value = "Magic", label = "Magic" },
            { value = "Martial Arts", label = "Martial Arts" },
            { value = "Mecha", label = "Mecha" },
            { value = "Medical", label = "Medical" },
            { value = "Military", label = "Military" },
            { value = "Music", label = "Music" },
            { value = "Mystery", label = "Mystery" },
            { value = "One-Shot", label = "One-Shot" },
            { value = "Police", label = "Police" },
            { value = "Psychological", label = "Psychological" },
            { value = "Reincarnation", label = "Reincarnation" },
            { value = "Romance", label = "Romance" },
            { value = "School", label = "School" },
            { value = "School Life", label = "School Life" },
            { value = "Sci-Fi", label = "Sci-Fi" },
            { value = "Seinen", label = "Seinen" },
            { value = "Shoujo", label = "Shoujo" },
            { value = "Shoujo Ai", label = "Shoujo Ai" },
            { value = "Shounen", label = "Shounen" },
            { value = "Shounen Ai", label = "Shounen Ai" },
            { value = "Slice of Life", label = "Slice of Life" },
            { value = "Sports", label = "Sports" },
            { value = "Super Power", label = "Super Power" },
            { value = "Supernatural", label = "Supernatural" },
            { value = "Thriller", label = "Thriller" },
            { value = "Tragedy", label = "Tragedy" },
            { value = "Vampire", label = "Vampire" },
            { value = "Webtoons", label = "Webtoons" },
            { value = "Yuri", label = "Yuri" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local params = {}
    local sort = filters["sort"]
    if sort and sort ~= "" then table.insert(params, "sort=" .. url_encode(sort)) end
    local status = filters["status"]
    if status and status ~= "" then table.insert(params, "status=" .. url_encode(status)) end
    local format = filters["format"]
    if format and format ~= "" then table.insert(params, "format=" .. url_encode(format)) end
    local type = filters["type"]
    if type and type ~= "" then table.insert(params, "type=" .. url_encode(type)) end
    local genres = filters["genres_included"]
    if genres and #genres > 0 then
        for _, g in ipairs(genres) do
            table.insert(params, "genre=" .. url_encode(g))
        end
    end
    return browsePage(CATLIB.nextIndex(index), params)
end

-- ── Book details ──────────────────────────────────────────────────────────────

local _pageCache = {}

local function fetchSeriesPage(slug)
    if _pageCache[slug] then return _pageCache[slug] end
    local html = fetchHtml(baseUrl .. "series/" .. slug)
    if html then _pageCache[slug] = html end
    return html
end

function getBookTitle(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local title = html:match('<h1 class="series%-title">([^<]+)</h1>')
    return title and decodeEntities(title) or nil
end

function getBookCoverImageUrl(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local cover = html:match('alt="Cover [^"]*"[^>]-src="([^"]+)"')
    return cover and decodeEntities(cover) or nil
end

function getBookDescription(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local text = html:match('<p class="synopsis synopsis%-desktop">([^<]+)</p>')
    if text and text ~= "" then return string_trim(decodeEntities(text)) end
    return nil
end

function getBookAuthor(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    -- Visible info row: <div class="info-list-item"><span>✎ Author</span><strong>NAME</strong></div>
    local author = html:match('info%-list%-item"><span>[^<]*Author</span><strong>([^<]+)</strong>')
    -- Fallbacks: article:author meta, then JSON-LD Person name.
    if not author or author == "" then
        author = html:match('property="article:author" content="([^"]+)"')
    end
    if not author or author == "" then
        author = html:match('"author":%{"@type":"Person","name":"([^"]+)"%}')
    end
    if author and author ~= "" and author ~= "VoraToon" then
        return string_trim(decodeEntities(author))
    end
    return nil
end

function getBookGenres(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return {} end
    local html = fetchSeriesPage(slug)
    if not html then return {} end
    local genres = {}
    for name in html:gmatch('class="tag" href="/browse%?genre=[^"]+">([^<]+)</a>') do
        local g = decodeEntities(name)
        if g ~= "Adult" and g ~= "Ecchi" and g ~= "Mature" then
            table.insert(genres, g)
        end
    end
    return genres
end

function getBookRating(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local r = html:match('rating%.png" width="64"/>([%d%.]+)')
    if r and tonumber(r) and tonumber(r) > 0 then return r .. "/10" end
    return nil
end

function getBookStatus(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local st = html:match('data%-status%-tone="([^"]+)"')
    if st and st ~= "" then
        return st:sub(1, 1):upper() .. st:sub(2)
    end
    return nil
end

function getBookChaptersCount(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    local html = fetchSeriesPage(slug)
    if not html then return nil end
    local count = html:match('<h2>(%d+)<!%-%- %-%-> <!%-%- %-%->Chapters</h2>')
    return count and tonumber(count) or nil
end

-- ── Chapter list ──────────────────────────────────────────────────────────────

function getChapterList(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return {} end
    local html = fetchSeriesPage(slug)
    if not html then return {} end
    local result, seen = {}, {}
    -- <a class="chapter-item" href="/series/SLUG/chapter/N">
    --   <span class="chapter-number">Chapter <!-- -->N</span>
    for idx in html:gmatch('class="chapter%-item" href="/series/[^"]+/chapter/([%d%.]+)"') do
        if not seen[idx] then
            seen[idx] = true
            table.insert(result, {
                title = "Chapter " .. idx,
                url   = baseUrl .. "series/" .. slug .. "/chapter/" .. idx,
            })
        end
    end
    -- Page lists newest first; guide wants chronological (oldest -> newest).
    local reversed = {}
    for i = #result, 1, -1 do
        table.insert(reversed, result[i])
    end
    return reversed
end

function getChapterListHash(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return "" end
    local html = fetchSeriesPage(slug)
    if not html then return "" end
    local idx = html:match('class="chapter%-item" href="/series/[^"]+/chapter/([%d%.]+)"')
    if not idx then return "" end
    return baseUrl .. "series/" .. slug .. "/chapter/" .. idx
end

-- ── Chapter pages ─────────────────────────────────────────────────────────────

local function parsePages(html)
    local pages, seen = {}, {}
    if not html then return pages end
    for src in html:gmatch('<img[^>]-src="(https://cdn%.voratoon%.com/[^"]+)"') do
        local url = decodeEntities(src)
        if not seen[url] then
            seen[url] = true
            table.insert(pages, url)
        end
    end
    return pages
end

function getPageList(html, url)
    local pages = parsePages(html)
    if #pages > 0 then return pages end
    -- Old library entries use /chapters/N (plural, now 404) and the host may
    -- hand us that error page; rebuild the current /chapter/N URL and fetch.
    local slug = url and url:match("/series/([^/]+)")
    local idx = url and url:match("/chapters?/([%d%.]+)")
    if slug and idx then
        pages = parsePages(fetchHtml(baseUrl .. "series/" .. slug .. "/chapter/" .. idx))
    end
    return pages
end

function getChapterText(html, url)
    local pages = getPageList(html, url)
    local imgs = {}
    for _, p in ipairs(pages) do
        table.insert(imgs, '<img src="' .. p:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
