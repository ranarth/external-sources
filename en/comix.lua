id       = "comix"
name     = "Comix"
version  = "1.0.1"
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
-- NOTE: host selector validation rejects "/" and "^", so waitFor selectors
-- must avoid them (a[href^="/title/"] silently returns nil from the host).
local function captureOnce(host, path, waitFor, settle, clicks)
    if type(webview_capture) ~= "function" then return nil end
    local cap = webview_capture(host .. path, {
        waitFor = waitFor,
        clicks  = clicks,
        settle  = settle or 3500,
        capture = true,
        probe   = true,
        timeout = 60000,
    })
    if type(cap) == "table" and cap.html and cap.html ~= "" then
        return cap
    end
    return nil
end

-- Try every mirror until `accept(html, cap)` passes: a mirror can answer
-- with a reader/browse shell whose content never rendered (empty pages),
-- and stopping at the first non-empty HTML was the "Chapter pages are
-- empty" bug. Without accept, first non-empty HTML wins (old behavior).
local function captureHtml(path, waitFor, accept, settle)
    local fallbackHtml, fallbackHost, fallbackCap = nil, HOSTS[1], nil
    for _, host in ipairs(HOSTS) do
        local cap = captureOnce(host, path, waitFor, settle)
        if cap then
            if not accept or accept(cap.html, cap) then
                return cap.html, host, cap
            end
            if not fallbackHtml then
                fallbackHtml, fallbackHost, fallbackCap = cap.html, host, cap
            end
        end
    end
    return fallbackHtml, fallbackHost, fallbackCap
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
        'a[href*="title"]',
        function(h) return #itemsFromDom(h, HOSTS[1]) > 0 end)
    local items = itemsFromDom(html, host)
    return { items = items, hasNext = #items > 0 }
end

function getCatalogSearch(index, query)
    local page = pageOf(index)
    local html, host = captureHtml(
        "/browse?keyword=" .. url_encode(query) .. "&page=" .. page,
        'a[href*="title"]',
        function(h) return #itemsFromDom(h, HOSTS[1]) > 0 end)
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
    local html, host = captureHtml("/title/" .. hid, 'a[href*="-chapter-"]',
        function(h) return h:find("-chapter-", 1, true) ~= nil end)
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
-- Reader imgs carry class "rpage-page__img" and alt "Page N"; they mount
-- only for a preload window around the current page (or all pages when the
-- site's preload setting is "all"). Waiting for a bare "img" matched the
-- header logo instantly, so capture raced the signed chapter API and often
-- read the shell before any page mounted -> "Chapter pages are empty".

local function cleanImgUrl(src, host)
    if not src or src == "" then return nil end
    src = src:gsub("&amp;", "&")
    if src:sub(1, 5) == "data:" or src:sub(1, 5) == "blob:" then return nil end
    -- Skip site assets, covers, avatars and banners; keep chapter pages.
    if src:find("/assets/", 1, true) or src:find("/images/covers/", 1, true)
        or src:find("/images/avatars/", 1, true)
        or src:find("avatar", 1, true) or src:find("pbanner", 1, true)
        or src:find("logo", 1, true) then
        return nil
    end
    if src:sub(1, 2) == "//" then return "https:" .. src end
    if src:sub(1, 4) ~= "http" then return host .. src end
    return src
end

-- Returns ordered page urls + total page count (from loader counters).
local function pagesFromCapture(cap, host)
    local byNum, unnumbered, seen = {}, {}, {}
    local function add(src, num)
        local url = cleanImgUrl(src, host)
        if not url or seen[url] then return end
        seen[url] = true
        if num and not byNum[num] then byNum[num] = url
        else table.insert(unnumbered, url) end
    end
    local dom = cap and cap.html or ""
    local total = nil
    for n in dom:gmatch('data%-page="(%d+)"') do
        local v = tonumber(n)
        if v and (not total or v > total) then total = v end
    end
    -- Preferred: real reader page imgs (src, else srcset/data-src).
    for tag in dom:gmatch("<img[^>]*>") do
        if tag:find("rpage%-page__img") then
            local num = tonumber(tag:match('alt="Page (%d+)"') or "")
            local src = tag:match('src="([^"]+)"')
                or tag:match("src='([^']+)'")
                or tag:match('data%-src="([^"]+)"')
            if not src then
                local srcset = tag:match('srcset="([^"]+)"')
                if srcset then src = srcset:match("^%s*(%S+)") end
            end
            add(src, num)
        end
    end
    -- Fallback: any img in DOM, then recorded image requests.
    if not next(byNum) and #unnumbered == 0 then
        for tag in dom:gmatch("<img[^>]*>") do
            add(tag:match('src="([^"]+)"') or tag:match('data%-src="([^"]+)"'))
        end
    end
    if not next(byNum) and #unnumbered == 0
        and cap and type(cap.requests) == "table" then
        for _, req in ipairs(cap.requests) do
            local u = type(req) == "table" and req.url or req
            if type(u) == "string"
                and (u:find("%.webp") or u:find("%.jpg") or u:find("%.jpeg")
                    or u:find("%.png") or u:find("%.avif")) then
                add(u)
            end
        end
    end
    local pages = {}
    local nums = {}
    for n in pairs(byNum) do table.insert(nums, n) end
    table.sort(nums)
    for _, n in ipairs(nums) do table.insert(pages, byNum[n]) end
    for _, u in ipairs(unnumbered) do table.insert(pages, u) end
    return pages, total
end

function getPageList(html, url)
    local path = url:match("https?://[^/]+(/.*)") or url
    for _, host in ipairs(HOSTS) do
        -- Wait for an actual reader page img (host polls up to 10s), then
        -- settle longer so the preload window finishes mounting.
        local cap = captureOnce(host, path, ".rpage-page__img", 6000)
        local pages, total = pagesFromCapture(cap, host)
        if #pages > 0 then
            if total and #pages < total then
                -- Mount more of the chapter: clicking a page placeholder
                -- scrolls it into view, shifting the preload window; the
                -- site keeps already-mounted pages in the DOM.
                local clicks = {}
                for _, frac in ipairs({ 0.34, 0.67, 1.0 }) do
                    local n = math.max(1, math.floor(total * frac))
                    table.insert(clicks,
                        '.rpage-page[data-page="' .. n .. '"]')
                end
                local cap2 = captureOnce(host, path, ".rpage-page__img",
                    3000, clicks)
                local more = pagesFromCapture(cap2, host)
                local seen = {}
                for _, u in ipairs(pages) do seen[u] = true end
                for _, u in ipairs(more) do
                    if not seen[u] then
                        seen[u] = true
                        table.insert(pages, u)
                    end
                end
            end
            return pages
        end
    end
    return {}
end

function getChapterText(html, url)
    local imgs = {}
    for _, p in ipairs(getPageList(html, url)) do
        table.insert(imgs, '<img src="' .. p:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
