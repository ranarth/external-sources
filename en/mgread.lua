id       = "mgread"
name     = "MGREAD"
version  = "1.0.1"
-- MGREAD (mgread.io) runs the InitManga WordPress theme (verified via
-- keiyoushi). Catalogue/detail/chapter pages are server-rendered HTML;
-- search and the chapter list are JSON:
--   GET /recently-updated/            (+ /page/N/)
--   GET /wp-json/initlise/v1/search?term=&page=
--       -> [{title,url,thumb,post_type}]   (post_type "manga" only)
--   GET /manga/<slug>/                detail; body class carries postid-<id>
--   GET /wp-json/wp/v2/author_tax?post=<id>
--       -> [{name,...}] author terms (author fallback; often [] on mgread)
--   GET /wp-json/initmanga/v1/chapters?manga_id=&per_page=50&paged=
--       -> {items:[{title,number,slug,created_at,lock_type,is_purchased}],
--           total_pages}
-- Chapter pages: #chapter-content > img (lazy attrs) and/or
-- canvas[data-enc] holding the page URL as reversed base64.
-- Adult content: cards/genres tagged 18+/Adult/Hentai/Ecchi/Smut are
-- never shown, and anime-* entries (the site's anime section) are excluded.
baseUrl  = "https://mgread.io"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/mgread.png"
content_type = "manga"

-- Old builds ship no require_lib: keep the plugin loadable (a top-level error
-- would drop it from the source list) and fail on the first call instead.
local _libs
local function LIB(id_)
    if type(require_lib) ~= "function" then
        show_error("Requires app update", "This plugin needs the shared libraries")
        error("Requires app update (require_lib)", 0)
    end
    if not _libs then _libs = {} end
    if not _libs[id_] then _libs[id_] = require_lib(id_) end
    return _libs[id_]
end

local function absUrl(href)
    return LIB("urls").absUrl(baseUrl, href)
end

local function pageOf(index)
    return LIB("catalog").nextIndex(index)
end

-- Book detail page: shared session cache (the engine calls the getBook*
-- functions in parallel). Catalogue/search/chapters use direct http_get so
-- updates are never served stale.
local function fetch(url)
    return LIB("fetch").page(url)
end

local ADULT_TOKENS = { "18+", "adult", "hentai", "ecchi", "smut" }

local function isAdultText(text)
    local lower = tostring(text or ""):lower()
    for _, token in ipairs(ADULT_TOKENS) do
        if lower:find(token, 1, true) then return true end
    end
    return false
end

-- The site mixes its anime section into the same listings under anime-*
-- slugs; those are not manga and are always dropped.
local function isAnimeUrl(url)
    local slug = tostring(url or ""):match("/manga/([^/?#]+)")
        or tostring(url or ""):match("/([^/?#]+)/?$")
    return slug ~= nil and slug:sub(1, 6) == "anime-"
end

local function imgSrc(img)
    if not img then return "" end
    for _, attr in ipairs({ "data-original-src", "data-src", "src" }) do
        local src = img:attr(attr)
        if src and src ~= "" and src:sub(1, 5) ~= "data:" then return src end
    end
    return ""
end

local function apiJson(url)
    local r = http_get(url)
    if not r.success then
        log_error("mgread: GET failed code=" .. tostring(r.code) .. " " .. url)
        return nil
    end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" then
        log_error("mgread: json_parse failed for " .. url)
        return nil
    end
    return data
end

-- ── Catalog ───────────────────────────────────────────────────────────────────

local function parseCards(body)
    local items, seen = {}, {}
    for _, card in ipairs(html_select(body,
        "div.manga-card, div.manga-item-grid > div.uk-panel, div.manga-item-details")) do
        local a = html_select_first(card.html, "h2 a, h3 a")
            or html_select_first(card.html, "a[href*='/manga/']")
        if a and a.href ~= "" then
            local url = absUrl(a.href)
            if url ~= "" and not seen[url] and not isAnimeUrl(url)
                and not isAdultText(card.text) then
                local title = string_clean(a.text)
                if title == "" then title = string_clean(a.title or "") end
                local img = html_select_first(card.html, "img")
                if title == "" and img then
                    title = string_clean(img:attr("alt") or "")
                end
                if title ~= "" then
                    seen[url] = true
                    table.insert(items, {
                        title = title,
                        url   = url,
                        cover = absUrl(imgSrc(img)),
                    })
                end
            end
        end
    end
    return items
end

-- UIkit pagination: a next page exists when an enabled link points past the
-- current page (the "next" arrow is li.uk-disabled on the last page).
local function hasNextPage(body, page)
    for _, a in ipairs(html_select(body,
        "ul.uk-pagination li:not(.uk-disabled) a")) do
        local n = tonumber(tostring(a.href or ""):match("/page/(%d+)"))
            or tonumber(string_trim(a.text))
        if n and n > page then return true end
        local label = string_clean(a.text):lower()
        if label == "next" or label == "›" or label == "»" then return true end
    end
    return false
end

function getCatalogList(index)
    local page = pageOf(index)
    local url = baseUrl .. "/recently-updated/"
    if page > 1 then url = url .. "page/" .. page .. "/" end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseCards(r.body)
    return { items = items, hasNext = #items > 0 and hasNextPage(r.body, page) }
end

function getCatalogSearch(index, query)
    if type(query) ~= "string" or string_trim(query) == "" then
        return { items = {}, hasNext = false }
    end
    local page = pageOf(index)
    local data = apiJson(baseUrl .. "/wp-json/initlise/v1/search?term="
        .. url_encode(query) .. "&page=" .. page)
    if not data then return { items = {}, hasNext = false } end
    local items, seen = {}, {}
    for _, row in ipairs(data) do
        if type(row) == "table" and row.url and row.title
            and (row.post_type == nil or row.post_type == "manga") then
            local url = absUrl(row.url)
            if url ~= "" and not seen[url] and not isAnimeUrl(url)
                and not isAdultText(row.title) then
                seen[url] = true
                table.insert(items, {
                    title = string_clean(row.title),
                    url   = url,
                    cover = absUrl(row.thumb or ""),
                })
            end
        end
    end
    -- Page size is not exposed; an empty page ends the scroll.
    return { items = items, hasNext = #data > 0 }
end

-- ── Book details ──────────────────────────────────────────────────────────────

function getBookTitle(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    local h1 = html_select_first(body, "h1")
    local title = h1 and string_clean(h1.text) or ""
    return title ~= "" and title or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    local src = imgSrc(html_select_first(body, "a.story-cover img"))
    if src == "" then
        src = html_attr(body, "meta[property='og:image']", "content")
    end
    return src ~= "" and absUrl(src) or nil
end

function getBookDescription(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "div#manga-description")
    if el then
        local text = string_trim(html_text(el.html))
        if text ~= "" then return text end
    end
    local meta = html_attr(body, "meta[name='description']", "content")
    return meta ~= "" and string_trim(meta) or nil
end

function getBookGenres(bookUrl)
    local body = fetch(bookUrl)
    local genres, seen = {}, {}
    if not body then return genres end
    for _, a in ipairs(html_select(body, "div#genre-tags a")) do
        local g = string_clean(a.text)
        if g ~= "" and not seen[g] and not isAdultText(g) then
            seen[g] = true
            table.insert(genres, g)
        end
    end
    return genres
end

-- div.manga-info-details rows are a bare "Label:" text node followed by the
-- value in the next element sibling (keiyoushi InitManga infoValue; the EN
-- label is "Author", cf. MangaDrama -- MgreadIo itself never overrides the
-- Turkish default, so upstream gets no author here either). html_text only
-- breaks on <p>/<br>, so rows without <br> flatten into a single line
-- ("Alternate Title: X Author: Y Illustrator: Z ...") and a line-start
-- label match misses Author entirely. Replacing every tag with <br> puts
-- each label/value fragment on its own line whatever the row markup is.
local INFO_LABELS = {
    "alternate title", "author", "authors", "illustrator", "artist",
    "uploader", "country", "type", "status", "genre", "genres", "team",
    "designer", "publisher", "release", "schedule", "age rating",
    "rating", "views", "chapters",
}

-- Cut a value fragment at the next known " Label:" (plain-text rows with
-- no tags between fields stay in one fragment even after segmentation).
local function cutAtNextLabel(text)
    local lower = text:lower()
    local cut
    for _, known in ipairs(INFO_LABELS) do
        local at = lower:find(" " .. known .. ":", 1, true)
        if at and at > 1 and (not cut or at < cut) then cut = at end
    end
    if cut then text = string_trim(text:sub(1, cut - 1)) end
    return text
end

local function isInfoLabelLine(line)
    local lower = line:lower()
    for _, known in ipairs(INFO_LABELS) do
        if lower == known .. ":"
            or lower:sub(1, #known + 2) == known .. ": " then
            return true
        end
    end
    -- Any other short "Word(s):" fragment is a row label, not a value.
    return line:match("^%a[%a /%(%)%-]*:$") ~= nil
end

local function infoField(body, label)
    local el = html_select_first(body, "div.manga-info-details")
    if not el then return nil end
    local segmented = el.html:gsub("<[^>]*>", "<br>")
    local lines = {}
    for line in (html_text(segmented) .. "\n"):gmatch("([^\n]*)\n") do
        local t = string_clean(line)
        if t ~= "" then lines[#lines + 1] = t end
    end
    local lowerLabel = label:lower() .. ":"
    for i, line in ipairs(lines) do
        if line:lower():sub(1, #lowerLabel) == lowerLabel then
            local parts = {}
            local inline = cutAtNextLabel(string_trim(line:sub(#label + 2)))
            if inline ~= "" then parts[#parts + 1] = inline end
            -- Value element(s) follow the label: collect fragments (a
            -- multi-author value is several links) until the next row.
            for j = i + 1, #lines do
                if isInfoLabelLine(lines[j]) then break end
                local part = cutAtNextLabel(lines[j])
                if part ~= "" then parts[#parts + 1] = part end
                if part ~= lines[j] then break end
            end
            local value = table.concat(parts, " ")
                :gsub("%s+,", ","):gsub(",%s*,", ",")
            value = string_clean(value)
            return value ~= "" and value or nil
        end
    end
    return nil
end

-- "Unknown"/"Updating"/"-"/"N/A" are placeholders for a missing credit.
local function cleanAuthor(author)
    if not author then return nil end
    author = string_clean(author)
    local lower = author:lower()
    if author == "" or author == "-" or lower == "unknown"
        or lower == "updating" or lower == "n/a" then
        return nil
    end
    return author
end

-- The theme's author credit is the author_tax taxonomy; when the detail
-- page renders no Author row, the terms are still readable over REST
-- (the endpoint is in the manga post's _links). On mgread the importer
-- usually leaves author_tax empty, so this returns nil there -- it only
-- rescues titles whose terms exist but whose row markup differs.
local function authorFromTax(body)
    local postId = body:match("postid%-(%d+)")
    if not postId then return nil end
    local data = apiJson(baseUrl .. "/wp-json/wp/v2/author_tax?post=" .. postId)
    if type(data) ~= "table" then return nil end
    local names, seen = {}, {}
    for _, term in ipairs(data) do
        if type(term) == "table" and type(term.name) == "string" then
            local name = cleanAuthor(html_text(term.name))
            if name and not seen[name] then
                seen[name] = true
                names[#names + 1] = name
            end
        end
    end
    if #names == 0 then return nil end
    return table.concat(names, ", ")
end

function getBookAuthor(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    -- Author only: the Illustrator/Artist field is a different credit and
    -- must not be merged in or used as a fallback.
    local author = cleanAuthor(infoField(body, "Author"))
        or cleanAuthor(infoField(body, "Authors"))
        or authorFromTax(body)
    return author
end

function getBookStatus(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    for _, selector in ipairs({
        "#manga-status", ".manga-status", ".status-ribbon", ".ribbon",
    }) do
        local el = html_select_first(body, selector)
        if el then
            local text = string_clean(el.text)
            text = string_trim(text:gsub("^[Ss]tatus%s*:%s*", ""))
            if text ~= "" and #text <= 40 then return text end
        end
    end
    return infoField(body, "Status")
end

function getBookRating(bookUrl)
    local body = fetch(bookUrl)
    if not body then return nil end
    -- JSON-LD aggregateRating when present; the app rejects bare values
    -- above 5, so a wider scale is always emitted explicitly ("8.7/10").
    local value = body:match('"ratingValue"%s*:%s*"?([%d%.]+)')
    if not value then
        local el = html_select_first(body, "#manga-rating, .rating-value")
        if el then value = string_clean(el.text):match("([%d%.]+)") end
    end
    local n = tonumber(value)
    if not n or n <= 0 then return nil end
    if n > 5 then
        local best = tonumber(body:match('"bestRating"%s*:%s*"?([%d%.]+)')) or 10
        return tostring(n) .. "/" .. tostring(best)
    end
    return tostring(n)
end

-- ── Chapters ──────────────────────────────────────────────────────────────────

local function parseCreatedAt(value)
    if type(value) ~= "string" then return nil end
    local y, m, d, hh, mm, ss = value:match(
        "(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
    if not y then
        y, m, d = value:match("(%d%d%d%d)%-(%d%d)%-(%d%d)")
        hh, mm, ss = 0, 0, 0
    end
    if not y then return nil end
    local ok, ts = pcall(os.time, {
        year = tonumber(y), month = tonumber(m), day = tonumber(d),
        hour = tonumber(hh), min = tonumber(mm), sec = tonumber(ss),
    })
    return ok and ts or nil
end

local function isLocked(ch)
    local lock = ch.lock_type
    if lock == nil or lock == false or lock == "" or lock == 0
        or lock == "0" or lock == "free" or lock == "none" then
        return false
    end
    local bought = ch.is_purchased
    return not (bought == true or bought == 1 or bought == "1")
end

function getChapterList(bookUrl)
    -- Direct fetch (not the session cache): the post id is stable, but the
    -- chapter list itself must always be fresh.
    local r = http_get(bookUrl)
    if not r.success then return {} end
    local mangaId = r.body:match("postid%-(%d+)")
    if not mangaId then
        log_error("mgread: no postid in " .. tostring(bookUrl))
        return {}
    end

    local base = tostring(bookUrl)
    if base:sub(-1) ~= "/" then base = base .. "/" end

    local raw, paged, totalPages = {}, 1, 1
    while paged <= totalPages and paged <= 200 do
        local data = apiJson(baseUrl .. "/wp-json/initmanga/v1/chapters"
            .. "?manga_id=" .. mangaId .. "&per_page=50&paged=" .. paged)
        if not data or type(data.items) ~= "table" then break end
        totalPages = tonumber(data.total_pages) or totalPages
        for _, ch in ipairs(data.items) do raw[#raw + 1] = ch end
        if #data.items == 0 then break end
        paged = paged + 1
    end

    local picked, seen = {}, {}
    for i, ch in ipairs(raw) do
        if type(ch) == "table" and ch.slug and not isLocked(ch) then
            local slug = tostring(ch.slug):gsub("^/+", ""):gsub("/+$", "")
            local url = slug:sub(1, 4) == "http" and slug or (base .. slug .. "/")
            if slug ~= "" and not seen[url] then
                seen[url] = true
                local number = tonumber(ch.number)
                local title = string_clean(ch.title or "")
                if title == "" then
                    title = "Chapter " .. tostring(ch.number or "")
                elseif number and not title:find(tostring(ch.number), 1, true) then
                    title = "Chapter " .. tostring(ch.number) .. " - " .. title
                end
                local entry = { title = title, url = url }
                local uploaded = parseCreatedAt(ch.created_at)
                if uploaded then entry.uploaded = uploaded end
                picked[#picked + 1] = { entry = entry, number = number, ord = i }
            end
        end
    end

    -- The API lists newest first; the app wants chronological. Sort by
    -- chapter number ascending (upload order only breaks ties, so
    -- re-uploaded old chapters stay in place).
    table.sort(picked, function(a, b)
        if a.number and b.number and a.number ~= b.number then
            return a.number < b.number
        end
        if (a.number == nil) ~= (b.number == nil) then
            return a.number ~= nil
        end
        return a.ord > b.ord
    end)

    local chapters = {}
    for _, p in ipairs(picked) do chapters[#chapters + 1] = p.entry end
    return chapters
end

-- ── Pages ─────────────────────────────────────────────────────────────────────

-- canvas[data-enc] carries the page URL as base64 of the reversed string.
local function decodeCanvas(enc)
    if type(base64_decode) ~= "function" then return nil end
    local ok, decoded = pcall(base64_decode, enc:reverse())
    if not ok or type(decoded) ~= "string" then return nil end
    decoded = string_trim(decoded)
    if decoded:sub(1, 4) == "http" then return decoded end
    return decoded:match("https?://[^%s\"'<>]+")
end

local function pagesFromHtml(body)
    local pages, seen, canvasFailed = {}, {}, false
    local function add(src)
        src = absUrl(src or "")
        if src ~= "" and not seen[src] then
            seen[src] = true
            pages[#pages + 1] = src
        end
    end
    local els = html_select(body,
        "#chapter-content > img, #chapter-content > canvas[data-enc]")
    if #els == 0 then
        els = html_select(body,
            "#chapter-content img, #chapter-content canvas[data-enc]")
    end
    for _, el in ipairs(els) do
        local enc = el:attr("data-enc")
        if enc and enc ~= "" then
            local src = decodeCanvas(enc)
            if src then add(src) else canvasFailed = true end
        else
            add(imgSrc(el))
        end
    end
    return pages, canvasFailed
end

-- Rendered-DOM fallback (mangahub pattern): the site's own reader script
-- turns canvas[data-enc] into real images in-page.
local function pagesFromWebView(url)
    if type(webview_capture) ~= "function" then return {} end
    local cap = webview_capture(url, {
        waitFor = "#chapter-content img",
        settle  = 6000,
        capture = true,
        probe   = true,
        timeout = 60000,
    })
    local pages, seen = {}, {}
    local function add(src)
        src = absUrl(src or "")
        if src == "" or seen[src] then return end
        local lower = src:lower()
        if lower:find("logo", 1, true) or lower:find("avatar", 1, true)
            or lower:find("thumb", 1, true) or lower:find("cover", 1, true) then
            return
        end
        seen[src] = true
        pages[#pages + 1] = src
    end
    if type(cap) == "table" and cap.html then
        local rendered = pagesFromHtml(cap.html)
        for _, src in ipairs(rendered) do add(src) end
    end
    if #pages == 0 and type(cap) == "table" and type(cap.requests) == "table" then
        for _, req in ipairs(cap.requests) do
            local u = type(req) == "table" and req.url or req
            if type(u) == "string"
                and (u:find("%.webp") or u:find("%.jpg")
                    or u:find("%.jpeg") or u:find("%.png")) then
                add(u)
            end
        end
    end
    return pages
end

function getPageList(html, url)
    local body = html
    if not body or body == "" then
        local r = http_get(url)
        if not r.success then return {} end
        body = r.body
    end
    local pages, canvasFailed = pagesFromHtml(body)
    if #pages == 0 or canvasFailed then
        local rendered = pagesFromWebView(url)
        if #rendered > #pages then pages = rendered end
    end
    if #pages == 0 then
        log_error("mgread: no page images found for " .. tostring(url))
    end
    return pages
end

function getChapterText(html, url)
    local imgs = {}
    for _, p in ipairs(getPageList(html, url)) do
        imgs[#imgs + 1] = '<img src="' .. p:gsub("&", "&amp;") .. '">'
    end
    return table.concat(imgs, "\n")
end
