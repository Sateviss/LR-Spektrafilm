-- Draws the controls listed in Parameters, for the dialog and the Export dialog section.

local LrView = import 'LrView'

local Numbers = require 'Numbers'
local Parameters = require 'Parameters'

local Controls = {}

local bind = LrView.bind
local LABEL = LrView.share 'spk_label'

--- A binding that is true while everything the control needs is in place.
local function enabled(control)
    local needs = control.needs or {}
    if #needs == 0 then return true end
    local keys, seen = {}, {}
    for _, name in ipairs(needs) do
        for _, key in ipairs(Parameters.conditions[name].keys) do
            if not seen[key] then
                seen[key] = true
                keys[#keys + 1] = key
            end
        end
    end
    return bind {
        keys = keys,
        operation = function(_, values) return Parameters.applies(control, values) end,
    }
end

local function row(f, title, tip, ...)
    return f:row {
        spacing = f:label_spacing(), fill_horizontal = 1,
        f:static_text { title = title, tooltip = tip, width = LABEL, alignment = 'right' },
        ...
    }
end

--- A slider with a number field for the property `key`.
function Controls.slider(f, control, isEnabled)
    local numbers = Numbers.field(control.low, control.high, control.digits)
    return row(f, control.title, control.tip,
        f:slider {
            value = bind(control.key), min = control.low, max = control.high, integral = control.digits == 0,
            width = 220, tooltip = control.tip, enabled = isEnabled,
        },
        f:edit_field {
            value = bind(control.key), width_in_digits = 7, immediate = false, enabled = isEnabled,
            value_to_string = numbers.value_to_string,
            string_to_value = numbers.string_to_value,
            validate = numbers.validate,
        })
end

local function menuItems(control)
    if type(control.items) ~= 'function' then return control.items end
    if not control.follows then return control.items() end
    return bind {
        keys = control.follows,
        operation = function(_, values) return control.items(values) end,
    }
end

local function draw(f, control)
    local isEnabled = enabled(control)
    if control.low then
        return Controls.slider(f, control, isEnabled)
    elseif control.items then
        return row(f, control.title, control.tip, f:popup_menu {
            value = bind(control.key), items = menuItems(control), tooltip = control.tip,
            enabled = isEnabled, fill_horizontal = 1,
        })
    end
    return row(f, '', nil, f:checkbox {
        title = control.title, value = bind(control.key), tooltip = control.tip, enabled = isEnabled,
    })
end

--- The picture whose file is in the property `key`, which on a Mac calls `action` when the mouse
-- goes down on it. Lightroom reports that for text but not for pictures, so an empty text lies on top.
-- Windows fills empty text with the colour of the dialog, which would hide the picture, so there the
-- picture is on its own: whatever `action` does needs another control too.
function Controls.clickablePicture(f, key, width, height, tip, action)
    local picture = f:picture { value = bind(key), width = width, height = height }
    if WIN_ENV then return picture end
    local cover = f:static_text { title = '', width = width, height = height, tooltip = tip, mouse_down = action }
    return f:view { place = 'overlapping', picture, cover }
end

--- context: 'dialog' or 'export'
function Controls.build(f, context)
    local tabs = {}
    for _, tab in ipairs(Parameters.tabs) do
        local sections = { spacing = f:control_spacing(), margin = 8, fill_horizontal = 1 }
        for _, section in ipairs(tab.sections) do
            local box = { title = section.title, fill_horizontal = 1 }
            for _, control in ipairs(section.controls) do
                if not control.context or control.context == context then box[#box + 1] = draw(f, control) end
            end
            sections[#sections + 1] = f:group_box(box)
        end
        tabs[#tabs + 1] = f:tab_view_item {
            title = tab.title, identifier = tab.title, f:column(sections),
        }
    end
    return f:tab_view(tabs)
end

return Controls
