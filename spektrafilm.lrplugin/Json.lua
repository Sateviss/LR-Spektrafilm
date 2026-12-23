-- Just enough JSON to write the engine's parameter file: objects with string
-- keys, arrays, numbers, strings and booleans.

local Json = {}

local function quote(text)
    return '"' .. text:gsub('[%c"\\]', function(c)
        return string.format('\\u%04x', c:byte())
    end) .. '"'
end

function Json.encode(value)
    local kind = type(value)
    if kind == 'number' then
        return string.format('%.10g', value)
    elseif kind == 'boolean' then
        return tostring(value)
    elseif kind == 'string' then
        return quote(value)
    elseif kind ~= 'table' then
        error('cannot encode a ' .. kind .. ' as JSON')
    end

    local parts = {}
    if #value > 0 then
        for _, item in ipairs(value) do
            parts[#parts + 1] = Json.encode(item)
        end
        return '[' .. table.concat(parts, ',') .. ']'
    end
    for key, item in pairs(value) do
        parts[#parts + 1] = quote(key) .. ':' .. Json.encode(item)
    end
    table.sort(parts)
    return '{' .. table.concat(parts, ',') .. '}'
end

return Json
