-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english/bakaTsuki).
-- Everything goes through the MediaWiki API: the catalogue is the
-- "Light novel (English)" category, book meta is extracts/pageimages/
-- categories, and the chapter list is scraped (in document order) from the
-- project page's parsed HTML. Chapter text is fetched via action=parse so
-- the wiki chrome never reaches the reader; the fetched page HTML is the
-- fallback. Not ported: the possibly-empty-project probing in search and
-- per-chapter release times.
id       = "bakatsuki"
name     = "Baka-Tsuki"
version  = "1.0.0"
baseUrl  = "https://www.baka-tsuki.org/project"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/bakatsuki.png"

local libErr = nil
local HAS_LIBS = type(require_lib) == "function"
local function tryLib(n)
    if not HAS_LIBS then return nil end
    local ok, res = pcall(require_lib, n)
    if not ok then libErr = tostring(res) return nil end
    return res
end
local CATLIB = tryLib("catalog") or {
    nextIndex = function(index) return (index or 0) + 1 end,
    hasNextPage = function(items) return type(items) == "table" and #items > 0 end,
}

local API = baseUrl .. "/api.php?format=json&formatversion=2"
local PAGE_SIZE = 40

local STATUS_BY_CATEGORY = {
    ["Active Projects"] = "Ongoing",
    ["Completed Project"] = "Completed",
    ["Stalled Projects"] = "On Hiatus",
    ["Inactive Projects"] = "Inactive",
    ["Hosted Projects"] = "Ongoing",
}
local STATUS_CATEGORY = {
    active = "Active Projects", completed = "Completed Project",
    stalled = "Stalled Projects", inactive = "Inactive Projects",
}

-- Sub-pages that share a project prefix but are not the project itself.
local SUBPAGE_WORDS = {
    "volume", "vol", "chapter", "part", "book", "full text", "full_text",
    "illustration", "illustrations", "prologue", "epilogue", "afterword",
    "side story", "side stories", "short story", "short stories",
    "names and terminology", "registration", "registry", "update",
    "updates", "staff", "guidelines", "format",
}
local NON_CHAPTER = {
    "registration", "registry", "archive", "archives", "staff",
    "guideline", "guidelines", "update", "updates", "format",
    "names and terminology", "names_and_terminology", "terminology",
    "translation", "translator", "translators", "editor", "editors",
    "discussion", "sandbox", "talk", "status", "reference", "references",
    "credit", "credits", "to-do", "todo", "feedback", "preview",
    "announcement", "announcements",
}
local NON_ENGLISH = {
    "francais", "espanol", "spanish", "french", "german", "deutsch",
    "italian", "italiano", "polski", "polish", "portuguese", "brazilian",
    "russian", "swedish", "svenska", "indonesia", "indonesian",
    "vietnamese", "chinese", "thai", "turkish", "arabic", "korean",
    "japanese", "dutch", "nederlands", "hungarian", "romanian", "greek",
    "hebrew", "persian", "farsi", "czech", "bulgarian", "serbian",
    "croatian", "finnish", "danish", "norwegian", "ukrainian", "latvian",
    "lithuanian", "estonian", "slovak", "slovenian", "catalan",
    "filipino", "tagalog", "malay", "hindi", "bengali", "tamil", "urdu",
}
-- Publisher imprints / structural categories, excluded when guessing the
-- author from a page's category list.
local NON_AUTHOR = {
    "light novel", "web novel", "original light novel", "visual novel",
    "audio novel", "genre", "hosted", "active", "completed", "inactive",
    "stalled", "teaser", "licensed", "page", "candidate", "article",
    "project", "series", "novel", "manga", "bunko", "books",
    "publishing", "shoten", "shuppan", "kadokawa", "shueisha",
    "kodansha", "shogakukan", "ascii", "media factory", "enterbrain",
    "hobby japan", "overlap", "softbank", "fujimi", "dengeki", "gagaga",
    "sneaker", "ichijinsha", "earth star", "micro magazine", "to books",
    "alphapolis", "famitsu", "fantasia", "dash", "kobunsha",
    "takeshobo", "houbunsha", "media works",
}

local function startsWithWord(lower, words)
    for _, w in ipairs(words) do
        if lower:sub(1, #w) == w then return true end
    end
    return false
end

local function containsWord(lower, words)
    for _, w in ipairs(words) do
        if lower:find(w, 1, true) then return true end
    end
    return false
end

local function isSubPageTitle(title)
    local suffix = title:match(":%s*(.+)$")
    if not suffix then return false end
    return startsWithWord(suffix:lower(), SUBPAGE_WORDS)
end

local function toTitle(path)
    return string_trim((tostring(path or ""):gsub("_", " ")))
end

local function toPath(title)
    return tostring(title):gsub(" ", "_")
end

local function bookUrlFor(title)
    return baseUrl .. "/index.php?title=" .. url_encode(toPath(title))
end

local function urlDecode(s)
    s = s:gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function titleFromUrl(url)
    url = tostring(url or "")
    local raw = url:match("[?&]title=([^&#]+)")
    if raw then return toTitle(urlDecode(raw)) end
    raw = url:match("/project/(.+)$") or url:match("([^/]+)$")
    if not raw then return nil end
    return toTitle(urlDecode(raw:gsub("[?#].*$", "")))
end

local function apiQuery(params)
    local parts = {}
    for _, kv in ipairs(params) do
        table.insert(parts, kv[1] .. "=" .. url_encode(kv[2]))
    end
    local r = http_get(API .. "&" .. table.concat(parts, "&"))
    if not r.success or not r.body or r.body == "" then return nil end
    local ok, data = pcall(json_parse, r.body)
    if not ok or type(data) ~= "table" or data.error then return nil end
    return data
end

local function categoryMembers(category)
    local titles, continueToken = {}, nil
    repeat
        local params = {
            { "action", "query" }, { "list", "categorymembers" },
            { "cmtitle", "Category:" .. category }, { "cmnamespace", "0" },
            { "cmtype", "page" }, { "cmlimit", "500" },
        }
        if continueToken then table.insert(params, { "cmcontinue", continueToken }) end
        local data = apiQuery(params)
        if not data or type(data.query) ~= "table" then break end
        for _, member in ipairs(data.query.categorymembers or {}) do
            if member.title then table.insert(titles, member.title) end
        end
        continueToken = type(data.continue) == "table" and data.continue.cmcontinue or nil
    until not continueToken
    return titles
end

local _catalogue, _catalogueSet = nil, nil
local function getCatalogue()
    if _catalogue then return _catalogue end
    local titles, seen = {}, {}
    for _, title in ipairs(categoryMembers("Light novel (English)")) do
        if not isSubPageTitle(title) and not seen[title] then
            seen[title] = true
            table.insert(titles, title)
        end
    end
    table.sort(titles, function(a, b) return a:lower() < b:lower() end)
    _catalogue, _catalogueSet = titles, seen
    return titles
end

local function withCovers(titles)
    local items, byTitle = {}, {}
    for _, title in ipairs(titles) do
        local item = { title = title, url = bookUrlFor(title), cover = "" }
        table.insert(items, item)
        byTitle[title] = item
    end
    if #titles == 0 then return items end
    local data = apiQuery({
        { "action", "query" }, { "titles", table.concat(titles, "|") },
        { "prop", "pageimages" }, { "piprop", "thumbnail" },
        { "pithumbsize", "300" }, { "pilimit", "50" },
    })
    if data and type(data.query) == "table" then
        for _, page in ipairs(data.query.pages or {}) do
            local item = page.title and byTitle[page.title]
            if item and type(page.thumbnail) == "table" and page.thumbnail.source then
                item.cover = page.thumbnail.source
            end
        end
    end
    return items
end

local function pageSlice(titles, index)
    local page = CATLIB.nextIndex(index)
    local first = (page - 1) * PAGE_SIZE + 1
    if first > #titles then return { items = {}, hasNext = false } end
    local slice = {}
    for i = first, math.min(#titles, first + PAGE_SIZE - 1) do
        table.insert(slice, titles[i])
    end
    return { items = withCovers(slice), hasNext = first + PAGE_SIZE - 1 < #titles }
end

function getCatalogList(index)
    return pageSlice(getCatalogue(), index)
end

local function normalize(s)
    return string_trim((tostring(s):lower():gsub("[^a-z0-9]+", " ")))
end

local function score(title, term)
    local a, b = normalize(title), normalize(term)
    if a == "" or b == "" then return 0 end
    if a == b then return 1000 end
    if a:sub(1, #b) == b then return 900 - math.min(#a - #b, 99) end
    if a:find(b, 1, true) then return 800 - math.min(#a - #b, 99) end
    local matched, total = 0, 0
    for token in b:gmatch("%S+") do
        total = total + 1
        for word in a:gmatch("%S+") do
            if word:sub(1, #token) == token then matched = matched + 1 break end
        end
    end
    if total > 0 and matched == total then return 700 - math.min(#a, 99) end
    if matched > 0 then return math.floor(matched / total * 500) end
    return 0
end

local function isNovelTitle(title)
    if _catalogueSet and _catalogueSet[title] then return true end
    if title:find(":", 1, true) then return false end
    if title:match("%([^)]+%)%s*$") then return false end
    if isSubPageTitle(title) then return false end
    return not containsWord(title:lower(), NON_ENGLISH)
end

function getCatalogSearch(index, query)
    local term = string_trim(tostring(query or ""))
    if term == "" then return { items = {}, hasNext = false } end
    local page = CATLIB.nextIndex(index)
    getCatalogue()
    if page > 1 then
        local data = apiQuery({
            { "action", "query" }, { "list", "search" },
            { "srsearch", term }, { "srnamespace", "0" },
            { "srlimit", tostring(PAGE_SIZE) },
            { "sroffset", tostring((page - 1) * PAGE_SIZE) },
        })
        local titles = {}
        if data and type(data.query) == "table" then
            for _, result in ipairs(data.query.search or {}) do
                if result.title and isNovelTitle(result.title) then
                    table.insert(titles, result.title)
                end
            end
        end
        return { items = withCovers(titles), hasNext = #titles > 0 }
    end
    local scored = {}
    for _, title in ipairs(_catalogue) do
        local s = score(title, term)
        if s > 0 then scored[title] = s end
    end
    local remote = {}
    local prefix = apiQuery({
        { "action", "query" }, { "list", "prefixsearch" },
        { "pssearch", term }, { "psnamespace", "0" }, { "pslimit", "50" },
    })
    if prefix and type(prefix.query) == "table" then
        for _, r in ipairs(prefix.query.prefixsearch or {}) do
            table.insert(remote, r.title)
        end
    end
    local full = apiQuery({
        { "action", "query" }, { "list", "search" },
        { "srsearch", term }, { "srnamespace", "0" }, { "srlimit", "50" },
    })
    if full and type(full.query) == "table" then
        for _, r in ipairs(full.query.search or {}) do
            table.insert(remote, r.title)
        end
    end
    for _, title in ipairs(remote) do
        if title and not scored[title] and isNovelTitle(title) then
            local s = score(title, term)
            if s > 0 then scored[title] = s - 50 end
        end
    end
    local ranked = {}
    for title, s in pairs(scored) do
        table.insert(ranked, { title = title, score = s })
    end
    table.sort(ranked, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.title:lower() < b.title:lower()
    end)
    local titles = {}
    for i = 1, math.min(#ranked, PAGE_SIZE) do
        table.insert(titles, ranked[i].title)
    end
    return { items = withCovers(titles), hasNext = #ranked > PAGE_SIZE }
end

local _metaCache = {}
local function fetchMeta(bookUrl)
    local title = titleFromUrl(bookUrl)
    if not title or title == "" then return nil end
    if _metaCache[title] then return _metaCache[title] end
    local data = apiQuery({
        { "action", "query" }, { "titles", title },
        { "prop", "extracts|pageimages|categories" },
        { "explaintext", "1" }, { "exsectionformat", "raw" },
        { "piprop", "thumbnail" }, { "pithumbsize", "400" },
        { "cllimit", "max" }, { "clshow", "!hidden" }, { "redirects", "1" },
    })
    local page = data and type(data.query) == "table"
        and type(data.query.pages) == "table" and data.query.pages[1] or nil
    if not page or page.missing then return nil end
    _metaCache[title] = page
    return page
end

local function categoriesOf(page)
    local out = {}
    if page and type(page.categories) == "table" then
        for _, c in ipairs(page.categories) do
            if c.title then table.insert(out, c.title) end
        end
    end
    return out
end

function getBookTitle(bookUrl)
    local page = fetchMeta(bookUrl)
    return page and page.title or titleFromUrl(bookUrl)
end

function getBookCoverImageUrl(bookUrl)
    local page = fetchMeta(bookUrl)
    if page and type(page.thumbnail) == "table" then
        return page.thumbnail.source
    end
    return nil
end

local BOILERPLATE = {
    "only available to registered users", "register here", "please read",
    "this project", "the project", "note:", "warning:", "attention",
    "status:", "translation", "editing", "recruit",
    "available in the following languages", "this project has been",
    "has been restored", "has been licensed", "has been removed",
    "has been discontinued", "has been taken down", "do you follow",
}

local function cleanParagraphs(text)
    local kept = {}
    for line in tostring(text or ""):gmatch("[^\n]+") do
        local clean = string_clean(line)
        if #clean > 40 and not startsWithWord(clean:lower(), BOILERPLATE)
            and not containsWord(clean:lower(), { "available in the following languages" }) then
            table.insert(kept, clean)
        end
    end
    if #kept == 0 then return nil end
    local summary = table.concat(kept, "\n\n")
    if #summary > 1500 then summary = summary:sub(1, 1497) .. "..." end
    return summary
end

function getBookDescription(bookUrl)
    local page = fetchMeta(bookUrl)
    if not page or not page.extract then return nil end
    -- Prefer an explicitly titled synopsis section; headings in the raw
    -- extract are either "== Heading ==" or marker bytes around the text.
    local extract = page.extract
    local lower = extract:lower()
    for _, word in ipairs({ "synopsis", "summary", "story", "plot", "description" }) do
        local pos = lower:find(word, 1, true)
        if pos then
            local body = extract:sub(pos + #word)
            local nextHeading = body:find("\n==", 1, true)
            if nextHeading then body = body:sub(1, nextHeading) end
            local summary = cleanParagraphs(body)
            if summary then return summary end
        end
    end
    local lead = extract:match("^(.-)\n==") or extract
    return cleanParagraphs(lead)
end

function getBookGenres(bookUrl)
    local genres = {}
    for _, category in ipairs(categoriesOf(fetchMeta(bookUrl))) do
        local genre = category:match("^Category:Genre%s*%-%s*(.+)$")
        if genre and string_trim(genre) ~= "" then
            table.insert(genres, string_trim(genre))
        end
    end
    return genres
end

function getBookAuthor(bookUrl)
    for _, category in ipairs(categoriesOf(fetchMeta(bookUrl))) do
        local name = string_trim((category:gsub("^Category:", "")))
        local lower = name:lower()
        if not category:match("^Category:Genre%s*%-")
            and not containsWord(lower, NON_AUTHOR)
            and not name:find("%d")
            and name:find("%s") then
            return name
        end
    end
    return nil
end

function getBookStatus(bookUrl)
    for _, category in ipairs(categoriesOf(fetchMeta(bookUrl))) do
        local status = STATUS_BY_CATEGORY[category:gsub("^Category:", "")]
        if status then return status end
    end
    return nil
end

local function parsePageHtml(title)
    local data = apiQuery({
        { "action", "parse" }, { "page", title }, { "prop", "text" },
        { "disableeditsection", "1" }, { "disabletoc", "1" },
        { "redirects", "1" },
    })
    if data and type(data.parse) == "table" then return data.parse.text end
    return nil
end

function getChapterList(bookUrl)
    local page = fetchMeta(bookUrl)
    local novelTitle = page and page.title or titleFromUrl(bookUrl)
    if not novelTitle then return {} end
    local html = parsePageHtml(novelTitle)
    if not html then return {} end
    -- Chapters are not always filed under the full title ("Anohana: The
    -- Flower..." keeps chapters at "Anohana:..."), so accept the short form.
    local prefixes = { novelTitle .. ":" }
    local short = string_trim(novelTitle:match("^([^:]+)") or "")
    if short ~= "" and short ~= novelTitle then
        table.insert(prefixes, short .. ":")
    end
    local candidates, seen = {}, {}
    for _, a in ipairs(html_select(html, "a[href]")) do
        local class = " " .. tostring(a.class or "") .. " "
        local href = tostring(a.href or "")
        local rawTitle = string_trim(tostring(a.title or ""))
        if not class:find(" new ", 1, true) and not class:find(" external ", 1, true)
            and not href:match("^https?://") and not href:match("^//")
            and not href:lower():match("%.pdf$") and not href:lower():match("%.epub$")
            and not href:find("action=edit", 1, true)
            and rawTitle ~= "" and not rawTitle:match("%(page does not exist%)$") then
            local title = toTitle(rawTitle)
            local prefix = nil
            for _, candidate in ipairs(prefixes) do
                if title:sub(1, #candidate) == candidate then prefix = candidate break end
            end
            if prefix and not title:match("^(File|Image|Category|Template|Help|User|Talk|Special):") then
                local suffix = string_trim(title:sub(#prefix + 1))
                local label = string_clean(a.text)
                if not startsWithWord(suffix:lower(), NON_CHAPTER) and not seen[title] then
                    seen[title] = true
                    table.insert(candidates, {
                        title = label ~= "" and label or suffix,
                        url = bookUrlFor(title),
                        volume = tonumber(suffix:lower():match("vol%.?%s*(%d+)")
                            or suffix:lower():match("volume%s*(%d+)")),
                        fullText = suffix:lower():find("full text", 1, true) ~= nil
                            or suffix:lower():find("full_text", 1, true) ~= nil
                            or label:lower() == "full text",
                        order = #candidates + 1,
                    })
                end
            end
        end
    end
    -- A volume's Full Text page duplicates its chapters; keep it only
    -- where the volume has nothing else.
    local perVolume = {}
    for _, c in ipairs(candidates) do
        if not c.fullText then
            local key = tostring(c.volume)
            perVolume[key] = (perVolume[key] or 0) + 1
        end
    end
    local kept = {}
    for _, c in ipairs(candidates) do
        if not c.fullText or not perVolume[tostring(c.volume)] then
            table.insert(kept, c)
        end
    end
    -- Volumes ascending, ungrouped last, document order within a group.
    table.sort(kept, function(a, b)
        local av, bv = a.volume or math.huge, b.volume or math.huge
        if av ~= bv then return av < bv end
        return a.order < b.order
    end)
    local chapters = {}
    for _, c in ipairs(kept) do
        table.insert(chapters, {
            title = c.title,
            url = c.url,
            volume = c.volume and ("Volume " .. c.volume) or "Other",
        })
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local chapters = getChapterList(bookUrl)
    if #chapters == 0 then return nil end
    return #chapters .. ":" .. chapters[#chapters].url
end

local function chapterHtmlToText(html)
    local cleaned = html_remove(html, "script", "style", ".mw-editsection",
        "#toc", ".toc", ".navbox", ".printfooter", ".catlinks",
        ".mw-jump-link", ".noprint", "#siteSub", ".mw-empty-elt",
        "#contentSub")
    local el = html_select_first(cleaned, "#mw-content-text .mw-parser-output")
        or html_select_first(cleaned, ".mw-parser-output")
        or html_select_first(cleaned, "#mw-content-text")
    local text = string_trim(html_text(el and el.html or cleaned))
    -- Drop chapter-navigation lines ("Back to ...", "Forward to ...").
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local lower = string_trim(line):lower()
        if not lower:match("^back to") and not lower:match("^return to")
            and not lower:match("^forward to") and lower ~= "main page" then
            table.insert(lines, line)
        end
    end
    return string_trim(table.concat(lines, "\n"))
end

function getChapterText(html, url)
    local title = titleFromUrl(url)
    if title and title ~= "" then
        local parsed = parsePageHtml(title)
        if parsed and parsed ~= "" then
            local text = chapterHtmlToText(parsed)
            if text ~= "" then return text end
        end
    end
    if html and html ~= "" then return chapterHtmlToText(html) end
    return ""
end

function getFilterList()
    return {
        { type = "select", key = "status", label = "Status", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "active", label = "Active" },
            { value = "completed", label = "Completed" },
            { value = "stalled", label = "Stalled" },
            { value = "inactive", label = "Inactive" },
        } },
        { type = "select", key = "order", label = "Order", defaultValue = "asc", options = {
            { value = "asc", label = "A-Z" }, { value = "desc", label = "Z-A" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    filters = filters or {}
    local titles = getCatalogue()
    local category = STATUS_CATEGORY[filters["status"] or ""]
    if category then
        local inStatus = {}
        for _, title in ipairs(categoryMembers(category)) do
            inStatus[title] = true
        end
        local filtered = {}
        for _, title in ipairs(titles) do
            if inStatus[title] then table.insert(filtered, title) end
        end
        titles = filtered
    else
        local copy = {}
        for _, title in ipairs(titles) do table.insert(copy, title) end
        titles = copy
    end
    if filters["order"] == "desc" then
        local reversed = {}
        for i = #titles, 1, -1 do table.insert(reversed, titles[i]) end
        titles = reversed
    end
    return pageSlice(titles, index)
end
