-- The simulation's settings, and their translation to the engine's parameter file.

local Numbers = require 'Numbers'
local Parameters = require 'Parameters'
local Stocks = require 'Stocks'

local Settings = {}

Settings.defaults = {}
Parameters.each(function(control) Settings.defaults[control.key] = control.default end)

--- Copy the known settings out of a property table or preferences, filling gaps.
function Settings.snapshot(source)
    local copy = {}
    for key, default in pairs(Settings.defaults) do
        local value = source[key]
        if value == nil then value = default end
        copy[key] = value
    end
    return copy
end

function Settings.store(target, settings)
    for key in pairs(Settings.defaults) do
        target[key] = settings[key]
    end
end

function Settings.exportPresetFields()
    local fields = {}
    for key, default in pairs(Settings.defaults) do
        fields[#fields + 1] = { key = key, default = default }
    end
    return fields
end

--- A value as the interface shows it, or nil for a menu entry that is not on offer.
local function shown(control, value, settings)
    if control.low then return Numbers.format(value, control.digits) end
    if not control.items then return value and 'on' or 'off' end
    local items = type(control.items) == 'function' and control.items(settings) or control.items
    for _, item in ipairs(items) do
        if item.value == value then return item.title end
    end
    return nil
end

--- One line for people: the film, the paper, and every setting that was changed.
function Settings.describe(settings)
    local parts = { 'Film simulation: ' .. Stocks.describe(settings.spk_film, settings.spk_paper) }
    -- Named above, or said by the file itself.
    local known = { spk_film = true, spk_paper = true, spk_space = true }
    for _, tab in ipairs(Parameters.tabs) do
        for _, section in ipairs(tab.sections) do
            local changes = {}
            for _, control in ipairs(section.controls) do
                local value = settings[control.key]
                if value ~= control.default and not known[control.key] and Parameters.applies(control, settings) then
                    local text = shown(control, value, settings)
                    if text then changes[#changes + 1] = control.title .. ' ' .. text end
                end
            end
            if #changes > 0 then parts[#parts + 1] = section.title .. ': ' .. table.concat(changes, ', ') end
        end
    end
    if #parts == 1 then parts[2] = 'Standard settings' end
    return table.concat(parts, '. ') .. '.'
end

--- Set a value in nested tables: 'a.b.1' is t.a.b[1].
local function assign(target, path, value)
    local parent, last = target, nil
    for name in path:gmatch('[^.]+') do
        if last then
            parent[last] = parent[last] or {}
            parent = parent[last]
        end
        last = tonumber(name) or name
    end
    parent[last] = value
end

--- Engine parameters.
-- frame.scale:       working size relative to the input file
-- frame.formatShare: how much of the film frame's long side the input covers
-- frame.inputSpace:  engine name of the input's primaries
-- frame.outputSpace: engine name of the output primaries
function Settings.engineParams(s, frame)
    local params = {}
    local printCurvesChanged = false
    Parameters.each(function(control)
        if not control.path then return end
        local value = s[control.key]
        if control.convert then value = control.convert(value, s) end
        local paths = type(control.path) == 'table' and control.path or { control.path }
        for _, path in ipairs(paths) do
            assign(params, path, value)
            if path:find('density_curves_morph', 1, true) and s[control.key] ~= control.default then
                printCurvesChanged = true
            end
        end
    end)

    assign(params, 'print_render.density_curves_morph.active', printCurvesChanged)
    assign(params, 'camera.diffusion_filter.active', s.spk_diffusion ~= 'none')
    assign(params, 'enlarger.diffusion_filter.active', s.spk_printDiffusion ~= 'none')
    assign(params, 'camera.film_format_mm', s.spk_format * frame.formatShare)
    assign(params, 'io.input_color_space', frame.inputSpace)     -- the engine overrides this for raw files
    assign(params, 'io.output_color_space', frame.outputSpace)
    assign(params, 'io.upscale_factor', frame.scale)
    assign(params, 'settings.use_enlarger_lut', true)
    assign(params, 'settings.use_scanner_lut', true)
    return params
end

return Settings
