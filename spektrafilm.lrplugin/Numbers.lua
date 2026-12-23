-- Reading and showing numbers in text fields. Lightroom's own conversion accepts only
-- the system's decimal separator; these fields take a point or a comma everywhere.

local Numbers = {}

--- The number written in `text`, or nil.
function Numbers.parse(text)
    local plain = tostring(text):gsub('%s', ''):gsub('\226\136\146', '-'):gsub('^%+', '')     -- U+2212 minus
    if not plain:match('^%-?%d*[.,]?%d*$') or not plain:find('%d') then return nil end
    return tonumber((plain:gsub(',', '.')))
end

function Numbers.format(value, digits)
    local text = string.format('%.' .. digits .. 'f', value)
    return (text:gsub('^%-(0%.?0*)$', '%1'))    -- no "-0.00"
end

--- The conversion callbacks for an edit_field holding a number from low to high.
-- Out-of-range entries become the nearest allowed value.
function Numbers.field(low, high, digits)
    local shown = low
    return {
        value_to_string = function(_, value)
            local number = Numbers.parse(value)
            if not number then return tostring(value) end
            shown = number
            return Numbers.format(number, digits)
        end,
        string_to_value = function(_, text)
            local number = Numbers.parse(text)
            return number and math.max(low, math.min(high, number)) or text
        end,
        validate = function(_, value)
            local number = Numbers.parse(value)
            if number then return true, math.max(low, math.min(high, number)) end
            return false, shown, 'Type a number from ' .. Numbers.format(low, digits)
                .. ' to ' .. Numbers.format(high, digits) .. '.'
        end,
    }
end

return Numbers
