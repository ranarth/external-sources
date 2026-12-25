id       = "kiryuuid"
name     = "Kiryuu ID"
version  = "1.0.1"
-- kiryuu.io adalah portal resmi (link/domain terbaru + aplikasi);
-- situs baca aktif saat ini v8.kiryuu.to (WordPress, tema "kiryuu").
-- Katalog/detail memakai WP REST API, halaman chapter memakai API
-- kiru/v2, jadi rotasi subdomain baca adalah satu-satunya titik rapuh.
baseUrl  = "https://v8.kiryuu.to/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/kiryuuid.png"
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

local function pageOf(index)
    if CATLIB then return CATLIB.nextIndex(index) end
    return (index or 0) + 1
end

-- ── Хелперы ───────────────────────────────────────────────────────────────────

local API = baseUrl .. "wp-json/"

local function apiGet(path)
    local r = http_get(API .. path, {
        headers = { ["Accept"] = "application/json", ["Referer"] = baseUrl },
    })
    if not r.success then return nil end
    local ok, data = pcall(json_parse, r.body)
    if not ok then return nil end
    return data
end

local function cleanText(s)
    if not s or s == "" then return "" end
    -- title.rendered / content.rendered masih mengandung HTML entity
    return string_trim(html_text(s))
end

local function slugFromUrl(bookUrl)
    if not bookUrl then return nil end
    return bookUrl:match("/manga/([^/%?]+)")
end

-- ── Каталог ───────────────────────────────────────────────────────────────────
-- GET wp/v2/manga?per_page=30&page=N&orderby=modified
--   &_fields=id,slug,title,link,metadata
-- metadata.meta.thumbnail = cover, metadata.meta.score = rating,
-- metadata.tax[] = semua term (genre/status/type/author/artist).
-- Filter taksonomi memakai term_id: genre=2,14 (OR di dalam satu
-- taksonomi, AND antar-taksonomi), manga-type=8679, manga-status=8684.

local function listItems(params)
    local query = "per_page=30&_fields=id,slug,title,link,metadata"
    for k, v in pairs(params) do
        if v ~= nil and v ~= "" then
            query = query .. "&" .. k .. "=" .. url_encode(tostring(v))
        end
    end
    local data = apiGet("wp/v2/manga?" .. query)
    if not data or type(data) ~= "table" then
        return { items = {}, hasNext = false }
    end
    local items = {}
    for _, m in ipairs(data) do
        local meta = m.metadata and m.metadata.meta or {}
        table.insert(items, {
            title = cleanText(m.title and m.title.rendered) ~= ""
                and cleanText(m.title.rendered) or "Untitled",
            url   = baseUrl .. "manga/" .. (m.slug or "") .. "/",
            cover = meta.thumbnail or "",
        })
    end
    return { items = items, hasNext = #items >= 30 }
end

function getCatalogList(index)
    return listItems({
        page = pageOf(index), orderby = "modified", order = "desc",
    })
end

function getCatalogSearch(index, query)
    return listItems({
        page = pageOf(index), search = query, orderby = "relevance",
    })
end

-- ── Фильтры ───────────────────────────────────────────────────────────────────
-- Nilai genre/type/status adalah term_id WordPress (stabil, dari
-- wp/v2/genre, wp/v2/manga-type, wp/v2/manga-status). Genre Adult /
-- Hentai / Dewasa (dan sejenisnya) sengaja tidak ditawarkan.

function getFilterList()
    return {
        { key = "sort", label = "Sort", type = "select", defaultValue = "modified", options = {
            { value = "modified", label = "Latest Update" },
            { value = "date", label = "New Series" },
            { value = "title", label = "A-Z" },
        }},
        { key = "status", label = "Status", type = "select", defaultValue = "", options = {
            { value = "", label = "Any" },
            { value = "8684", label = "Ongoing" },
            { value = "8680", label = "Completed" },
            { value = "9341", label = "On Hiatus" },
            { value = "21095", label = "Cancelled" },
        }},
        { key = "type", label = "Type", type = "checkbox", multiselect = true, options = {
            { value = "8683", label = "Manga" },
            { value = "8679", label = "Manhwa" },
            { value = "8687", label = "Manhua" },
            { value = "21390", label = "Mangatoon" },
            { value = "11540", label = "Comic" },
        }},
        { key = "genre", label = "Genre", type = "checkbox", multiselect = true, options = {
            { value = "2400", label = "4-Koma" },
            { value = "2", label = "Action" },
            { value = "3475", label = "Adaptation" },
            { value = "3", label = "Adventure" },
            { value = "14", label = "Comedy" },
            { value = "1372", label = "Cooking" },
            { value = "5175", label = "Crime" },
            { value = "37", label = "Demons" },
            { value = "11", label = "Drama" },
            { value = "66", label = "Ecchi" },
            { value = "4", label = "Fantasy" },
            { value = "4460", label = "Full Color" },
            { value = "1494", label = "Game" },
            { value = "84", label = "Gender Bender" },
            { value = "2167", label = "Gore" },
            { value = "23", label = "Harem" },
            { value = "24", label = "Historical" },
            { value = "67", label = "Horror" },
            { value = "15", label = "Isekai" },
            { value = "78", label = "Josei" },
            { value = "38", label = "Magic" },
            { value = "18", label = "Martial Arts" },
            { value = "30", label = "Mature" },
            { value = "329", label = "Mecha" },
            { value = "1709", label = "Medical" },
            { value = "3510", label = "Military" },
            { value = "5656", label = "Monsters" },
            { value = "5587", label = "Murim" },
            { value = "2024", label = "Music" },
            { value = "7", label = "Mystery" },
            { value = "3956", label = "One-Shot" },
            { value = "92", label = "Psychological" },
            { value = "5862", label = "Regression" },
            { value = "40", label = "Reincarnation" },
            { value = "7676", label = "Revenge" },
            { value = "8", label = "Romance" },
            { value = "1194", label = "School" },
            { value = "12", label = "School Life" },
            { value = "49", label = "Sci-fi" },
            { value = "19", label = "Seinen" },
            { value = "9", label = "Shoujo" },
            { value = "240", label = "Shoujo Ai" },
            { value = "5", label = "Shounen" },
            { value = "97", label = "Shounen Ai" },
            { value = "20", label = "Slice of Life" },
            { value = "1070", label = "Smut" },
            { value = "166", label = "Sports" },
            { value = "3613", label = "Super Power" },
            { value = "21", label = "Supernatural" },
            { value = "1124", label = "Thriller" },
            { value = "6056", label = "Time Travel" },
            { value = "36", label = "Tragedy" },
            { value = "4024", label = "Vampire" },
            { value = "7150", label = "Villainess" },
            { value = "5626", label = "Web Comic" },
            { value = "7674", label = "Webtoon" },
            { value = "378", label = "Wuxia" },
            { value = "224", label = "Yuri" },
        }},
    }
end

function getCatalogFiltered(index, filters)
    local params = { page = pageOf(index) }

    local sort = filters["sort"]
    if sort and sort ~= "" then
        params.orderby = sort
        params.order = (sort == "title") and "asc" or "desc"
    else
        params.orderby = "modified"
        params.order = "desc"
    end

    local status = filters["status"]
    if status and status ~= "" then params["manga-status"] = status end

    local types = filters["type_included"]
    if types and #types > 0 then
        params["manga-type"] = table.concat(types, ",")
    end

    local genres = filters["genre_included"]
    if genres and #genres > 0 then
        params["genre"] = table.concat(genres, ",")
    end

    return listItems(params)
end

-- ── Детали книги ──────────────────────────────────────────────────────────────
-- GET wp/v2/manga?slug={slug}&_fields=id,slug,title,content,modified,metadata

local _detailCache = {}

local function fetchDetail(bookUrl)
    local slug = slugFromUrl(bookUrl)
    if not slug then return nil end
    if _detailCache[slug] then return _detailCache[slug] end
    local data = apiGet("wp/v2/manga?slug=" .. url_encode(slug)
        .. "&_fields=id,slug,title,content,modified,metadata")
    if data and type(data) == "table" and data[1] then
        _detailCache[slug] = data[1]
        return data[1]
    end
    return nil
end

local function detailMeta(d)
    return d and d.metadata and d.metadata.meta or {}
end

local function detailTax(d, taxonomy)
    local out = {}
    local tax = d and d.metadata and d.metadata.tax or {}
    for _, t in ipairs(tax) do
        if t.taxonomy == taxonomy and t.name and t.name ~= "" then
            table.insert(out, t)
        end
    end
    return out
end

function getBookTitle(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local title = cleanText(d.title and d.title.rendered)
    return title ~= "" and title or nil
end

function getBookAuthor(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return nil end
    local names = {}
    for _, t in ipairs(detailTax(d, "series-author")) do
        local name = cleanText(t.name)
        if name ~= "" then table.insert(names, name) end
    end
    if #names == 0 then return nil end
    return table.concat(names, ", ")
end

function getBookCoverImageUrl(bookUrl)
    local d = fetchDetail(bookUrl)
    local cover = detailMeta(d).thumbnail
    return cover and cover ~= "" and cover or nil
end

function getBookDescription(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d or not d.content then return nil end
    local desc = cleanText(d.content.rendered)
    return desc ~= "" and desc or nil
end

function getBookGenres(bookUrl)
    local d = fetchDetail(bookUrl)
    if not d then return {} end
    local genres = {}
    for _, t in ipairs(detailTax(d, "genre")) do
        if t.slug ~= "adult" and t.slug ~= "hentai" and t.slug ~= "dewasa" then
            table.insert(genres, t.name)
        end
    end
    for _, t in ipairs(detailTax(d, "type")) do
        table.insert(genres, t.name)
    end
    return genres
end

function getBookRating(bookUrl)
    local d = fetchDetail(bookUrl)
    local score = tonumber(detailMeta(d).score)
    if score and score > 0 then
        return string.format("%.1f/10", score)
    end
    return nil
end

function getBookStatus(bookUrl)
    local d = fetchDetail(bookUrl)
    local statuses = detailTax(d, "status")
    if #statuses == 0 then return nil end
    local slug = statuses[1].slug
    if slug == "ongoing" then return "Ongoing" end
    if slug == "completed" then return "Completed" end
    if slug == "on-hiatus" then return "Hiatus" end
    if slug == "cancelled" then return "Cancelled" end
    return statuses[1].name
end

-- ── Список глав ───────────────────────────────────────────────────────────────
-- Daftar chapter lengkap hanya ada inline di halaman detail:
--   #chapter-list div[data-chapter-number] > a[href=/manga/{slug}/chapter-{n}.{id}/]
-- (API kiru/v2/chapter?parent_id= hanya mengembalikan 100 chapter terbaru
-- dan parameter halamannya tidak berpengaruh.) Situs mengurutkan terbaru
-- di atas — dibalik jadi kronologis. Fetch langsung, tanpa cache, supaya
-- chapter baru langsung terlihat.

local function fetchChapterRows(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return {} end
    local rows = {}
    local seen = {}
    for _, row in ipairs(html_select(r.body, "#chapter-list div[data-chapter-number]")) do
        local a = html_select_first(row.html, "a")
        local href = a and a.href or ""
        if href ~= "" and not seen[href] then
            seen[href] = true
            local num = row:attr("data-chapter-number") or ""
            table.insert(rows, {
                title = num ~= "" and ("Chapter " .. num) or cleanText(a.text),
                url = href,
            })
        end
    end
    return rows
end

function getChapterList(bookUrl)
    local rows = fetchChapterRows(bookUrl)
    local result = {}
    for i = #rows, 1, -1 do
        table.insert(result, rows[i])
    end
    return result
end

function getChapterListHash(bookUrl)
    -- `modified` post manga ikut ter-update saat chapter baru terbit
    -- (terverifikasi: sama persis dengan tanggal chapter terbaru),
    -- jadi hash cukup dari API ringan — tanpa mengunduh halaman detail
    -- yang bisa beberapa MB untuk seri panjang. Tanpa cache.
    local slug = slugFromUrl(bookUrl)
    if not slug then return "" end
    local data = apiGet("wp/v2/manga?slug=" .. url_encode(slug)
        .. "&_fields=id,slug,modified")
    if data and type(data) == "table" and data[1] then
        return slug .. ":" .. tostring(data[1].modified or "")
    end
    return ""
end

-- ── Текст главы (картинки) ────────────────────────────────────────────────────
-- URL chapter mengandung id numerik: /manga/{slug}/chapter-{n}.{id}/
-- GET kiru/v2/chapter?id={id} → { slug, title, number, content: "<img …>" }
-- Gambar di cdn.kiryuu.io, bisa diakses langsung.

function getPageList(html, url)
    local chapterId = url and url:match("/chapter%-[^/]*%.(%d+)")
    local data = nil
    if chapterId then
        data = apiGet("kiru/v2/chapter?id=" .. chapterId)
    else
        local slug = url and url:match("[?&]chapter=([^&]+)")
        if slug then
            data = apiGet("kiru/v2/chapter?slug=" .. url_encode(slug))
        end
    end

    local pages = {}
    if data and data.content then
        for _, img in ipairs(html_select(data.content, "img")) do
            if img.src and img.src ~= "" then
                table.insert(pages, img.src)
            end
        end
    end

    -- Fallback: parse halaman chapter yang diberikan engine
    if #pages == 0 and html and html ~= "" then
        for _, img in ipairs(html_select(html, "img")) do
            local src = img.src or ""
            local alt = img:attr("alt") or ""
            if src ~= "" and alt:find("%- Page %d+") then
                table.insert(pages, src)
            end
        end
    end
    return pages
end

function getChapterText(html, url)
    local pages = getPageList(html, url)
    local imgs = {}
    for _, src in ipairs(pages) do
        table.insert(imgs, '<img src="' .. src:gsub("&", "&amp;") .. '">')
    end
    return table.concat(imgs, "\n")
end
