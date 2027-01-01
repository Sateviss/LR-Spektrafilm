-- Runs the plug-in's own modules against a small stand-in for Lightroom's SDK, with
-- the real engine and helper. Needs macOS and any Lua 5.1 or newer:
--
--   lua tests/test_plugin.lua [photo.raw]
--   lua tests/test_plugin.lua controls
--
-- With a raw file the raw path is exercised too; it is only read. `controls` instead
-- checks that every control changes the picture.

local root = arg[0]:match('^(.*)/tests/') or '.'
local plugin = root .. '/spektrafilm.lrplugin'
local onlyControls = arg[1] == 'controls'
local rawFile = not onlyControls and arg[1] or nil
package.path = plugin .. '/?.lua;' .. package.path
_PLUGIN = { path = plugin }
MAC_ENV, WIN_ENV = true, false

local function quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local function capture(command)
    local pipe = io.popen(command)
    local text = pipe:read('*a')
    pipe:close()
    return (text:gsub('%s+$', ''))
end
local function exists(path) local f = io.open(path, 'rb'); if f then f:close() end; return f ~= nil end

local temp = capture('mktemp -d')
local lightroomTiff = temp .. '/lightroom.tif'      -- what the fake Lightroom "renders"

local sdk = {
    LrPathUtils = {
        child = function(a, b) return a .. '/' .. b end,
        parent = function(p) return p:match('^(.*)/') end,
        leafName = function(p) return p:match('[^/]*$') end,
        extension = function(p) return p:match('%.([^./]*)$') end,
        removeExtension = function(p) return (p:gsub('%.[^./]*$', '')) end,
        getStandardFilePath = function() return temp end,
    },
    LrFileUtils = {
        exists = exists,
        readFile = function(p) local f = assert(io.open(p, 'rb')); local t = f:read('*a'); f:close(); return t end,
        delete = function(p) os.execute('rm -rf ' .. quote(p)) end,
        createAllDirectories = function(p) os.execute('mkdir -p ' .. quote(p)) end,
        chooseUniqueFileName = function(p)
            local stem, extension = p:match('^(.*)(%.[^./]*)$')
            if not stem then stem, extension = p, '' end
            local try, n = p, 1
            while exists(try) do try = stem .. '-' .. n .. extension; n = n + 1 end
            return try
        end,
        files = function(p) return capture('find ' .. quote(p) .. ' -maxdepth 1 -type f'):gmatch('[^\n]+') end,
    },
    LrTasks = {
        execute = function(command)
            local a, _, code = os.execute(command)
            return type(a) == 'number' and a or code
        end,
        pcall = pcall, yield = function() coroutine.yield() end,
    },
    LrApplication = {},
    -- Views are plain tables here, so that a test can walk them.
    LrView = {
        bind = function(what) return { binding = type(what) == 'table' and what or { key = what } } end,
        share = function(name) return name end,
    },
    LrExportSession = function(request)
        sdk_lastExport = request.exportSettings
        return { renditions = function()
            local given = false
            return function()
                if given then return nil end
                given = true
                return 1, { waitForRender = function() return true, lightroomTiff end }
            end
        end }
    end,
}
function import(name) return assert(sdk[name], 'unexpected import ' .. name) end

local Engine, Json, Numbers, Parameters = require 'Engine', require 'Json', require 'Numbers', require 'Parameters'
local Render, Settings, Stocks = require 'Render', require 'Settings', require 'Stocks'
local Controls, StockGrid = require 'Controls', require 'StockGrid'

local passed, failed = 0, 0
local function test(name, body)
    local ok, message = pcall(body)
    if ok then passed = passed + 1 else failed = failed + 1; print('FAIL ' .. name .. '\n     ' .. tostring(message)) end
end
local function same(got, want, what)
    if got ~= want then error((what or 'value') .. ': got ' .. tostring(got) .. ', want ' .. tostring(want), 2) end
end
local function property(path, key) return capture('sips -g ' .. key .. ' ' .. quote(path) .. ' | tail -1'):match(': (.*)$') end
local function with(changes)
    local s = Settings.snapshot(Settings.defaults)
    for k, v in pairs(changes or {}) do s[k] = v end
    return s
end
local function photo(path, format, develop, width, height, croppedWidth, croppedHeight)
    local raw = {
        path = path, fileFormat = format,
        dimensions = { width = width, height = height },
        croppedDimensions = { width = croppedWidth or width, height = croppedHeight or height },
    }
    return {
        getRawMetadata = function(_, key) assert(raw[key], key); return raw[key] end,
        getDevelopSettings = function() return develop or {} end,
        checkPhotoAvailability = function() return exists(path) end,
    }
end

-- A 600x400 ProPhoto gradient, with bright and dark patches, and Lightroom's profile.
do
    local pixels = {}
    for y = 0, 399 do
        for x = 0, 599 do
            local v = math.floor(x * 109)
            local w = math.floor(y * 100)
            local function b(n) return string.char(n % 256, math.floor(n / 256)) end
            if (math.floor(x / 60) + math.floor(y / 50)) % 5 == 0 then v, w = 65535, 65535
            elseif (math.floor(x / 60) + math.floor(y / 50)) % 5 == 2 then v, w = 900, 300 end
            pixels[#pixels + 1] = b(v) .. b(math.floor((v + w) / 2)) .. b(w)
        end
    end
    local data = table.concat(pixels)
    local function n(v, size) local t = {} for _ = 1, size do t[#t + 1] = string.char(v % 256); v = math.floor(v / 256) end return table.concat(t) end
    local tags = { { 256, 4, 1, 600 }, { 257, 4, 1, 400 }, { 258, 3, 1, 16 }, { 259, 3, 1, 1 }, { 262, 3, 1, 2 },
        { 273, 4, 1, 8 }, { 277, 3, 1, 3 }, { 278, 4, 1, 400 }, { 279, 4, 1, #data } }
    local out = { 'II*\0', n(8 + #data, 4), data, n(#tags, 2) }
    for _, t in ipairs(tags) do out[#out + 1] = n(t[1], 2) .. n(t[2], 2) .. n(t[3], 4) .. n(t[4], 4) end
    out[#out + 1] = n(0, 4)
    local f = assert(io.open(temp .. '/plain.tif', 'wb')); f:write(table.concat(out)); f:close()
    Engine.finish(temp .. '/plain.tif', lightroomTiff,
        { { 'assign', 'ProPhotoRGB' }, { 'format', 'tiff' } }, temp .. '/log')
end

local function readAll(path) local f = assert(io.open(path, 'rb')); local t = f:read('*a'); f:close(); return t end
local function finishTests()
    os.execute('rm -rf ' .. quote(temp))
    print(string.format('%d passed, %d failed', passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

if onlyControls then
    -- Collect the engine's commands and run them four at a time.
    local commands = {}
    local execute = sdk.LrTasks.execute
    sdk.LrTasks.execute = function(command) commands[#commands + 1] = command; return 0 end
    local linear = temp .. '/linear.tif'
    Engine.linearize(lightroomTiff, linear)
    local frame = { scale = 1, formatShare = 1, inputSpace = 'ProPhoto RGB', outputSpace = 'sRGB' }
    local count = 0
    local function render(settings)
        count = count + 1
        local out = temp .. '/c' .. count .. '.tif'
        Engine.simulate(linear, out, settings, frame)
        return out
    end

    -- Settings in which a control can have an effect, chosen by what it needs.
    local contexts = {
        filmTimes = { spk_film = 'kodak_doublex' }, printTimes = { spk_film = 'kodak_doublex' },
        lensFilter = { spk_diffusion = 'black_pro_mist' }, printFilter = { spk_printDiffusion = 'black_pro_mist' },
        whitePoint = { spk_whiteCorrection = true }, blackPoint = { spk_blackCorrection = true }, boost = { spk_boost = 3 },
    }
    local special = {
        spk_preflashYellow = { spk_preflash = 0.1 }, spk_preflashMagenta = { spk_preflash = 0.1 },
        spk_printFollows = { spk_exposure = 1.5 },
    }
    local elsewhere = { spk_source = true, spk_space = true, spk_precision = true }     -- not engine parameters
    local pairsToCompare = {}
    Parameters.each(function(control)
        if elsewhere[control.key] then return end
        local base = { spk_format = 5.8, spk_grain = false, spk_glare = false }
        for _, need in ipairs(control.needs or {}) do
            for key, value in pairs(contexts[need] or {}) do base[key] = value end
            if need == 'grain' then base.spk_grain = true elseif need == 'glare' then base.spk_glare = true end
        end
        for key, value in pairs(special[control.key] or {}) do base[key] = value end
        base = with(base)
        local before = render(base)
        local values = {}
        if control.low then
            values = { control.high ~= control.default and control.high or control.low }
        elseif control.items then
            local items = type(control.items) == 'function' and control.items(base) or control.items
            for _, item in ipairs(items) do
                if item.value and item.value ~= base[control.key] and item.value ~= 'none' then values[#values + 1] = item.value end
            end
            if control.key == 'spk_film' or control.key == 'spk_paper' then values = { values[#values] } end
        else
            values = { not base[control.key] }
        end
        for _, value in ipairs(values) do
            local changed = with(base)
            changed[control.key] = value
            pairsToCompare[#pairsToCompare + 1] = { control.key .. ' = ' .. tostring(value), before, render(changed) }
        end
    end)

    -- The defaults must be the engine's own.
    local params = Settings.engineParams
    for _, film in ipairs { 'kodak_portra_400', 'fujifilm_velvia_100', 'kodak_doublex', 'kodak_vision3_500t' } do
        local ours = render(with { spk_film = film })
        Settings.engineParams = function() return { settings = { use_enlarger_lut = true, use_scanner_lut = true } } end
        local plain = render(with { spk_film = film })
        Settings.engineParams = params
        pairsToCompare[#pairsToCompare + 1] = { 'defaults on ' .. film, ours, plain, equal = true }
    end

    assert(execute(table.remove(commands, 1)) == 0)     -- linearize comes first
    local list = assert(io.open(temp .. '/commands', 'wb'))
    for i, command in ipairs(commands) do
        local f = assert(io.open(temp .. '/run' .. i, 'wb')); f:write(command); f:close()
        list:write(temp .. '/run' .. i .. '\n')
    end
    list:close()
    execute('xargs -P 4 -n 1 /bin/sh < ' .. quote(temp .. '/commands'))
    for _, pair in ipairs(pairsToCompare) do
        test(pair[1], function()
            for i = 2, 3 do assert(exists(pair[i]), exists(pair[i] .. '.log') and readAll(pair[i] .. '.log') or 'no output') end
            local equal = readAll(pair[2]) == readAll(pair[3])
            assert(equal == (pair.equal or false), equal and 'changes nothing' or 'the picture differs')
        end)
    end
    finishTests()
end

test('numbers are read with a point or a comma', function()
    for text, want in pairs { ['0.5'] = 0.5, ['0,5'] = 0.5, [' 1,25 '] = 1.25, ['-2'] = -2, ['+1.5'] = 1.5, ['.5'] = 0.5, [',5'] = 0.5, ['3.'] = 3, ['\226\136\1461'] = -1 } do
        same(Numbers.parse(text), want, text)
    end
    for _, text in ipairs { '', '-', '.', 'abc', '1.2.3', '1,000.5', '0x10', '1e3' } do same(Numbers.parse(text), nil, text) end
    same(Numbers.format(-0.001, 2), '0.00')
    same(Numbers.format(-0.5, 2), '-0.50')
end)

test('number fields', function()
    local field = Numbers.field(-4, 4, 2)
    same(field.value_to_string(nil, 1.23456), '1.23')
    same(field.string_to_value(nil, '0,75'), 0.75)
    same(field.string_to_value(nil, '99'), 4, 'nearest allowed value')
    same(select(2, field.validate(nil, 0.75)), 0.75)
    local ok, value, message = field.validate(nil, field.string_to_value(nil, 'abc'))
    same(ok, false)
    same(value, 1.23456, 'the last value comes back')
    same(message, 'Type a number from -4.00 to 4.00.')
end)

test('the interface shows every control, and each dependency can be evaluated', function()
    for _, context in ipairs { 'dialog', 'export' } do
        local bound, tabs, views = {}, 0, 0
        local factory = setmetatable({}, { __index = function(_, kind)
            return function(_, args)
                if type(args) ~= 'table' then return 8 end
                args.kind = kind
                return args
            end
        end })
        local function walk(view)
            views = views + 1
            if view.kind == 'tab_view_item' then tabs = tabs + 1; assert(view.title and view.identifier) end
            for name, value in pairs(view) do
                local binding = type(value) == 'table' and value.binding
                if binding and name == 'value' then
                    bound[binding.key] = true
                    local default = Settings.defaults[binding.key]
                    assert(default ~= nil, tostring(binding.key))
                    if view.kind == 'edit_field' then
                        local text = view.value_to_string(view, default)
                        same(view.string_to_value(view, text), default, binding.key)
                        assert(view.min == nil and view.precision == nil, "Lightroom's own number handling must stay off")
                    end
                elseif binding then
                    for _, film in ipairs { 'kodak_portra_400', 'fujifilm_velvia_100', 'kodak_doublex' } do
                        local got = binding.operation(nil, with { spk_film = film })
                        same(type(got), name == 'items' and 'table' or 'boolean', name)
                    end
                elseif type(name) == 'number' then
                    walk(value)
                end
            end
        end
        walk(Controls.build(factory, context))
        same(tabs, 8)
        Parameters.each(function(control)
            same(bound[control.key] == true, control.context == nil or control.context == context, context .. ' ' .. control.key)
        end)
    end
end)

test('developing times belong to their stock', function()
    same(#Stocks.developmentTimes('kodak_doublex'), 5)
    same(#Stocks.developmentTimes('kodak_portra_400'), 0)
    local frame = { scale = 1, formatShare = 1, inputSpace = 'ProPhoto RGB', outputSpace = 'sRGB' }
    same(Settings.engineParams(with { spk_film = 'kodak_doublex', spk_filmTime = 6.5 }, frame).film_render.development_time, 6.5)
    same(Settings.engineParams(with { spk_film = 'kodak_trix', spk_filmTime = 6.5 }, frame).film_render.development_time, nil)
end)

local folder = temp .. "/it's a фото folder"
os.execute('mkdir -p ' .. quote(folder))
local jpeg = photo(folder .. '/pic.jpg', 'JPG', {}, 1200, 800, 600, 400)

test('100% of a small picture shows all of it', function()
    assert(Render.withWorkFolder(function(work)
        local prepared = Render.prepareViews(Render.preparePreview(jpeg, with(), work, nil), with(), work)
        Render.view(prepared, { zoom = 1, x = 0.5, y = 0.5 }, work, work .. '/d.jpg', 1360, 1200)
        same(property(work .. '/d.jpg', 'pixelWidth') .. 'x' .. property(work .. '/d.jpg', 'pixelHeight'), '600x400')
    end))
end)

test('tiles fill the space they have', function()
    for _, shape in ipairs { 0.4, 2 / 3, 1, 1.5, 3 } do
        for count = 1, 40 do
            local columns, width, height = StockGrid.layout(count, 680, 600, shape)
            local rows = math.ceil(count / columns)
            assert(width >= 40 and height >= 25, count .. ' tiles are too small')
            assert(columns * width + (columns - 1) * 8 <= 680 and rows * (height + 30) + (rows - 1) * 8 <= 600, count .. ' tiles do not fit')
        end
    end
    same(StockGrid.layout(22, 680, 600, 1.5), 5)
    assert(StockGrid.layout(22, 680, 600, 2 / 3) > 5, 'upright photos sit closer')
end)

test('a picture is covered by text on a Mac, and on its own on Windows', function()
    local f = {}
    for _, kind in ipairs { 'picture', 'static_text', 'view' } do
        f[kind] = function(_, view) view.kind = kind; return view end
    end
    local function press() end
    local function picture() return Controls.clickablePicture(f, 'preview', 30, 20, 'Tip', press) end
    local stack = picture()
    same(stack.place, 'overlapping')
    same(stack[1].kind, 'picture')
    same(stack[#stack].mouse_down, press, 'what the front view does')
    MAC_ENV, WIN_ENV = false, true
    local ok, alone = pcall(picture)
    MAC_ENV, WIN_ENV = true, false
    assert(ok, alone)
    same(alone.kind, 'picture')
    same(alone.width .. 'x' .. alone.height, '30x20')
end)

test('the bundle is complete', function() same(Engine.problem(), nil) end)

test('JSON', function()
    same(Json.encode { a = { 1, 2.5 }, b = true, c = 'x"\n\\' }, '{"a":[1,2.5],"b":true,"c":"x\\u0022\\u000a\\u005c"}')
end)

test('stocks and papers', function()
    same(Stocks.resolvePaper('kodak_portra_400', 'auto'), 'kodak_portra_endura')
    same(Stocks.resolvePaper('kodak_portra_400', 'scan'), nil)
    same(Stocks.resolvePaper('kodak_portra_400', 'kodak_2383'), 'kodak_2383')
    same(Stocks.resolvePaper('fujifilm_velvia_100', 'kodak_2383'), nil, 'slides are never printed')
    same(Stocks.resolvePaper('kodak_doublex', 'auto'), 'kodak_2302')
    same(Stocks.describe('kodak_gold_200', 'auto'), 'Kodak Gold 200 on Kodak Professional Portra Endura')
    local films, papers = 0, 0
    for _, item in ipairs(Stocks.filmItems()) do if item.value then films = films + 1 end end
    for _, item in ipairs(Stocks.paperItems()) do if item.value then papers = papers + 1 end end
    same(films + papers - 2, 31, 'every profile is offered once')
end)

test('Windows command syntax', function()
    same(Engine.shellCommand({ 'C:\\My Plug-ins\\x.exe', 'a b' }, { 'V=1' }, 'C:\\t\\log', true),
        '"set "V=1" && "C:\\My Plug-ins\\x.exe" "a b" > "C:\\t\\log" 2>&1"')
    assert(not pcall(Engine.shellCommand, { 'a"b' }, {}, 'log', true))
end)

test('settings are described for people', function()
    same(Settings.describe(with()),
        'Film simulation: Kodak Portra 400 on Kodak Professional Portra Endura. Standard settings.')
    same(Settings.describe(with { spk_exposure = 1, spk_format = 56, spk_grain = false, spk_grainSize = 2, spk_diffusion = 'cinebloom' }),
        'Film simulation: Kodak Portra 400 on Kodak Professional Portra Endura. Stock: Film size Medium format, 6 cm. '
        .. 'Camera: Film exposure 1.00. Grain: Grain off. Diffusion filter on the camera: Filter CineBloom.')
    -- Settings without an effect are left out: slides are not printed, and other films have other times.
    same(Settings.describe(with { spk_film = 'fujifilm_velvia_100', spk_printContrast = 1.5, spk_filmTime = 6.5 }),
        'Film simulation: ' .. Stocks.get('fujifilm_velvia_100').name .. ', scanned. Standard settings.')
    for _, item in ipairs(Stocks.filmItems()) do
        if item.value then assert(not Settings.describe(with { spk_film = item.value }):find('[^ -~]'), 'plain ASCII only') end
    end
end)

test('crop detection', function()
    same(Render.cropOf { CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 }, nil)
    same(Render.cropOf({ CropLeft = 0.1 }).right, 1)
end)

test('every kind of film renders, next to the original', function()
    for _, film in ipairs { 'kodak_portra_400', 'fujifilm_velvia_100', 'kodak_doublex', 'kodak_vision3_500t' } do
        assert(Render.withWorkFolder(function(work)
            local path, crop = Render.toNewFile(jpeg, with { spk_film = film }, work)
            same(path, folder .. '/pic-' .. film:gsub('_', '-') .. '.tif')
            same(crop, nil)
            same(property(path, 'pixelWidth'), '600')
            same(property(path, 'bitsPerSample'), '16')
            same(property(path, 'profile'), 'sRGB IEC61966-2.1')
        end))
    end
    same(sdk_lastExport.LR_size_doConstrain, false)
end)

test('a second render does not overwrite the first', function()
    assert(Render.withWorkFolder(function(work)
        same(Render.toNewFile(jpeg, with(), work), folder .. '/pic-kodak-portra-400-1.tif')
    end))
end)

test('all controls at once, in ProPhoto, on the reference engine', function()
    assert(Render.withWorkFolder(function(work)
        local path = Render.toNewFile(jpeg, with {
            spk_exposure = 1, spk_printBrightness = -0.5, spk_printContrast = 1.3, spk_yellow = 10, spk_magenta = -5,
            spk_couplers = 1.5, spk_format = 5.8, spk_grainSize = 2, spk_halation = 2, spk_diffusion = 'cinebloom',
            spk_diffusionStrength = 1, spk_space = 'ProPhotoRGB', spk_precision = 'reference', spk_autoExposure = false,
        }, work)
        same(property(path, 'profile'), 'ProPhoto RGB (sRGB curve)')
    end))
end)

test('grain keeps its size on a cropped photo', function()
    assert(Render.withWorkFolder(function(work)
        local input = Render.preparePreview(jpeg, with(), work, 1360)
        same(input.formatShare, 0.5)
        same(input.longSide, 600)
    end))
end)

test('preview fits its box', function()
    assert(Render.withWorkFolder(function(work)
        local input = Render.preparePreview(jpeg, with(), work, 1360)
        local scale = Render.preview(input, with(), work, work .. '/p.jpg', 300, 300)
        assert(math.abs(scale - 0.5) < 0.001, 'scale: ' .. tostring(scale))
        same(property(work .. '/p.jpg', 'pixelWidth') .. 'x' .. property(work .. '/p.jpg', 'pixelHeight'), '300x200')
    end))
end)

test('export formats and spaces', function()
    for format, extension in pairs { jpeg = 'jpg', png = 'png', tiff = 'tif' } do
        assert(Render.withWorkFolder(function(work)
            local out = folder .. '/out.' .. extension
            Render.forExport(jpeg, with(), work, lightroomTiff, out,
                { format = format, bits = 8, quality = 0.8, space = 'AdobeRGB', resized = true })
            same(property(out, 'format'), format)
            same(property(out, 'pixelWidth'), '600')
            local bytes = readAll(out)
            assert(bytes:find('Film simulation: Kodak Portra 400 on', 1, true) and bytes:find('<spektrafilm:Film>Kodak Portra 400<', 1, true), 'not recorded')
            same(property(out, 'profile'), 'Adobe RGB (1998)')
        end))
    end
end)

test('failures say what went wrong, and leave nothing behind', function()
    local kept
    local ok, message = Render.withWorkFolder(function(work)
        kept = work
        Engine.simulate(folder .. '/missing.tif', work .. '/out.tif', with(), { scale = 1, formatShare = 1, inputSpace = 'ProPhoto RGB', outputSpace = 'sRGB' })
    end)
    same(ok, false)
    assert(message:find('The film simulation failed', 1, true) and message:find('missing.tif', 1, true), message)
    same(exists(kept), false)
end)

test('the dialog: preview, change a setting, zoom, move, drag, zoom out, confirm', function()
    local tasks, observers, stored = {}, {}, {}
    local values, props = {}, nil
    props = setmetatable({}, {
        __index = function(_, key)
            if key == 'addObserver' then return function(_, name, action) observers[name] = action end end
            return values[key]
        end,
        __newindex = function(_, key, value)
            if values[key] == value then return end
            values[key] = value
            if observers[key] then observers[key]() end
        end,
    })
    sdk.LrTasks.startAsyncTask = function(body) tasks[#tasks + 1] = coroutine.create(body) end
    local function step()
        for _, task in ipairs(tasks) do
            if coroutine.status(task) ~= 'dead' then assert(coroutine.resume(task)) end
        end
    end
    sdk.LrTasks.sleep = function() if coroutine.isyieldable() then coroutine.yield() else step() end end
    sdk.LrBinding = { makePropertyTable = function() return props end }
    sdk.LrPrefs = { prefsForPlugin = function() return stored end }
    sdk.LrFunctionContext = { postAsyncTaskWithContext = function(_, body) body({}) end }
    sdk.LrProgressScope = {}
    local source = photo(folder .. '/pic.jpg', 'JPG', {}, 1200, 800, 600, 400)
    source.getFormattedMetadata = function() return 'pic.jpg' end
    sdk.LrApplication.activeCatalog = function()
        return { getTargetPhotos = function() return { source } end, getTargetPhoto = function() return source end }
    end
    sdk.LrView.osFactory = function()
        return setmetatable({}, { __index = function() return function(_, args) return args or 8 end end })
    end

    local simulations = 0
    local simulate = Engine.simulate
    Engine.simulate = function(...) simulations = simulations + 1; return simulate(...) end
    -- The helper has to run beside the plug-in while the photo is dragged.
    local execute, drag = sdk.LrTasks.execute, Engine.drag
    sdk.LrTasks.execute = function(command)
        if not command:find("'drag'", 1, true) then return execute(command) end
        local done = temp .. '/drag-done'
        os.remove(done)
        execute('( ' .. command .. '; echo $? > ' .. quote(done .. '.new') .. '; mv ' .. quote(done .. '.new') .. ' ' .. quote(done) .. ' ) &')
        while not exists(done) do coroutine.yield() end
        return tonumber(readAll(done))
    end
    local pointer
    Engine.drag = function(input, output, options, log)
        options[#options + 1] = { 'pointer', pointer }
        return drag(input, output, options, log)
    end
    local function find(view, name)
        if type(view) ~= 'table' then return nil end
        if rawget(view, name) then return view end
        for _, child in ipairs(view) do
            local found = find(child, name)
            if found then return found end
        end
    end

    local function settle(change)
        local before = values.preview
        change()
        for _ = 1, 20 do step() end
        local image = values.preview
        assert(exists(image), 'the image shown must exist')
        assert(image ~= before, 'no new preview: ' .. tostring(values.status))
        same(values.status, Stocks.describe(values.spk_film, values.spk_paper))
        return property(image, 'pixelWidth') .. 'x' .. property(image, 'pixelHeight')
    end
    sdk.LrDialogs = {
        attachErrorDialogToFunctionContext = function() end,
        message = function(...) error(table.concat({ ... }, ' ')) end,
        presentModalDialog = function(dialog)
            assert(dialog.contents and dialog.actionVerb == 'Render')
            same(settle(function() end), '1360x907')
            settle(function() props.spk_filmContrast = 1.5 end)
            same(simulations, 2)
            assert(math.abs(values.fit - 1360 / 600) < 0.01, 'fit: ' .. values.fit)
            -- 600 pixels at three times their size do not fit across 1360.
            same(settle(function() props.zoom = 50 end), '1360x1200')
            settle(function() props.viewX = 90 end)
            settle(function() props.viewY = 10 end)
            same(simulations, 3, 'moving reuses the picture')

            props.viewX = 50
            for _ = 1, 20 do step() end
            local folder, frames, last = values.preview:match('^(.*)/'), 0, nil
            pointer = '0,0 20,0 30,0 40,0 50,0'
            find(dialog.contents, 'mouse_down').mouse_down()
            for _ = 1, 300 do
                step()
                if values.preview ~= last then
                    last = values.preview
                    assert(exists(last), 'the frame shown must exist')
                    if last:find('/drag-', 1, true) then
                        frames = frames + 1
                        same(property(last, 'pixelWidth') .. 'x' .. property(last, 'pixelHeight'), '453x400', 'a third of the size')
                    end
                end
                os.execute('sleep 0.005')
            end
            same(frames, 4, 'frames while dragging')
            assert(not last:find('/drag-', 1, true) and property(last, 'pixelWidth') == '1360', 'sharp once released')
            -- 50 points to the right are 100 pixels, of a photo 600 pixels wide and enlarged.
            local scale = values.fit * (4 / values.fit) ^ 0.5
            assert(math.abs(values.viewX - (50 - 100 * 100 / scale / 600)) < 0.01, 'left at ' .. values.viewX)
            same(capture('ls ' .. quote(folder) .. " | grep -c '^drag-.*jpg'"), '0', 'frames left over')
            same(simulations, 3)

            pointer = ''
            find(dialog.contents, 'mouse_down').mouse_down()
            for _ = 1, 40 do step(); os.execute('sleep 0.005') end
            same(values.preview, last, 'a click changes nothing')

            settle(function() props.zoom = 0 end)
            same(simulations, 3, 'going back to an unchanged view reuses it')
            find(dialog.contents, 'mouse_down').mouse_down()
            settle(function() props.zoom = 70 end)
            settle(function() props.spk_exposure = 1 end)
            settle(function() props.zoom = 0 end)
            same(simulations, 5)

            local function tiles(key)
                local images = {}
                for name, image in pairs(values) do
                    local stock = name:match('^tile_' .. key .. '_(.*)')
                    if stock then images[stock] = image end
                end
                return images
            end
            local function click(title)
                local function search(view)
                    if type(view) ~= 'table' then return nil end
                    if rawget(view, 'tooltip') == 'Click to choose ' .. title .. '.' then return view end
                    for _, child in ipairs(view) do
                        local found = search(child)
                        if found then return found end
                    end
                end
                assert(search(dialog.contents), 'no tile for ' .. title).mouse_down()
            end
            local function wait() for _ = 1, 200 do step() end end
            --- Every tile has its own picture, no larger than its place.
            local function allDrawn(key, count)
                local seen, different = {}, 0
                for stock, image in pairs(tiles(key)) do
                    count = count - 1
                    assert(image:find('@2x.jpg', 1, true) and exists(image), stock .. ' has no picture')
                    assert(tonumber(property(image, 'pixelWidth')) <= 450, 'low resolution')
                    local bytes = readAll(image)
                    if not seen[bytes] then seen[bytes], different = true, different + 1 end
                end
                same(count, 0, 'tiles missing')
                return different
            end

            for _, image in pairs(tiles('spk_film')) do assert(image:find('blank.png', 1, true), 'drawn before it is looked at') end
            props.tab = 'film'
            step()
            same(values.status, 'Developing the photo on every stock...')
            wait()
            same(allDrawn('spk_film', 22), 22, 'different pictures')
            same(simulations, 27)
            same(values.status, Stocks.describe('kodak_portra_400', 'auto'))

            click 'Kodak Gold 200'
            wait()
            same(values.spk_film, 'kodak_gold_200')
            same(values.status, Stocks.describe('kodak_gold_200', 'auto'))
            same(simulations, 27, 'choosing a film changes no tile')

            props.tab = 'paper'
            wait()
            same(allDrawn('spk_paper', 11), 10, 'the matched paper is there twice')
            same(simulations, 38)
            click 'Kodak Vision 2383'
            same(values.spk_paper, 'kodak_2383')
            wait()
            same(simulations, 38)

            -- Leaving halfway: the rest is drawn on coming back.
            local before = tiles('spk_paper')
            props.spk_exposure = 0.5
            while simulations < 42 do step() end
            settle(function() props.tab = 'preview' end)
            local partly = simulations
            assert(partly < 49, 'kept drawing tiles nobody sees')
            props.tab = 'paper'
            wait()
            same(simulations, 50, 'one preview and each tile once')
            for stock, image in pairs(before) do assert(not exists(image), stock .. ': old picture left over') end
            allDrawn('spk_paper', 11)

            click 'Fujifilm Velvia 100 (slide)'
            click 'Kodak Vision Premier 2393'
            wait()
            same(values.spk_paper, 'kodak_2383', 'slides are not printed')
            for _, image in pairs(tiles('spk_paper')) do assert(image:find('blank.png', 1, true)) end
            same(simulations, 50)

            -- A stock that fails says so, and the others are still drawn.
            local working = Engine.simulate
            Engine.simulate = function(input, output, settings, frame)
                if settings.spk_film == 'kodak_ektar_100' then error('broken', 0) end
                return working(input, output, settings, frame)
            end
            props.tab = 'film'
            wait()
            Engine.simulate = working
            same(values.status, 'Kodak Ektar 100: broken')
            same(simulations, 71)
            for stock, image in pairs(tiles('spk_film')) do
                same(image:find('blank.png', 1, true) ~= nil, stock == 'kodak_ektar_100', stock)
            end

            settle(function()
                props.tab, props.spk_exposure = 'preview', 1
                props.spk_film, props.spk_paper = 'kodak_portra_400', 'auto'
            end)
            return 'ok'
        end,
    }
    local rendered
    package.loaded.Batch = {
        stills = function(photos) return photos end,
        run = function(_, _, settings) rendered = settings end,
    }
    dofile(plugin .. '/FilmDialog.lua')
    Engine.simulate, Engine.drag, sdk.LrTasks.execute = simulate, drag, execute
    same(rendered.spk_exposure, 1)
    same(stored.spk_filmContrast, 1.5, 'remembered for next time')
    for _, task in ipairs(tasks) do same(coroutine.status(task), 'dead') end
end)

if rawFile then
    local crop = { CropLeft = 0.225407, CropTop = 0.09482, CropRight = 0.961641, CropBottom = 0.949245, CropAngle = 4.03876, orientation = 'DA' }
    os.execute('ln -s ' .. quote(rawFile) .. ' ' .. quote(folder .. '/shot.arw'))
    local width, height = tonumber(property(rawFile, 'pixelWidth')), tonumber(property(rawFile, 'pixelHeight'))
    local raw = photo(folder .. '/shot.arw', 'RAW', crop, width, height)
    -- Lightroom gives this crop of a 6000x4000 photo 4647x3098 pixels.
    local dx, dy, angle = (crop.CropRight - crop.CropLeft) * width, (crop.CropBottom - crop.CropTop) * height, math.rad(crop.CropAngle)
    local across, down = dx * math.cos(angle) + dy * math.sin(angle), dy * math.cos(angle) - dx * math.sin(angle)
    local exported = string.format('%.0fx%.0f', down, across)

    test('raw: full frame, rotation tagged, crop handed back', function()
        assert(Render.withWorkFolder(function(work)
            local path, left = Render.toNewFile(raw, with(), work)
            same(left.angle, 4.03876)
            same(property(path, 'pixelWidth'), tostring(width))
            same(sdk_lastExport.LR_size_maxWidth, 64)
        end))
    end)
    test('raw: export bakes rotation and crop to Lightroom\'s size', function()
        assert(Render.withWorkFolder(function(work)
            local out = temp .. '/raw.jpg'
            Render.forExport(raw, with(), work, lightroomTiff, out,
                { format = 'jpeg', bits = 8, quality = 0.8, space = 'sRGB', resized = false })
            same(property(out, 'pixelWidth') .. 'x' .. property(out, 'pixelHeight'), exported)
        end))
    end)
    test('raw: the small copy develops into the same picture as the raw file', function()
        assert(Render.withWorkFolder(function(work)
            local settings = with { spk_grain = false, spk_glare = false }
            local pictures = {}
            for i, longEdge in ipairs { false, 1360 } do
                local own = work .. '/' .. i
                os.execute('mkdir ' .. quote(own))
                local input = Render.preparePreview(raw, settings, own, longEdge or nil)
                same(input.path == folder .. '/shot.arw', not longEdge, 'the raw file itself')
                Render.preview(input, settings, own, own .. '/p.jpg', 1360, 1200)
                pictures[i] = readAll(own .. '/simulated.tif')
            end
            same(#pictures[1], #pictures[2])
            -- 16-bit values, little-endian, after the file's 8-byte header.
            for at = 9, 9 + 6 * 100000, 2 do
                local a, b = pictures[1]:byte(at) + 256 * pictures[1]:byte(at + 1), pictures[2]:byte(at) + 256 * pictures[2]:byte(at + 1)
                assert(math.abs(a - b) <= 4, 'differs at byte ' .. at .. ': ' .. a .. ' and ' .. b)
            end
        end))
    end)
    test('raw: preview is upright and cropped', function()
        assert(Render.withWorkFolder(function(work)
            local input = Render.preparePreview(raw, with(), work, 1360)
            local out = (os.getenv('KEEP') or work) .. '/preview@2x.jpg'
            local scale = Render.preview(input, with(), work, out, 1360, 1200)
            same(property(out, 'pixelHeight'), '1200')
            assert(math.abs(scale - 1200 / across) < 0.002, 'scale: ' .. scale .. ' of ' .. 1200 / across)
        end))
    end)
    test('raw: 100% inside a rotated crop', function()
        assert(Render.withWorkFolder(function(work)
            local prepared = Render.prepareViews(Render.preparePreview(raw, with(), work, nil), with(), work)
            local out = (os.getenv('KEEP') or work) .. '/detail'
            for name, at in pairs { a = { 0.6, 0.65 }, b = { 0, 0 }, c = { 1, 1 } } do
                Render.view(prepared, { zoom = 1, x = at[1], y = at[2] }, work, out .. name .. '.jpg', 1360, 1200)
                same(property(out .. name .. '.jpg', 'pixelWidth') .. 'x' .. property(out .. name .. '.jpg', 'pixelHeight'), '1360x1200')
            end
        end))
    end)
    test('raw: Lightroom edit can be chosen instead', function()
        same(Render.usesRaw(raw, with { spk_source = 'edit' }), false)
        same(Render.usesRaw(raw, with()), true)
    end)
    test('raw: an offline original is reported', function()
        local gone = photo('/nowhere/x.arw', 'RAW', {}, 6000, 4000)
        local ok, message = Render.withWorkFolder(function(work) Render.toNewFile(gone, with(), work) end)
        same(ok, false)
        assert(message:find('offline', 1, true), message)
    end)
end

finishTests()
