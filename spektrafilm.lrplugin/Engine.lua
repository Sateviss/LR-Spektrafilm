-- Runs the two command-line programs in the bundle: the spektrafilm engine and
-- the spektra-image helper. Must be called from an LrTasks task.

local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'
local LrTasks = import 'LrTasks'

local Json = require 'Json'
local Settings = require 'Settings'
local Stocks = require 'Stocks'

local Engine = { version = 'spektrafilm-rs 0.1.2' }

local function inBundle(...)
    local path = _PLUGIN.path
    for _, name in ipairs { ... } do path = LrPathUtils.child(path, name) end
    return path
end

local PLATFORM = WIN_ENV and 'win' or 'mac'
local EXE = WIN_ENV and '.exe' or ''

local HELPER = inBundle('bin', PLATFORM, 'spektra-image' .. EXE)
local DATA = inBundle('engine', 'data')
local BINARIES = {
    fast = { path = inBundle('engine', PLATFORM, 'spektrafilm' .. EXE), backend = 'wgpu' },
    reference = { path = inBundle('engine', PLATFORM, 'spektrafilm-f64' .. EXE), backend = 'cpu' },
}

-- Output primaries -> the engine's name for them, and the helper's name for what
-- comes out: the engine applies the sRGB curve whatever the primaries.
Engine.outputSpaces = {
    sRGB = { engine = 'sRGB', helper = 'sRGB' },
    ProPhotoRGB = { engine = 'ProPhoto RGB', helper = 'ProPhotoRGB-sRGBcurve' },
}

--- Build a shell command that sets `environment`, runs `words` and logs all output.
-- `windows` selects cmd.exe syntax over sh.
function Engine.shellCommand(words, environment, logPath, windows)
    local function quote(text)
        text = tostring(text)
        if not windows then return "'" .. text:gsub("'", "'\\''") .. "'" end
        -- Windows file names cannot contain quotes, and nothing else passed here does.
        if text:find('"', 1, true) then error('Cannot pass a quotation mark to a program: ' .. text, 0) end
        return '"' .. text .. '"'
    end

    local parts = {}
    for _, assignment in ipairs(environment) do
        parts[#parts + 1] = windows and ('set ' .. quote(assignment) .. ' &&') or quote(assignment)
    end
    if not windows and #parts > 0 then table.insert(parts, 1, '/usr/bin/env') end
    for _, word in ipairs(words) do parts[#parts + 1] = quote(word) end
    local command = table.concat(parts, ' ') .. ' > ' .. quote(logPath) .. ' 2>&1'
    -- cmd.exe strips the outermost pair of quotes from what it is given.
    return windows and '"' .. command .. '"' or command
end

--- Run a program and return what it printed. Raises its last lines if it fails.
local function run(label, words, environment, logPath)
    local status = LrTasks.execute(Engine.shellCommand(words, environment, logPath, WIN_ENV))
    local log = LrFileUtils.exists(logPath) and LrFileUtils.readFile(logPath) or ''
    log = log:gsub('%s+$', '')
    if status ~= 0 then
        error(label .. ' failed.\n' .. (log == '' and 'It gave no reason.' or log:sub(-600)), 0)
    end
    return log
end

--- nil when everything is in place, otherwise what is missing.
function Engine.problem()
    for _, path in ipairs { HELPER, BINARIES.fast.path, BINARIES.reference.path, DATA } do
        if not LrFileUtils.exists(path) then
            return 'Part of the plug-in is missing:\n' .. path .. '\nSee the README for how to install it.'
        end
    end
    return nil
end

--- Without a paper, the film itself is scanned.
local function process(label, binary, input, output, film, paper, params, environment)
    local paramsPath = output .. '.json'
    local file = assert(io.open(paramsPath, 'wb'))
    file:write(Json.encode(params))
    file:close()

    local words = {
        binary, 'process', input, '--output', output,
        '--film', film, '--params', paramsPath, '--data-dir', DATA,
    }
    if paper then
        words[#words + 1] = '--paper'
        words[#words + 1] = paper
    else
        words[#words + 1] = '--scan-film'
    end
    environment[#environment + 1] = 'RUST_LOG=error'
    run(label, words, environment, output .. '.log')
end

function Engine.simulate(input, output, settings, frame)
    local binary = BINARIES[settings.spk_precision]
    process('The film simulation', binary.path, input, output,
        settings.spk_film, Stocks.resolvePaper(settings.spk_film, settings.spk_paper),
        Settings.engineParams(settings, frame), { 'SPEKTRAFILM_BACKEND=' .. binary.backend })
end

--- options: ordered list of { name, value } pairs.
local function helper(label, command, options, logPath)
    local words = { HELPER, command }
    for _, option in ipairs(options) do
        words[#words + 1] = '--' .. option[1]
        words[#words + 1] = option[2]
    end
    return run(label, words, {}, logPath)
end

function Engine.linearize(input, output)
    helper('Preparing the photo', 'linearize',
        { { 'in', input }, { 'out', output } }, output .. '.log')
end

--- Save a raw file's picture, resized by `scale`, as linear light with sRGB primaries: the
-- same pixels the engine would work on. It reads and resizes raw files but cannot save them.
-- What it can save, for debugging and only on the CPU, is the exposure on film. By Mallett's
-- method, and with nothing blurring it, that is a matrix times the picture, which the helper
-- undoes.
function Engine.shrinkRaw(input, output, scale)
    local function expose(picture, name, size)
        local result = { picture = output .. name .. '.tif', exposure = output .. name .. '.exposure' }
        process('Reading the raw file', BINARIES.fast.path, picture, result.picture, Settings.defaults.spk_film, nil, {
            camera = { auto_exposure = false },
            film_render = { halation = { active = false } },
            settings = { rgb_to_raw_method = 'mallett2019' },
            io = { input_color_space = 'sRGB', upscale_factor = size },
        }, { 'SPEKTRAFILM_BACKEND=cpu', 'SPEKTRAFILM_DUMP_FILM_LOG_RAW=' .. result.exposure })
        return result
    end
    local primaries = output .. '.primaries.tif'
    helper('Reading the raw file', 'primaries', { { 'out', primaries } }, output .. '.log')
    local colours, photo = expose(primaries, '.colours', 1), expose(input, '.photo', scale)
    helper('Reading the raw file', 'unexpose', {
        { 'in', photo.exposure }, { 'like', photo.picture }, { 'primaries', colours.exposure }, { 'out', output },
    }, output .. '.log')
end

local function withFiles(input, output, options)
    local all = { { 'in', input }, { 'out', output } }
    for _, option in ipairs(options) do all[#all + 1] = option end
    return all
end

--- With a 'fit' option, returns the scale at which the picture fits.
function Engine.finish(input, output, options, logPath)
    return tonumber(helper('Saving the result', 'finish', withFiles(input, output, options), logPath))
end

--- Save part of a picture, for looking at.
function Engine.view(input, output, options, logPath)
    helper('Showing the photo', 'view', withFiles(input, output, options), logPath)
end

--- Follow the mouse until its button is released, writing frames <output>1.jpg and up.
-- Each waits for the one two before it to be deleted. Returns the centre the picture was
-- left at, as fractions, or nothing if it was not moved.
function Engine.drag(input, output, options, logPath)
    local x, y = helper('Moving the photo', 'drag', withFiles(input, output, options), logPath):match('^(%S+) (%S+)$')
    return tonumber(x), tonumber(y)
end

return Engine
