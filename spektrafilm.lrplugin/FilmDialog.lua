-- Library/File > Plug-in Extras > Film Simulation...

local LrApplication = import 'LrApplication'
local LrBinding = import 'LrBinding'
local LrDialogs = import 'LrDialogs'
local LrFileUtils = import 'LrFileUtils'
local LrFunctionContext = import 'LrFunctionContext'
local LrPathUtils = import 'LrPathUtils'
local LrPrefs = import 'LrPrefs'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'

local Batch = require 'Batch'
local Controls = require 'Controls'
local Engine = require 'Engine'
local Parameters = require 'Parameters'
local Render = require 'Render'
local Settings = require 'Settings'
local StockGrid = require 'StockGrid'
local Stocks = require 'Stocks'

local PREVIEW_WIDTH, PREVIEW_HEIGHT = 680, 600      -- in screen points
-- Retina screens have two pixels per point; macOS recognises such images by name.
local DENSITY = MAC_ENV and 2 or 1
local IMAGE_SUFFIX = MAC_ENV and '@2x.jpg' or '.jpg'
local SETTLE = 0.35         -- seconds without a change before a preview starts
local IDLE = 0.03           -- seconds between looks for something to do
-- Pixels of the preview per pixel, each way, while dragging: fewer to load is much smoother.
-- macOS enlarges such frames to size; Windows is not known to, so it gets all of them.
local COARSENESS = MAC_ENV and 3 or 1
local CLOSEST = 4           -- the zoom slider's far end, in screen pixels per photo pixel

local WIDTH, HEIGHT = PREVIEW_WIDTH * DENSITY, PREVIEW_HEIGHT * DENSITY       -- in pixels

-- The zoom slider runs from the whole photo at 0 to CLOSEST at 100, in even ratios.
-- `fit` is the scale at which the whole photo is shown.
local function scaleAt(slider, fit)
    local scale = fit * (CLOSEST / fit) ^ (slider / 100)
    return math.abs(scale - 1) < 0.01 and 1 or scale        -- exactly 100% is the sharpest
end

local function sliderAt(scale, fit)
    return 100 * math.log(scale / fit) / math.log(CLOSEST / fit)
end

--- Renders previews of one photo, keeping whatever the next one can reuse.
local function makePreviewer(photo, folder)
    local previewer, inputs = {}, {}
    local prepared, preparedVersion

    local function inputFor(settings, longEdge)
        local kind = (Render.usesRaw(photo, settings) and 'raw' or 'edit') .. (longEdge and '-small' or '')
        if not inputs[kind] then
            local own = LrPathUtils.child(folder, kind)
            LrFileUtils.createAllDirectories(own)
            inputs[kind] = Render.preparePreview(photo, settings, own, longEdge)
        end
        return inputs[kind]
    end

    --- The whole photo. Returns its scale.
    function previewer.whole(settings, image)
        return Render.preview(inputFor(settings, WIDTH), settings, folder, image, WIDTH, HEIGHT)
    end

    --- Returns a function that draws the whole photo small, for StockGrid.
    function previewer.thumbnails(settings)
        local input = inputFor(settings, WIDTH)
        return function(tileSettings, own, image, width, height)
            Render.preview(input, tileSettings, own, image, width, height)
        end
    end

    --- True when a part can be shown without simulating first. `version` changes
    -- whenever the settings do.
    function previewer.ready(version) return preparedVersion == version end

    function previewer.part(settings, version, view, image)
        if not previewer.ready(version) then
            preparedVersion = nil
            local own = LrPathUtils.child(folder, 'full')
            LrFileUtils.createAllDirectories(own)
            prepared = Render.prepareViews(inputFor(settings, nil), settings, own)
            preparedVersion = version
        end
        Render.view(prepared, view, folder, image, WIDTH, HEIGHT)
    end

    --- Follow the mouse until it lets go, passing each frame to `show`. Returns where the
    -- photo was left, or nothing if it was not moved.
    function previewer.drag(view, frames, show)
        local finished, ok, x, y = false, nil, nil, nil
        LrTasks.startAsyncTask(function()
            ok, x, y = LrTasks.pcall(Render.drag, prepared, view, folder, frames, WIDTH, HEIGHT, DENSITY, COARSENESS)
            finished = true
        end)
        local count = 0
        while true do
            local last = finished       -- read first: frames may arrive up to that moment
            local nextFrame = frames .. (count + 1) .. '.jpg'
            if LrFileUtils.exists(nextFrame) then
                count = count + 1
                show(nextFrame)
            elseif last then
                break
            end
            LrTasks.yield()         -- even the shortest sleep takes about 30 ms, longer than a frame
        end
        if not ok then error(x, 0) end
        return x, y
    end

    return previewer
end

--- Keeps the open tab up to date with the settings and the view until told to stop.
-- `grids` are the tabs of stocks, by the tab's name.
-- Returns functions to call when the mouse goes down on the picture, and to stop.
local function startPreviewing(photo, props, folder, grids)
    local version = 1
    local grabbed, stop, running = false, false, true
    for key in pairs(Settings.defaults) do
        props:addObserver(key, function() version = version + 1 end)
    end
    local function currentView()
        if grids[props.tab] then return { name = props.tab, id = props.tab } end
        if props.fit == 0 or props.zoom <= 0 then return { name = 'whole', id = 'whole' } end
        local view = {
            name = 'part', zoom = scaleAt(props.zoom, props.fit), x = props.viewX / 100, y = props.viewY / 100,
        }
        view.id = string.format('%.6f %.6f %.6f', view.zoom, view.x, view.y)
        return view
    end

    LrTasks.startAsyncTask(function()
        local previewer = makePreviewer(photo, folder)
        local shown = { whole = {}, part = {} }     -- the version and view last tried, its image and status
        for name in pairs(grids) do shown[name] = {} end
        local triedVersion, count = 0, 0

        local function show(name, image)
            local previous = shown[name].image
            shown[name].image, props.preview = image, image
            if previous then LrFileUtils.delete(previous) end
        end

        --- What to say below the tabs for as long as this view stays as it is.
        local function report(name, text)
            shown[name].status, props.status = text, text
        end

        local function renderGrid(wanted, view)
            local settings, last = Settings.snapshot(props), shown[view.name]
            last.version, last.id = wanted, view.id
            props.status = 'Developing the photo on every stock...'
            local complete, failure = grids[view.name].render(settings, previewer.thumbnails(settings), function()
                return version == wanted and props.tab == view.name and not stop
            end)
            if not complete then last.version = nil end
            report(view.name, failure or Stocks.describe(settings.spk_film, settings.spk_paper))
        end

        local function render(wanted, view)
            if grids[view.name] then return renderGrid(wanted, view) end
            local settings, last = Settings.snapshot(props), shown[view.name]
            if last.version ~= wanted then
                props.status = view.name == 'whole' and 'Developing the preview...'
                    or 'Developing at full size, which takes a few seconds...'
            end
            last.version, last.id = wanted, view.id
            count = count + 1
            local image = LrPathUtils.child(folder, 'preview-' .. count .. IMAGE_SUFFIX)
            if view.name == 'whole' then
                props.fit = previewer.whole(settings, image)
            else
                previewer.part(settings, wanted, view, image)
            end
            show(view.name, image)
            report(view.name, Stocks.describe(settings.spk_film, settings.spk_paper))
        end

        local function drag(view)
            count = count + 1
            local x, y = previewer.drag(view, LrPathUtils.child(folder, 'drag-' .. count .. '-'), function(image)
                show('part', image)
            end)
            if x then
                shown.part.id = nil     -- the last frame is only a sketch
                props.viewX, props.viewY = x * 100, y * 100
            end
        end

        local function try(name, action, ...)
            local ok, message = LrTasks.pcall(action, ...)
            if not ok then report(name, tostring(message)) end
        end

        while not stop do
            local wanted, view = version, currentView()
            local last = shown[view.name]
            local movable = view.name == 'part' and previewer.ready(wanted)
            if grabbed and movable then
                grabbed = false
                try(view.name, drag, view)
            elseif last.version == wanted and last.id == view.id then
                if last.image and props.preview ~= last.image then props.preview = last.image end
                if last.status and props.status ~= last.status then props.status = last.status end
                LrTasks.sleep(IDLE)
            else
                -- New settings are worth waiting for; moving around should follow the hand.
                if triedVersion ~= wanted then LrTasks.sleep(SETTLE) end
                if version == wanted and not stop then
                    triedVersion = wanted
                    try(view.name, render, wanted, view)
                end
            end
            if not movable then grabbed = false end
        end
        running = false
    end)

    return function()
        grabbed = true
    end, function()
        stop = true
        while running do LrTasks.sleep(0.05) end
    end
end

--- How closely to look, and at which part.
local function viewControls(f, props)
    local bind = LrView.bind
    local function whenFit(test)
        return bind { key = 'fit', transform = function(fit) return test(fit) end }
    end
    local known = whenFit(function(fit) return fit > 0 end)
    local function slider(key, width, enabled)
        return f:slider { value = bind(key), min = 0, max = 100, width = width, enabled = enabled }
    end
    local zoomed = bind { key = 'zoom', transform = function(zoom) return zoom > 0 end }
    return f:row {
        spacing = f:control_spacing(),
        f:push_button { title = 'Fit', action = function() props.zoom = 0 end },
        f:push_button {
            title = '100%', enabled = whenFit(function(fit) return fit > 0 and fit < 1 end),
            action = function() props.zoom = sliderAt(1, props.fit) end,
        },
        f:static_text { title = 'Zoom' }, slider('zoom', 130, known),
        f:static_text {
            width_in_chars = 4,
            title = bind {
                keys = { 'zoom', 'fit' },
                operation = function(_, values)
                    if values.fit == 0 then return '' end
                    return string.format('%.0f%%', 100 * scaleAt(values.zoom, values.fit))
                end,
            },
        },
        f:static_text { title = 'Left - right' }, slider('viewX', 70, zoomed),
        f:static_text { title = 'Top - bottom' }, slider('viewY', 70, zoomed),
    }
end

local function choose(context, photos, photo, folder)
    local prefs = LrPrefs.prefsForPlugin()
    local props = LrBinding.makePropertyTable(context)
    Settings.store(props, Settings.snapshot(prefs))
    props.preview = LrPathUtils.child(_PLUGIN.path, 'blank.png')
    props.zoom, props.viewX, props.viewY = 0, 50, 50
    props.fit = 0       -- not known until the whole photo has been shown
    props.status = ''
    props.tab = 'preview'

    local size = photo:getRawMetadata('croppedDimensions')
    local function grid(key, items, offered)
        return StockGrid.new {
            props = props, key = key, items = items, offered = offered, folder = folder,
            width = PREVIEW_WIDTH, height = PREVIEW_HEIGHT, shape = size.width / size.height,
            density = DENSITY, suffix = IMAGE_SUFFIX,
        }
    end
    local films = grid('spk_film', Stocks.filmItems(), function() return true end)
    local papers = grid('spk_paper', Stocks.paperItems(), Parameters.conditions.negative.test)

    local f = LrView.osFactory()
    local bind = LrView.bind
    local grab, stopPreviewing = startPreviewing(photo, props, folder, { film = films, paper = papers })
    local answer = LrDialogs.presentModalDialog {
        title = 'Film Simulation - ' .. photo:getFormattedMetadata('fileName'),
        resizable = false,
        actionVerb = #photos == 1 and 'Render' or ('Render ' .. #photos .. ' Photos'),
        contents = f:row {
            bind_to_object = props,
            spacing = f:dialog_spacing(),
            f:column {
                spacing = f:control_spacing(),
                f:tab_view {
                    value = bind 'tab',
                    f:tab_view_item {
                        title = 'Preview', identifier = 'preview',
                        f:column {
                            spacing = f:control_spacing(),
                            Controls.clickablePicture(f, 'preview', PREVIEW_WIDTH, PREVIEW_HEIGHT,
                                'Zoom in, then drag the photo to move around.', function()
                                    grab()
                                    return true
                                end),
                            viewControls(f, props),
                        },
                    },
                    f:tab_view_item { title = 'Film stock', identifier = 'film', films.view(f) },
                    f:tab_view_item {
                        title = 'Paper stock', identifier = 'paper',
                        f:column {
                            spacing = f:control_spacing(),
                            papers.view(f),
                            f:static_text {
                                title = 'Slide film is already a positive, so it is not printed: there is no paper to choose.',
                                visible = bind {
                                    key = 'spk_film',
                                    transform = function(film)
                                        return not Parameters.conditions.negative.test { spk_film = film }
                                    end,
                                },
                            },
                        },
                    },
                },
                f:static_text {
                    title = bind 'status', width = PREVIEW_WIDTH, height_in_lines = 3, wrap = true,
                },
            },
            Controls.build(f, 'dialog'),
        },
        accessoryView = f:row {
            f:push_button {
                title = 'Reset',
                action = function() Settings.store(props, Settings.defaults) end,
            },
        },
    }
    stopPreviewing()

    if answer ~= 'ok' then return nil end
    local settings = Settings.snapshot(props)
    Settings.store(prefs, settings)
    return settings
end

LrFunctionContext.postAsyncTaskWithContext('Film simulation', function(context)
    LrDialogs.attachErrorDialogToFunctionContext(context)
    local problem = Engine.problem()
    if problem then
        LrDialogs.message('spektrafilm is not ready', problem, 'critical')
        return
    end
    local catalog = LrApplication.activeCatalog()
    local photos = Batch.stills(catalog:getTargetPhotos())
    if #photos == 0 then
        LrDialogs.message('No photos selected', 'Select one or more photos first. Videos are skipped.')
        return
    end
    local active = catalog:getTargetPhoto()
    if not active or active:getRawMetadata('fileFormat') == 'VIDEO' then active = photos[1] end

    local settings
    local ok, message = Render.withWorkFolder(function(folder)
        settings = choose(context, photos, active, folder)
    end)
    if not ok then error(message, 0) end
    if settings then Batch.run(context, photos, settings) end
end)
