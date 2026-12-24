id       = "comix"
name     = "Comix"
version  = "1.0.0"
-- Mirrors: comix.li (primary), comix.st, comix.ws — same backend/ids.
-- The JSON API (/api/v1/*) requires a per-request signature minted by the
-- site's obfuscated client and encrypts chapter responses; the signing
-- material rotates with frontend builds, so this plugin does NOT call it.
-- Instead: catalog/detail from the server-rendered `initial-data` JSON
-- embedded in pages, and chapter list / page images from the rendered DOM
-- via webview_capture (the site's own client does the signing in-page).
baseUrl  = "https://comix.li/"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/comix.png"
content_type = "manga"

local HOSTS = { "https://comix.li", "https://comix.st", "https://comix.ws" }

local libErr = nil
local HAS_LIBS = type(require_lib) == "function"
local function tryLib(name)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, name)
    if not ok then libErr = tostring(res) return nil end
    return res
end
local CATLIB = tryLib("catalog")
local function pageOf(index)
    if CATLIB then return CATLIB.nextIndex(index) end
    return (index or 0) + 1
end

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function hidFromUrl(bookUrl)
    return bookUrl:match("/title/([%w]+)")
end

-- Fetch a page from the first mirror that answers; returns html, host.
local function fetchPage(path)
    for _, host in ipairs(HOSTS) do
        local r = http_get(host .. path, {
            headers = { ["Accept"] = "text/html", ["Referer"] = host .. "/" },
        })
        if r.success and r.body and r.body:find("initial-data", 1, true) then
            return r.body, host
        end
    end
    return nil, HOSTS[1]
end

-- Embedded SSR JSON: <script id="initial-data" ...>{...}</script>
local function initialData(html)
    if not html then return nil end
    local json = html:match('id="initial%-data"[^>]*>(.-)</script>')
    if not json then return nil end
    local ok, data = pcall(json_parse, json)
    if ok then return data end
    return nil
end

local function coverOf(m, host)
    local poster = m.poster
    local path = poster and (poster.large or poster.medium)
    if not path or path == "" then return "" end
    if path:sub(1, 4) == "http" then return path end
    return host .. path
end

local function itemsFrom(list, host)
    local items, seen = {}, {}
    for _, m in ipairs(list or {}) do
        -- SFW only: skip adult-rated entries (user removed adult sources).
        if m.hid and m.title and m.contentRating ~= "erotica"
            and m.contentRating ~= "pornographic" and not seen[m.hid] then
            seen[m.hid] = true
            table.insert(items, {
                title = m.title,
                url   = host .. (m.url or ("/title/" .. m.hid)),
                cover = coverOf(m, host),
            })
        end
    end
    return items
end

-- Rendered DOM via the app WebView (site client signs API calls itself).
local function captureHtml(path, waitFor)
    if type(webview_capture) ~= "function" then return nil end
    for _, host in ipairs(HOSTS) do
        local cap = webview_capture(host .. path, {
            waitFor = waitFor,
            settle  = 3500,
            capture = true,
            probe   = true,
            timeout = 60000,
        })
        if type(cap) == "table" and cap.html and cap.html ~= "" then
            return cap.html, host, cap
        end
    end
    return nil, HOSTS[1], nil
end

-- Parse /title/<hid>-<slug> cards out of rendered browse/search DOM.
local function itemsFromDom(html, host)
    local items, seen = {}, {}
    if not html then return items end
    for href, inner in html:gmatch('<a[^>]-href="(/title/[%w][^"]*)"[^>]*>(.-)</a>') do
        local hid = href:match("/title/([%w]+)")
        if hid and not seen[hid] and not href:find("/%d+%-chapter") then
            local title = inner:match('alt="([^"]+)"')
                or inner:match('title="([^"]+)"')
            local cover = inner:match('<img[^>]-src="([^"]+)"')
            if title and title ~= "" then
                seen[hid] = true
                if cover and cover:sub(1, 4) ~= "http" then
                    cover = host .. cover
                end
                table.insert(items, {
                    title = title,
                    url   = host .. href,
                    cover = cover or "",
                })
            end
        end
    end
    return items
end

-- ── Catalog ───────────────────────────────────────────────────────────────────

function getCatalogList(index)
    local page = pageOf(index)
    if page == 1 then
        -- Home SSR embeds the trending top-50 (safe/suggestive only).
        local html, host = fetchPage("/")
        local data = initialData(html)
        if data and data.queries then
            for _, v in pairs(data.queries) do
                if type(v) == "table" and v[1] and v[1].hid then
                    return { items = itemsFrom(v, host), hasNext = true }
                end
            end
        end
    end
    local html, host = captureHtml(
        "/browse?order[chapter_updated_at]=desc&page=" .. page,
        'a[href^="/title/"]')
    local items = itemsFromDom(html, host)
    return { items = items, hasNext = #items > 0 }
end

function getCatalogSearch(index, query)
    local page = pageOf(index)
    local html, host = captureHtml(
        "/browse?keyword=" .. url_encode(query) .. "&page=" .. page,
        'a[href^="/title/"]')
    local items = itemsFromDom(html, host)
    return { items = items, hasNext = #items >= 20 }
end

-- ── Book details (SSR initial-data) ───────────────────────────────────────────

local _detailCache = {}

local function fetchDetail(bookUrl)
    local hid = hidFromUrl(bookUrl)
    if not hid then return nil, HOSTS[1] end
    if _detailCache[hid] then return _detailCache[hid], HOSTS[1] end
    local html, host = fetchPage("/title/" .. hid)
    local data = initialData(html)
    if data and data.queries then
        for k, v in pairs(data.queries) do
            if k:find('"detail"', 1, true) and type(v) == "table" and v.hid then
                _detailCache[hid] = v
                return v, host
            end
        end
    end
    return nil, host
end

function getBookTitle(bookUrl)
    local d = fetchDetail(bookUrl)
    return d and d.title or nil
end

function getBookCoverImageUrl(bookUrl)
    local d, host = fetchDetail(bookUrl)
    if not d then return nil end
    local cover = coverOf(d, host)
    return cover ~= "" and cover or nil
end

function getBookDescription(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.synopsis or d.synopsis == "" then return nil end
    return string_trim(d.synopsis)
end

function getBookGenres(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return {} end
    local genres = {}
    for _, g in ipairs(d.genres or {}) do
        local label = type(g) == "table" and (g.title or g.name) or g
        if label and label ~= "" and label ~= "Adult" and label ~= "Hentai" then
            table.insert(genres, label)
        end
    end
    if d.type and d.type ~= "" then
        table.insert(genres, d.type:sub(1, 1):upper() .. d.type:sub(2))
    end
    return genres
end

function getBookAuthor(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.authors or not d.authors[1] then return nil end
    local a = d.authors[1]
    return type(a) == "table" and (a.title or a.name) or a
end

function getBookRating(bookUrl)
    local d = fetchDetail(bookUrl)
    if d and d.ratedAvg and d.ratedAvg > 0 then
        return string.format("%.1f/10", d.ratedAvg)
    end
    return nil
end

function getBookStatus(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    if d.status == "releasing" then return "Ongoing" end
    if d.status == "finished" then return "Completed" end
    if d.status == "hiatus" then return "Hiatus" end
    if d.status == "cancelled" then return "Cancelled" end
    return nil
end

-- ── Chapter list (rendered title page) ────────────────────────────────────────

function getChapterList(bookUrl)
    local hid = hidFromUrl(bookUrl)
    if not hid then return {} end
    local html, host = captureHtml("/title/" .. hid, 'a[href*="-chapter-"]')
    local chapters, seen = {}, {}
    if html then
        for href in html:gmatch('href="(/title/[^"]*/%d+%-chapter[^"]*)"') do
            if not seen[href] then
                seen[href] = true
                local num = href:match("%-chapter%-([%d%.]+)") or ""
                table.insert(chapters, {
                    title = "Chapter " .. num,
                    url   = host .. href,
                    _num  = tonumber(num) or 0,
                })
            end
        end
    end
    table.sort(chapters, function(a, b) return a._num < b._num end)
    for _, ch in ipairs(chapters) do ch._num = nil end
    return chapters
end

function getBookChaptersCount(bookUrl)
    local d = fetchDetail(bookUrl)
    if d and d.latestChapter and d.latestChapter > 0 then
        return math.floor(d.latestChapter)
    end
    return nil
end

-- ── Pages (rendered reader) ───────────────────────────────────────────────────

function getPageList(html, url)
    local path = url:match("https?://[^/]+(/.*)") or url
    local dom, host, cap = captureHtml(path, "img")
    local pages, seen = {}, {}
    local function add(src)
        if not src or src == "" or seen[src] then return end
        -- Skip site assets, covers and avatars; keep chapter page images.
        if src:find("/assets/", 1, true) or src:find("/images/covers/", 1, true)
            or src:find("icon", 1, true) or src:find("avatar", 1, true) then
            return
        end
        if src:sub(1, 4) ~= "http" then src = host .. src end
        seen[src] = true
        table.insert(pages, src)
    end
    if dom then
        for src in dom:gmatch('<img[^>]-src="([^"]+)"') do add(src) end
    end
    if #pages == 0 and cap and type(cap.requests) == "table" then
        for _, req in ipairs(cap.requests) do
            local u = type(req) == "table" and req.url or req
            if type(u) == "string"
                and (u:find("%.webp") or u:find("%.jpg") or u:find("%.png")) then
                add(u)
            end
        end
    end
    return pages
end

function getChapterText(html, url)
    local imgs = {}
    for _, p in ipairs(getPageList(html, url)) do
        table.insert(imgs, '<img src="' .. p:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
