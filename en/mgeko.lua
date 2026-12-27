id       = "mgeko"
name     = "MGEKO"
version  = "1.0.12"
baseUrl  = "https://www.mgeko.cc"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/mgeko.png"
content_type = "manga"

-- MGEKO (the user asked for "MGECO" / mgeco.cc, which is a Coming Soon page;
-- the live site is mgeko.cc, keiyoushi MangaRawClub baseUrl www.mgeko.cc).
--
-- Surface verified live:
--   Catalog/search: GET /browse-comics/data/?page=N&sort=latest
--          &safe_mode=1 (search adds q=<query>) JSON results_html,
--          cards .comic-card,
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
-- 1.0.12: reverted to exact 1.0.0 behaviour at user request. Catalog/
-- search use GET /browse-comics/data/ JSON (safe_mode=1, browser headers),
-- results_html .comic-card cards + num_pages. No WebView capture, sitemap,
-- eval or retry layers added in 1.0.2-1.0.11.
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
    return items
end

-- 1.0.0 catalog/search: JSON endpoint, safe_mode=1 always (NSFW hidden).
local function dataCards(qs, page)
    local r = safeGet(baseUrl .. "/browse-comics/data/?" .. qs)
    if not r or not r.success then return {}, false end
    local ok, data = pcall(json_parse, r.body or "")
    if not ok or type(data) ~= "table" then return {}, false end
    local items = parseCards(data.results_html or "")
    local numPages = tonumber(data.num_pages) or page
    return items, page < numPages
end

function getCatalogList(index)
    local page = (index or 0) + 1
    local items, hasNext = dataCards(
        "page=" .. page .. "&sort=latest&safe_mode=1", page)
    return { items = items, hasNext = hasNext }
end

function getCatalogSearch(index, query)
    if type(query) ~= "string" or string_trim(query) == "" then
        return { items = {}, hasNext = false }
    end
    local q = string_trim(query)
    local page = (index or 0) + 1
    local items, hasNext = dataCards("q=" .. url_encode(q)
        .. "&page=" .. page .. "&sort=latest&safe_mode=1", page)
    if #items == 0 and page == 1 then
        -- 1.0.0 search fallback: /search/ page .novel-item cards.
        local r = safeGet(baseUrl .. "/search/?search=" .. url_encode(q)
            .. "&results=")
        if r and r.success then
            local seen = {}
            for _, el in ipairs(html_select(r.body or "", ".novel-item")) do
                local a = html_select_first(el.html, "a[href*='/manga/']")
                local url = a and bookUrlOf(a.href) or nil
                if url and not seen[url] then
                    local img = html_select_first(el.html, "img")
                    local title = string_clean(a:attr("title") or "")
                    if title == "" then title = string_clean(a.text or "") end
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
    end
    return { items = items, hasNext = hasNext }
end

-- ── Book metadata ──

-- Session-cached detail page: the parallel getBook* calls share one
-- fetch. HTTP only (1.0.0).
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

-- Simple author read (1.0.0): .author a title/text, skipping the
-- "Updating" placeholder. Many titles genuinely have no author row.
function getBookAuthor(bookUrl)
    local body = detailBody(bookUrl)
    if not body then return nil end
    local el = selectFirstScoped(body, ".author a")
    if not el then return nil end
    local name = string_clean(el:attr("title") or "")
    if name == "" then name = string_clean(el.text or "") end
    local lower = string.lower(name)
    if name == "" or lower == "updating" then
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
        log_error("mgeko: all-chapters parsed empty " .. url)
    else
        log_error("mgeko: all-chapters failed code=" .. tostring(r and r.code) .. " " .. url)
    end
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

function getPageList(html, url)
    local body = html
    if not body or body == "" then
        local r = safeGet(url)
        if r and r.success then body = r.body end
    end
    local pages = body and extractPages(body) or {}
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
