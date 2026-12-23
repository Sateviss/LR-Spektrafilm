-- Film and paper lists, read from the engine's own profiles so that stocks
-- added to engine/data/profiles show up without touching the plugin.

local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'

local Stocks = {}

Stocks.AUTO = 'auto'
Stocks.SCAN = 'scan'

-- Black-and-white negatives name no paper of their own; this is the B&W print stock.
local BW_PRINT = 'kodak_2302'

local folder = LrPathUtils.child(LrPathUtils.child(LrPathUtils.child(_PLUGIN.path, 'engine'), 'data'), 'profiles')

local function readProfile(path)
    local file = io.open(path, 'rb')
    if not file then return nil end
    local head = file:read(8192) or ''      -- the "info" block sits at the top
    file:close()
    local info = head:match('"info"%s*:%s*(%b{})')
    if not info then return nil end
    local function field(name)
        return info:match('"' .. name .. '"%s*:%s*"([^"]*)"')
    end
    return {
        path = path,
        id = field('stock'),
        name = field('name'),
        positive = field('type') == 'positive',
        stage = field('stage'),
        cine = field('use') == 'cine',
        bw = field('channel_model') == 'bw',
        targetPrint = field('target_print'),
    }
end

local loaded

local function load()
    if loaded then return loaded end
    local result = { byId = {}, films = {}, papers = {} }
    if LrFileUtils.exists(folder) then
        for path in LrFileUtils.files(folder) do
            local stock = LrPathUtils.extension(path) == 'json' and readProfile(path)
            if stock and stock.id then
                result.byId[stock.id] = stock
                table.insert(stock.stage == 'printing' and result.papers or result.films, stock)
            end
        end
        loaded = result
    end
    local function byName(a, b) return a.name < b.name end
    table.sort(result.films, byName)
    table.sort(result.papers, byName)
    return result
end

function Stocks.get(id)
    return load().byId[id]
end

--- The developing times, in minutes, a stock was measured at. Often there is just one, or none.
function Stocks.developmentTimes(id)
    local stock = id and Stocks.get(id)
    if not stock then return {} end
    if not stock.times then
        stock.times = {}
        local list = LrFileUtils.readFile(stock.path):match('"development_time"%s*:%s*%[([^%]]*)%]') or ''
        for time in list:gmatch('[%d.]+') do table.insert(stock.times, tonumber(time)) end
    end
    return stock.times
end

--- The print stock a film will really use, or nil when the film itself is scanned.
-- Slide film is already a positive, so it is never printed on negative paper.
function Stocks.resolvePaper(filmId, paper)
    local film = Stocks.get(filmId)
    if not film then error('Unknown film stock: ' .. tostring(filmId)) end
    if film.positive or paper == Stocks.SCAN then return nil end
    if paper ~= Stocks.AUTO then
        if not Stocks.get(paper) then error('Unknown paper: ' .. tostring(paper)) end
        return paper
    end
    return film.targetPrint or (film.bw and BW_PRINT) or nil
end

function Stocks.describe(filmId, paper)
    local film = Stocks.get(filmId)
    if not film then return tostring(filmId) end
    local print = Stocks.resolvePaper(filmId, paper)
    return film.name .. (print and (' on ' .. Stocks.get(print).name) or ', scanned')
end

function Stocks.filmItems()
    local groups = {
        { function(f) return not f.positive and not f.bw and not f.cine end, '' },
        { function(f) return f.positive and not f.bw end, ' (slide)' },
        { function(f) return not f.positive and not f.bw and f.cine end, ' (cine)' },
        { function(f) return f.bw end, ' (B&W)' },
    }
    local items = {}
    for _, group in ipairs(groups) do
        if #items > 0 then items[#items + 1] = { separator = true } end
        for _, film in ipairs(load().films) do
            if group[1](film) then
                items[#items + 1] = { title = film.name .. group[2], value = film.id }
            end
        end
    end
    return items
end

function Stocks.paperItems()
    local items = {
        { title = 'Matched to the film', value = Stocks.AUTO },
        { title = 'None (scan the film)', value = Stocks.SCAN },
        { separator = true },
    }
    for _, paper in ipairs(load().papers) do
        items[#items + 1] = { title = paper.name, value = paper.id }
    end
    return items
end

return Stocks
