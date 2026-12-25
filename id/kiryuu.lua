-- ── Metadata ──

id       = "kiryuu"
name     = "Kiryuu"
version  = "1.0.1"
baseUrl  = "https://kiryuu.net/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/kiryuu.png"
content_type = "manga"

-- Kiryuu is a Laravel + Inertia site: every page embeds its data as JSON
-- in the data-page attribute (HTML-escaped), so no separate API is needed.
--   Catalog/search/filters: GET /manga?page=&search=&sort=&type=&status=&genre[]=
--   Detail:                 GET /manga/{slug}            (props.manga, incl. chapters)
--   Reader:                 GET /manga/{slug}/chapter/{number} (props.chapter.images)
-- The Inertia JSON endpoint (X-Inertia header) needs the rotating
-- X-Inertia-Version hash, so the plugin parses data-page from HTML instead.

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

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function parseProps(body)
    if not body or body == "" then return nil end
    local raw = body:match('data%-page="([^"]+)"')
    if not raw then return nil end
    -- Attribute is HTML-escaped JSON; unescape &amp; last to avoid
    -- double-unescaping sequences that were literal in the JSON.
    raw = raw:gsub("&quot;", '"')
             :gsub("&#x27;", "'")
             :gsub("&#039;", "'")
             :gsub("&lt;", "<")
             :gsub("&gt;", ">")
             :gsub("&amp;", "&")
    local ok, data = pcall(json_parse, raw)
    if not ok or not data then return nil end
    return data.props
end

local _propsCache = {}

local function fetchProps(url)
    if _propsCache[url] then return _propsCache[url] end
    local r = http_get(url, {
        headers = { ["Accept"] = "text/html", ["Referer"] = baseUrl },
    })
    if not r.success then return nil end
    local props = parseProps(r.body)
    if props then _propsCache[url] = props end
    return props
end

local function slugFromUrl(bookUrl)
    if not bookUrl then return nil end
    return bookUrl:match("/manga/([^/%?]+)")
end

local function formatNumber(n)
    local num = tonumber(n)
    if not num then return tostring(n or "") end
    if num == math.floor(num) then
        return string.format("%d", num)
    end
    local s = string.format("%.4f", num)
    s = s:gsub("0+$", ""):gsub("%.$", "")
    return s
end

local function listFromProps(props)
    local mangas = props and props.mangas
    if not mangas or not mangas.data then
        return { items = {}, hasNext = false }
    end
    local items = {}
    for _, m in ipairs(mangas.data) do
        if m.slug and m.slug ~= "" then
            table.insert(items, {
                title = m.title or "Untitled",
                url   = baseUrl .. "manga/" .. m.slug,
                cover = (type(m.poster) == "string") and m.poster or "",
            })
        end
    end
    local hasNext = type(mangas.next_page_url) == "string"
        and mangas.next_page_url ~= ""
    return { items = items, hasNext = hasNext }
end

local function catalogPage(page, params)
    local query = { "page=" .. page }
    for _, p in ipairs(params or {}) do
        table.insert(query, p)
    end
    local props = fetchProps(baseUrl .. "manga?" .. table.concat(query, "&"))
    return listFromProps(props)
end

-- ── Catalog ───────────────────────────────────────────────────────────────────

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    return catalogPage(page)
end

function getCatalogSearch(index, query)
    local page = CATLIB.nextIndex(index)
    return catalogPage(page, { "search=" .. url_encode(query) })
end

-- ── Filters ───────────────────────────────────────────────────────────────────

function getFilterList()
    return {
        { key = "sort", label = "Urutkan", type = "select", defaultValue = "latest_update", options = {
            { value = "latest_update", label = "Update Terbaru" },
            { value = "new_manga", label = "Judul Baru" },
            { value = "popular", label = "Terpopuler" },
            { value = "rating", label = "Rating Tertinggi" },
            { value = "title", label = "Judul A-Z" },
        }},
        { key = "type", label = "Tipe", type = "select", defaultValue = "", options = {
            { value = "", label = "Semua" },
            { value = "Manga", label = "Manga" },
            { value = "Manhwa", label = "Manhwa" },
            { value = "Manhua", label = "Manhua" },
        }},
        { key = "status", label = "Status", type = "select", defaultValue = "", options = {
            { value = "", label = "Semua" },
            { value = "ongoing", label = "Berjalan (Ongoing)" },
            { value = "tamat", label = "Tamat (Completed)" },
            { value = "hiatus", label = "Hiatus" },
        }},
        { key = "genre", label = "Genre", type = "checkbox", multiselect = true, options = {
            { value = "4-koma", label = "4-Koma" },
            { value = "academy", label = "Academy" },
            { value = "action", label = "Action" },
            { value = "adaptation", label = "Adaptation" },
            { value = "adult-cast", label = "Adult Cast" },
            { value = "adventure", label = "Adventure" },
            { value = "age-gap", label = "Age Gap" },
            { value = "animals", label = "Animals" },
            { value = "apocalypse", label = "apocalypse" },
            { value = "beasts", label = "Beasts" },
            { value = "blacksmith", label = "Blacksmith" },
            { value = "bodyswap", label = "Bodyswap" },
            { value = "china", label = "China" },
            { value = "chinese", label = "Chinese" },
            { value = "college-life", label = "College life" },
            { value = "comedy", label = "Comedy" },
            { value = "comic", label = "Comic" },
            { value = "completed", label = "Completed" },
            { value = "cooking", label = "Cooking" },
            { value = "crime", label = "Crime" },
            { value = "crossdressing", label = "Crossdressing" },
            { value = "dark-fantasy", label = "Dark Fantasy" },
            { value = "demon", label = "Demon" },
            { value = "demons", label = "Demons" },
            { value = "detective", label = "Detective" },
            { value = "doujinshi", label = "Doujinshi" },
            { value = "drama", label = "Drama" },
            { value = "eastern", label = "Eastern" },
            { value = "ecchi", label = "Ecchi" },
            { value = "entertainment", label = "Entertainment" },
            { value = "fanfiction", label = "Fanfiction" },
            { value = "fantasy", label = "Fantasy" },
            { value = "fight", label = "Fight" },
            { value = "fighting", label = "Fighting" },
            { value = "full-color", label = "Full Color" },
            { value = "game", label = "Game" },
            { value = "gender-bender", label = "Gender Bender" },
            { value = "genderswap", label = "Genderswap" },
            { value = "genius", label = "Genius" },
            { value = "ghosts", label = "Ghosts" },
            { value = "girls", label = "Girls" },
            { value = "girls-love", label = "Girls' Love" },
            { value = "gore", label = "Gore" },
            { value = "gyaru", label = "Gyaru" },
            { value = "harem", label = "Harem" },
            { value = "high-stakes-game", label = "High Stakes Game" },
            { value = "historical", label = "Historical" },
            { value = "horror", label = "Horror" },
            { value = "htl", label = "HTL" },
            { value = "immortals", label = "Immortals" },
            { value = "isekai", label = "Isekai" },
            { value = "jepang", label = "Jepang" },
            { value = "josei", label = "Josei" },
            { value = "knight", label = "Knight" },
            { value = "korea", label = "Korea" },
            { value = "long-strip", label = "Long Strip" },
            { value = "love-polygon", label = "Love Polygon" },
            { value = "mafia", label = "Mafia" },
            { value = "magic", label = "Magic" },
            { value = "mahou-shoujo", label = "Mahou Shoujo" },
            { value = "manga", label = "Manga" },
            { value = "mangatoon", label = "Mangatoon" },
            { value = "manhwa", label = "Manhwa" },
            { value = "martial-art", label = "Martial Art" },
            { value = "martial-arts", label = "Martial Arts" },
            { value = "mature", label = "Mature" },
            { value = "mc-rebirth", label = "MC Rebirth" },
            { value = "mecha", label = "Mecha" },
            { value = "medical", label = "Medical" },
            { value = "military", label = "Military" },
            { value = "monster", label = "Monster" },
            { value = "monster-girls", label = "Monster girls" },
            { value = "monsters", label = "Monsters" },
            { value = "murim", label = "Murim" },
            { value = "music", label = "Music" },
            { value = "mystery", label = "Mystery" },
            { value = "mythology", label = "Mythology" },
            { value = "novel", label = "Novel" },
            { value = "office-workers", label = "Office Workers" },
            { value = "one-shot", label = "One Shot" },
            { value = "oneshot", label = "Oneshot" },
            { value = "otaku-culture", label = "Otaku Culture" },
            { value = "parody", label = "Parody" },
            { value = "performing-arts", label = "Performing Arts" },
            { value = "police", label = "Police" },
            { value = "psychological", label = "Psychological" },
            { value = "regression", label = "Regression" },
            { value = "reincarnation", label = "Reincarnation" },
            { value = "revenge", label = "Revenge" },
            { value = "reverse-harem", label = "Reverse Harem" },
            { value = "rofan", label = "Rofan" },
            { value = "romance", label = "Romance" },
            { value = "royal-family", label = "Royal Family" },
            { value = "royalty", label = "Royalty" },
            { value = "samurai", label = "Samurai" },
            { value = "school", label = "School" },
            { value = "school-life", label = "School life" },
            { value = "sci-fi", label = "Sci-Fi" },
            { value = "seinen", label = "Seinen" },
            { value = "shoujo", label = "Shoujo" },
            { value = "shoujo-ai", label = "Shoujo Ai" },
            { value = "shoujog", label = "Shoujo(G)" },
            { value = "shounen", label = "Shounen" },
            { value = "shounen-ai", label = "Shounen Ai" },
            { value = "shounenb", label = "Shounen(B)" },
            { value = "slice-of-life", label = "Slice of Life" },
            { value = "slow-life", label = "Slow Life" },
            { value = "smut", label = "Smut" },
            { value = "space", label = "Space" },
            { value = "sport", label = "Sport" },
            { value = "sports", label = "Sports" },
            { value = "strategy", label = "Strategy" },
            { value = "strategy-game", label = "Strategy Game" },
            { value = "super-power", label = "Super Power" },
            { value = "superhero", label = "Superhero" },
            { value = "supernatural", label = "Supernatural" },
            { value = "supranatural", label = "Supranatural" },
            { value = "survival", label = "Survival" },
            { value = "suspense", label = "Suspense" },
            { value = "sword-fight", label = "Sword Fight" },
            { value = "sword-master", label = "Sword Master" },
            { value = "swormanship", label = "Swormanship" },
            { value = "system", label = "System" },
            { value = "tamat", label = "Tamat" },
            { value = "team-sports", label = "Team Sports" },
            { value = "tess", label = "tess" },
            { value = "thriller", label = "Thriller" },
            { value = "time-travel", label = "Time Travel" },
            { value = "tragedy", label = "Tragedy" },
            { value = "transmigration", label = "Transmigration" },
            { value = "trauma", label = "Trauma" },
            { value = "urban-fantasy", label = "Urban Fantasy" },
            { value = "vampire", label = "Vampire" },
            { value = "video-game", label = "Video Game" },
            { value = "video-games", label = "Video Games" },
            { value = "villainess", label = "Villainess" },
            { value = "violence", label = "Violence" },
            { value = "web-comic", label = "Web Comic" },
            { value = "webtoon", label = "Webtoon" },
            { value = "webtoons", label = "Webtoons" },
            { value = "wuxia", label = "Wuxia" },
            { value = "xianxia", label = "Xianxia" },
            { value = "xuanhuan", label = "Xuanhuan" },
            { value = "yaoi", label = "Yaoi" },
            { value = "yuri", label = "Yuri" },
        }},
    }
end

function getCatalogFiltered(index, filters)
    local page = CATLIB.nextIndex(index)
    local params = {}

    local sort = filters["sort"]
    if sort and sort ~= "" then
        table.insert(params, "sort=" .. url_encode(sort))
    end

    local ftype = filters["type"]
    if ftype and ftype ~= "" then
        table.insert(params, "type=" .. url_encode(ftype))
    end

    local status = filters["status"]
    if status and status ~= "" then
        table.insert(params, "status=" .. url_encode(status))
    end

    -- Site genre filter is OR across genre[] values (single-select in its UI).
    local genres = filters["genre_included"]
    if genres then
        for _, g in ipairs(genres) do
            if g and g ~= "" then
                table.insert(params, "genre%5B%5D=" .. url_encode(g))
            end
        end
    end

    return catalogPage(page, params)
end

-- ── Book details ──────────────────────────────────────────────────────────────

local function fetchManga(bookUrl)
    local props = fetchProps(bookUrl)
    return props and props.manga or nil
end

function getBookTitle(bookUrl)
    local m = fetchManga(bookUrl)
    return m and m.title or nil
end

function getBookAuthor(bookUrl)
    local m = fetchManga(bookUrl)
    if not m or type(m.author) ~= "string" then return nil end
    local author = string_trim(m.author)
    if author == "" or author == "-"
        or author:lower() == "tidak diketahui" then
        return nil
    end
    return author
end

function getBookCoverImageUrl(bookUrl)
    local m = fetchManga(bookUrl)
    if m and type(m.poster) == "string" and m.poster ~= "" then
        return m.poster
    end
    return nil
end

function getBookDescription(bookUrl)
    local m = fetchManga(bookUrl)
    if not m or type(m.synopsis) ~= "string" or m.synopsis == "" then
        return nil
    end
    return string_trim(m.synopsis)
end

function getBookGenres(bookUrl)
    local m = fetchManga(bookUrl)
    local genres = {}
    if m and m.genres then
        for _, g in ipairs(m.genres) do
            if g.name and g.name ~= "" then
                table.insert(genres, g.name)
            end
        end
    end
    return genres
end

function getBookRating(bookUrl)
    local m = fetchManga(bookUrl)
    if not m then return nil end
    local r = tonumber(m.rating)
    if r and r > 0 then
        return string.format("%.1f/10", r)
    end
    return nil
end

function getBookStatus(bookUrl)
    local m = fetchManga(bookUrl)
    if not m or type(m.status) ~= "string" or m.status == "" then
        return nil
    end
    if m.status == "End" then return "Completed" end
    return m.status
end

-- ── Chapter list ──────────────────────────────────────────────────────────────

local function chapterUrl(slug, ch)
    return baseUrl .. "manga/" .. slug .. "/chapter/"
        .. formatNumber(ch.chapter_number)
end

local function chapterTitle(ch)
    local title = ch.title
    if type(title) == "string" and title:match("^Chapter%s+%d") then
        return title
    end
    return "Chapter " .. formatNumber(ch.chapter_number)
end

function getChapterList(bookUrl)
    local slug = slugFromUrl(bookUrl)
    local m = fetchManga(bookUrl)
    if not slug or not m or not m.chapters then return {} end
    -- Site lists newest first; reverse into chronological order.
    local result = {}
    for i = #m.chapters, 1, -1 do
        local ch = m.chapters[i]
        table.insert(result, {
            title = chapterTitle(ch),
            url   = chapterUrl(slug, ch),
        })
    end
    return result
end

function getChapterListHash(bookUrl)
    local slug = slugFromUrl(bookUrl)
    local m = fetchManga(bookUrl)
    if not slug or not m or not m.chapters or #m.chapters == 0 then
        return ""
    end
    return chapterUrl(slug, m.chapters[1])
end

function getBookChaptersCount(bookUrl)
    local m = fetchManga(bookUrl)
    if not m or not m.chapters or #m.chapters == 0 then return nil end
    return #m.chapters
end

-- ── Chapter pages ─────────────────────────────────────────────────────────────

function getPageList(html, url)
    local props = parseProps(html)
    if not (props and props.chapter and props.chapter.images) then
        props = fetchProps(url)
    end
    local chapter = props and props.chapter
    if not chapter then return {} end

    local images = {}
    for _, img in ipairs(chapter.images or {}) do
        -- Mirror the site reader: drop junk entries by source path.
        local path = (type(img.image_path) == "string")
            and img.image_path:lower() or ""
        local junk = path:find("thumb", 1, true)
            or path:find("emoji", 1, true)
            or path:find("icon", 1, true)
            or path:find("avatar", 1, true)
            or path:find("logo", 1, true)
            or path:find("banner", 1, true)
            or path:find("-0x0", 1, true)
            or path:find("-45x45", 1, true)
        if not junk then
            table.insert(images, img)
        end
    end
    table.sort(images, function(a, b)
        return (tonumber(a.order) or 0) < (tonumber(b.order) or 0)
    end)

    local pages = {}
    for _, img in ipairs(images) do
        -- r2_url is what the reader uses and loads without a referer;
        -- image_path (source CDN) is the fallback.
        local src = nil
        if type(img.r2_url) == "string" and img.r2_url ~= "" then
            src = img.r2_url
        elseif type(img.image_path) == "string" and img.image_path ~= "" then
            src = img.image_path
        end
        if src then table.insert(pages, src) end
    end

    -- Fallback: some chapters may carry raw HTML content instead.
    if #pages == 0 and type(chapter.content) == "string"
        and chapter.content ~= "" then
        for _, img in ipairs(html_select(chapter.content, "img")) do
            if img.src and img.src ~= "" then
                table.insert(pages, img.src)
            end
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
