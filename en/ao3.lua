-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english/ao3;
-- upstream id "archiveofourown", file/id here is "ao3").
-- Catalog/search/filter all go through AO3's works search; chapters come
-- from the work's /navigate index. AO3 has no cover images. The adult
-- interstitial is bypassed with the view_adult cookie on plugin requests
-- and ?view_adult=true on chapter URLs (which the engine fetches itself).
-- Not ported: tag autocomplete suggestions and the full ~150-language list
-- (a short language list is offered instead); tag filters are comma-
-- separated text fields.
id       = "ao3"
name     = "Archive Of Our Own"
version  = "1.0.0"
baseUrl  = "https://archiveofourown.org"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/ao3.png"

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

local HEADERS = { headers = { Cookie = "view_adult=true" } }

local function absUrl(href)
    if not href or href == "" then return "" end
    if string_starts_with(href, "http") then return href end
    if string_starts_with(href, "//") then return "https:" .. href end
    return url_resolve(baseUrl, href)
end

local _pageCache = {}
local function fetchPage(url)
    if _pageCache[url] then return _pageCache[url] end
    local r = http_get(url, HEADERS)
    if r.success then _pageCache[url] = r.body return r.body end
    return nil
end

local function workId(bookUrl)
    return tostring(bookUrl or ""):match("/works/(%d+)")
end

local function workUrl(bookUrl)
    local id = workId(bookUrl)
    return id and (baseUrl .. "/works/" .. id .. "?view_adult=true") or nil
end

-- AO3 serves the adult gate, login notice and rate-limit page with HTTP
-- 200; a real work page always carries h2.title and #chapters.
local function isWorkPage(body)
    return body ~= nil and body:find('id="chapters"', 1, true) ~= nil
end

local function fetchWork(bookUrl)
    local url = workUrl(bookUrl)
    if not url then return nil end
    local body = fetchPage(url)
    return isWorkPage(body) and body or nil
end

local function parseItems(body)
    local items, seen = {}, {}
    for _, li in ipairs(html_select(body, "li.work")) do
        local a = html_select_first(li.html, "h4.heading > a")
        if a and a.href and a.href ~= "" then
            local id = a.href:match("/works/(%d+)")
            if id and not seen[id] then
                seen[id] = true
                table.insert(items, {
                    title = string_clean(a.text),
                    url = baseUrl .. "/works/" .. id,
                    cover = "",
                })
            end
        end
    end
    return items
end

-- work_search[...] params, brackets pre-encoded like the site's own form.
local function searchUrl(page, params)
    local parts = { "commit=Search", "page=" .. page }
    for _, kv in ipairs(params) do
        table.insert(parts, "work_search%5B" .. kv[1] .. "%5D=" .. url_encode(kv[2]))
    end
    return baseUrl .. "/works/search?" .. table.concat(parts, "&")
end

local function listing(url)
    local r = http_get(url, HEADERS)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogList(index)
    return listing(searchUrl(CATLIB.nextIndex(index), {
        { "language_id", "en" }, { "sort_column", "hits" }, { "sort_direction", "desc" },
    }))
end

function getCatalogSearch(index, query)
    return listing(searchUrl(CATLIB.nextIndex(index), {
        { "language_id", "en" }, { "query", query },
    }))
end

function getBookTitle(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "h2.title")
    return el and string_clean(el.text) or nil
end

function getBookCoverImageUrl(bookUrl)
    return nil -- AO3 works have no cover art.
end

local function tagTexts(body, selector)
    local out = {}
    for _, a in ipairs(html_select(body, selector)) do
        local t = string_clean(a.text)
        if t ~= "" then table.insert(out, t) end
    end
    return out
end

function getBookDescription(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return nil end
    local parts = {}
    local summary = html_select_first(body, ".summary blockquote.userstuff")
    if summary then
        local text = string_trim(html_text(summary.html))
        if text ~= "" then table.insert(parts, text) end
    end
    local details = {}
    local function addDetail(label, selector)
        local tags = tagTexts(body, selector)
        if #tags > 0 then
            table.insert(details, label .. ": " .. table.concat(tags, " - "))
        end
    end
    addDetail("Fandom", "dd.fandom.tags li a.tag")
    addDetail("Rating", "dd.rating.tags li a.tag")
    addDetail("Warnings", "dd.warning.tags li a.tag")
    addDetail("Series", "dd.series li a.tag")
    addDetail("Relationships", "dd.relationship.tags li a.tag")
    addDetail("Characters", "dd.character.tags li a.tag")
    -- Stats are dt/dd pairs in dl.stats; zip them by position.
    local labels = html_select(body, "dl.stats dt")
    local values = html_select(body, "dl.stats dd")
    local stats = {}
    for i, dt in ipairs(labels) do
        local label = string_clean(dt.text):gsub(":$", "")
        local value = values[i] and string_clean(values[i].text) or ""
        if label ~= "" and value ~= "" then
            table.insert(stats, label .. " " .. value)
        end
    end
    if #stats > 0 then
        table.insert(details, "Stats: " .. table.concat(stats, " - "))
    end
    if #details > 0 then table.insert(parts, table.concat(details, "\n\n")) end
    return #parts > 0 and table.concat(parts, "\n\n") or nil
end

function getBookAuthor(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return nil end
    local authors = tagTexts(body, ".byline a[rel='author']")
    if #authors > 0 then return table.concat(authors, ", ") end
    local byline = html_select_first(body, ".byline")
    local text = byline and string_clean(byline.text) or ""
    return text ~= "" and text or nil
end

function getBookGenres(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return {} end
    local genres, seen = {}, {}
    for _, selector in ipairs({
        "dd.fandom.tags li a.tag", "dd.category.tags li a.tag",
        "dd.freeform.tags li a.tag",
    }) do
        for _, tag in ipairs(tagTexts(body, selector)) do
            if not seen[tag] then
                seen[tag] = true
                table.insert(genres, tag)
            end
        end
    end
    return genres
end

function getBookStatus(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return nil end
    local el = html_select_first(body, "dt.status")
    if not el then return nil end
    return el.text:find("Updated", 1, true) and "Ongoing" or "Completed"
end

function getBookLastUpdate(bookUrl)
    local body = fetchWork(bookUrl)
    if not body then return nil end
    for _, selector in ipairs({ "dd.status", "dd.published" }) do
        local el = html_select_first(body, selector)
        local date = el and el.text:match("(%d%d%d%d%-%d%d%-%d%d)")
        if date then return date end
    end
    return nil
end

function getChapterList(bookUrl)
    local id = workId(bookUrl)
    if not id then return {} end
    local chapters, seen = {}, {}
    local nav = fetchPage(baseUrl .. "/works/" .. id .. "/navigate?view_adult=true")
    if nav then
        for _, li in ipairs(html_select(nav, "ol.index li")) do
            local a = html_select_first(li.html, "a")
            if a and a.href and a.href:match("/works/%d+/chapters/%d+") and not seen[a.href] then
                seen[a.href] = true
                table.insert(chapters, {
                    title = string_clean(a.text) ~= "" and string_clean(a.text)
                        or ("Chapter " .. (#chapters + 1)),
                    url = absUrl(a.href) .. "?view_adult=true",
                })
            end
        end
    end
    if #chapters == 0 then
        -- One-shot: the work page itself is the only chapter. Only offer
        -- it when the work page really loaded (not a gate/login page).
        local title = getBookTitle(bookUrl)
        if title then
            table.insert(chapters, { title = title, url = workUrl(bookUrl) })
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local url = workUrl(bookUrl)
    if not url then return nil end
    local r = http_get(url, HEADERS)
    if not r.success or not isWorkPage(r.body) then return nil end
    local el = html_select_first(r.body, "dl.stats dd.chapters")
    if el and string_clean(el.text) ~= "" then return string_clean(el.text) end
    local updated = html_select_first(r.body, "dd.status")
    return updated and string_clean(updated.text) or nil
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    if not isWorkPage(html) then
        if type(show_error) == "function" then
            local why = "AO3 did not return the chapter text. The work may be "
                .. "restricted to registered users, or AO3 is rate-limiting. "
                .. "Open it in the built-in browser, then try again."
            show_error("Archive Of Our Own", why, url)
        end
        return ""
    end
    local cleaned = html_remove(html, "script", "style", "ins", "noscript",
        "iframe", ".landmark", "#workskin .preface .module")
    local el = html_select_first(cleaned, "#chapters div.userstuff[role='article']")
        or html_select_first(cleaned, "#chapters .userstuff")
        or html_select_first(cleaned, "#chapters")
    if not el then return "" end
    local text = string_trim(html_text(el.html))
    local heading = html_select_first(cleaned, "#chapters h3.title")
    if heading then
        local title = string_clean(heading.text)
        if title ~= "" and not text:find(title, 1, true) then
            text = title .. "\n\n" .. text
        end
    end
    return text
end

function getFilterList()
    return {
        { type = "select", key = "sort", label = "Sort by", defaultValue = "hits", options = {
            { value = "_score", label = "Best Match" }, { value = "hits", label = "Hits" },
            { value = "kudos", label = "Kudos" }, { value = "comments", label = "Comments" },
            { value = "bookmarks", label = "Bookmarks" },
            { value = "word_count", label = "Word Count" },
            { value = "revised_at", label = "Date Updated" },
            { value = "created_at", label = "Date Posted" },
            { value = "authors_to_sort_on", label = "Author" },
            { value = "title_to_sort_on", label = "Title" },
        } },
        { type = "select", key = "sortdir", label = "Sort direction", defaultValue = "desc", options = {
            { value = "desc", label = "Descending" }, { value = "asc", label = "Ascending" },
        } },
        { type = "select", key = "ratings", label = "Ratings", defaultValue = "", options = {
            { value = "", label = "Any rating" }, { value = "9", label = "Not Rated" },
            { value = "10", label = "General Audiences" },
            { value = "11", label = "Teen And Up Audiences" },
            { value = "12", label = "Mature" }, { value = "13", label = "Explicit" },
        } },
        { type = "select", key = "language", label = "Language", defaultValue = "en", options = {
            { value = "", label = "Any" }, { value = "en", label = "English" },
            { value = "id", label = "Bahasa Indonesia" }, { value = "ja", label = "Japanese" },
            { value = "ko", label = "Korean" }, { value = "zh", label = "Chinese" },
            { value = "es", label = "Spanish" }, { value = "fr", label = "French" },
            { value = "de", label = "German" }, { value = "ru", label = "Russian" },
            { value = "ptBR", label = "Portuguese (Brazil)" },
        } },
        { type = "select", key = "completion", label = "Completion Status", defaultValue = "", options = {
            { value = "", label = "All works" }, { value = "T", label = "Complete works only" },
            { value = "F", label = "Works in progress only" },
        } },
        { type = "select", key = "crossover", label = "Crossover Status", defaultValue = "", options = {
            { value = "", label = "Include crossovers" },
            { value = "F", label = "Exclude crossovers" },
            { value = "T", label = "Only crossovers" },
        } },
        { type = "checkbox", key = "categories", label = "Categories", options = {
            { value = "116", label = "F/F" }, { value = "22", label = "F/M" },
            { value = "21", label = "Gen" }, { value = "23", label = "M/M" },
            { value = "2246", label = "Multi" }, { value = "24", label = "Other" },
        } },
        { type = "checkbox", key = "warnings", label = "Warnings", options = {
            { value = "14", label = "Creator Chose Not To Use Archive Warnings" },
            { value = "17", label = "Graphic Depictions Of Violence" },
            { value = "18", label = "Major Character Death" },
            { value = "16", label = "No Archive Warnings Apply" },
            { value = "19", label = "Rape/Non-Con" }, { value = "20", label = "Underage" },
        } },
        { type = "text", key = "fandoms", label = "Fandoms (comma-separated)", defaultValue = "" },
        { type = "text", key = "characters", label = "Characters (comma-separated)", defaultValue = "" },
        { type = "text", key = "relationships", label = "Relationships (comma-separated)", defaultValue = "" },
        { type = "text", key = "additionalTags", label = "Additional Tags (comma-separated)", defaultValue = "" },
        { type = "text", key = "excludedTags", label = "Exclude Tags (comma-separated)", defaultValue = "" },
        { type = "text", key = "author", label = "Author/Artist", defaultValue = "" },
        { type = "text", key = "words", label = "Word Count (e.g. >1000, 10-100)", defaultValue = "" },
        { type = "text", key = "hits", label = "Hits", defaultValue = "" },
        { type = "text", key = "kudos", label = "Kudos", defaultValue = "" },
        { type = "switch", key = "singlechap", label = "Single Chapter Stories", defaultValue = false },
    }
end

function getCatalogFiltered(index, filters)
    filters = filters or {}
    local params = {
        { "language_id", filters["language"] or "en" },
        { "sort_column", filters["sort"] or "hits" },
        { "sort_direction", filters["sortdir"] or "desc" },
    }
    local function add(key, value)
        if value and value ~= "" then table.insert(params, { key, value }) end
    end
    add("rating_ids", filters["ratings"])
    add("complete", filters["completion"])
    add("crossover", filters["crossover"])
    add("fandom_names", filters["fandoms"])
    add("character_names", filters["characters"])
    add("relationship_names", filters["relationships"])
    add("freeform_names", filters["additionalTags"])
    add("excluded_tag_names", filters["excludedTags"])
    add("creators", filters["author"])
    add("word_count", filters["words"])
    add("hits", filters["hits"])
    add("kudos_count", filters["kudos"])
    if filters["singlechap"] == "true" then add("single_chapter", "1") end
    local url = searchUrl(CATLIB.nextIndex(index), params)
    for _, v in ipairs(filters["categories_included"] or {}) do
        url = url .. "&work_search%5Bcategory_ids%5D%5B%5D=" .. url_encode(v)
    end
    for _, v in ipairs(filters["warnings_included"] or {}) do
        url = url .. "&work_search%5Barchive_warning_ids%5D%5B%5D=" .. url_encode(v)
    end
    return listing(url)
end
