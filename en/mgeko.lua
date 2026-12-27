id       = "mgeko"
name     = "MGEKO"
version  = "1.0.11"
baseUrl  = "https://www.mgeko.cc"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/mgeko.png"
content_type = "manga"

-- MGEKO (the user asked for "MGECO" / mgeco.cc, which is a Coming Soon page;
-- the live site is mgeko.cc, keiyoushi MangaRawClub baseUrl www.mgeko.cc).
--
-- Surface verified live:
--   Catalog/search: WebView capture of /browse-comics/?page=N&sort=latest
--          &safe_mode=1 (search adds q=<query>), cards .comic-card,
--          title .comic-card__title a, cover .comic-card__cover img
--          (data-src/src), href /manga/<slug>/.
--   Detail /manga/<slug>/: .novel-header, author .author a (title attr),
--          description .description, genres .categories a[href*=genre],
--          status div.header-stats strong.completed/ongoing,
--          cover .cover img, title h1 / og:title.
--   Chapters GET <bookUrl>all-chapters/: ul.chapter-list > li a,
--          .chapter-title/.chapter-number ownText (strip "-eng-li"),
--          .chapter-update datetime attr.
--   Pages: #chapter-reader img (src/data-src), excluding credits-mgeko.png.
--
-- safe_mode=1 is sent on every catalog/search request so NSFW titles stay
-- hidden; adult genre labels are also filtered out of the detail metadata.
--
-- 1.0.2: the site 403s the app's HTTP client on-device and the engine
-- THROWS a Network error on that 403 instead of returning r.success=false,
-- so every unprotected http_get aborted the call and no fallback ever ran.
-- All requests now go through pcall (safeGet / pcall'd fetch lib), and
-- catalog, search, detail, chapter list and pages each fall back to ONE
-- webview_capture of the rendered page (the WebView passes where the raw
-- client is blocked), parsed with the same selectors as the HTTP path.
-- Capture budget: at most one capture per operation; captured detail pages
-- are session-cached (incl. a short failure cooldown) so the parallel
-- getBook* calls cannot each burn a capture.
--
-- 1.0.3: catalog/search are WEBVIEW-FIRST on the browse page itself
-- (user-suggested https://www.mgeko.cc/browse-comics/). The page is
-- server-rendered: ?page=N and ?q=<query> are honoured server-side
-- (verified live, 24 cards/page, pagination links ?page=N+1 present),
-- so one capture of the rendered page replaces the /data/ JSON call
-- that 403s on-device. The JSON endpoint + /search/ page remain only as
-- fallbacks when a capture yields nothing. Card parsing also falls back
-- to bare /manga/ anchors in case the WebView DOM drops .comic-card.
--
-- 1.0.10: catalog/search are capture-only. The /browse-comics/data/
-- endpoint is never called: on-device its 403 surfaces as a host
-- Network throw that pcall cannot catch, aborting the whole catalog
-- call. One WebView capture of /browse-comics/ with a longer settle
-- and waitFor=.comic-card; empty capture returns empty, no HTTP fallback.
--
-- 1.0.11: browse capture still came back empty on-device (floating ads /
-- changed card DOM: live browse anchors now carry rating+title+synopsis
-- in one link, so the old <=120-char anchor-title fallback rejected
-- every card). Generic /manga/ anchors are now always merged in, title
-- from heading/title/alt or humanised slug. If browse capture yields
-- nothing, fall back to capturing /sitemap_2.xml (verified live, recent
-- /manga/ URLs with lastmod) and paginate/filter it locally. Still no
-- /data/ http_get anywhere in catalog/search.
--
-- Old builds ship no require_lib: keep the plugin loadable (a top-level error
-- would drop it from the source list) and fail on the first call instead.
local _libs
local function LIB(id)
    if type(require_lib) ~= "function" then
        show_error("Requires NoveLA update", "This plugin needs the shared libraries")
        error("Requires NoveLA update (require_lib)", 0)
    end
    if not _libs then _libs = {} end
    if not _libs[id] then _libs[id] = require_lib(id) end
    return _libs[id]
end

local function absUrl(href)
    return LIB("urls").absUrl(baseUrl, href)
end

-- Session-cached detail page (the engine calls getBook* in parallel).
-- Catalog/search/chapter requests stay direct http_get so they are fresh.
-- Site returns 403 to non-browser User-Agents (verified live); send
-- browser headers on every request.
local BROWSER_CONFIG = { headers = {
    ["User-Agent"] = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0 Mobile Safari/537.36",
    ["Accept"] = "application/json,text/html,application/xhtml+xml,*/*;q=0.8",
    ["Accept-Language"] = "en-US,en;q=0.9",
    ["Referer"] = baseUrl .. "/browse-comics/",
    ["X-Requested-With"] = "XMLHttpRequest",
} }

local function fetchPage(url)
    return LIB("fetch").page(url, BROWSER_CONFIG)
end

-- pcall'd GET: on a 403 the engine throws instead of returning
-- r.success=false. Returns the response table, or nil (+ error) on a throw.
local function safeGet(url)
    local ok, r = pcall(http_get, url, BROWSER_CONFIG)
    if not ok then
        log_error("mgeko: GET threw for " .. tostring(url) .. ": " .. tostring(r))
        return nil, r
    end
    return r
end

-- One rendered-DOM capture; returns the capture table or nil. waitFor
-- selectors must avoid "/" and "^" (host selector validation rejects them).
local function capturePage(url, waitFor, settle, clicks)
    if type(webview_capture) ~= "function" then return nil end
    local ok, cap = pcall(webview_capture, url, {
        waitFor = waitFor,
        clicks  = clicks,
        settle  = settle or 3500,
        capture = true,
        probe   = true,
        timeout = 60000,
    })
    if not ok then
        log_error("mgeko: webview_capture threw for " .. tostring(url)
            .. ": " .. tostring(cap))
        return nil
    end
    if type(cap) ~= "table" then
        log_error("mgeko: webview_capture returned nothing for " .. tostring(url)
            .. " (capture limit/timeout/blocked?)")
        return nil
    end
    return cap
end

local function captureHtml(url, waitFor, settle, clicks)
    local cap = capturePage(url, waitFor, settle, clicks)
    if cap and type(cap.html) == "string" and cap.html ~= "" then
        return cap.html
    end
    return nil
end

local function isPlaceholder(src)
    if type(src) ~= "string" or src == "" then return true end
    local l = string.lower(src)
    return string.find(l, "data:image", 1, true) ~= nil
        or string.find(l, "placeholder", 1, true) ~= nil
        or string.find(l, "loading", 1, true) ~= nil
        or string.find(l, "blank.", 1, true) ~= nil
end

-- Cover images lazy-load: data-src is the real cover, src may be a placeholder.
local function coverSrc(img)
    if not img then return "" end
    local src = img:attr("data-src")
    if isPlaceholder(src) then src = img.src end
    if isPlaceholder(src) then src = img:attr("data-original") end
    if isPlaceholder(src) then return "" end
    return absUrl(src)
end

-- Reader images: src is normally the page, data-src the lazy-load fallback.
local function pageSrc(img)
    if not img then return "" end
    local src = img.src
    if isPlaceholder(src) then src = img:attr("data-src") end
    if isPlaceholder(src) then src = img:attr("data-original") end
    if isPlaceholder(src) then return "" end
    return absUrl(src)
end

-- Canonical book URL: baseUrl .. "/manga/<slug>/" (trailing slash matters,
-- the chapter list lives at bookUrl .. "all-chapters/").
local function bookUrlOf(href)
    if type(href) ~= "string" then return nil end
    local slug = string.match(href, "/manga/([^/?#]+)")
    if not slug then return nil end
    return baseUrl .. "/manga/" .. slug .. "/"
end

local function normalizeBookUrl(bookUrl)
    return bookUrlOf(bookUrl) or bookUrl
end

-- ── Catalog ──

local ADULT_SLUG = { "adult", "hentai", "ecchi", "smut", "18+" }
local function adultSlug(slug)
    local l = string.lower(slug or "")
    for _, w in ipairs(ADULT_SLUG) do
        if string.find(l, w, 1, true) then return true end
    end
    return false
end

-- "gds5-a-tiny-fenrir" -> "A Tiny Fenrir" (sitemap/browse slugs carry a
-- short code prefix; strip a <=4-char first token when more follows,
-- unless it is a common title word).
local KEEP_FIRST = { the=true, my=true, ["for"]=true, ["and"]=true,
    with=true, from=true, into=true, that=true, this=true, your=true }
local function slugTitle(slug)
    if type(slug) ~= "string" or slug == "" then return "" end
    local words = {}
    for w in string.gmatch(slug, "[^%-]+") do table.insert(words, w) end
    if #words >= 3 and #words[1] <= 4 and not KEEP_FIRST[string.lower(words[1])] then
        table.remove(words, 1)
    end
    for i, w in ipairs(words) do
        if #w > 1 then
            words[i] = string.upper(string.sub(w, 1, 1)) .. string.sub(w, 2)
        else
            words[i] = string.upper(w)
        end
    end
    return table.concat(words, " ")
end

local function isBookHref(href)
    if type(href) ~= "string" then return false end
    return string.match(href, "/manga/[^/?#]+/?$") ~= nil
        or string.match(href, "/manga/[^/?#]+/?[?#]") ~= nil
end

local function parseCards(resultsHtml)
    local items, seen = {}, {}
    if type(resultsHtml) ~= "string" or resultsHtml == "" then return items end
    for _, card in ipairs(html_select(resultsHtml, ".comic-card")) do
        local titleEl = html_select_first(card.html, ".comic-card__title a")
            or html_select_first(card.html, "a[href*='/manga/']")
        local url = titleEl and bookUrlOf(titleEl.href) or nil
        if url and not seen[url] then
            local title = string_clean(titleEl.text or "")
            local img = html_select_first(card.html, ".comic-card__cover img")
                or html_select_first(card.html, "img")
            if title == "" and img then
                title = string_clean(img:attr("alt") or "")
            end
            if title ~= "" then
                seen[url] = true
                local item = { title = title, url = url }
                local cover = coverSrc(img)
                if cover ~= "" then item.cover = cover end
                table.insert(items, item)
            end
        end
    end
    do
        -- Generic anchors always merged (new browse DOM: one big anchor
        -- with rating+title+synopsis; headings/alt/slug give the title).
        for _, a in ipairs(html_select(resultsHtml, "a[href*='/manga/']")) do
            local url = isBookHref(a.href) and bookUrlOf(a.href) or nil
            local slug = url and string.match(url, "/manga/([^/]+)/") or nil
            if url and not seen[url] and not adultSlug(slug) then
                local img = html_select_first(a.html, "img")
                local title = string_clean(a:attr("title") or "")
                if title == "" then
                    local h = html_select_first(a.html, "h3")
                        or html_select_first(a.html, "h2")
                        or html_select_first(a.html, "h4")
                    if h then title = string_clean(h.text or "") end
                end
                if title == "" and img then
                    title = string_clean(img:attr("alt") or "")
                end
                if title == "" and img then title = slugTitle(slug) end
                if title == "" then
                    local t = string_clean(a.text or "")
                    -- strip leading rating "0.0 " / "4.8 "
                    t = string.gsub(t, "^%d+%.%d+%s+", "")
                    if #t >= 2 and #t <= 80 then title = t end
                end
                if title == "" then title = slugTitle(slug) end
                if title ~= "" then
                    seen[url] = true
                    local item = { title = title, url = url }
                    local cover = coverSrc(img)
                    if cover ~= "" then item.cover = cover end
                    table.insert(items, item)
                end
            end
        end
    end
    return items
end

-- Rendered browse page (1.0.3 catalog/search path): same .comic-card DOM the data endpoint's
-- results_html carries. Whether the HTML page honours ?page= is unverified,
-- so captured pages are deduped against earlier captured pages of the same
-- listing (reset on page 1): if pagination is ignored, the repeat page
-- comes back all-duplicates and scrolling stops instead of looping.
local _captureSeen = {}

local function capturedCards(url, page, seenKey)
    local html = captureHtml(url, "img", 6000)
    local items, hasNext = {}, false
    if html then
        items = parseCards(html)
        hasNext = #items > 0
            and string.find(html, "page=" .. (page + 1), 1, true) ~= nil
    end
    if page <= 1 then _captureSeen[seenKey] = {} end
    local seen = _captureSeen[seenKey] or {}
    _captureSeen[seenKey] = seen
    local out = {}
    for _, item in ipairs(items) do
        if not seen[item.url] then
            seen[item.url] = true
            table.insert(out, item)
        end
    end
    log_info("mgeko: browse capture htmlLen=" .. tostring(html and #html or 0)
        .. " items=" .. tostring(#out) .. " url=" .. tostring(url))
    return out, hasNext and #out > 0
end

-- Sitemap fallback: /sitemap_2.xml lists recent /manga/ URLs (verified
-- live). Captured via WebView (no http_get, so no host Network throw),
-- parsed by raw URL scan so XML-viewer DOM transforms do not matter.
local _sitemapItems = nil
local function sitemapItems()
    if _sitemapItems then return _sitemapItems end
    local html = captureHtml(baseUrl .. "/sitemap_2.xml", nil, 4000)
    local items, seen = {}, {}
    if html then
        for slug in string.gmatch(html, "/manga/([%w%-]+)/") do
            local url = baseUrl .. "/manga/" .. slug .. "/"
            if not seen[url] and not adultSlug(slug) then
                seen[url] = true
                local title = slugTitle(slug)
                if title ~= "" then
                    table.insert(items, { title = title, url = url })
                end
            end
        end
    end
    log_info("mgeko: sitemap capture htmlLen=" .. tostring(html and #html or 0)
        .. " items=" .. tostring(#items))
    if #items > 0 then _sitemapItems = items end
    return items
end

local PAGE_SIZE = 24
local function sitemapPage(page, query)
    local all = sitemapItems()
    local filtered = {}
    if query and query ~= "" then
        local tokens = {}
        for t in string.gmatch(string.lower(query), "[%w]+") do
            table.insert(tokens, t)
        end
        for _, item in ipairs(all) do
            local hay = string.lower(item.title .. " " .. item.url)
            local ok = #tokens > 0
            for _, t in ipairs(tokens) do
                if not string.find(hay, t, 1, true) then ok = false break end
            end
            if ok then table.insert(filtered, item) end
        end
    else
        filtered = all
    end
    local out = {}
    local first = (page - 1) * PAGE_SIZE + 1
    for i = first, math.min(first + PAGE_SIZE - 1, #filtered) do
        table.insert(out, filtered[i])
    end
    return out, first + PAGE_SIZE - 1 < #filtered
end

function getCatalogList(index)
    local page = (index or 0) + 1
    -- WebView-first on the browse page itself (1.0.3).
    local qs = "page=" .. page .. "&sort=latest&safe_mode=1"
    local capItems, capHasNext = capturedCards(baseUrl
        .. "/browse-comics/?" .. qs, page, "catalog")
    if #capItems == 0 then
        local items, hasNext = sitemapPage(page, nil)
        return { items = items, hasNext = hasNext }
    end
    return { items = capItems, hasNext = capHasNext }
end

function getCatalogSearch(index, query)
    if type(query) ~= "string" or string_trim(query) == "" then
        return { items = {}, hasNext = false }
    end
    local q = string_trim(query)
    local page = (index or 0) + 1
    -- WebView-first: the browse page honours ?q= server-side (1.0.3).
    local qs = "q=" .. url_encode(q)
        .. "&page=" .. page .. "&sort=latest&safe_mode=1"
    local capItems, capHasNext = capturedCards(baseUrl
        .. "/browse-comics/?" .. qs, page, "search:" .. q)
    if #capItems == 0 then
        local items, hasNext = sitemapPage(page, q)
        return { items = items, hasNext = hasNext }
    end
    return { items = capItems, hasNext = capHasNext }
end

-- ── Book metadata ──

-- Session-cached detail page: the parallel getBook* calls share one
-- fetch/capture. HTTP first, one WebView capture if HTTP yields nothing.
local _detailCache = {}

local function detailBody(bookUrl)
    local url = normalizeBookUrl(bookUrl)
    local cached = _detailCache[url]
    if cached ~= nil then return cached or nil end
    local ok, body = pcall(fetchPage, url)
    if not ok then
        log_error("mgeko: detail fetch threw for " .. tostring(url)
            .. ": " .. tostring(body))
        body = nil
    elseif type(body) ~= "string" or body == "" then
        body = nil
    end
    if not body then
        body = captureHtml(url, ".novel-header", 2500)
    end
    _detailCache[url] = body or false
    return body
end

-- Detail fields live in .novel-header; fall back to the whole page in case
-- a field sits outside it (og:title always does).
local function detailScope(body)
    local header = html_select_first(body, ".novel-header")
    return header and header.html or body
end

local function selectFirstScoped(body, selector)
    local scope = detailScope(body)
    local el = html_select_first(scope, selector)
    if not el and scope ~= body then
        el = html_select_first(body, selector)
    end
    return el
end

local function selectAllScoped(body, selector)
    local scope = detailScope(body)
    local els = html_select(scope, selector)
    if #els == 0 and scope ~= body then
        els = html_select(body, selector)
    end
    return els
end

function getBookTitle(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    local h1 = selectFirstScoped(body, "h1")
    if h1 then
        local title = string_clean(h1.text or "")
        if title ~= "" then return title end
    end
    local og = html_attr(body, "meta[property='og:title']", "content")
    if og and og ~= "" then
        local title = string_clean(og)
        return title ~= "" and title or nil
    end
    return nil
end

function getBookCoverImageUrl(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    local cover = coverSrc(selectFirstScoped(body, ".cover img"))
    if cover ~= "" then return cover end
    local og = html_attr(body, "meta[property='og:image']", "content")
    return og and og ~= "" and absUrl(og) or nil
end

-- Simple author read (pre-1.0.4): .author a title/text, skipping the
-- "Updating"/"Unknown" placeholders the site shows when it does not
-- know the author. Many titles genuinely have no author row.
function getBookAuthor(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    local el = selectFirstScoped(body, ".author a")
    if not el then return nil end
    local name = string_clean(el:attr("title") or "")
    if name == "" then name = string_clean(el.text or "") end
    local lower = string.lower(name)
    if name == "" or lower == "updating" or lower == "unknown" then
        return nil
    end
    return name
end

function getBookDescription(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    local el = selectFirstScoped(body, ".description")
    if not el then return nil end
    local text = string_trim(el.text or "")
    -- The block reads "<Title> Summary is ..." / "Summary is ...": keep only
    -- what follows the marker (plain find, "-" is special in Lua patterns).
    local _, e = string.find(text, "Summary is", 1, true)
    if e then
        text = string_trim(string.sub(text, e + 1))
        text = string_trim(regex_replace(text, "^[:\\-]\\s*", ""))
    end
    return text ~= "" and text or nil
end

local ADULT_GENRES = { "adult", "hentai", "ecchi", "smut", "18+" }

function getBookGenres(bookUrl)
    local body = detailBody(bookUrl)
    local out, seen = {}, {}
    if not body then return out end
    for _, a in ipairs(selectAllScoped(body, ".categories a[href*='genre']")) do
        local name = string_clean(a.text or "")
        if name ~= "" and not seen[name] then
            local lower = string.lower(name)
            local adult = false
            for _, word in ipairs(ADULT_GENRES) do
                if string.find(lower, word, 1, true) then
                    adult = true
                    break
                end
            end
            if not adult then
                seen[name] = true
                table.insert(out, name)
            end
        end
    end
    return out
end

function getBookStatus(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    if selectFirstScoped(body, "div.header-stats strong.completed") then
        return "Completed"
    end
    if selectFirstScoped(body, "div.header-stats strong.ongoing") then
        return "Ongoing"
    end
    return nil
end

-- ── Chapters ──

-- Jsoup ownText equivalent: the element's direct text, without the text of
-- child elements (badges/dates nested inside the chapter label).
local function ownText(el)
    if not el then return "" end
    local inner = string.match(el.html or "", "^<[^>]+>(.*)</[^>]+>%s*$")
        or el.html or ""
    local prev
    repeat
        prev = inner
        inner = string.gsub(inner, "<(%w+)[^>]*>.-</%1>", " ")
    until inner == prev
    inner = string.gsub(inner, "<[^>]+>", " ")
    local text = string_clean(html_text(inner) or inner)
    if text ~= "" then return text end
    return string_clean(el.text or "")
end

local function stripEngLi(text)
    local lower = string.lower(text)
    local s, e = string.find(lower, "-eng-li", 1, true)
    while s do
        text = string.sub(text, 1, s - 1) .. string.sub(text, e + 1)
        lower = string.lower(text)
        s, e = string.find(lower, "-eng-li", 1, true)
    end
    return string_trim(text)
end

-- "045.50" -> "45.5", "45." -> "45" (string-wise, so no float formatting).
local function normalizeNumber(num)
    local int, frac = string.match(num, "^(%d+)%.?(%d*)$")
    if not int then return num end
    int = string.gsub(int, "^0+(%d)", "%1")
    frac = string.gsub(frac or "", "0+$", "")
    if frac ~= "" then return int .. "." .. frac end
    return int
end

local function chapterNumber(text)
    local num = string.match(text or "", "(%d+%.?%d*)")
    return num and normalizeNumber(num) or nil
end

-- ISO datetime attr -> epoch milliseconds (the host's `uploaded` unit).
local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function parseDatetime(s)
    if type(s) ~= "string" or s == "" then return nil end
    local y, mo, d, h, mi, sec, frac, tail = string.match(s,
        "^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):?(%d*)%.?(%d*)(.*)$")
    if not y then
        y, mo, d = string.match(s, "^(%d%d%d%d)-(%d%d)-(%d%d)")
        if not y then return nil end
        h, mi, sec, frac, tail = "0", "0", "0", "", ""
    end
    y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
    h, mi = tonumber(h) or 0, tonumber(mi) or 0
    sec = tonumber(sec) or 0
    if mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or sec > 60 then
        return nil
    end
    local ms = 0
    if frac and frac ~= "" then
        ms = tonumber(string.sub(frac .. "00", 1, 3)) or 0
    end
    local epochMs = (((daysFromCivil(y, mo, d) * 24 + h) * 60 + mi) * 60 + sec) * 1000 + ms
    -- Apply a "+07:00" / "-0500" zone offset when present ("Z" needs none).
    local sign, oh, om = string.match(tail or "", "^([%+%-])(%d%d):?(%d%d)")
    if sign then
        local offsetMs = ((tonumber(oh) or 0) * 60 + (tonumber(om) or 0)) * 60000
        if sign == "+" then epochMs = epochMs - offsetMs
        else epochMs = epochMs + offsetMs end
    end
    return epochMs
end

local function parseChapters(body)
    local chapters, seen = {}, {}
    for _, li in ipairs(html_select(body, "ul.chapter-list > li")) do
        local a = html_select_first(li.html, "a")
        local href = a and absUrl(a.href) or ""
        if href ~= "" and not seen[href] then
            seen[href] = true

            local titleText = stripEngLi(ownText(
                html_select_first(li.html, ".chapter-title")))
            local numberText = stripEngLi(ownText(
                html_select_first(li.html, ".chapter-number")))
            local num = chapterNumber(titleText)
                or chapterNumber(numberText)
                or chapterNumber(string.match(string.lower(href),
                    "chapter%-([%d%.]+)"))
            local title
            if num then
                title = "Chapter " .. num
            elseif titleText ~= "" then
                title = titleText
            elseif numberText ~= "" then
                title = numberText
            else
                title = "Chapter"
            end

            local entry = { title = title, url = href, _num = tonumber(num) }
            local uploaded = parseDatetime(
                html_attr(li.html, ".chapter-update", "datetime"))
            if uploaded then entry.uploaded = uploaded end
            table.insert(chapters, entry)
        end
    end

    -- The app wants chronological order (oldest first); the site lists newest
    -- first, so reverse when the chapter numbers run descending.
    local firstNum, lastNum
    for i = 1, #chapters do
        if chapters[i]._num then firstNum = chapters[i]._num break end
    end
    for i = #chapters, 1, -1 do
        if chapters[i]._num then lastNum = chapters[i]._num break end
    end
    if firstNum and lastNum and firstNum > lastNum then
        local reversed = {}
        for i = #chapters, 1, -1 do
            table.insert(reversed, chapters[i])
        end
        chapters = reversed
    end
    for _, entry in ipairs(chapters) do entry._num = nil end
    return chapters
end

function getChapterList(bookUrl)
    local base = normalizeBookUrl(bookUrl)
    if not base then return {} end
    local url = base .. "all-chapters/"
    -- Direct request, not the cached detail page: the list must be fresh.
    local r = safeGet(url)
    if r and r.success then
        local chapters = parseChapters(r.body or "")
        if #chapters > 0 then return chapters end
        log_error("mgeko: all-chapters parsed empty, trying capture " .. url)
    else
        log_error("mgeko: all-chapters failed code=" .. tostring(r and r.code) .. " " .. url)
    end
    local html = captureHtml(url, "ul.chapter-list li", 3500)
    if html then return parseChapters(html) end
    return {}
end

-- ── Chapter pages ──

local function extractPages(body)
    local pages, seen = {}, {}
    for _, img in ipairs(html_select(body, "#chapter-reader img")) do
        local src = pageSrc(img)
        if src ~= "" and not seen[src]
            and not string.find(string.lower(src), "credits-mgeko.png", 1, true) then
            seen[src] = true
            table.insert(pages, src)
        end
    end
    return pages
end

-- Rendered reader fallback: parse #chapter-reader from the captured DOM,
-- else the image requests the reader itself made (DOM read can time out
-- while requests still carry every page).
local function pagesFromWebView(url)
    local cap = capturePage(url, "#chapter-reader img", 6000)
    if not cap then return {} end
    if type(cap.html) == "string" and cap.html ~= "" then
        local pages = extractPages(cap.html)
        if #pages > 0 then return pages end
    end
    local pages, seen = {}, {}
    if type(cap.requests) == "table" then
        for _, req in ipairs(cap.requests) do
            local u = type(req) == "table" and req.url or req
            if type(u) == "string" then
                local lower = string.lower(u)
                local isImage = string.find(lower, "%.webp")
                    or string.find(lower, "%.jpg")
                    or string.find(lower, "%.jpeg")
                    or string.find(lower, "%.png")
                if isImage and not seen[u]
                    and not string.find(lower, "credits-mgeko.png", 1, true)
                    and not string.find(lower, "logo", 1, true)
                    and not string.find(lower, "avatar", 1, true) then
                    seen[u] = true
                    table.insert(pages, absUrl(u))
                end
            end
        end
    end
    return pages
end

function getPageList(html, url)
    local body = html
    if not body or body == "" then
        local r = safeGet(url)
        if r and r.success then body = r.body end
    end
    local pages = body and extractPages(body) or {}
    if #pages == 0 and url and url ~= "" then
        pages = pagesFromWebView(url)
    end
    if #pages == 0 then
        log_error("mgeko: no page images found for " .. tostring(url))
    end
    return pages
end

-- Legacy fallback for app builds without page-list support.
function getChapterText(html, url)
    local rows = {}
    for _, src in ipairs(getPageList(html, url)) do
        rows[#rows + 1] = '<img src="' .. src:gsub("&", "&amp;") .. '">'
    end
    return table.concat(rows, "\n")
end
