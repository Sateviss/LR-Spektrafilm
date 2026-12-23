-- From a catalog photo to a simulated image.

local LrApplication = import 'LrApplication'
local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local Engine = require 'Engine'
local Json = require 'Json'
local Settings = require 'Settings'
local Stocks = require 'Stocks'

local Render = {}

-- Lightroom names an orientation by where the stored image's top-left and
-- top-right corners end up (A top left, then clockwise). Values are EXIF's.
local ORIENTATIONS = { AB = 1, BA = 2, CD = 3, DC = 4, AD = 5, BC = 6, CB = 7, DA = 8 }

local RAW_FORMATS = { RAW = true, DNG = true }

function Render.isRaw(photo)
    return RAW_FORMATS[photo:getRawMetadata('fileFormat')] == true
end

function Render.usesRaw(photo, settings)
    return settings.spk_source == 'raw' and Render.isRaw(photo)
end

--- A private folder for one job's intermediate files.
function Render.makeWorkFolder()
    local base = LrPathUtils.child(LrPathUtils.getStandardFilePath('temp'), 'spektrafilm')
    local folder = LrFileUtils.chooseUniqueFileName(base)
    LrFileUtils.createAllDirectories(folder)
    return folder
end

--- Lightroom's own render as a 16-bit ProPhoto TIFF, all edits and metadata applied.
local function lightroomRender(photo, folder, longEdge)
    local session = LrExportSession {
        photosToExport = { photo },
        exportSettings = {
            LR_export_destinationType = 'specificFolder',
            LR_export_destinationPathPrefix = folder,
            LR_export_useSubfolder = false,
            LR_collisionHandling = 'rename',
            LR_reimportExportedPhoto = false,
            LR_renamingTokensOn = false,
            LR_format = 'TIFF',
            LR_tiff_compressionMethod = 'compressionMethod_None',
            LR_export_bitDepth = 16,
            LR_export_colorSpace = 'ProPhotoRGB',
            LR_enableHDRDisplay = false,
            LR_size_doConstrain = longEdge ~= nil,
            LR_size_resizeType = 'longEdge',
            LR_size_maxWidth = longEdge,
            LR_size_maxHeight = longEdge,
            LR_size_units = 'pixels',
            LR_size_doNotEnlarge = true,
            LR_outputSharpeningOn = false,
            LR_useWatermark = false,
            LR_embeddedMetadataOption = 'allExceptCameraRawInfo',
            LR_metadata_keywordOptions = 'lightroomHierarchical',
            LR_removeFaceMetadata = false,
            LR_removeLocationMetadata = false,
            LR_includeVideoFiles = false,
        },
    }
    for _, rendition in session:renditions() do
        local ok, result = rendition:waitForRender()
        if not ok then error('Lightroom could not render the photo: ' .. tostring(result), 0) end
        return result
    end
    error('Lightroom rendered nothing for this photo.', 0)
end

--- The crop as stored in develop settings, or nil when the full frame is used.
function Render.cropOf(develop)
    local crop = {
        left = develop.CropLeft or 0, top = develop.CropTop or 0,
        right = develop.CropRight or 1, bottom = develop.CropBottom or 1,
        angle = develop.CropAngle or 0,
    }
    if crop.left == 0 and crop.top == 0 and crop.right == 1 and crop.bottom == 1 and crop.angle == 0 then
        return nil
    end
    return crop
end

local function orientationOf(develop)
    return ORIENTATIONS[develop.orientation or 'AB'] or 1
end

local function longSide(dimensions)
    return math.max(dimensions.width, dimensions.height)
end

--- Describe the original raw file as engine input.
local function rawInput(photo)
    if not photo:checkPhotoAvailability() then
        error('The original raw file is offline. Connect its drive, or use the Lightroom edit as the source.', 0)
    end
    local develop = photo:getDevelopSettings()
    return {
        path = photo:getRawMetadata('path'),
        space = 'sRGB',
        longSide = longSide(photo:getRawMetadata('dimensions')),
        share = 1,
        formatShare = 1,
        orientation = orientationOf(develop),
        crop = Render.cropOf(develop),
    }
end

--- Describe a Lightroom render as engine input. It is already upright and cropped,
-- so it covers only part of the film frame: that keeps the grain's size honest.
local function editInput(photo, renderPath, folder, renderedLongSide)
    local linear = LrPathUtils.child(folder, 'linear.tif')
    Engine.linearize(renderPath, linear)
    local croppedLongSide = longSide(photo:getRawMetadata('croppedDimensions'))
    local rendered = math.min(renderedLongSide or croppedLongSide, croppedLongSide)
    return {
        path = linear,
        space = 'ProPhoto RGB',
        longSide = rendered,
        share = rendered / croppedLongSide,     -- of the full-size picture's length
        formatShare = math.min(1, croppedLongSide / longSide(photo:getRawMetadata('dimensions'))),
        orientation = 1,
        crop = nil,
    }
end

--- How much to resize a photo so that what its crop leaves is at least `size` pixels long.
local function scaleTo(size, input)
    local shown = 1
    if input.crop then
        shown = math.max(0.05, math.min(input.crop.right - input.crop.left, input.crop.bottom - input.crop.top))
    end
    return math.min(1, size / (input.longSide * shown))
end

--- A small copy of a raw file. Reading and resizing the file is most of the work of
-- simulating it at a small size, so this pays off from the second time on.
local function shrunk(input, folder, size)
    local scale = scaleTo(size, input)
    if scale == 1 then return input end
    local small = LrPathUtils.child(folder, 'small.tif')
    Engine.shrinkRaw(input.path, small, scale)
    local copy = {}
    for key, value in pairs(input) do copy[key] = value end
    copy.path, copy.longSide = small, math.floor(input.longSide * scale + 0.5)
    copy.share = copy.longSide / input.longSide
    return copy
end

--- Prepare a photo for previews: at about longEdge pixels, or at full size without it.
function Render.preparePreview(photo, settings, folder, longEdge)
    if Render.usesRaw(photo, settings) then
        local input = rawInput(photo)
        return longEdge and shrunk(input, folder, longEdge) or input
    end
    return editInput(photo, lightroomRender(photo, folder, longEdge), folder, longEdge)
end

local function cropOption(crop)
    return { 'crop', string.format('%.8f,%.8f,%.8f,%.8f,%.8f',
        crop.left, crop.top, crop.right, crop.bottom, crop.angle) }
end

--- What the helper notes in a finished file: a line for people, and details for programs.
local function recordOption(settings, folder)
    local paper = Stocks.resolvePaper(settings.spk_film, settings.spk_paper)
    local path = LrPathUtils.child(folder, 'record.txt')
    local file = assert(io.open(path, 'wb'))
    file:write('Comment=', Settings.describe(settings), '\n',
        'Film=', Stocks.get(settings.spk_film).name, '\n',
        'Paper=', paper and Stocks.get(paper).name or 'None', '\n',
        'Engine=', Engine.version, '\n',
        'Settings=', Json.encode(settings), '\n')
    file:close()
    return { 'record', path }
end

local function simulate(input, settings, spaceName, folder, scale)
    local output = LrPathUtils.child(folder, 'simulated.tif')
    local space = Engine.outputSpaces[spaceName]
    Engine.simulate(input.path, output, settings, {
        scale = scale, formatShare = input.formatShare, inputSpace = input.space, outputSpace = space.engine,
    })
    return output, { { 'assign', space.helper } }
end

--- Simulate for a preview: always fast, and in the final output space, because the
-- engine fits colours into whichever gamut it is given.
local function simulateForPreview(input, settings, folder, scale)
    local quick = {}
    for key, value in pairs(settings) do quick[key] = value end
    quick.spk_precision = 'fast'
    return simulate(input, quick, settings.spk_space, folder, scale)
end

--- Render a JPEG of the whole picture, fitted to a width x height box. Returns its scale:
-- 1 when a pixel of the box is a pixel of the full-size picture.
function Render.preview(input, settings, folder, output, width, height)
    local scale = scaleTo(math.max(width, height), input)
    local simulated, options = simulateForPreview(input, settings, folder, scale)
    if input.crop then options[#options + 1] = cropOption(input.crop) end
    options[#options + 1] = { 'orientation', input.orientation }
    options[#options + 1] = { 'fit', width .. 'x' .. height }
    options[#options + 1] = { 'space', 'sRGB' }
    options[#options + 1] = { 'format', 'jpeg' }
    return Engine.finish(simulated, output, options, LrPathUtils.child(folder, 'finish.log')) * scale * input.share
end

--- Simulate at full size, for any number of Render.view and Render.drag calls.
function Render.prepareViews(input, settings, folder)
    local simulated, options = simulateForPreview(input, settings, folder, 1)
    if input.crop then options[#options + 1] = cropOption(input.crop) end
    options[#options + 1] = { 'orientation', input.orientation }
    return { path = simulated, options = options }
end

--- The helper's options for looking at a prepared picture: `zoom` is 1 for pixel for pixel,
-- and x and y, from 0 to 1, are the place in the middle of a width x height box.
local function viewOptions(prepared, view, width, height)
    local options = {
        { 'box', width .. 'x' .. height },
        { 'zoom', string.format('%.8f', view.zoom) },
        { 'centre', string.format('%.8f,%.8f', view.x, view.y) },
    }
    for _, option in ipairs(prepared.options) do options[#options + 1] = option end
    return options
end

--- Render a JPEG of part of a prepared picture.
function Render.view(prepared, view, folder, output, width, height)
    Engine.view(prepared.path, output, viewOptions(prepared, view, width, height),
        LrPathUtils.child(folder, 'view.log'))
end

--- Move a prepared picture with the mouse; see Engine.drag. `density` is the box's pixels
-- per screen point, and the frames have a pixel for every `coarseness` pixels of the box.
function Render.drag(prepared, view, folder, frames, width, height, density, coarseness)
    local options = viewOptions(prepared, view, width, height)
    options[#options + 1] = { 'density', density }
    options[#options + 1] = { 'coarseness', coarseness }
    return Engine.drag(prepared.path, frames, options, LrPathUtils.child(folder, 'drag.log'))
end

--- Full-size simulation written next to the original. Returns the new file and the
-- crop still to be applied: it stays adjustable in Lightroom instead of being baked in.
function Render.toNewFile(photo, settings, folder)
    local input, metadata
    if Render.usesRaw(photo, settings) then
        input = rawInput(photo)
        metadata = lightroomRender(photo, folder, 64)
    else
        metadata = lightroomRender(photo, folder, nil)
        input = editInput(photo, metadata, folder, nil)
    end

    local simulated, options = simulate(input, settings, settings.spk_space, folder, 1)
    options[#options + 1] = { 'orientation', input.orientation }
    options[#options + 1] = { 'bake', 0 }
    options[#options + 1] = { 'meta', metadata }
    options[#options + 1] = recordOption(settings, folder)
    options[#options + 1] = { 'format', 'tiff' }

    local original = photo:getRawMetadata('path')
    local name = LrPathUtils.removeExtension(LrPathUtils.leafName(original))
        .. '-' .. settings.spk_film:gsub('_', '-') .. '.tif'
    local output = LrFileUtils.chooseUniqueFileName(LrPathUtils.child(LrPathUtils.parent(original), name))
    Engine.finish(simulated, output, options, LrPathUtils.child(folder, 'finish.log'))
    return output, input.crop
end

--- Import a finished file and stack it on its original.
function Render.addToCatalog(path, original, crop)
    local catalog = LrApplication.activeCatalog()
    local added
    local function write(title, action)
        local status = catalog:withWriteAccessDo(title, action, { timeout = 60 })
        if status ~= 'executed' then error('The catalog is busy; ' .. path .. ' was not imported.', 0) end
    end
    write('Add film simulation', function()
        added = catalog:addPhoto(path, original, 'above')
    end)
    if crop then
        write('Crop film simulation', function()
            added:applyDevelopSettings {
                CropLeft = crop.left, CropTop = crop.top, CropRight = crop.right,
                CropBottom = crop.bottom, CropAngle = crop.angle,
            }
        end)
    end
    return added
end

--- Simulate for the Export dialog's film step: `rendered` is Lightroom's own output
-- (16-bit ProPhoto TIFF), `output` the file the user asked for.
-- options: format, bits, quality, space, resized
function Render.forExport(photo, settings, folder, rendered, output, options)
    local input
    if Render.usesRaw(photo, settings) then
        input = rawInput(photo)
    else
        input = editInput(photo, rendered, folder, nil)
    end

    local spaceName = options.space == 'sRGB' and 'sRGB' or 'ProPhotoRGB'
    local simulated, finish = simulate(input, settings, spaceName, folder, 1)
    if input.crop then finish[#finish + 1] = cropOption(input.crop) end
    finish[#finish + 1] = { 'orientation', input.orientation }
    if options.resized then finish[#finish + 1] = { 'match', rendered } end
    finish[#finish + 1] = { 'meta', rendered }
    finish[#finish + 1] = recordOption(settings, folder)
    finish[#finish + 1] = { 'space', options.space }
    finish[#finish + 1] = { 'format', options.format }
    finish[#finish + 1] = { 'bits', options.bits }
    finish[#finish + 1] = { 'quality', options.quality }
    Engine.finish(simulated, output, finish, LrPathUtils.child(folder, 'finish.log'))
end

--- Run `action` with a private folder that is removed afterwards, whatever happens.
-- Returns true, or false and the error.
function Render.withWorkFolder(action)
    local folder = Render.makeWorkFolder()
    local ok, message = LrTasks.pcall(action, folder)
    LrFileUtils.delete(folder)
    return ok, message
end

return Render
