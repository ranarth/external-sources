-- ── Метаданные ──

id       = "softkomik"
name     = "Softkomik"
version  = "1.0.1"
baseUrl  = "https://softkomik.app/"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/softkomik.png"
content_type = "manga"

-- Situs Next.js (SSR). Katalog (/komik/list, /komik/library) dan pencarian
-- (/api/content/search) bisa diparse langsung, tapi detail buku dan daftar
-- gambar chapter hanya ada di payload terenkripsi __NEXT_DATA__ ("_stk"):
-- CryptoJS AES-256-CBC, passphrase EVP_BytesToKey (MD5), format Salted__.
-- Passphrase di bawah adalah fallback publik dari bundle JS situs
-- (NEXT_PUBLIC_*_KEY || "..."); kalau situs merotasinya, dekripsi gagal
-- dan plugin jatuh ke parsing HTML (gambar chapter hanya 3 preload pertama).
-- Kategori SENSITIVE/NSFW (/komik/list?category=...) sengaja tidak diekspos;
-- katalog default situs adalah NORMAL dan hasil search non-normal disaring.

-- ── Guard: old app builds without require_lib ────────────────────────────────
local libErr = nil
local HAS_LIBS = type(require_lib) == "function"

local function tryLib(name)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, name)
    if not ok then libErr = tostring(res) return nil end
    return res
end

local CATLIB = tryLib("catalog") or {
    nextIndex = function(index) return (index or 0) + 1 end,
}

-- ── Хелперы ──

local STK_PASSPHRASE = "nYTInq9MwR4pWa8yeXtu/2iO3t9nGP65WHpWEvqpEdU="
local IMG_TOKEN = "T4Kmwztku" -- ?id= yang ditempel komponen gambar situs
local COVER_BASE = "https://cover.softdevices.my.id/softkomik-cover/"
local PAGE_SIZE = 24

local _detailCache = {}

local function absUrl(href)
    if not href or href == "" then return "" end
    if href:find("^http") then return href end
    if href:find("^//") then return "https:" .. href end
    return url_resolve(baseUrl, href)
end

local function clean(text)
    if not text then return "" end
    if rawget(_G, "string_clean") ~= nil then return string_clean(text) end
    return (text:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "))
end

local function percentDecode(s)
    return (s:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

-- Cover di HTML lewat /_next/image?url=<encoded cover CDN>&w=384&q=75 —
-- bongkar ke URL CDN aslinya.
local function unwrapCover(src)
    if not src or src == "" then return "" end
    local encoded = src:match("/_next/image%?url=([^&]+)")
    if encoded then return percentDecode(encoded) end
    return absUrl(src)
end

local function slugFromUrl(bookUrl)
    if not bookUrl then return "" end
    local slug = bookUrl:match("softkomik%.app/([^/%?#]+)")
        or bookUrl:match("/([^/%?#]+)/?$")
    return slug or ""
end

-- ── Dekripsi _stk (CryptoJS passphrase) ──
-- Pola yang sama dengan es/m440in.lua: md5 untuk EVP_BytesToKey dan
-- aes_decrypt(b64, key, iv) — ciphertext diberikan sebagai base64 (engine
-- yang men-decode), key/iv byte mentah. Karena _stk = Salted__+salt+ct,
-- ct-nya dipisah lalu di-encode ulang ke base64 di sini (base64_encode
-- engine tidak aman untuk data biner).

local B64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function bytesToBase64(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = string.byte(s, i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        out[#out + 1] = B64_ALPHABET:sub(math.floor(n / 262144) % 64 + 1,
                                         math.floor(n / 262144) % 64 + 1)
        out[#out + 1] = B64_ALPHABET:sub(math.floor(n / 4096) % 64 + 1,
                                         math.floor(n / 4096) % 64 + 1)
        out[#out + 1] = b and B64_ALPHABET:sub(math.floor(n / 64) % 64 + 1,
                                               math.floor(n / 64) % 64 + 1) or "="
        out[#out + 1] = c and B64_ALPHABET:sub(n % 64 + 1, n % 64 + 1) or "="
    end
    return table.concat(out)
end

local function decryptStk(html)
    if not html or html == "" then return nil end
    if rawget(_G, "md5") == nil or rawget(_G, "aes_decrypt") == nil
        or rawget(_G, "base64_decode_bytes") == nil then
        return nil
    end
    local encoded = html:match('"_stk"%s*:%s*"([^"]+)"')
    if not encoded then return nil end
    local raw = base64_decode_bytes(encoded)
    if not raw or raw:sub(1, 8) ~= "Salted__" then return nil end
    local salt = raw:sub(9, 16)
    local cipherText = raw:sub(17)
    -- EVP_BytesToKey: D_i = MD5(D_{i-1} .. passphrase .. salt)
    local derived, prev = "", ""
    while #derived < 48 do
        prev = md5(prev .. STK_PASSPHRASE .. salt)
        derived = derived .. prev
    end
    local plain = aes_decrypt(bytesToBase64(cipherText),
        derived:sub(1, 32), derived:sub(33, 48))
    if not plain or plain == "" then return nil end
    local ok, data = pcall(json_parse, plain)
    if ok and type(data) == "table" then return data end
    return nil
end

-- Halaman detail di-cache: engine memanggil fungsi detail secara paralel.
local function fetchDetail(bookUrl)
    if _detailCache[bookUrl] then return _detailCache[bookUrl] end
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local detail = { html = r.body, stk = decryptStk(r.body) }
    _detailCache[bookUrl] = detail
    return detail
end

local function detailData(bookUrl)
    local detail = fetchDetail(bookUrl)
    if detail and detail.stk and type(detail.stk.data) == "table" then
        return detail.stk.data, detail
    end
    return nil, detail
end

-- ── Карточки каталога ──
-- /komik/list dan /komik/library sama-sama: div.item-komik >
-- a>img (cover) + div.item-title>a (judul), 24 per halaman.

local function parseCards(html)
    local items = {}
    local seen = {}
    for _, card in ipairs(html_select(html, ".item-komik")) do
        local titleEl = html_select_first(card, ".item-title a")
        local imgEl = html_select_first(card, "img")
        if titleEl and titleEl.href and titleEl.href ~= "" then
            local url = absUrl(titleEl.href)
            if not seen[url] then
                seen[url] = true
                table.insert(items, {
                    title = clean(titleEl.text),
                    url   = url,
                    cover = imgEl and unwrapCover(imgEl.src or "") or "",
                })
            end
        end
    end
    return items
end

-- ── Каталог ──

function getCatalogList(index)
    local page = CATLIB.nextIndex(index)
    local url = baseUrl .. "komik/list"
    if page > 1 then url = url .. "?page=" .. page end

    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end

    local items = parseCards(r.body)
    return { items = items, hasNext = #items >= PAGE_SIZE }
end

function getCatalogSearch(index, query)
    -- API pencarian situs: maks 30 hasil, tanpa cover, tanpa paginasi.
    if index and index >= 1 then return { items = {}, hasNext = false } end

    local url = baseUrl .. "api/content/search?name=" .. url_encode(query)
    local r = http_get(url, { headers = { ["Accept"] = "application/json" } })
    if not r.success then return { items = {}, hasNext = false } end

    local ok, data = pcall(json_parse, r.body)
    if not ok or not data or type(data.data) ~= "table" then
        return { items = {}, hasNext = false }
    end

    local items = {}
    for _, item in ipairs(data.data) do
        -- Hanya kategori normal; sensitive/nsfw tidak ditampilkan.
        if item.title_slug and item.title_slug ~= ""
            and (item.contentRating == nil or item.contentRating == "normal") then
            table.insert(items, {
                title = clean(item.title),
                url   = baseUrl .. item.title_slug,
                cover = "",
            })
        end
    end
    return { items = items, hasNext = false }
end

-- ── Фильтры ──
-- Nilai genre persis dari /komik/library (termasuk typo situs: Musyc,
-- Thriler, Oneshoot; huruf kecil: demon, magic, parody, zombies).
-- Tidak ada genre Adult/Hentai/Dewasa di situs.

local GENRES = {
    "Action", "Adventure", "Comedy", "Cooking", "Crime", "demon", "Drama",
    "Ecchi", "Fantasy", "Full Color", "Game", "Gender Bender", "Gore",
    "Harem", "Historical", "Horror", "Isekai", "Josei", "magic", "Mangatoon",
    "Martial Arts", "Mature", "Mecha", "Medical", "Military", "Musyc",
    "Mystery", "Oneshoot", "parody", "Police", "Psychological",
    "Reincarnation", "Reverse Harem", "Rofan", "Romance", "School",
    "School Life", "Sci-fi", "Seinen", "Shoujo", "Shoujo Ai", "Shounen",
    "Shounen Ai", "Slice of Life", "Smut", "Sports", "Super Power",
    "Supernatural", "Thriler", "Tragedy", "Webtoons", "Yaoi (BL)", "Yuri",
    "zombies",
}

function getFilterList()
    local genreOptions = {}
    for _, genre in ipairs(GENRES) do
        table.insert(genreOptions, { value = genre, label = genre })
    end
    return {
        { type = "select", key = "sort", label = "Urutkan", defaultValue = "", options = {
            { value = "", label = "Populer" },
            { value = "newKomik", label = "Baru Ditambahkan" },
        }},
        { type = "select", key = "type", label = "Tipe", defaultValue = "", options = {
            { value = "", label = "Semua" },
            { value = "manga", label = "Manga" },
            { value = "manhwa", label = "Manhwa" },
            { value = "manhua", label = "Manhua" },
        }},
        { type = "select", key = "status", label = "Status", defaultValue = "", options = {
            { value = "", label = "Semua status" },
            { value = "ongoing", label = "Ongoing" },
            { value = "tamat", label = "Tamat" },
            { value = "hiatus", label = "Hiatus" },
        }},
        { type = "tristate", key = "genre", label = "Genre", options = genreOptions },
    }
end

function getCatalogFiltered(index, filters)
    local page = CATLIB.nextIndex(index)
    filters = filters or {}

    -- /komik/library tanpa parameter tidak menampilkan item (SSR hanya
    -- jalan kalau ada query), jadi page selalu ikut dikirim.
    local params = { "page=" .. page }
    local sort = filters["sort"] or ""
    if sort ~= "" then table.insert(params, "sortBy=" .. url_encode(sort)) end
    local ftype = filters["type"] or ""
    if ftype ~= "" then table.insert(params, "type=" .. url_encode(ftype)) end
    local status = filters["status"] or ""
    if status ~= "" then table.insert(params, "status=" .. url_encode(status)) end
    for _, genre in ipairs(filters["genre_included"] or {}) do
        table.insert(params, "genreInclude=" .. url_encode(genre))
    end
    for _, genre in ipairs(filters["genre_excluded"] or {}) do
        table.insert(params, "genreExclude=" .. url_encode(genre))
    end

    local url = baseUrl .. "komik/library?" .. table.concat(params, "&")
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end

    local items = parseCards(r.body)
    return { items = items, hasNext = #items >= PAGE_SIZE }
end

-- ── Детали книги ──

function getBookTitle(bookUrl)
    local data, detail = detailData(bookUrl)
    if data and data.title and data.title ~= "" then return clean(data.title) end
    if not detail then return nil end
    local el = html_select_first(detail.html, "h1")
    return el and clean(el.text) or nil
end

function getBookAuthor(bookUrl)
    local data, detail = detailData(bookUrl)
    local author = data and type(data.author) == "string" and clean(data.author) or ""
    if author == "" and detail then
        -- Info table: <td ...>Author</td><td ...>Name</td>
        -- (meta name="author" is the site itself, "softkomik" -- not used)
        author = clean(detail.html:match(">Author</td>%s*<td[^>]*>([^<]+)</td>"))
    end
    return author ~= "" and author or nil
end

function getBookCoverImageUrl(bookUrl)
    local data, detail = detailData(bookUrl)
    if data and data.gambar and data.gambar ~= "" then
        if data.gambar:find("^http") then return data.gambar end
        return COVER_BASE .. data.gambar:gsub("^/", "")
    end
    if not detail then return nil end
    local cover = html_attr(detail.html, 'meta[property="og:image"]', "content")
    if cover and cover ~= "" then return absUrl(cover) end
    return nil
end

function getBookDescription(bookUrl)
    local data, detail = detailData(bookUrl)
    if data and data.sinopsis and data.sinopsis ~= "" then
        return string_trim(data.sinopsis)
    end
    if not detail then return nil end
    local el = html_select_first(detail.html, ".des-sinopsis p")
    return el and string_trim(el.text) or nil
end

function getBookGenres(bookUrl)
    local data, detail = detailData(bookUrl)
    local genres = {}
    local function add(genre)
        genre = clean(genre)
        local lower = genre:lower()
        if genre ~= "" and lower ~= "adult" and lower ~= "hentai"
            and lower ~= "dewasa" then
            table.insert(genres, genre)
        end
    end
    if data and type(data.Genre) == "table" then
        for _, genre in ipairs(data.Genre) do add(genre) end
        return genres
    end
    if not detail then return genres end
    for _, el in ipairs(html_select(detail.html, "a[href*='/komik/genre/']")) do
        add(el.text)
    end
    return genres
end

function getBookRating(bookUrl)
    local data, detail = detailData(bookUrl)
    if data and type(data.rating) == "table" then
        local value = tonumber(data.rating.value)
        if value and value > 0 then
            return string.format("%.1f/5", value)
        end
        return nil
    end
    if not detail then return nil end
    -- aria-label="5.0 dari 5 bintang"
    local label = html_attr(detail.html, ".rating-stars", "aria-label")
    local value = label and tonumber(label:match("([%d%.]+)"))
    if value and value > 0 then return string.format("%.1f/5", value) end
    return nil
end

function getBookStatus(bookUrl)
    local data, detail = detailData(bookUrl)
    local status = data and data.status or nil
    if (not status or status == "") and detail then
        -- Tabel info: <td class="... col-1">Status</td><td ...>ongoing</td>
        status = detail.html:match(">Status</td>%s*<td[^>]*>([^<]+)</td>")
    end
    if not status or status == "" then return nil end
    status = clean(status)
    return status:sub(1, 1):upper() .. status:sub(2)
end

function getBookLastUpdate(bookUrl)
    local data = detailData(bookUrl)
    if data and data.updated_at and #data.updated_at >= 10 then
        return data.updated_at:sub(1, 10)
    end
    return nil
end

-- ── Список глав ──

-- "079" -> "79", "0010" -> "10", "063.2" -> "63.2", "268.end" tetap.
local function chapterLabel(raw)
    local label = tostring(raw):gsub("^0+", "")
    if label == "" then label = "0" end
    if label:sub(1, 1) == "." then label = "0" .. label end
    return label
end

local function chaptersFromStk(stk, slug)
    if not stk or type(stk.chapterData) ~= "table"
        or type(stk.chapterData.chapter) ~= "table" then
        return nil
    end
    -- Situs memberi chapter terbaru di atas; balik ke kronologis.
    local chapters = {}
    local seen = {}
    local list = stk.chapterData.chapter
    for i = #list, 1, -1 do
        local raw = list[i] and list[i].chapter
        if raw ~= nil and tostring(raw) ~= "" and not seen[tostring(raw)] then
            seen[tostring(raw)] = true
            table.insert(chapters, {
                title = "Chapter " .. chapterLabel(raw),
                url   = baseUrl .. slug .. "/chapter/" .. tostring(raw),
            })
        end
    end
    return chapters
end

local function chaptersFromHtml(html)
    local chapters = {}
    local seen = {}
    for _, link in ipairs(html_select(html, ".chapter-items a")) do
        local href = link.href or ""
        if href ~= "" and not seen[href] then
            seen[href] = true
            table.insert(chapters, {
                title = clean(link.text),
                url   = absUrl(href),
            })
        end
    end
    local reversed = {}
    for i = #chapters, 1, -1 do table.insert(reversed, chapters[i]) end
    return reversed
end

function getChapterList(bookUrl)
    local detail = fetchDetail(bookUrl)
    if not detail then return {} end
    local chapters = chaptersFromStk(detail.stk, slugFromUrl(bookUrl))
    if chapters and #chapters > 0 then return chapters end
    return chaptersFromHtml(detail.html)
end

function getChapterListHash(bookUrl)
    -- Fetch segar, bukan cache, supaya chapter baru terdeteksi.
    local r = http_get(bookUrl)
    if not r.success then return "" end
    local stk = decryptStk(r.body)
    if stk and type(stk.chapterData) == "table"
        and type(stk.chapterData.chapter) == "table"
        and stk.chapterData.chapter[1] then
        return baseUrl .. slugFromUrl(bookUrl) .. "/chapter/"
            .. tostring(stk.chapterData.chapter[1].chapter)
    end
    local link = html_select_first(r.body, ".chapter-items a")
    return link and absUrl(link.href or "") or ""
end

function getBookChaptersCount(bookUrl)
    local chapters = getChapterList(bookUrl)
    if #chapters == 0 then return nil end
    return #chapters
end

-- ── Текст главы (картинки) ──

function getPageList(html, url)
    if (not html or html == "") and url then
        local r = http_get(url)
        if r.success then html = r.body end
    end
    if not html or html == "" then return {} end

    local stk = decryptStk(html)
    if stk and type(stk.imgList) == "table" and #stk.imgList > 0 then
        -- Host gambar tergantung storage chapter (logika CDN 1 situs):
        -- backBS3 / tanpa storageInter2 -> psy1, storageInter2 -> image.
        local chapterData = stk.data and stk.data.data or {}
        local host = "https://psy1.komik.im/"
        if chapterData.storageInter2 and not chapterData.backBS3 then
            host = "https://image.komik.im/softkomik/"
        end
        local pages = {}
        for _, path in ipairs(stk.imgList) do
            if path and path ~= "" and not path:find("/00%-hello/") then
                local src = path
                if not src:find("^http") then
                    src = host .. src:gsub("^/", "")
                end
                if not src:find("[?&]id=") then
                    src = src .. (src:find("?") and "&" or "?")
                        .. "id=" .. IMG_TOKEN
                end
                table.insert(pages, src)
            end
        end
        if #pages > 0 then return pages end
    end

    -- Fallback tanpa dekripsi: hanya 3 gambar preload pertama di HTML.
    local pages = {}
    local seen = {}
    for _, img in ipairs(html_select(html, "img")) do
        local src = img.src or ""
        if src ~= "" and src:find("komik%.im") and not seen[src] then
            seen[src] = true
            table.insert(pages, src)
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
