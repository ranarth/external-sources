id       = "shinigami"
name     = "Shinigami"
version  = "1.0.1"
-- Domain utama (shinigami.bio / shinigami.to) adalah halaman link;
-- situs baca aktif saat ini s2.shinigami.mx (config.shinigami.gg).
-- Data diambil dari API, jadi rotasi domain web tidak memutus plugin.
baseUrl  = "https://s2.shinigami.mx/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/shinigami.webp"
content_type = "manga"

-- ── Guard: old app builds without require_lib ────────────────────────────────
local libErr = nil
local HAS_LIBS = type(require_lib) == "function"

local function tryLib(name)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, name)
    if not ok then libErr = tostring(res) return nil end
    return res
end

local CATLIB = tryLib("catalog")

-- ── Хелперы ───────────────────────────────────────────────────────────────────

-- API utama + fallback host lama
local API_HOSTS = { "https://api.shinigami.io", "https://api.shngm.io" }

local function apiGet(path, params)
    local query = ""
    if params then
        local sep = "?"
        for k, v in pairs(params) do
            if v ~= nil and v ~= "" then
                query = query .. sep .. k .. "=" .. url_encode(tostring(v))
                sep = "&"
            end
        end
    end
    for _, host in ipairs(API_HOSTS) do
        local r = http_get(host .. path .. query, {
            headers = { ["Accept"] = "application/json", ["Referer"] = baseUrl },
        })
        if r.success then
            local ok, resp = pcall(json_parse, r.body)
            if ok and resp and resp.data then
                return resp.data, resp.meta
            end
        end
    end
    return nil, nil
end

local function mangaIdFromUrl(bookUrl)
    return bookUrl:match("/series/([^/%?]+)")
end

local function coverOf(m)
    if m.cover_image_url and m.cover_image_url ~= "" then return m.cover_image_url end
    return m.cover_portrait_url or ""
end

local function listItems(params)
    local data, meta = apiGet("/v1/manga/list", params)
    if not data then return { items = {}, hasNext = false } end
    local items = {}
    for _, m in ipairs(data) do
        table.insert(items, {
            title = m.title or "Untitled",
            url   = baseUrl .. "series/" .. (m.manga_id or ""),
            cover = coverOf(m),
        })
    end
    local hasNext = meta and meta.has_next or false
    return { items = items, hasNext = hasNext }
end

-- ── Каталог ───────────────────────────────────────────────────────────────────

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    return listItems({ offset = (page - 1) * 30, limit = 30, sort = "latest" })
end

function getCatalogSearch(index, query)
    local page = CATLIB.nextIndex(index)
    return listItems({ offset = (page - 1) * 30, limit = 30, q = query })
end

-- ── Фильтры ───────────────────────────────────────────────────────────────────

function getFilterList()
    return {
        { key = "sort", label = "Sort", type = "select", defaultValue = "latest", options = {
            { value = "latest", label = "Latest Update" },
            { value = "new_manga", label = "New Series" },
            { value = "popularity", label = "Popular" },
            { value = "rating", label = "Rating" },
            { value = "title", label = "A-Z" },
        }},
        { key = "status", label = "Status", type = "select", defaultValue = "", options = {
            { value = "", label = "Any" },
            { value = "ongoing", label = "Ongoing" },
            { value = "completed", label = "Completed" },
            { value = "hiatus", label = "Hiatus" },
        }},
        { key = "format", label = "Format", type = "checkbox", multiselect = true, options = {
            { value = "manga", label = "Manga" },
            { value = "manhwa", label = "Manhwa" },
            { value = "manhua", label = "Manhua" },
        }},
        { key = "type", label = "Type", type = "checkbox", multiselect = true, options = {
            { value = "project", label = "Project" },
            { value = "mirror", label = "Mirror" },
        }},
        { key = "genre", label = "Genre", type = "checkbox", multiselect = true, options = {
            { value = "action", label = "Action" },
            { value = "adventure", label = "Adventure" },
            { value = "boys-love", label = "Boys' Love" },
            { value = "comedy", label = "Comedy" },
            { value = "crime", label = "Crime" },
            { value = "demon", label = "Demon" },
            { value = "drama", label = "Drama" },
            { value = "ecchi", label = "Ecchi" },
            { value = "fantasy", label = "Fantasy" },
            { value = "game", label = "Game" },
            { value = "girls-love", label = "Girls' Love" },
            { value = "harem", label = "Harem" },
            { value = "historical", label = "Historical" },
            { value = "horror", label = "Horror" },
            { value = "isekai", label = "Isekai" },
            { value = "josei-genre", label = "Josei" },
            { value = "magic", label = "Magic" },
            { value = "martial-arts", label = "Martial Arts" },
            { value = "mature", label = "Mature" },
            { value = "medical", label = "Medical" },
            { value = "murim", label = "Murim" },
            { value = "mystery", label = "Mystery" },
            { value = "philosophical", label = "Philosophical" },
            { value = "psychological", label = "Psychological" },
            { value = "revenge-genre", label = "Revenge" },
            { value = "romance", label = "Romance" },
            { value = "school-life", label = "School Life" },
            { value = "sci-fi", label = "Sci-fi" },
            { value = "seinen", label = "Seinen" },
            { value = "shoujo", label = "Shoujo" },
            { value = "shounen", label = "Shounen" },
            { value = "slice-of-life", label = "Slice of Life" },
            { value = "smut", label = "Smut" },
            { value = "sports", label = "Sports" },
            { value = "supernatural", label = "Supernatural" },
            { value = "thriller", label = "Thriller" },
            { value = "tragedy", label = "Tragedy" },
            { value = "wuxia", label = "Wuxia" },
        }},
    }
end

function getCatalogFiltered(index, filters)
    local page = CATLIB.nextIndex(index)
    local params = { offset = (page - 1) * 30, limit = 30 }

    local sort = filters["sort"]
    if sort and sort ~= "" then
        params.sort = sort
        params.sort_order = (sort == "title") and "asc" or "desc"
    end

    local status = filters["status"]
    if status and status ~= "" then params.status = status end

    for _, key in ipairs({ "format", "type", "genre" }) do
        local values = filters[key .. "_included"]
        if values and #values > 0 then
            params[key] = table.concat(values, ",")
        end
    end

    return listItems(params)
end

-- ── Детали книги ──────────────────────────────────────────────────────────────

local _detailCache = {}

local function fetchDetail(bookUrl)
    local id = mangaIdFromUrl(bookUrl)
    if not id then return nil end
    if _detailCache[id] then return _detailCache[id] end
    local data = apiGet("/v1/manga/detail/" .. id)
    if data then _detailCache[id] = data end
    return data
end

function getBookTitle(bookUrl)
    local d = fetchDetail(bookUrl)
    return d and d.title or nil
end

function getBookAuthor(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.taxonomy then return nil end
    -- Verified live 2026-12-26: detail taxonomy.Author = [{name, slug}, ...]
    -- (taxonomy.Artist is separate and deliberately not used as author).
    local names = {}
    for _, item in ipairs(d.taxonomy.Author or {}) do
        if item.name and string_trim(item.name) ~= "" then
            table.insert(names, string_trim(item.name))
        end
    end
    if #names == 0 then return nil end
    return table.concat(names, ", ")
end

function getBookCoverImageUrl(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local cover = coverOf(d)
    return cover ~= "" and cover or nil
end

function getBookDescription(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.description or d.description == "" then return nil end
    return string_trim(d.description)
end

function getBookGenres(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.taxonomy then return {} end
    local genres = {}
    for _, group in ipairs({ "Genre", "Format" }) do
        local list = d.taxonomy[group]
        if list then
            for _, item in ipairs(list) do
                if item.name and item.name ~= "" then
                    table.insert(genres, item.name)
                end
            end
        end
    end
    return genres
end

function getBookRating(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local score = d.weighted_score or d.user_rate
    if score and score > 0 then return string.format("%.1f/10", score) end
    return nil
end

function getBookStatus(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    if d.status == 1 then return "Ongoing" end
    if d.status == 2 then return "Completed" end
    if d.status == 3 then return "Hiatus" end
    return nil
end

-- ── Список глав ───────────────────────────────────────────────────────────────

local function fetchChapters(bookUrl)
    local id = mangaIdFromUrl(bookUrl)
    if not id then return {} end
    local chapters = {}
    local cursor = nil
    while true do
        local data, meta = apiGet("/v1/chapter/" .. id .. "/list",
            { limit = 100, cursor = cursor })
        if not data then break end
        for _, ch in ipairs(data) do
            table.insert(chapters, ch)
        end
        cursor = meta and meta.next_cursor or nil
        if not (meta and meta.has_next) or not cursor or cursor == "" then break end
    end
    return chapters
end

local function chapterTitle(ch)
    local num = ch.chapter_number
    local numStr = tostring(num or "")
    numStr = numStr:gsub("%.0$", "")
    local title = "Chapter " .. numStr
    if ch.chapter_title and ch.chapter_title ~= "" then
        title = title .. " " .. ch.chapter_title
    end
    return title
end

function getChapterList(bookUrl)
    local chapters = fetchChapters(bookUrl)
    -- API отдаёт новые сверху — разворачиваем в хронологический порядок
    local result = {}
    for i = #chapters, 1, -1 do
        local ch = chapters[i]
        table.insert(result, {
            title = chapterTitle(ch),
            url   = baseUrl .. "chapter/" .. (ch.chapter_id or ""),
        })
    end
    return result
end

function getChapterListHash(bookUrl)
    local chapters = fetchChapters(bookUrl)
    if #chapters == 0 then return "" end
    return baseUrl .. "chapter/" .. (chapters[1].chapter_id or "")
end

function getBookChaptersCount(bookUrl)
    local chapters = fetchChapters(bookUrl)
    if #chapters == 0 then return nil end
    return #chapters
end

-- ── Текст главы (картинки) ────────────────────────────────────────────────────

function getPageList(html, url)
    local chapterId = url:match("/chapter/([^/%?]+)")
    if not chapterId then return {} end
    local data = apiGet("/v1/chapter/detail/" .. chapterId)
    if not data or not data.chapter then return {} end
    local pages = {}
    local prefix = (data.base_url or "") .. (data.chapter.path or "")
    for _, fileName in ipairs(data.chapter.data or {}) do
        if fileName and fileName ~= "" then
            table.insert(pages, prefix .. fileName)
        end
    end
    return pages
end

function getChapterText(html, url)
    local pages = getPageList(html, url)
    local imgs = {}
    for _, p in ipairs(pages) do
        table.insert(imgs, '<img src="' .. p:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
