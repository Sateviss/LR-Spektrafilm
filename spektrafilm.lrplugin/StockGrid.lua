-- A tab of small pictures: the photo on every film, or on every paper. Clicking one chooses it.

local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'

local Controls = require 'Controls'
local Json = require 'Json'

local StockGrid = {}

local GAP = 8               -- between tiles, in screen points
local NAME_HEIGHT = 30      -- two small lines
local TOGETHER = 4          -- tiles drawn at once; more are hardly faster
local BLANK = LrPathUtils.child(_PLUGIN.path, 'blank.png')

--- The arrangement of `count` tiles in a width x height area that shows pictures of the given
-- shape (width / height) largest. Returns the columns, and a picture's width and height.
function StockGrid.layout(count, width, height, shape)
    local best, columns, across, down = 0, 1, 1, 1
    for try = 1, count do
        local rows = math.ceil(count / try)
        local w = math.floor((width - GAP * (try - 1)) / try)
        local h = math.floor((height - GAP * (rows - 1)) / rows) - NAME_HEIGHT
        local shown = math.min(w, h * shape)
        if shown > best then best, columns, across, down = shown, try, w, h end
    end
    return columns, across, down
end

--- options:
--   props, key      the property table, and the setting that the tiles choose
--   items           the stocks, as menu items
--   offered         function(settings): whether there is a choice to make
--   folder          for the pictures
--   width, height   the space for all tiles, in screen points
--   shape           the photo's width / height
--   density         pixels per screen point
--   suffix          the end of a picture's file name
function StockGrid.new(options)
    local grid, tiles, props, key = {}, {}, options.props, options.key
    for _, item in ipairs(options.items) do
        if item.value then
            local name = key .. '_' .. item.value
            tiles[#tiles + 1] = {
                title = item.title, value = item.value, image = 'tile_' .. name,
                folder = LrPathUtils.child(options.folder, name), count = 0,
            }
            props['tile_' .. name] = BLANK
        end
    end
    local columns, width, height = StockGrid.layout(#tiles, options.width, options.height, options.shape)

    local function show(tile, image)
        local previous = props[tile.image]
        props[tile.image] = image
        if previous ~= image and previous ~= BLANK then LrFileUtils.delete(previous) end
    end

    --- Draw the photo on every stock that is not up to date, a few at a time.
    -- `draw(settings, folder, image, width, height)` renders one, and `isCurrent()` turns false
    -- when the rest is no longer wanted. Returns whether all were drawn, and what went wrong.
    function grid.render(settings, draw, isCurrent)
        if not options.offered(settings) then
            for _, tile in ipairs(tiles) do
                tile.drawnFor = nil
                show(tile, BLANK)
            end
            return true
        end

        local function on(stock)
            local changed = {}
            for name, value in pairs(settings) do changed[name] = value end
            changed[key] = stock
            return changed
        end
        local others = Json.encode(on(nil))     -- the chosen stock makes no difference to a tile
        local running, failure = 0, nil
        local function drawTile(tile)
            tile.count = tile.count + 1
            local image = LrPathUtils.child(tile.folder, tile.count .. options.suffix)
            local ok, message = LrTasks.pcall(function()
                LrFileUtils.createAllDirectories(tile.folder)
                draw(on(tile.value), tile.folder, image, width * options.density, height * options.density)
            end)
            tile.drawnFor = others
            show(tile, ok and image or BLANK)
            if not ok then failure = failure or tile.title .. ': ' .. tostring(message) end
            running = running - 1
        end

        local complete = true
        for _, tile in ipairs(tiles) do
            if tile.drawnFor ~= others then
                while running >= TOGETHER do LrTasks.sleep(0.03) end
                if not isCurrent() then
                    complete = false
                    break
                end
                running = running + 1
                LrTasks.startAsyncTask(function() drawTile(tile) end)
            end
        end
        while running > 0 do LrTasks.sleep(0.03) end
        return complete, failure
    end

    function grid.view(f)
        local rows = { spacing = GAP, width = options.width, height = options.height }
        for i, tile in ipairs(tiles) do
            local tip = 'Click to choose ' .. tile.title .. '.'
            local function choose()
                if options.offered(props) then props[key] = tile.value end
                return true
            end
            local row = math.ceil(i / columns)
            rows[row] = rows[row] or { spacing = GAP }
            table.insert(rows[row], f:column {
                spacing = 0,
                Controls.clickablePicture(f, tile.image, width, height, tip, choose),
                f:static_text {
                    title = LrView.bind {
                        key = key,
                        transform = function(chosen) return (chosen == tile.value and '✓ ' or '') .. tile.title end,
                    },
                    font = '<system/small>', alignment = 'center', wrap = true,
                    width = width, height = NAME_HEIGHT, tooltip = tip, mouse_down = choose,
                },
            })
        end
        for i, row in ipairs(rows) do rows[i] = f:row(row) end
        return f:column(rows)
    end

    return grid
end

return StockGrid
