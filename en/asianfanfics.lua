-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/english).
-- Listings, story description and chapter text are HTMX fragments that the
-- pages load after render; fetch those fragments directly.
id       = "asianfanfics"
name     = "Asianfanfics"
version  = "1.0.0"
baseUrl  = "https://www.asianfanfics.com"
language = "en"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/fix/mangahub-api/icons/asianfanfics.png"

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
local function fetchPage(url, referer)
    if _pageCache[url] then return _pageCache[url] end
    local r
    if referer then
        r = http_get(url, { headers = { ["Referer"] = referer } })
    else
        r = http_get(url)
    end
    if r.success then _pageCache[url] = r.body return r.body end
    return nil
end

local function cleanText(html, selectors)
    local cleaned = html_remove(html, "script", "style", "ins", "noscript", "iframe", ".ads", ".advertisement")
    for _, sel in ipairs(selectors) do
        local el = html_select_first(cleaned, sel)
        if el then
            local text = string_trim(html_text(el.html))
            if text ~= "" then return text end
        end
    end
    return ""
end

local function parseItems(body)
    local items, seen = {}, {}
    for _, article in ipairs(html_select(body, "article")) do
        local link = html_select_first(article.html, "h3 a[href*='/story/view/']")
        if link and link.href ~= "" and not seen[link.href] then
            seen[link.href] = true
            table.insert(items, {
                title = string_clean(link.text),
                url = absUrl(link.href),
                cover = absUrl(html_attr(article.html, "img", "src")),
            })
        end
    end
    return items
end

local function browse(sort, language, page)
    local url = baseUrl .. "/htmx/browse/en/" .. sort .. "?page=" .. page
    if language and language ~= "" then
        url = url .. "&language=" .. url_encode(language)
    end
    local r = http_get(url)
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogList(index)
    return browse("trending", "", CATLIB.nextIndex(index))
end

function getCatalogSearch(index, query)
    local page = CATLIB.nextIndex(index)
    local params = "q=" .. url_encode(query) .. "&page=" .. page
    local r = http_get(baseUrl .. "/htmx/browse/search?" .. params,
        { headers = { ["Referer"] = baseUrl .. "/browse/search?" .. params } })
    if not r.success then return { items = {}, hasNext = false } end
    local items = parseItems(r.body)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

local function headerHtml(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil, nil end
    local header = html_select_first(body, "main header")
    return body, header and header.html or body
end

function getBookTitle(bookUrl)
    local _, header = headerHtml(bookUrl)
    if not header then return nil end
    local h1 = html_select_first(header, "h1")
    if not h1 then return nil end
    -- The h1 carries a badge span that is not part of the title.
    local title = string_clean(html_text(html_remove(h1.html, "span")))
    return title ~= "" and title or nil
end

function getBookCoverImageUrl(bookUrl)
    local _, header = headerHtml(bookUrl)
    if not header then return nil end
    local src = html_attr(header, "img", "src")
    return src ~= "" and absUrl(src) or nil
end

function getBookAuthor(bookUrl)
    local _, header = headerHtml(bookUrl)
    if not header then return nil end
    local el = html_select_first(header, "a[href*='/profile/']")
    return el and string_clean(el.text) or nil
end

function getBookDescription(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return nil end
    local path = html_attr(body, "#bodyText [hx-get^='/htmx/story/']", "hx-get")
    if path == "" then return nil end
    local fragment = fetchPage(absUrl(path), bookUrl)
    if not fragment then return nil end
    local el = html_select_first(fragment, "#story-description")
    return el and string_trim(el.text) or nil
end

function getBookGenres(bookUrl)
    local _, header = headerHtml(bookUrl)
    if not header then return {} end
    local genres = {}
    for _, a in ipairs(html_select(header, "a[href*='/browse/tag/']")) do
        local g = string_trim(a.text)
        if g ~= "" then table.insert(genres, g) end
    end
    return genres
end

function getBookStatus(bookUrl)
    local _, header = headerHtml(bookUrl)
    if not header then return nil end
    for _, span in ipairs(html_select(header, "span")) do
        if string_clean(span.text):lower() == "completed" then
            return "Completed"
        end
    end
    return "Ongoing"
end

function getChapterList(bookUrl)
    local body = fetchPage(bookUrl)
    if not body then return {} end
    -- The table of contents is rendered twice (sidebar and mobile sheet), and
    -- its entry 0 is the foreword, i.e. the story page itself.
    local chapters, seen = {}, {}
    for _, a in ipairs(html_select(body, "a[data-toc-chapter]")) do
        if a.href ~= "" and a:attr("data-toc-chapter") ~= "0" and not seen[a.href] then
            seen[a.href] = true
            local t = html_select_first(a.html, "span.truncate")
            table.insert(chapters, {
                title = t and string_clean(t.text) or ("Chapter " .. (#chapters + 1)),
                url = absUrl(a.href),
            })
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local r = http_get(bookUrl)
    if not r.success then return nil end
    local count, last, seen = 0, "", {}
    for _, a in ipairs(html_select(r.body, "a[data-toc-chapter]")) do
        if a.href ~= "" and a:attr("data-toc-chapter") ~= "0" and not seen[a.href] then
            seen[a.href] = true
            count = count + 1
            last = a.href
        end
    end
    return count .. ":" .. last
end

function getChapterText(html, url)
    if not html or html == "" then return "" end
    local path = html_attr(html, "#bodyText [hx-get^='/htmx/chapter/']", "hx-get")
    if path ~= "" then
        local fragment = fetchPage(absUrl(path), url)
        if fragment then
            return cleanText(fragment, { "#user-submitted-body" })
        end
        return ""
    end
    -- Members-only, subscribers-only and friends-only chapters show a notice
    -- and, sometimes, a public teaser instead of the chapter text.
    local notice = html_select_first(html, "#bodyText div.border-dashed:not(#content-load-error)")
    local text = (notice and string_clean(notice.text) or "This chapter is not publicly available.")
        .. " This chapter requires an Asianfanfics account and cannot be read in this plugin."
    local teaserPath = html_attr(html, "#bodyText [hx-get^='/htmx/teaser/']", "hx-get")
    if teaserPath ~= "" then
        local teaser = fetchPage(absUrl(teaserPath), url)
        if teaser then
            local teaserText = cleanText(teaser, { "#user-submitted-body" })
            if teaserText ~= "" then
                text = text .. "\n\nTeaser:\n" .. teaserText
            end
        end
    end
    return text
end

function getFilterList()
    return {
        { type = "select", key = "sort", label = "Sort", defaultValue = "trending", options = {
            { value = "trending", label = "Trending" }, { value = "latest", label = "Latest" },
            { value = "newest", label = "Newest" }, { value = "completed", label = "Completed" },
            { value = "one-shots", label = "One Shots" }, { value = "featured", label = "Featured" },
            { value = "views", label = "Views" }, { value = "favorited", label = "Subscriptions" },
            { value = "commented", label = "Commented" },
        } },
        { type = "select", key = "language", label = "Language", defaultValue = "", options = {
            { value = "", label = "All languages" }, { value = "ar", label = "Arabic" },
            { value = "zh", label = "Chinese" }, { value = "en", label = "English" },
            { value = "fr", label = "French" }, { value = "de", label = "German" },
            { value = "id", label = "Indonesian" }, { value = "ja", label = "Japanese" },
            { value = "ko", label = "Korean" }, { value = "ms", label = "Malay" },
            { value = "pt", label = "Portuguese" }, { value = "ru", label = "Russian" },
            { value = "es", label = "Spanish" }, { value = "tl", label = "Tagalog / Filipino" },
            { value = "th", label = "Thai" }, { value = "vi", label = "Vietnamese" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    return browse(filters["sort"] or "trending", filters["language"] or "",
        CATLIB.nextIndex(index))
end
