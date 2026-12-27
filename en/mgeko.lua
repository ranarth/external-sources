id       = "mgeko"
name     = "MGEKO"
version  = "1.0.8"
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
-- 1.0.6: author-info changes from 1.0.4/1.0.5 reverted at user request
-- (catalog worked at 1.0.3, broke after author info was added).
-- Catalog/search are back to pure 1.0.3 behaviour: WebView-first on
-- /browse-comics/, and the /browse-comics/data/ JSON endpoint is no
-- longer called at all -- on-device it 403s, the engine throws Network,
-- and that error is what the app surfaces for the whole catalog when a
-- capture comes back empty. An empty capture now retries once with a
-- longer settle instead. Author is back to the simple pre-1.0.4 read
-- (.author a, "Updating" skipped); many titles genuinely have no author.
--
-- 1.0.7: catalog "not found" on-device -- ad slots (pubadx) / overlays
-- can swallow the first capture of /browse-comics/. Capture now retries
-- up to 3x with longer settles (6s/8s/12s); attempt 2 clicks .footer,
-- which scrolls the page to the bottom (host click = scrollIntoView)
-- without navigating, forcing lazy content past the ad layer. First
-- capture that parses to cards wins; /data/ endpoint still never called.
--
-- 1.0.8: catalog/search primary path is now ONE webview_eval on the
-- browse page: extract cards from the live DOM, and if ads/a shell left
-- zero cards, fetch the same-origin /browse-comics/data/ JSON from inside
-- the page (browser cookies/UA, unlike the app HTTP client that 403s)
-- and extract from its results_html. Diagnostics (final URL, title,
-- card/anchor counts, in-page fetch status, ad/challenge markers) are
-- logged either way. Fallback is a single webview_capture (the 1.0.7
-- 3-attempt retry could burn the host capture budget and then every
-- later capture returns nil), also with diagnostics logged.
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
    local html = type(cap.html) == "string" and cap.html or ""
    local _, cardCount = string.gsub(html, "comic%-card", "")
    local _, anchorCount = string.gsub(html, "/manga/", "")
    log_error("mgeko: capture diag url=" .. tostring(url)
        .. " finalUrl=" .. tostring(cap.finalUrl)
        .. " htmlLen=" .. #html
        .. " cardMarkers=" .. cardCount
        .. " mangaAnchors=" .. anchorCount
        .. " requests=" .. tostring(type(cap.requests) == "table" and #cap.requests or -1)
        .. " title=" .. tostring(string.match(html, "<title[^>]*>([^<]*)</title>"))
        .. " pubadx=" .. tostring(string.find(html, "pubadx", 1, true) ~= nil)
        .. " challenge=" .. tostring(
            string.find(string.lower(html), "cloudflare", 1, true) ~= nil
            or string.find(string.lower(html), "captcha", 1, true) ~= nil))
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
                if title == "" then
                    local t = string_clean(a.text or "")
                    if #t >= 2 and #t <= 120 then title = t end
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

-- Rendered browse page (1.0.3 catalog/search path): same .comic-card DOM the data endpoint's
-- results_html carries. Whether the HTML page honours ?page= is unverified,
-- so captured pages are deduped against earlier captured pages of the same
-- listing (reset on page 1): if pagination is ignored, the repeat page
-- comes back all-duplicates and scrolling stops instead of looping.
local _captureSeen = {}

-- In-page extraction (1.0.8): runs inside the browse page, so it sees the
-- real DOM even when capture serialization is swallowed by ad overlays,
-- and its same-origin fetch carries browser cookies/UA where the app
-- HTTP client gets 403. Returns structured items + diagnostics.
local EVAL_SCRIPT = [=[
const diag = { href: location.href, title: document.title,
  ready: document.readyState, cards: 0, anchors: 0,
  fetchStatus: -1, fetchCards: 0,
  pubadx: !!document.querySelector('[class*="pubadx"],[id*="pubadx"]'),
  challenge: /cloudflare|captcha|just a moment/i.test(document.body ? document.body.innerText.slice(0, 2000) : '') };
function extract(root) {
  const items = [], seen = {};
  root.querySelectorAll('.comic-card').forEach(card => {
    const a = card.querySelector(".comic-card__title a, a[href*='/manga/']");
    if (!a) return;
    const m = (a.getAttribute('href') || '').match(/\/manga\/([^/?#]+)/);
    if (!m || seen[m[1]]) return;
    const img = card.querySelector('.comic-card__cover img, img');
    let title = (a.textContent || '').trim();
    if (!title && img) title = (img.getAttribute('alt') || '').trim();
    if (!title) return;
    seen[m[1]] = 1;
    let cover = '';
    if (img) cover = img.getAttribute('data-src') || img.getAttribute('src') || '';
    if (/data:image|placeholder|loading|blank\./i.test(cover)) cover = '';
    items.push({ title: title, slug: m[1], cover: cover });
  });
  if (!items.length) {
    root.querySelectorAll("a[href*='/manga/']").forEach(a => {
      const m = (a.getAttribute('href') || '').match(/\/manga\/([^/?#]+)/);
      if (!m || seen[m[1]]) return;
      const img = a.querySelector('img');
      let title = (a.getAttribute('title') || '').trim();
      if (!title && img) title = (img.getAttribute('alt') || '').trim();
      if (!title) { const t = (a.textContent || '').trim();
        if (t.length >= 2 && t.length <= 120) title = t; }
      if (!title) return;
      seen[m[1]] = 1;
      let cover = img ? (img.getAttribute('data-src') || img.getAttribute('src') || '') : '';
      if (/data:image|placeholder|loading|blank\./i.test(cover)) cover = '';
      items.push({ title: title, slug: m[1], cover: cover });
    });
  }
  return items;
}
diag.cards = document.querySelectorAll('.comic-card').length;
diag.anchors = document.querySelectorAll("a[href*='/manga/']").length;
let items = extract(document);
let hasNext = !!document.querySelector("a[href*='page=__NEXT__']");
if (!items.length) {
  try {
    const r = await fetch('/browse-comics/data/?__QUERY__', {
      credentials: 'same-origin',
      headers: { 'Accept': 'application/json', 'X-Requested-With': 'XMLHttpRequest' }
    });
    diag.fetchStatus = r.status;
    if (r.ok) {
      const data = await r.json();
      const doc = new DOMParser().parseFromString(data.results_html || '', 'text/html');
      items = extract(doc);
      diag.fetchCards = items.length;
      hasNext = (data.page || __PAGE__) < (data.num_pages || 0);
    }
  } catch (e) { diag.fetchError = String(e && e.message || e); }
}
return { items: items, hasNext: hasNext, diag: diag };
]=]

local function evalCards(url, page, queryString)
    if type(webview_eval) ~= "function" then
        log_error("mgeko: webview_eval unavailable, capture fallback")
        return nil
    end
    local script = string.gsub(EVAL_SCRIPT, "__NEXT__", tostring(page + 1))
    script = string.gsub(script, "__QUERY__", function() return queryString end)
    script = string.gsub(script, "__PAGE__", tostring(page))
    local ok, r = pcall(webview_eval, url, script,
        { waitFor = ".comic-card", settle = 4000, timeout = 60000 })
    if not ok or type(r) ~= "table" or not r.success then
        log_error("mgeko: webview_eval failed url=" .. url
            .. " err=" .. tostring(ok and r and r.error or r))
        return nil
    end
    local v = type(r.value) == "table" and r.value or {}
    local d = type(v.diag) == "table" and v.diag or {}
    log_error("mgeko: eval diag href=" .. tostring(d.href)
        .. " title=" .. tostring(d.title)
        .. " ready=" .. tostring(d.ready)
        .. " cards=" .. tostring(d.cards)
        .. " anchors=" .. tostring(d.anchors)
        .. " fetchStatus=" .. tostring(d.fetchStatus)
        .. " fetchCards=" .. tostring(d.fetchCards)
        .. " fetchError=" .. tostring(d.fetchError)
        .. " pubadx=" .. tostring(d.pubadx)
        .. " challenge=" .. tostring(d.challenge)
        .. " items=" .. tostring(type(v.items) == "table" and #v.items or -1))
    local items = {}
    if type(v.items) == "table" then
        for _, it in ipairs(v.items) do
            if type(it) == "table" and it.slug and it.title then
                local item = { title = string_clean(it.title),
                    url = baseUrl .. "/manga/" .. it.slug .. "/" }
                if type(it.cover) == "string" and it.cover ~= "" then
                    item.cover = absUrl(it.cover)
                end
                if item.title ~= "" then table.insert(items, item) end
            end
        end
    end
    return items, v.hasNext == true
end

local function capturedCards(url, page, seenKey, queryString)
    local items, hasNext = evalCards(url, page, queryString)
    if not items or #items == 0 then
        -- Single capture fallback (1.0.8): repeated captures can exhaust
        -- the host budget, after which every capture returns nil.
        local html = captureHtml(url, ".comic-card", 8000, { ".footer" })
        if html then
            items = parseCards(html)
            hasNext = #items > 0
                and string.find(html, "page=" .. (page + 1), 1, true) ~= nil
            log_error("mgeko: capture fallback items=" .. #items .. " " .. url)
        else
            items, hasNext = {}, false
        end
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
    return out, hasNext and #out > 0
end

function getCatalogList(index)
    local page = (index or 0) + 1
    -- WebView-first on the browse page itself (1.0.3).
    local qs = "page=" .. page .. "&sort=latest&safe_mode=1"
    local capItems, capHasNext = capturedCards(baseUrl
        .. "/browse-comics/?" .. qs, page, "catalog", qs)
    if #capItems == 0 then
        log_error("mgeko: browse capture empty page=" .. page)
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
        .. "/browse-comics/?" .. qs, page, "search:" .. q, qs)
    if #capItems == 0 then
        log_error("mgeko: search capture empty q=" .. q)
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
