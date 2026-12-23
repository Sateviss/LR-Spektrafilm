-- Render a set of photos into the catalog, with progress and a summary of failures.

local LrDialogs = import 'LrDialogs'
local LrProgressScope = import 'LrProgressScope'

local Render = require 'Render'
local Stocks = require 'Stocks'

local Batch = {}

function Batch.stills(photos)
    local stills = {}
    for _, photo in ipairs(photos) do
        if photo:getRawMetadata('fileFormat') ~= 'VIDEO' then stills[#stills + 1] = photo end
    end
    return stills
end

function Batch.run(context, photos, settings)
    local progress = LrProgressScope {
        title = 'Film simulation: ' .. Stocks.describe(settings.spk_film, settings.spk_paper),
        functionContext = context,
    }
    progress:setCancelable(true)

    local failures, done = {}, 0
    for index, photo in ipairs(photos) do
        if progress:isCanceled() then break end
        local name = photo:getFormattedMetadata('fileName')
        progress:setPortionComplete(index - 1, #photos)
        progress:setCaption(name)
        local ok, message = Render.withWorkFolder(function(folder)
            local path, crop = Render.toNewFile(photo, settings, folder)
            Render.addToCatalog(path, photo, crop)
        end)
        if ok then
            done = done + 1
        else
            failures[#failures + 1] = name .. ': ' .. tostring(message)
        end
    end
    progress:done()

    if #failures > 0 then
        LrDialogs.message(
            string.format('%d of %d photos could not be simulated', #failures, #photos),
            table.concat(failures, '\n\n', 1, math.min(#failures, 5)), 'critical')
    elseif done > 0 then
        LrDialogs.showBezel(done == 1 and 'Film simulation added' or (done .. ' film simulations added'))
    end
end

return Batch
