-- The "Film Simulation" step in the Export dialog.
--
-- Lightroom is asked for a 16-bit ProPhoto TIFF instead of the final format. That
-- render supplies the size and metadata and, unless the raw file is used, the
-- picture. The finished file is then written in the format the user chose.

local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrView = import 'LrView'

local Controls = require 'Controls'
local Engine = require 'Engine'
local Render = require 'Render'
local Settings = require 'Settings'
local Stocks = require 'Stocks'

local FORMATS = { JPEG = 'jpeg', TIFF = 'tiff', PNG = 'png' }
local SPACES = { sRGB = true, AdobeRGB = true, DisplayP3 = true, ProPhotoRGB = true, Rec2020 = true }

--- What stands in the way of this export, or nil.
local function obstacle(export)
    if not FORMATS[export.LR_format] then
        return 'The film simulation can write JPEG, TIFF and PNG files. Choose one of those formats.'
    elseif not SPACES[export.LR_export_colorSpace] then
        return 'The film simulation supports sRGB, Display P3, Adobe RGB, Rec. 2020 and ProPhoto RGB.'
    end
    return Engine.problem()
end

local function startDialog(props)
    local function check() props.LR_cantExportBecause = obstacle(props) end
    props:addObserver('LR_format', check)
    props:addObserver('LR_export_colorSpace', check)
    check()
end

local function sectionForFilterInDialog(f, props)
    return {
        title = 'Film Simulation (spektrafilm)',
        synopsis = LrView.bind {
            keys = { 'spk_film', 'spk_paper' },
            operation = function(_, values) return Stocks.describe(values.spk_film, values.spk_paper) end,
        },
        Controls.build(f, 'export'),
        f:static_text {
            title = 'With the raw file as source, export sharpening and watermarks are not applied. '
                .. 'HDR output and JPEG size limits are not supported.',
            width_in_chars = 60, height_in_lines = 2, wrap = true,
        },
    }
end

local function postProcessRenderedPhotos(_, filterContext)
    local export = filterContext.propertyTable
    local problem = obstacle(export)
    if problem then LrDialogs.message('Film simulation skipped', problem, 'critical') end
    local settings = Settings.snapshot(export)
    local options = {
        format = FORMATS[export.LR_format],
        space = export.LR_export_colorSpace,
        bits = export.LR_export_bitDepth == 8 and 8 or 16,
        quality = export.LR_jpeg_quality or 0.9,
        resized = export.LR_size_doConstrain == true,
    }

    local ok, message = Render.withWorkFolder(function(folder)
        local count = 0
        local renditions = filterContext:renditions {
            filterSettings = function(rendition, upstream)
                if rendition.photo:getRawMetadata('fileFormat') == 'VIDEO' then return rendition.destinationPath end
                upstream.LR_format = 'TIFF'
                upstream.LR_tiff_compressionMethod = 'compressionMethod_None'
                upstream.LR_tiff_preserveTransparency = false
                upstream.LR_export_bitDepth = 16
                upstream.LR_export_colorSpace = 'ProPhotoRGB'
                upstream.LR_enableHDRDisplay = false
                if upstream.LR_embeddedMetadataOption == 'all' then
                    -- Develop settings describe Lightroom's picture, not this one.
                    upstream.LR_embeddedMetadataOption = 'allExceptCameraRawInfo'
                end
                count = count + 1
                return LrPathUtils.child(folder, 'lightroom-' .. count .. '.tif')
            end,
        }
        for source, target in renditions do
            local rendered, path = source:waitForRender()
            if not rendered then
                target:renditionIsDone(false, path)
            elseif problem then
                target:renditionIsDone(false, problem)
            elseif target.photo:getRawMetadata('fileFormat') == 'VIDEO' then
                target:renditionIsDone(true)
            else
                local done, reason = Render.withWorkFolder(function(own)
                    Render.forExport(target.photo, settings, own, path, target.destinationPath, options)
                end)
                target:renditionIsDone(done, not done and tostring(reason) or nil)
                LrFileUtils.delete(path)
            end
        end
    end)
    if not ok then error(message, 0) end
end

return {
    exportPresetFields = Settings.exportPresetFields(),
    startDialog = startDialog,
    sectionForFilterInDialog = sectionForFilterInDialog,
    postProcessRenderedPhotos = postProcessRenderedPhotos,
}
