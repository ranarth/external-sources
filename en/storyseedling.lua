-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
id       = "storyseedling"
name     = "StorySeedling"
version  = "1.0.0"
baseUrl  = "https://storyseedling.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/storyseedling.png"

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

local function utf8Char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000),
        0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local function decodeEntities(text)
    if not text then return "" end
    text = text:gsub("&#(%d+);", function(n) return utf8Char(tonumber(n) or 63) end)
    text = text:gsub("&#x([%da-fA-F]+);", function(n) return utf8Char(tonumber(n, 16) or 63) end)
    text = text:gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&#039;", "'")
        :gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " "):gsub("&amp;", "&")
    return text
end

-- The /ajax endpoint wants the per-page token embedded in the browse page
-- as browse('<token>'); the LNReader plugin sends it as multipart FormData,
-- urlencoded form data is accepted too.
local _browseToken = nil
local function browseToken()
    if _browseToken then return _browseToken end
    local body = fetchPage(baseUrl .. "/browse")
    if not body then return nil end
    _browseToken = body:match("browse%('([^']+)'%)")
    return _browseToken
end

local function getNovels(page, searchTerm)
    local token = browseToken()
    if not token then return { items = {}, hasNext = false } end
    local form = "search=" .. url_encode(searchTerm or "")
        .. "&orderBy=recent&curpage=" .. page
        .. "&post=" .. url_encode(token) .. "&action=fetch_browse"
    local r = http_post(baseUrl .. "/ajax", form, {
        headers = {
            ["Content-Type"] = "application/x-www-form-urlencoded",
            ["Referer"] = baseUrl .. "/browse/",
        },
    })
    if not r.success then return { items = {}, hasNext = false } end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" or type(data.data) ~= "table"
        or type(data.data.posts) ~= "table" then
        return { items = {}, hasNext = false }
    end
    local items = {}
    for _, post in ipairs(data.data.posts) do
        if type(post) == "table" and post.title and post.permalink then
            table.insert(items, {
                title = string_clean(decodeEntities(post.title)),
                url = absUrl(post.permalink),
                cover = absUrl(post.thumbnail or ""),
            })
        end
    end
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogList(index)
    return getNovels(CATLIB.nextIndex(index), "")
end

function getCatalogSearch(index, query)
    return getNovels(CATLIB.nextIndex(index), query)
end

function getBookTitle(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "h1")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local src = html_attr(body, "img[x-ref='art']", "src")
    if src == "" then src = html_attr(body, "meta[property='og:image']", "content") end
    return src ~= "" and absUrl(src) or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "div.mb-4.order-2")
    if not el then return nil end
    local parts = {}
    for _, p in ipairs(html_select(el.html, "p")) do
        local text = string_trim(p.text)
        if text ~= "" then table.insert(parts, text) end
    end
    if #parts > 0 then return table.concat(parts, "\n\n") end
    local text = string_trim(el.text)
    return text ~= "" and text or nil
end

function getBookGenres(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local genres, seen = {}, {}
    for _, a in ipairs(html_select(body, "a[href*='includeGenres']")) do
        local g = string_clean(a.text)
        if g ~= "" and not seen[g] then
            seen[g] = true
            table.insert(genres, g)
        end
    end
    return genres
end

function getBookRating(bookUrl)
    return nil
end

function getBookStatus(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local known = {
        ongoing = "Ongoing", hiatus = "Hiatus", dropped = "Dropped",
        cancelled = "Cancelled", completed = "Completed",
    }
    for _, span in ipairs(html_select(body, "span.text-sm")) do
        local status = known[string_clean(span.text):lower()]
        if status then return status end
    end
    return nil
end

-- Chapter list comes from /ajax action=series_toc with the toc('<id>',
-- '<token>') pair embedded in the book page.
local function fetchChapters(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    local novelId, token = body:match("toc%('([^']+)',%s*'([^']+)'%)")
    if not novelId then novelId = bookUrl:match("/series/(%d+)") end
    if not novelId or not token then return {} end
    local form = "post=" .. url_encode(token) .. "&id=" .. url_encode(novelId)
        .. "&action=series_toc"
    local r = http_post(baseUrl .. "/ajax", form, {
        headers = {
            ["Content-Type"] = "application/x-www-form-urlencoded",
            ["Referer"] = bookUrl,
        },
    })
    if not r.success then return {} end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" or type(data.data) ~= "table" then return {} end
    local chapters = {}
    for _, chap in ipairs(data.data) do
        if type(chap) == "table" and chap.url then
            table.insert(chapters, {
                title = string_clean(decodeEntities(chap.title or chap.slug or "")),
                url = absUrl(chap.url),
            })
        end
    end
    return chapters
end

function getChapterList(bookUrl)
    return fetchChapters(bookUrl)
end

function getChapterListHash(bookUrl)
    local chapters = fetchChapters(bookUrl)
    if #chapters == 0 then return nil end
    return #chapters .. ":" .. chapters[#chapters].title
end

-- Chapter text is obfuscated: ASCII is shifted into the CJK radicals block
-- (offset 12033, or 12027 above U+2F57) and junk cls<hex> tokens are mixed
-- in. The plain text is served by POST <chapter>/content with the x-nonce
-- from loadChapter('<sitekey>', '<nonce>') on the chapter page.
local function decodeChapterHtml(text)
    text = text:gsub("cls[%da-f]+", "")
    local out, i, len = {}, 1, #text
    while i <= len do
        local b = text:byte(i)
        local cp, width
        if b < 0x80 then cp, width = b, 1
        elseif b < 0xE0 then
            cp = (b - 0xC0) * 0x40 + ((text:byte(i + 1) or 0x80) - 0x80)
            width = 2
        elseif b < 0xF0 then
            cp = (b - 0xE0) * 0x1000
                + ((text:byte(i + 1) or 0x80) - 0x80) * 0x40
                + ((text:byte(i + 2) or 0x80) - 0x80)
            width = 3
        else
            cp = (b - 0xF0) * 0x40000
                + ((text:byte(i + 1) or 0x80) - 0x80) * 0x1000
                + ((text:byte(i + 2) or 0x80) - 0x80) * 0x40
                + ((text:byte(i + 3) or 0x80) - 0x80)
            width = 4
        end
        local decoded = cp - (cp > 12123 and 12027 or 12033)
        if decoded >= 32 and decoded <= 126 then
            table.insert(out, string.char(decoded))
        else
            table.insert(out, text:sub(i, i + width - 1))
        end
        i = i + width
    end
    return table.concat(out)
end

local function fetchChapterContent(chapterUrl, nonce)
    local url = chapterUrl:gsub("/+$", "") .. "/content"
    local r = http_post(url, json_stringify({ captcha_response = "" }), {
        headers = {
            ["Content-Type"] = "application/json",
            ["x-nonce"] = nonce,
            ["Referer"] = chapterUrl,
        },
    })
    if not r.success then return nil end
    return r.body
end

function getChapterText(html, url)
    if not url or url == "" then return "" end
    local nonce = html and html:match("loadChapter%('[^']*',%s*'([^']+)'%)") or nil
    if not nonce then
        local page = fetchPage(url)
        nonce = page and page:match("loadChapter%('[^']*',%s*'([^']+)'%)") or nil
    end
    if not nonce then return "" end
    local raw = fetchChapterContent(url, nonce)
    if not raw then return "" end
    if raw:find('"success":false', 1, true) or raw:find('"success": false', 1, true) then
        if not raw:find("Invalid security", 1, true) then return "" end
        -- stale nonce: refetch the chapter page once and retry
        _pageCache[url] = nil
        local page = fetchPage(url)
        local fresh = page and page:match("loadChapter%('[^']*',%s*'([^']+)'%)") or nil
        if not fresh or fresh == nonce then return "" end
        raw = fetchChapterContent(url, fresh)
        if not raw or raw:find('"success":false', 1, true)
            or raw:find('"success": false', 1, true) then
            return ""
        end
    end
    local decoded = decodeChapterHtml(raw)
    decoded = html_remove(decoded, "script", "style", "ins", "noscript", "iframe")
    decoded = decoded:gsub("<span[^>]*>([^<]*)</span>", function(inner)
        local lower = inner:lower()
        if lower:find("storyseedling", 1, true) or lower:find("story seedling", 1, true) then
            return ""
        end
        return "<span>" .. inner .. "</span>"
    end)
    return string_trim(html_text(decoded))
end
