-- Ported from LNReader plugins (lnreader/lnreader-plugins, plugins/indonesian).
id       = "wattpad"
name     = "Wattpad"
version  = "1.0.1"
baseUrl  = "https://www.wattpad.com"
language = "id"
icon     = "https://raw.githubusercontent.com/ranarth/external-sources/refs/heads/v2/icons/wattpad.png"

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

local function reversed(t)
    local out = {}
    for i = #t, 1, -1 do table.insert(out, t[i]) end
    return out
end


local API = baseUrl .. "/api/v3"
local PAGE_SIZE = 50

local function fetchJson(url)
    local r = http_get(url, { headers = { Accept = "application/json" } })
    if not r.success then return nil end
    return json_parse(r.body)
end

local function fetchCards(page, extra)
    local offset = (page - 1) * PAGE_SIZE
    if offset >= 1500 then return {} end
    local url = API .. "/stories?limit=" .. PAGE_SIZE .. "&offset=" .. offset
        .. "&language=20&fields=stories(id,title,cover)" .. extra
    local data = fetchJson(url)
    local items, seen = {}, {}
    if data and data.stories then
        for _, story in ipairs(data.stories) do
            local sid = tostring(story.id or "")
            if sid ~= "" and story.title and not seen[sid] then
                seen[sid] = true
                table.insert(items, {
                    title = string_trim(story.title),
                    url = baseUrl .. "/story/" .. sid,
                    cover = story.cover,
                })
            end
        end
    end
    return items
end

function getCatalogList(index)
    local items = fetchCards(CATLIB.nextIndex(index), "&filter=hot")
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

function getCatalogSearch(index, query)
    local items = fetchCards(CATLIB.nextIndex(index), "&query=" .. url_encode(query))
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end

local function storyId(bookUrl)
    return bookUrl:match("/story/(%d+)") or bookUrl:match("/(%d%d%d%d+)")
end

local _storyCache = {}
local function fetchStory(bookUrl)
    local sid = storyId(bookUrl)
    if not sid then return nil end
    if _storyCache[sid] then return _storyCache[sid] end
    local data = fetchJson(API .. "/stories/" .. sid)
    if data and data.title then _storyCache[sid] = data end
    return data
end

function getBookTitle(bookUrl)
    local story = fetchStory(bookUrl)
    return story and string_trim(story.title) or nil
end

function getBookCoverImageUrl(bookUrl)
    local story = fetchStory(bookUrl)
    return story and story.cover or nil
end

function getBookAuthor(bookUrl)
    local story = fetchStory(bookUrl)
    if not story or type(story.user) ~= "table" then return nil end
    local author = story.user.fullname
    if type(author) ~= "string" or string_trim(author) == "" then
        author = story.user.name
    end
    if type(author) ~= "string" then return nil end
    author = string_trim(author)
    return author ~= "" and author or nil
end

function getBookDescription(bookUrl)
    local story = fetchStory(bookUrl)
    return story and story.description and string_trim(story.description) or nil
end

function getBookGenres(bookUrl)
    local story = fetchStory(bookUrl)
    local genres = {}
    if story and story.tags then
        for i, tag in ipairs(story.tags) do
            if i > 10 then break end
            table.insert(genres, tag)
        end
    end
    return genres
end

function getBookStatus(bookUrl)
    local story = fetchStory(bookUrl)
    if not story then return nil end
    return story.completed and "Completed" or "Ongoing"
end

function getChapterList(bookUrl)
    local story = fetchStory(bookUrl)
    local chapters = {}
    if story and story.parts then
        for i, part in ipairs(story.parts) do
            if part.id and not part.draft then
                table.insert(chapters, {
                    title = part.title and string_trim(part.title) ~= "" and string_trim(part.title) or ("Part " .. i),
                    url = baseUrl .. "/" .. tostring(part.id),
                })
            end
        end
    end
    return chapters
end

function getChapterListHash(bookUrl)
    local sid = storyId(bookUrl)
    if not sid then return nil end
    local data = fetchJson(API .. "/stories/" .. sid)
    if data and data.parts and #data.parts > 0 then
        return tostring(data.parts[#data.parts].id)
    end
    return nil
end

-- Chapter text is fetched by the app from the chapter URL; Wattpad serves
-- the body as a bare fragment at /apiv2/storytext?id=<partId>, so when the
-- passed html is the reader page, refetch the fragment directly.
function getChapterText(html, url)
    local partId = url and url:match("/(%d+)")
    if partId then
        local r = http_get(baseUrl .. "/apiv2/storytext?id=" .. partId)
        if r.success and r.body and string_trim(r.body):sub(1, 1) == "<" then
            local cleaned = html_remove(r.body, "script", "style", "ins", "noscript", "iframe")
            local text = string_trim(html_text(cleaned))
            if text ~= "" then return text end
        end
    end
    if not html or html == "" then return "" end
    return cleanText(html, { ".panel-reading", "article", "main" })
end

function getFilterList()
    return {
        { type = "select", key = "category", label = "Category", defaultValue = "", options = {
            { value = "", label = "All" }, { value = "4", label = "Romance" },
            { value = "14", label = "Action" }, { value = "11", label = "Adventure" },
            { value = "3", label = "Fantasy" }, { value = "5", label = "Science Fiction" },
            { value = "8", label = "Mystery / Thriller" }, { value = "9", label = "Horror" },
            { value = "12", label = "Paranormal" }, { value = "22", label = "Werewolf" },
            { value = "18", label = "Vampire" }, { value = "23", label = "Historical Fiction" },
            { value = "1", label = "Teen Fiction" }, { value = "24", label = "ChickLit" },
            { value = "7", label = "Humor" }, { value = "2", label = "Poetry" },
            { value = "17", label = "Short Story" }, { value = "21", label = "General Fiction" },
            { value = "13", label = "Spiritual" }, { value = "16", label = "Non-Fiction" },
            { value = "10", label = "Classics" }, { value = "6", label = "Fanfiction" },
            { value = "19", label = "Random" },
        } },
    }
end

function getCatalogFiltered(index, filters)
    local extra = "&filter=hot"
    local category = filters["category"] or ""
    if category ~= "" then extra = extra .. "&category=" .. url_encode(category) end
    local items = fetchCards(CATLIB.nextIndex(index), extra)
    return { items = items, hasNext = CATLIB.hasNextPage(items) }
end
