id       = "mangahub"
name     = "MangaHub"
version  = "1.0.8"
-- MangaHub (mangahub.io) is a GraphQL SPA behind Cloudflare; the app's CF
-- interceptor handles the challenge on-device. API (same shape the site's
-- own client uses):
--   POST /graphql  header x-mhub-access: <key> + cookie mhub_access=<key>
-- Header and cookie must carry the SAME key or GraphQL answers an
-- api-key error (catalogue "Network", no CF challenge in the log). The
-- plugin sends Cookie: mhub_access=<key> itself; Yomika's host merges a
-- caller Cookie header with its bridged cookies per name, so cf_clearance
-- still goes out (keiyoushi addCookie parity). Needs that host merge —
-- on older builds a caller Cookie replaced the bridge.
--   {search(x:m01,q,genre,mod,hideNSFW,hideYaoi,offset){rows{title,slug,image}}}
--   {manga(x:m01,slug){title,status,image,author,artist,genres,description,
--                      alternativeTitle,chapters{number,title,date}}}
--   {chapter(x:m01,slug,number){pages,mangaID,number}}
-- Covers: https://thumb.mghcdn.com/<image>
-- Pages:  https://imgx.mghcdn.com/<path> (pages JSON: {p=prefix,i=[...]},
--         array, or object of paths). Some chapters return pages encrypted
--         as "enc:v1:<keyId>:<iv>:<tag>:<data>" (AES-GCM, key from
-- /api/chapter-crypto), decrypted with the engine's aes_gcm_decrypt; the
-- rendered reader DOM (webview_capture) stays as the fallback. Request flow
-- follows the keiyoushi MangaHub extension (Apache-2.0).
-- Adult content: hideNSFW is always true and Adult/Hentai/Ecchi genres are
-- never offered or shown.
baseUrl  = "https://mangahub.io"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/mangahub.png"
content_type = "manga"

local THUMB_CDN = "https://thumb.mghcdn.com"
local IMG_CDN   = "https://imgx.mghcdn.com"
local SOURCE    = "m01"
local PAGE_SIZE = 30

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

local function pageOf(index)
    return LIB("catalog").nextIndex(index)
end

-- Access key, kept stable per session. Preferred source is the site itself
-- (see refreshApiKey); a random hex token is only the fallback.
local _apiKey
local _keySeeded = false
local function randomKey()
    local seed = tostring(os.time()) .. tostring(math.random(100000, 999999))
    local h = 5381
    local out = {}
    for i = 1, 32 do
        local c = seed:byte((i - 1) % #seed + 1)
        h = (h * 33 + c + i) % 4294967296
        out[i] = string.format("%x", h % 16)
    end
    return table.concat(out)
end

-- Seed/refresh the key from a chapter page: ?reloadKey=1 makes the site
-- answer Set-Cookie mhub_access=<key>. The host cookie bridge stores it, so
-- later requests carry mhub_access merged with cf_clearance. Returns true
-- when a (possibly new) server key was adopted.
local function refreshApiKey()
    for attempt = 1, 2 do
        local suffix = attempt == 1 and "?reloadKey=1" or ""
        local url = baseUrl .. "/chapter/martial-peak/chapter-"
            .. tostring(math.random(1000, 3000)) .. suffix
        local ok, r = pcall(http_get, url, {
            followRedirects = false,
            headers = { ["Referer"] = baseUrl .. "/manga/martial-peak" },
        })
        if ok and type(r) == "table" and type(r.headers) == "table" then
            local cookies = r.headers["set-cookie"]
            if type(cookies) == "table" then
                for _, c in ipairs(cookies) do
                    local key = tostring(c):match("mhub_access=([^;]+)")
                    if key and key ~= "" then
                        _apiKey = key
                        _keySeeded = true
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function apiKey()
    -- Random key first (keiyoushi parity): the server accepts any key as
    -- long as header == cookie. Seeding from a chapter page only happens
    -- on an api-key error, not before every catalogue load.
    if not _apiKey then _apiKey = randomKey() end
    return _apiKey
end

local function graphql(query, retried)
    local r = http_post(baseUrl .. "/graphql",
        json_stringify({ query = query }),
        { headers = {
            ["Accept"]        = "application/json",
            ["Content-Type"]  = "application/json",
            ["x-mhub-access"] = apiKey(),
            -- Same key as cookie; host merges with cf_clearance.
            ["Cookie"]        = "mhub_access=" .. apiKey(),
            ["Origin"]        = baseUrl,
            ["Referer"]       = baseUrl .. "/",
        } })
    local data
    if r.success then
        local ok, parsed = pcall(json_parse, r.body)
        if ok and type(parsed) == "table" then data = parsed end
    end
    if data and not data.errors then return data.data end
    log_error("mangahub: graphql failed code=" .. tostring(r.code)
        .. " body=" .. string.sub(tostring(r.body), 1, 200))
    -- Stale/rejected key (or a first POST that raced the CF solve): refresh
    -- the server key once and retry; fall back to a fresh random key.
    if not retried then
        local oldKey = _apiKey
        if refreshApiKey() and _apiKey ~= oldKey then
            return graphql(query, true)
        end
        _apiKey = randomKey()
        return graphql(query, true)
    end
    local reason = "HTTP " .. tostring(r.code)
    if not r.success then
        -- Show the server's reply or the transport error text.
        reason = reason .. ": " .. string.sub(tostring(r.body), 1, 160)
    end
    if data and data.errors and data.errors[1] then
        reason = reason .. ": " .. tostring(data.errors[1].message)
    end
    return nil, reason
end

local function gqlEscape(s)
    return (tostring(s or ""):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", " "))
end

local ADULT_GENRES = { adult = true, hentai = true, ecchi = true, smut = true, yaoi = true }

local function coverUrl(image)
    if not image or image == "" then return "" end
    if image:sub(1, 4) == "http" then return image end
    return THUMB_CDN .. "/" .. image:gsub("^/", "")
end

-- ── Catalog / search ──────────────────────────────────────────────────────────

local function fetchList(page, order, query, genre)
    local offset = (page - 1) * PAGE_SIZE
    local q = string.format(
        '{search(x:%s,q:"%s",genre:"%s",mod:%s,hideNSFW:true,hideYaoi:true,offset:%d)'
        .. '{rows{title,slug,image}}}',
        SOURCE, gqlEscape(query), gqlEscape(genre or "all"), order or "POPULAR", offset)
    local data, reason = graphql(q)
    if not data then
        error("MangaHub: catalog request failed (" .. tostring(reason) .. ")", 0)
    end
    local rows = data.search and data.search.rows or {}
    local items = {}
    for _, row in ipairs(rows) do
        if row.slug and row.title then
            table.insert(items, {
                title = row.title,
                url   = baseUrl .. "/manga/" .. row.slug,
                cover = coverUrl(row.image),
            })
        end
    end
    return { items = items, hasNext = #rows >= PAGE_SIZE }
end

function getCatalogList(index)
    return fetchList(pageOf(index), "POPULAR", "", "all")
end

function getCatalogSearch(index, query)
    return fetchList(pageOf(index), "POPULAR", query or "", "all")
end

-- ── Filters ───────────────────────────────────────────────────────────────────

local GENRES = {
    { "all", "All" }, { "action", "Action" }, { "adventure", "Adventure" },
    { "comedy", "Comedy" }, { "drama", "Drama" }, { "fantasy", "Fantasy" },
    { "gender-bender", "Gender Bender" }, { "harem", "Harem" },
    { "historical", "Historical" }, { "horror", "Horror" },
    { "josei", "Josei" }, { "martial-arts", "Martial Arts" },
    { "mature", "Mature" }, { "mecha", "Mecha" }, { "mystery", "Mystery" },
    { "psychological", "Psychological" }, { "romance", "Romance" },
    { "school-life", "School Life" }, { "sci-fi", "Sci-Fi" },
    { "seinen", "Seinen" }, { "shoujo", "Shoujo" }, { "shounen", "Shounen" },
    { "slice-of-life", "Slice of Life" }, { "sports", "Sports" },
    { "supernatural", "Supernatural" }, { "tragedy", "Tragedy" },
    { "yuri", "Yuri" },
}

function getFilterList()
    local genreOptions = {}
    for _, g in ipairs(GENRES) do
        table.insert(genreOptions, { value = g[1], label = g[2] })
    end
    return {
        {
            type = "select", key = "order", label = "Order by", defaultValue = "POPULAR",
            options = {
                { value = "POPULAR",   label = "Popular" },
                { value = "LATEST",    label = "Updates" },
                { value = "ALPHABET",  label = "A-Z" },
                { value = "NEW",       label = "New" },
                { value = "COMPLETED", label = "Completed" },
            }
        },
        {
            type = "select", key = "genre", label = "Genre", defaultValue = "all",
            options = genreOptions
        },
    }
end

function getCatalogFiltered(index, filters)
    local order = filters["order"] or "POPULAR"
    local genre = filters["genre"] or "all"
    if ADULT_GENRES[genre] then genre = "all" end
    return fetchList(pageOf(index), order, "", genre)
end

-- ── Book details ──────────────────────────────────────────────────────────────

local function slugOf(bookUrl)
    return tostring(bookUrl or ""):match("/manga/([^/?#]+)")
        or tostring(bookUrl or ""):match("/chapter/([^/?#]+)")
end

local _detailCache = {}
local function fetchDetail(bookUrl)
    local slug = slugOf(bookUrl)
    if not slug then return nil end
    if _detailCache[slug] then return _detailCache[slug] end
    local q = string.format(
        '{manga(x:%s,slug:"%s"){title,slug,status,image,author,artist,genres,'
        .. 'description,alternativeTitle,chapters{number,title,date}}}',
        SOURCE, gqlEscape(slug))
    local data = graphql(q)
    local manga = data and data.manga or nil
    if manga then _detailCache[slug] = manga end
    return manga
end

function getBookTitle(bookUrl)
    local d = fetchDetail(bookUrl)
    return d and d.title or nil
end

function getBookCoverImageUrl(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local cover = coverUrl(d.image)
    return cover ~= "" and cover or nil
end

function getBookDescription(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local desc = string_trim(d.description or "")
    local alt = string_trim(d.alternativeTitle or "")
    if alt ~= "" then
        local names = {}
        for part in alt:gmatch("[^;]+") do
            local name = string_trim(part)
            if name ~= "" then table.insert(names, "- " .. name) end
        end
        if #names > 0 then
            if desc ~= "" then desc = desc .. "\n\n" end
            desc = desc .. "Alternative Names:\n" .. table.concat(names, "\n")
        end
    end
    return desc ~= "" and desc or nil
end

function getBookGenres(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.genres then return {} end
    local genres = {}
    for part in tostring(d.genres):gmatch("[^,]+") do
        local g = string_trim(part)
        if g ~= "" and not ADULT_GENRES[g:lower()] then
            table.insert(genres, g)
        end
    end
    return genres
end

function getBookAuthor(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local author = string_trim(d.author or "")
    return author ~= "" and author or nil
end

function getBookStatus(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    if d.status == "ongoing" then return "Ongoing" end
    if d.status == "completed" then return "Completed" end
    return nil
end

-- ── Chapters ──────────────────────────────────────────────────────────────────

local function numStr(n)
    local s = tostring(n)
    s = s:gsub("%.0$", "")
    return s
end

function getChapterList(bookUrl)
    local slug = slugOf(bookUrl)
    local d = fetchDetail(bookUrl)
    if not slug or not d or not d.chapters then return {} end
    -- API returns newest first; engine wants oldest → newest.
    local chapters = {}
    for i = #d.chapters, 1, -1 do
        local ch = d.chapters[i]
        local num = numStr(ch.number)
        local title = string_trim(ch.title or "")
        if title == "" then
            title = "Chapter " .. num
        elseif not title:find(num, 1, true) then
            title = "Chapter " .. num .. " - " .. title
        end
        table.insert(chapters, {
            title = title,
            url   = baseUrl .. "/chapter/" .. slug .. "/chapter-" .. num,
        })
    end
    return chapters
end

function getBookChaptersCount(bookUrl)
    local d = fetchDetail(bookUrl)
    if d and d.chapters then return #d.chapters end
    return nil
end

function getChapterListHash(bookUrl)
    -- Fresh fetch (bypass cache) so update checks see new chapters.
    local slug = slugOf(bookUrl)
    if slug then _detailCache[slug] = nil end
    local d = fetchDetail(bookUrl)
    if not d or not d.chapters or #d.chapters == 0 then return nil end
    local latest = d.chapters[1]
    return tostring(latest.number) .. "|" .. tostring(latest.date or "")
end

-- ── Pages ─────────────────────────────────────────────────────────────────────

local function pagesFromString(pagesString)
    local ok, parsed = pcall(json_parse, pagesString)
    if not ok or type(parsed) ~= "table" then return {} end
    local paths = {}
    if parsed.i and type(parsed.i) == "table" then
        local prefix = parsed.p or ""
        for _, p in ipairs(parsed.i) do
            table.insert(paths, prefix .. tostring(p))
        end
    elseif parsed[1] then
        for _, p in ipairs(parsed) do
            table.insert(paths, tostring(p))
        end
    else
        for _, p in pairs(parsed) do
            if type(p) == "string" then table.insert(paths, p) end
        end
    end
    local pages = {}
    for _, path in ipairs(paths) do
        if path:sub(1, 4) == "http" then
            table.insert(pages, path)
        else
            table.insert(pages, IMG_CDN .. "/" .. path:gsub("^/", ""))
        end
    end
    return pages
end

-- Encrypted page list: returns the decrypted JSON string, or nil so the
-- caller can fall back to the rendered reader.
local function decryptPages(pages)
    if rawget(_G, "aes_gcm_decrypt") == nil
        or rawget(_G, "base64_decode_bytes") == nil then
        return nil
    end
    local keyId, iv, tag, data = pages:match("^enc:v1:([^:]+):([^:]+):([^:]+):([^:]+)$")
    if not keyId then return nil end
    local r = http_get(baseUrl .. "/api/chapter-crypto", { headers = {
        ["Accept"] = "application/json",
        ["Referer"] = baseUrl .. "/",
    } })
    if not r.success then
        log_error("mangahub: chapter-crypto failed code=" .. tostring(r.code))
        return nil
    end
    local ok, params = pcall(json_parse, r.body)
    if not ok or type(params) ~= "table" then return nil end
    local key = type(params.keys) == "table" and params.keys[keyId] or nil
    if not key and (params.keyId == nil or params.keyId == keyId) then
        key = params.key
    end
    if type(key) ~= "string" then return nil end
    local rawKey, rawIv = base64_decode_bytes(key), base64_decode_bytes(iv)
    local rawData, rawTag = base64_decode_bytes(data), base64_decode_bytes(tag)
    if not (rawKey and rawIv and rawData and rawTag) then return nil end
    return aes_gcm_decrypt(rawKey, rawIv, rawData, rawTag)
end

-- Last resort: read the rendered reader DOM (site client decrypts in-page).
local function pagesFromWebView(url)
    if type(webview_capture) ~= "function" then return {} end
    local cap = webview_capture(url, {
        waitFor = "img",
        settle  = 6000,
        capture = true,
        probe   = true,
        timeout = 60000,
    })
    local pages, seen = {}, {}
    local function add(src)
        if not src or src == "" or seen[src] then return end
        if not src:find("mghcdn", 1, true) and not src:find("mghubcdn", 1, true) then
            return
        end
        if src:find("thumb.", 1, true) then return end
        seen[src] = true
        table.insert(pages, src)
    end
    if type(cap) == "table" and cap.html then
        for src in cap.html:gmatch('<img[^>]-src="([^"]+)"') do add(src) end
    end
    if type(cap) == "table" and type(cap.requests) == "table" then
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

function getPageList(html, url)
    local slug, num = tostring(url or ""):match("/chapter/([^/]+)/chapter%-([%d%.]+)")
    if slug and num then
        local q = string.format(
            '{chapter(x:%s,slug:"%s",number:%s){pages,mangaID,number}}',
            SOURCE, gqlEscape(slug), num)
        local data = graphql(q)
        local chapter = data and data.chapter or nil
        local list = chapter and chapter.pages or nil
        if list and list:sub(1, 6) == "enc:v1" then
            list = decryptPages(list)
        end
        if list and list ~= "" then
            local pages = pagesFromString(list)
            if #pages > 0 then return pages end
        end
    end
    local pages = pagesFromWebView(url)
    if #pages == 0 then
        log_error("mangahub: no page images found for " .. tostring(url))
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
