id       = "comix"
name     = "Comix"
version  = "1.0.3"
-- Mirrors: comix.li (primary), comix.st, comix.ws — same backend/ids.
-- The JSON API (/api/v1/*) requires a per-request signature minted by the
-- site's obfuscated client (key material is only readable by executing its
-- secure chunk) and encrypts chapter responses, so this plugin does NOT
-- call it. Instead: catalog/detail from the server-rendered `initial-data`
-- JSON embedded in pages, and chapter list / page images from the rendered
-- DOM via webview_capture (the site's own client does the signing in-page).
--
-- Capture budget matters: older hosts allowed only 4 webview captures per
-- minute (1 concurrent) and returned nil over the limit; newer hosts queue
-- (12/minute). The 1.0.1 mirror fallback burned up to 3 captures per
-- chapter list and 4 per chapter, so a normal browse -> book -> chapter
-- flow hit the limit and got nil captures back ("episodes 0", "failed to
-- load page"). Keep captures to ONE per operation on the book/chapter's own
-- host, fall back to a second mirror only when the first yields nothing
-- usable, and cache chapter/page results for the session. Failures raise a
-- specific error instead of an empty list, so "host limit/timeout" is
-- distinguishable from "site returned a shell" in the reader.
baseUrl  = "https://comix.li/"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/comix.png"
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

-- Full path of a book/chapter URL. Never reconstruct /title/<hid>: hids can
-- contain hyphens (UUID-style) and truncating at the first hyphen produced
-- a wrong title URL, hence detail/chapter count 0 and an empty chapter list.
local function pathOf(url)
    if not url then return nil end
    local path = url:match("https?://[^/]+(/[^?#]*)") or url:match("^(/[^?#]*)")
    return path
end

local function hostOf(url)
    local host = url and url:match("^(https?://[^/]+)")
    if host then
        for _, h in ipairs(HOSTS) do
            if h == host then return host end
        end
    end
    return HOSTS[1]
end

-- Preferred host first, then the remaining mirrors.
local function hostOrder(preferred)
    local order = { preferred }
    for _, h in ipairs(HOSTS) do
        if h ~= preferred then table.insert(order, h) end
    end
    return order
end

-- Fetch a page from the first mirror that answers; returns html, host.
-- Plain HTTP, no capture budget involved.
local function fetchPage(path, preferred)
    for _, host in ipairs(hostOrder(preferred or HOSTS[1])) do
        local r = http_get(host .. path, {
            headers = { ["Accept"] = "text/html", ["Referer"] = host .. "/" },
        })
        if r.success and r.body and r.body:find("initial-data", 1, true) then
            return r.body, host
        end
    end
    return nil, preferred or HOSTS[1]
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
local _lastCaptureNote = nil

local function captureOnce(host, path, waitFor, settle, clicks)
    if type(webview_capture) ~= "function" then
        _lastCaptureNote = "webview_capture is not available in this app version"
        return nil
    end
    local cap = webview_capture(host .. path, {
        waitFor = waitFor,
        clicks  = clicks,
        settle  = settle or 3500,
        capture = true,
        probe   = true,
        timeout = 60000,
    })
    if type(cap) ~= "table" then
        -- Host returned nil: launch limit, timeout, or a blocked/challenged
        -- page. NOT the same as "the chapter has no pages".
        _lastCaptureNote = "the app returned no capture (capture limit or timeout); wait a minute and retry"
        return nil
    end
    -- A capture whose DOM read timed out can still carry every image
    -- request the reader made; discarding it for empty html threw away
    -- exactly the pages we came for.
    local hasHtml = cap.html and cap.html ~= ""
    local hasRequests = type(cap.requests) == "table" and #cap.requests > 0
    local hasSteps = type(cap.steps) == "table" and #cap.steps > 0
    if hasHtml or hasRequests or hasSteps then
        if not hasHtml then
            _lastCaptureNote = "capture had no DOM, only recorded requests"
        end
        return cap
    end
    _lastCaptureNote = "capture was empty (site shell or challenge page)"
    return nil
end

-- One capture on the preferred host; a second mirror is tried ONLY when the
-- first capture is unusable per `accept(cap)` (shell/WAF page), and never a
-- third — see the capture-budget note at the top. Returns cap, host.
local function captureSmart(path, preferred, waitFor, settle, accept)
    _lastCaptureNote = nil
    local fallback, fallbackHost = nil, preferred
    local order = hostOrder(preferred)
    for i = 1, math.min(2, #order) do
        local host = order[i]
        local cap = captureOnce(host, path, waitFor, settle)
        if cap then
            if not accept or accept(cap) then return cap, host end
            if not fallback then fallback, fallbackHost = cap, host end
        end
    end
    if fallback then
        _lastCaptureNote = "the rendered page had none of the expected content (site shell or challenge page)"
    end
    return fallback, fallbackHost
end

-- Parse /title/<hid>-<slug> cards out of rendered browse/search DOM.
local function itemsFromDom(html, host)
    local items, seen = {}, {}
    if not html then return items end
    for href, inner in html:gmatch('<a[^>]-href="(/title/[^"]*)"[^>]*>(.-)</a>') do
        local segment = href:match("/title/([^/]+)")
        if segment and not seen[segment]
            and not href:find("/%d+%-chapter") then
            local title = inner:match('alt="([^"]+)"')
                or inner:match('title="([^"]+)"')
            local cover = inner:match('<img[^>]-src="([^"]+)"')
            if title and title ~= "" then
                seen[segment] = true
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
    local cap, host = captureSmart(
        "/browse?order[chapter_updated_at]=desc&page=" .. page,
        HOSTS[1], 'a[href*="title"]', 3500,
        function(c) return #itemsFromDom(c.html, HOSTS[1]) > 0 end)
    local items = itemsFromDom(cap and cap.html, host)
    return { items = items, hasNext = #items > 0 }
end

function getCatalogSearch(index, query)
    local page = pageOf(index)
    local cap, host = captureSmart(
        "/browse?keyword=" .. url_encode(query) .. "&page=" .. page,
        HOSTS[1], 'a[href*="title"]', 3500,
        function(c) return #itemsFromDom(c.html, HOSTS[1]) > 0 end)
    local items = itemsFromDom(cap and cap.html, host)
    return { items = items, hasNext = #items >= 20 }
end

-- ── Book details (SSR initial-data) ───────────────────────────────────────────

local _detailCache = {}

local function fetchDetail(bookUrl)
    local path = pathOf(bookUrl)
    if not path then return nil, HOSTS[1] end
    if _detailCache[path] then return _detailCache[path], hostOf(bookUrl) end
    local html, host = fetchPage(path, hostOf(bookUrl))
    local data = initialData(html)
    if data and data.queries then
        for k, v in pairs(data.queries) do
            if type(v) == "table" and v.hid and v.title
                and (k:find('"detail"', 1, true) or v.synopsis ~= nil) then
                _detailCache[path] = v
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
-- Chapter rows are <a class="mchap-row__primary" href="/title/<hid>-<slug>/
-- <chapterId>-chapter-<num>">. The list itself is loaded client-side through
-- the signed API, so it only exists in the rendered DOM (and, when the API
-- answer is not encrypted, in the probe's recorded fetch bodies).

local _chapterCache = {}

local function chaptersFromCapture(cap, host)
    local chapters, seenHref, seenNum = {}, {}, {}
    local function add(href, label)
        if not href then return end
        href = href:gsub("\\/", "/"):gsub("&amp;", "&")
        local path = pathOf(href)
        if not path or seenHref[path] then return end
        local num = path:match("%-chapter%-([%d%.]+)")
        if not num then return end
        local n = tonumber(num) or 0
        -- Same chapter from several scanlation groups: keep the first.
        if seenNum[n] then return end
        seenHref[path] = true
        seenNum[n] = true
        local title = nil
        if label then
            local cleaned = label:gsub("<[^>]*>", " ")
            cleaned = cleaned:gsub("%s+", " ")
            title = string_trim(cleaned)
        end
        if not title or title == "" then title = "Chapter " .. num end
        table.insert(chapters, { title = title, url = host .. path, _num = n })
    end
    local html = cap and cap.html or ""
    -- Preferred: the actual chapter-row anchors (label = row text).
    for href, inner in html:gmatch(
        '<a[^>]-class="[^"]*mchap%-row__primary[^"]*"[^>]-href="([^"]+)"[^>]*>(.-)</a>') do
        add(href, inner)
    end
    for inner, href in html:gmatch(
        '<a[^>]-href="([^"]+)"[^>]-class="[^"]*mchap%-row__primary[^"]*"[^>]*>(.-)</a>') do
        add(href, inner)
    end
    -- Fallback: any chapter href in the DOM.
    if #chapters == 0 then
        for href in html:gmatch('href="([^"]*/%d+%-chapter[^"]*)"') do
            add(href)
        end
    end
    -- Fallback: chapter URLs inside the probe's recorded fetch bodies
    -- (covers a virtualized/paginated list that never mounted its rows).
    if #chapters == 0 and cap and type(cap.probe) == "string" then
        for href in cap.probe:gmatch('(/title/[^"\\]*/%d+%-chapter[^"\\]*)') do
            add(href)
        end
    end
    table.sort(chapters, function(a, b) return a._num < b._num end)
    for _, ch in ipairs(chapters) do ch._num = nil end
    return chapters
end

function getChapterList(bookUrl)
    local path = pathOf(bookUrl)
    if not path then return {} end
    if _chapterCache[path] then return _chapterCache[path] end
    local cap, host = captureSmart(path, hostOf(bookUrl),
        ".mchap-row__primary", 5000,
        function(c) return #chaptersFromCapture(c, HOSTS[1]) > 0 end)
    local chapters = chaptersFromCapture(cap, host)
    if #chapters > 0 then
        _chapterCache[path] = chapters
        return chapters
    end
    error("Comix: could not load the chapter list — "
        .. (_lastCaptureNote or "no chapter rows in the rendered page"), 0)
end

function getBookChaptersCount(bookUrl)
    local path = pathOf(bookUrl)
    if path and _chapterCache[path] then return #_chapterCache[path] end
    local d = fetchDetail(bookUrl)
    if d and d.latestChapter and d.latestChapter > 0 then
        return math.floor(d.latestChapter)
    end
    return nil
end

-- ── Pages (rendered reader) ───────────────────────────────────────────────────
-- Reader imgs carry class "rpage-page__img" and alt "Page N", but with the
-- site's default preload="some" only a window around the visible pages is
-- mounted (visible -3/+2); the rest are placeholders. So: one capture for
-- the first window, and only when pages are missing a second capture that
-- clicks placeholders at 1/3, 2/3 and the end, merging DOM imgs AND the
-- recorded image requests from both sessions (requests accumulate across
-- clicks even though earlier imgs unmount again).

local _pageCache = {}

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

-- Collect into `sink` ({byNum={}, extra={}, seen={}}); returns total pages.
local function collectPages(cap, host, sink)
    local function add(src, num)
        local url = cleanImgUrl(src, host)
        if not url or sink.seen[url] then return end
        sink.seen[url] = true
        if num and not sink.byNum[num] then sink.byNum[num] = url
        else table.insert(sink.extra, url) end
    end
    local dom = cap and cap.html or ""
    local total = nil
    for n in dom:gmatch('data%-page="(%d+)"') do
        local v = tonumber(n)
        if v and (not total or v > total) then total = v end
    end
    for tag in dom:gmatch("<img[^>]*>") do
        local num = tonumber(tag:match('alt="Page (%d+)"') or "")
        -- Reader imgs (rpage-page__img), plus any img the site labels
        -- "Page N" if the class name ever changes.
        if tag:find("rpage%-page__img") or num then
            local src = tag:match('src="([^"]+)"')
                or tag:match("src='([^']+)'")
                or tag:match('data%-src="([^"]+)"')
            if not src then
                local srcset = tag:match('srcset="([^"]+)"')
                if srcset then
                    -- Last srcset entry is the largest rendition.
                    for entry in srcset:gmatch("[^,]+") do
                        src = entry:match("^%s*(%S+)") or src
                    end
                end
            end
            add(src, num)
        end
    end
    -- Recorded image requests: every page img the session actually loaded,
    -- including windows that have since unmounted. Appended after the
    -- numbered DOM pages; only used for pages the DOM no longer shows.
    local function addRequest(u)
        if type(u) == "string"
            and (u:find("%.webp") or u:find("%.jpg") or u:find("%.jpeg")
                or u:find("%.png") or u:find("%.avif")) then
            -- Parenthesized: gsub also returns a count, which add()
            -- would otherwise take as the page number.
            add((u:gsub("\\/", "/")))
        end
    end
    if cap and type(cap.requests) == "table" then
        for _, req in ipairs(cap.requests) do
            addRequest(type(req) == "table" and req.url or req)
        end
    end
    -- Per-click step deltas (same requests, but present even if a host
    -- build truncates the flat list).
    if cap and type(cap.steps) == "table" then
        for _, step in ipairs(cap.steps) do
            if type(step) == "table" and type(step.requests) == "table" then
                for _, req in ipairs(step.requests) do
                    addRequest(type(req) == "table" and req.url or req)
                end
            end
        end
    end
    -- Probe fetch/XHR bodies: when the chapter API answer is not
    -- encrypted, page image URLs appear in it verbatim.
    if cap and type(cap.probe) == "string" then
        for u in cap.probe:gmatch('(https?:[^"\\ ]+%.webp[^"\\ ]*)') do addRequest(u) end
        for u in cap.probe:gmatch('(https?:[^"\\ ]+%.jpe?g[^"\\ ]*)') do addRequest(u) end
        for u in cap.probe:gmatch('(https?:[^"\\ ]+%.png[^"\\ ]*)') do addRequest(u) end
        for u in cap.probe:gmatch('(https?:[^"\\ ]+%.avif[^"\\ ]*)') do addRequest(u) end
    end
    return total
end

local function sinkPages(sink, total)
    local pages, nums = {}, {}
    for n in pairs(sink.byNum) do table.insert(nums, n) end
    table.sort(nums)
    for _, n in ipairs(nums) do table.insert(pages, sink.byNum[n]) end
    -- Request-only pages (middle windows) arrive out of order; when their
    -- filenames carry a plausible page number, sort by it.
    local extra = {}
    for _, u in ipairs(sink.extra) do
        local base = u:match("([^/]+)%?") or u:match("([^/]+)$") or u
        local n = tonumber(base:match("(%d+)[^%d]*$") or "")
        if n and total and (n < 1 or n > total) then n = nil end
        table.insert(extra, { url = u, num = n })
    end
    local numbered, rest = {}, {}
    for _, e in ipairs(extra) do
        if e.num and not sink.byNum[e.num] and not numbered[e.num] then
            numbered[e.num] = e.url
        else
            table.insert(rest, e.url)
        end
    end
    if next(numbered) then
        -- Rebuild in page order: DOM-numbered + filename-numbered merged.
        pages = {}
        local all = {}
        for n, u in pairs(sink.byNum) do all[n] = u end
        for n, u in pairs(numbered) do all[n] = u end
        local keys = {}
        for n in pairs(all) do table.insert(keys, n) end
        table.sort(keys)
        for _, n in ipairs(keys) do table.insert(pages, all[n]) end
    end
    for _, u in ipairs(rest) do table.insert(pages, u) end
    if total and #pages > total then
        while #pages > total do table.remove(pages) end
    end
    return pages
end

function getPageList(html, url)
    local path = pathOf(url)
    if not path then return {} end
    if _pageCache[path] then return _pageCache[path] end
    local preferred = hostOf(url)
    local sink = { byNum = {}, extra = {}, seen = {} }
    local cap, host = captureSmart(path, preferred,
        ".rpage-page__img", 6000,
        function(c)
            local probe = { byNum = {}, extra = {}, seen = {} }
            collectPages(c, HOSTS[1], probe)
            return #sinkPages(probe) > 0
        end)
    local total = collectPages(cap, host, sink)
    local pages = sinkPages(sink, total)
    if #pages > 0 and total and #pages < total then
        -- Mount the rest: clicking a placeholder scrolls it into view and
        -- shifts the preload window. One extra capture, same host.
        local clicks = {}
        for _, frac in ipairs({ 0.34, 0.67, 1.0 }) do
            local n = math.max(1, math.floor(total * frac))
            table.insert(clicks, '.rpage-page[data-page="' .. n .. '"]')
        end
        local cap2 = captureOnce(host, path, ".rpage-page__img", 2500, clicks)
        collectPages(cap2, host, sink)
        pages = sinkPages(sink, total)
    end
    if #pages > 0 then
        _pageCache[path] = pages
        return pages
    end
    error("Comix: could not load chapter pages — "
        .. (_lastCaptureNote or "no page images in the rendered reader"), 0)
end

function getChapterText(html, url)
    local imgs = {}
    for _, p in ipairs(getPageList(html, url)) do
        table.insert(imgs, '<img src="' .. p:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
