id       = "mgeko"
name     = "MGEKO"
version  = "1.0.5"
baseUrl  = "https://www.mgeko.cc"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/mgeko.png"
content_type = "manga"

-- MGEKO (the user asked for "MGECO" / mgeco.cc, which is a Coming Soon page;
-- the live site is mgeko.cc, keiyoushi MangaRawClub baseUrl www.mgeko.cc).
--
-- Surface verified live:
--   GET /browse-comics/data/?page=N&sort=latest&safe_mode=1
--       -> JSON { results_html, total_results, page, num_pages }
--          cards .comic-card, title .comic-card__title a,
--          cover .comic-card__cover img (data-src/src), href /manga/<slug>/
--   Search: same endpoint with q=<query> (keiyoushi browse search);
--          fallback GET /search/?search=<query>&results=N
--          (.novel-item / .novel-title / .novel-cover img) if browse is empty.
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
-- 1.0.5: 1.0.4 could error the whole book page: an HTTP detail page
-- without author markup forced a WebView capture on top of a working
-- page, a failed capture was retried by every getBook* call, and any
-- throw inside the new author parsing (selector/regex) propagated.
-- Detail pages are now cached as-is (capture only when HTTP yields no
-- detail page at all), failures are negative-cached, and the author
-- getter can never throw.
--
-- 1.0.4: author showed on no title on-device, even ones whose detail page
-- carries a real author (many titles genuinely say "Updating"). The old
-- getter had four ways to lose it: it only read .author a inside the
-- .novel-header fragment and never fell through to the rest of the body
-- when that scope yielded a placeholder; a placeholder title attribute
-- ("Updating") shadowed a real link text; an HTTP body containing only
-- og:title counted as a detail page, so the WebView capture never ran;
-- and a captured page was session-cached forever, so one early/incomplete
-- capture stuck. Author now tries, in order, header then whole body:
-- .author a / [itemprop=author] / .author span / .author-name / author
-- links (text, title and content attributes, href slug last), then
-- meta author, JSON-LD author, and a raw-markup regex. Captured pages
-- expire after two minutes; an HTTP detail page with no author marker
-- at all also falls through to one capture.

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
local function capturePage(url, waitFor, settle)
    if type(webview_capture) ~= "function" then return nil end
    local ok, cap = pcall(webview_capture, url, {
        waitFor = waitFor,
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
        log_error("mgeko: webview_capture returned nothing for " .. tostring(url))
        return nil
    end
    return cap
end

local function captureHtml(url, waitFor, settle)
    local cap = capturePage(url, waitFor, settle)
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
    if #items == 0 then
        -- WebView DOM variant: bare /manga/ anchors with a cover/title.
        for _, a in ipairs(html_select(resultsHtml, "a[href*='/manga/']")) do
            local url = bookUrlOf(a.href)
            if url and not seen[url] then
                local img = html_select_first(a.html, "img")
                local title = string_clean(a:attr("title") or "")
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
    end
    return items
end

-- Browse endpoint (catalog + search). Returns items, hasNext, ok where ok
-- is false when the request/parse failed (vs. a legitimately empty page),
-- so callers know whether the WebView fallback is worth a capture.
local function browse(url)
    local r = safeGet(url)
    if not r or not r.success then
        log_error("mgeko: browse request failed code=" .. tostring(r and r.code) .. " " .. url)
        return {}, false, false
    end
    local ok, data = pcall(json_parse, r.body or "")
    if not ok or type(data) ~= "table" then
        log_error("mgeko: json_parse failed for " .. url)
        return {}, false, false
    end
    local items = parseCards(data.results_html)
    local page, numPages = tonumber(data.page), tonumber(data.num_pages)
    local hasNext
    if page and numPages then
        hasNext = page < numPages
    else
        hasNext = #items > 0
    end
    return items, hasNext and #items > 0, true
end

-- Rendered browse page fallback: same .comic-card DOM the data endpoint's
-- results_html carries. Whether the HTML page honours ?page= is unverified,
-- so captured pages are deduped against earlier captured pages of the same
-- listing (reset on page 1): if pagination is ignored, the repeat page
-- comes back all-duplicates and scrolling stops instead of looping.
local _captureSeen = {}
local function capturedCards(url, page, seenKey)
    local okCap, html = pcall(captureHtml, url, ".comic-card", 3500)
    if not okCap then html = nil end
    if not html then return {}, false end
    if page <= 1 then _captureSeen[seenKey] = {} end
    local seen = _captureSeen[seenKey] or {}
    _captureSeen[seenKey] = seen
    local items = {}
    for _, item in ipairs(parseCards(html)) do
        if not seen[item.url] then
            seen[item.url] = true
            table.insert(items, item)
        end
    end
    local hasNext = #items > 0
        and string.find(html, "page=" .. (page + 1), 1, true) ~= nil
    return items, hasNext
end

function getCatalogList(index)
    local page = (index or 0) + 1
    -- WebView-first on the browse page itself (1.0.3).
    local capItems, capHasNext = capturedCards(baseUrl
        .. "/browse-comics/?page=" .. page .. "&sort=latest&safe_mode=1",
        page, "catalog")
    if #capItems > 0 then
        return { items = capItems, hasNext = capHasNext }
    end
    log_error("mgeko: browse capture empty page=" .. page .. ", trying data endpoint")
    local items, hasNext = browse(baseUrl
        .. "/browse-comics/data/?page=" .. page .. "&sort=latest&safe_mode=1")
    return { items = items, hasNext = hasNext }
end

-- Fallback search page, only used when the browse search returns nothing.
-- Returns the result table plus ok=false when the request itself failed.
local function searchFallback(index, query)
    local page = (index or 0) + 1
    local url = baseUrl .. "/search/?search=" .. url_encode(query)
        .. "&results=" .. page
    local r = safeGet(url)
    if not r or not r.success then
        log_error("mgeko: search request failed code=" .. tostring(r and r.code) .. " " .. url)
        return { items = {}, hasNext = false }, false
    end
    local items, seen = {}, {}
    for _, row in ipairs(html_select(r.body, ".novel-item")) do
        local titleEl = html_select_first(row.html, ".novel-title a")
            or html_select_first(row.html, ".novel-title")
        local linkEl = html_select_first(row.html, "a[href*='/manga/']")
        local url2 = bookUrlOf(titleEl and titleEl.href)
            or bookUrlOf(linkEl and linkEl.href)
        if url2 and not seen[url2] then
            local title = titleEl and string_clean(titleEl.text or "") or ""
            local img = html_select_first(row.html, ".novel-cover img")
                or html_select_first(row.html, "img")
            if title == "" and img then
                title = string_clean(img:attr("alt") or "")
            end
            if title ~= "" then
                seen[url2] = true
                local item = { title = title, url = url2 }
                local cover = coverSrc(img)
                if cover ~= "" then item.cover = cover end
                table.insert(items, item)
            end
        end
    end
    return { items = items, hasNext = #items > 0 }, true
end

function getCatalogSearch(index, query)
    if type(query) ~= "string" or string_trim(query) == "" then
        return { items = {}, hasNext = false }
    end
    local q = string_trim(query)
    local page = (index or 0) + 1
    -- WebView-first: the browse page honours ?q= server-side (1.0.3).
    local capItems, capHasNext = capturedCards(baseUrl
        .. "/browse-comics/?q=" .. url_encode(q)
        .. "&page=" .. page .. "&sort=latest&safe_mode=1",
        page, "search:" .. q)
    if #capItems > 0 then
        return { items = capItems, hasNext = capHasNext }
    end
    log_error("mgeko: search capture empty q=" .. q .. ", trying HTTP paths")
    local items, hasNext = browse(baseUrl
        .. "/browse-comics/data/?q=" .. url_encode(q)
        .. "&page=" .. page .. "&sort=latest&safe_mode=1")
    if #items > 0 then
        return { items = items, hasNext = hasNext }
    end
    local fallback = searchFallback(index, q)
    return fallback
end

-- ── Book metadata ──

-- Captured detail pages, cached by URL for two minutes: the getBook*
-- sequence must share one capture, but a capture taken before the page
-- finished rendering (or while the author was still a placeholder) must
-- not stick for the whole session. Failures cool down for a minute so a
-- blocked page does not burn one capture per getBook* call.
local _detailCache, _detailFailedAt = {}, {}
local DETAIL_CACHE_TTL = 120

-- og:title alone is not a detail page: it sits in <head> of interstitial
-- and partial responses too, and accepting it meant the capture fallback
-- (the only path that works on-device) never ran.
local function looksLikeDetail(body)
    return type(body) == "string" and body ~= ""
        and string.find(body, "novel-header", 1, true) ~= nil
end

local function hasAuthorMarker(body)
    return string.find(body, 'itemprop="author"', 1, true) ~= nil
        or string.find(body, "itemprop='author'", 1, true) ~= nil
        or string.find(body, 'class="author', 1, true) ~= nil
        or string.find(body, "class='author", 1, true) ~= nil
        or string.find(body, "/author/", 1, true) ~= nil
end

local function detailBody(bookUrl)
    local url = normalizeBookUrl(bookUrl)
    local cached = _detailCache[url]
    if cached and os.time() - cached.at < DETAIL_CACHE_TTL then
        return cached.body or nil
    end
    local ok, body = pcall(fetchPage, url)
    if not ok then
        log_error("mgeko: detail fetch threw for " .. tostring(url)
            .. ": " .. tostring(body))
        body = nil
    elseif not looksLikeDetail(body) then
        body = nil
    end
    if body then
        -- A working detail page is cached as-is, author markup or not:
        -- forcing a capture here (1.0.4) could error/timeout the whole
        -- book page for the sake of one optional field.
        _detailCache[url] = { body = body, at = os.time() }
        return body
    end
    local failedAt = _detailFailedAt[url]
    if failedAt and os.time() - failedAt < 60 then return nil end
    local html = captureHtml(url, ".novel-header", 2500)
    if looksLikeDetail(html) then
        _detailCache[url] = { body = html, at = os.time() }
        return html
    end
    -- Negative-cache so the remaining getBook* calls in this sequence do
    -- not each repeat the fetch + capture.
    _detailFailedAt[url] = os.time()
    _detailCache[url] = { body = false, at = os.time() }
    return nil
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

-- "Updating"/"Unknown"/"-" are placeholders shown when the site does not
-- know the author yet; they must never shadow a real name carried by
-- another attribute or another node, so every candidate is filtered on
-- its own instead of taking the first non-empty one.
local AUTHOR_PLACEHOLDERS = {
    ["updating"] = true, ["updating..."] = true, ["unknown"] = true,
    ["unknown author"] = true, ["-"] = true, ["--"] = true,
    ["n/a"] = true, ["na"] = true, ["none"] = true,
    ["not provided"] = true, ["author"] = true, ["authors"] = true,
}

local function cleanAuthorName(raw)
    if type(raw) ~= "string" then return nil end
    local name = string_clean(raw:gsub("&amp;", "&"))
    -- Strip a leading label ("Author: X", "by X") and anything from an
    -- Artist label on, in case a whole info block was captured as text.
    name = string_trim(regex_replace(name,
        "^(?i)(authors?|by)(\\s*[:\\-]\\s*|\\s+)", ""))
    local artistAt = string.find(string.lower(name), "artist:", 1, true)
    if artistAt then name = string_trim(string.sub(name, 1, artistAt - 1)) end
    name = string_trim(regex_replace(name, "[,;]+$", ""))
    if name == "" or #name > 100 then return nil end
    if AUTHOR_PLACEHOLDERS[string.lower(name)] then return nil end
    return name
end

-- Last resort for a link whose text/title are placeholders: the author
-- slug itself ("/author/wenyuan-culture/" -> "Wenyuan Culture").
local function authorFromHref(href)
    if type(href) ~= "string" then return nil end
    local slug = string.match(href, "/author/([^/?#]+)")
    if not slug or string.match(slug, "^%d+$") then return nil end
    local name = slug:gsub("[-_]+", " ")
    name = name:gsub("(%a)([%w']*)", function(first, rest)
        return string.upper(first) .. rest
    end)
    return cleanAuthorName(name)
end

local function collectAuthors(els)
    local names, seen = {}, {}
    for _, el in ipairs(els) do
        -- Text first (title can be a tooltip), then title, then a
        -- microdata content attribute; the href slug only if all three
        -- are placeholders/empty.
        local name = cleanAuthorName(el.text)
            or cleanAuthorName(el:attr("title"))
            or cleanAuthorName(el:attr("content"))
            or authorFromHref(el.href)
        if name and not seen[name] then
            seen[name] = true
            names[#names + 1] = name
        end
    end
    return names
end

local function jsonLdAuthors(body)
    local names, seen = {}, {}
    local function add(value)
        local name
        if type(value) == "string" then
            name = cleanAuthorName(value)
        elseif type(value) == "table" then
            if type(value.name) == "string" then
                name = cleanAuthorName(value.name)
            else
                for _, item in ipairs(value) do add(item) end
            end
        end
        if name and not seen[name] then
            seen[name] = true
            names[#names + 1] = name
        end
    end
    for _, script in ipairs(html_select(body, "script")) do
        if script:attr("type") == "application/ld+json" then
        local ok, data = pcall(json_parse, script.html or script.text or "")
        if ok and type(data) == "table" then
            add(data.author)
            if type(data["@graph"]) == "table" then
                for _, item in ipairs(data["@graph"]) do
                    if type(item) == "table" then add(item.author) end
                end
            end
        end
        end
    end
    return names
end

-- Raw-markup fallback for when the parsed DOM lost the author node
-- (invalid nesting, template/noscript wrapping in the captured DOM).
local function rawMarkupAuthors(body)
    local candidates = {
        string.match(body, 'itemprop=["\']author["\'][^>]*>([^<]+)'),
        string.match(body,
            'class=["\'][^"\']*author[^"\']*["\'][^>]*>.-title=["\']([^"\']+)["\']'),
        string.match(body,
            'class=["\'][^"\']*author[^"\']*["\'][^>]*>%s*<a[^>]*>([^<]+)'),
    }
    for _, raw in ipairs(candidates) do
        local name = cleanAuthorName(raw)
        if name then return { name } end
    end
    local slugName = authorFromHref(
        string.match(body, 'href=["\']([^"\']*/author/[^"\']*)["\']'))
    return slugName and { slugName } or {}
end

local function bookAuthorImpl(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    -- Header scope first, then the whole body: the old code stopped at
    -- the header fragment even when it only held a placeholder, and the
    -- fragment reparse can also drop nodes the full page keeps.
    local scopes = { detailScope(body) }
    if scopes[1] ~= body then scopes[#scopes + 1] = body end
    local selectors = {
        ".author a", ".authors a", "[itemprop='author']",
        ".author span", ".author-name a", ".author-name",
        "a[href*='/author/']", ".author",
    }
    for _, scope in ipairs(scopes) do
        for _, selector in ipairs(selectors) do
            local names = collectAuthors(html_select(scope, selector))
            if #names > 0 then return table.concat(names, ", ") end
        end
    end
    local meta = cleanAuthorName(
        html_attr(body, "meta[name='author']", "content"))
        or cleanAuthorName(
            html_attr(body, "meta[property='article:author']", "content"))
    if meta then return meta end
    local names = jsonLdAuthors(body)
    if #names == 0 then names = rawMarkupAuthors(body) end
    if #names > 0 then return table.concat(names, ", ") end
    log_error("mgeko: no author found for " .. tostring(bookUrl)
        .. " bodyLen=" .. #body
        .. " authorMarker=" .. tostring(hasAuthorMarker(body)))
    return nil
end

function getBookAuthor(bookUrl)
    local ok, author = pcall(bookAuthorImpl, bookUrl)
    if not ok then
        log_error("mgeko: author parse threw for " .. tostring(bookUrl)
            .. ": " .. tostring(author))
        return nil
    end
    return author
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
