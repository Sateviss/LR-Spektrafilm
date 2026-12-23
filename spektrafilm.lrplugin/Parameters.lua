-- Every control: its place in the interface, its default, and the engine parameter
-- it sets. Controls draws this table; Settings reads defaults and values through it.
--
-- A control has a key (also its export preset field, hence the prefix), title, default
-- and one of:
--   low, high, digits   a slider with a number field
--   items               a menu: a list, or a function of the settings returning one
--                       (then `follows` names the keys it depends on)
--   neither             a checkbox
-- and optionally:
--   path                where the value goes in the engine's parameters; a list sets several
--   convert             function(value, settings) giving the engine's value; nil leaves it out
--   needs               conditions, by name, without which the control has no effect
--   tip                 tooltip

local Stocks = require 'Stocks'

local Parameters = {}

local function isOn(key) return { keys = { key }, test = function(s) return s[key] == true end } end
local function isChosen(key) return { keys = { key }, test = function(s) return s[key] ~= 'none' end } end

Parameters.conditions = {
    printing = {
        keys = { 'spk_film', 'spk_paper' },
        test = function(s) return Stocks.resolvePaper(s.spk_film, s.spk_paper) ~= nil end,
    },
    negative = {
        keys = { 'spk_film' },
        test = function(s) return Stocks.resolvePaper(s.spk_film, Stocks.AUTO) ~= nil end,
    },
    filmTimes = {
        keys = { 'spk_film' },
        test = function(s) return #Stocks.developmentTimes(s.spk_film) > 1 end,
    },
    printTimes = {
        keys = { 'spk_film', 'spk_paper' },
        test = function(s) return #Stocks.developmentTimes(Stocks.resolvePaper(s.spk_film, s.spk_paper)) > 1 end,
    },
    metering = isOn 'spk_autoExposure',
    grain = isOn 'spk_grain',
    glare = isOn 'spk_glare',
    whitePoint = isOn 'spk_whiteCorrection',
    blackPoint = isOn 'spk_blackCorrection',
    lensFilter = isChosen 'spk_diffusion',
    printFilter = isChosen 'spk_printDiffusion',
    boost = { keys = { 'spk_boost' }, test = function(s) return s.spk_boost > 0 end },
    hanatos = { keys = { 'spk_spectra' }, test = function(s) return s.spk_spectra == 'hanatos2025' end },
}

local function round(value) return math.floor(value + 0.5) end

--- Development times are per stock: one left over from another stock is ignored.
local function timeOf(stockOf)
    return function(value, s)
        for _, time in ipairs(Stocks.developmentTimes(stockOf(s))) do
            if time == value then return time end
        end
        return nil
    end
end
local function timeItems(stockOf)
    return function(s)
        local times = Stocks.developmentTimes(stockOf(s))
        local middle = math.ceil(#times / 2)        -- what the engine uses unless told otherwise
        local items = {}
        for i, time in ipairs(times) do
            items[i] = i == middle and { title = string.format('%g minutes (standard)', time), value = 'standard' }
                or { title = string.format('%g minutes', time), value = time }
        end
        return #items > 0 and items or { { title = 'Standard', value = 'standard' } }
    end
end
local function filmOf(s) return s.spk_film end
local function paperOf(s) return Stocks.resolvePaper(s.spk_film, s.spk_paper) end

--- The two diffusion filters differ only in where they sit.
local function diffusionFilter(prefix, path, condition, placeNeeds, tip)
    local needs = { condition }
    for _, name in ipairs(placeNeeds) do needs[#needs + 1] = name end
    local function amount(name, title, default, low, high, field, tooltip)
        return {
            key = prefix .. name, title = title, default = default, low = low, high = high, digits = 2,
            path = path .. '.' .. field, needs = needs, tip = tooltip,
        }
    end
    return {
        {
            key = prefix, title = 'Filter', default = 'none', needs = placeNeeds, tip = tip,
            path = path .. '.filter_family',
            convert = function(value) if value ~= 'none' then return value end end,
            items = {
                { title = 'None', value = 'none' },
                { title = 'Black Pro-Mist', value = 'black_pro_mist' },
                { title = 'Pro-Mist', value = 'pro_mist' },
                { title = 'Glimmerglass', value = 'glimmerglass' },
                { title = 'CineBloom', value = 'cinebloom' },
            },
        },
        amount('Strength', 'Strength', 0.5, 0.125, 2, 'strength', 'As sold: 1/8, 1/4, 1/2, 1 and 2.'),
        amount('Size', 'Overall size', 1, 0.1, 3, 'spatial_scale', 'Scales the whole glow.'),
        amount('Warmth', 'Halo warmth', 0, -1.5, 1.5, 'halo_warmth', 'Higher is warmer outside and cooler inside.'),
        amount('Core', 'Core amount', 1, 0, 4, 'core_intensity', 'Share of light in the tight core of the glow.'),
        amount('CoreSize', 'Core size', 1, 0.1, 4, 'core_size'),
        amount('Halo', 'Halo amount', 1, 0, 4, 'halo_intensity', 'Share of light in the middle of the glow.'),
        amount('HaloSize', 'Halo size', 1, 0.1, 4, 'halo_size'),
        amount('Bloom', 'Bloom amount', 1, 0, 4, 'bloom_intensity', 'Share of light in the wide outer glow.'),
        amount('BloomSize', 'Bloom size', 1, 0.1, 4, 'bloom_size'),
    }
end

local printing = { 'printing' }

--- Tabs of sections of controls. `context` limits a control to the dialog, because the
-- Export dialog has its own setting for the same thing.
Parameters.tabs = {
    { title = 'Film', sections = {
        { title = 'Stock', controls = {
            { key = 'spk_film', title = 'Film', default = 'kodak_portra_400', items = Stocks.filmItems },
            { key = 'spk_paper', title = 'Print on', default = Stocks.AUTO, items = Stocks.paperItems, needs = { 'negative' },
                tip = 'Slide film is already a positive, so it is scanned directly.' },
            { key = 'spk_format', title = 'Film size', default = 35,
                tip = 'Smaller film shows larger grain and wider halation.',
                items = {
                    { title = 'Super 8', value = 5.8 },
                    { title = 'Super 16', value = 12.5 },
                    { title = 'Half frame', value = 24 },
                    { title = '35 mm', value = 35 },
                    { title = 'Medium format, 6 cm', value = 56 },
                    { title = 'Medium format, 6 x 7', value = 70 },
                    { title = 'Large format, 4 x 5 in', value = 120 },
                } },
            { key = 'spk_source', title = 'Source', default = 'raw',
                tip = 'The raw file gives the truest film response: only your crop and rotation carry over, and '
                    .. 'white balance is as shot. The Lightroom edit keeps every adjustment, but film is simulated on '
                    .. "top of Adobe's tone curve. Photos that are not raw always use the Lightroom edit.",
                items = {
                    { title = 'Original raw file', value = 'raw' },
                    { title = 'Lightroom edit', value = 'edit' },
                } },
        } },
        { title = 'Camera', controls = {
            { key = 'spk_autoExposure', title = 'Meter automatically', default = true, path = 'camera.auto_exposure' },
            { key = 'spk_metering', title = 'Metering', default = 'center_weighted', needs = { 'metering' },
                path = 'camera.auto_exposure_method',
                items = {
                    { title = 'Centre-weighted', value = 'center_weighted' },
                    { title = 'Average', value = 'average' },
                    { title = 'Median', value = 'median' },
                    { title = 'Partial', value = 'partial' },
                    { title = 'Matrix', value = 'matrix' },
                    { title = 'Multi-zone', value = 'multi_zone' },
                    { title = 'Highlight-weighted', value = 'highlight_weighted' },
                } },
            { key = 'spk_exposure', title = 'Film exposure', default = 0, low = -4, high = 4, digits = 2,
                path = 'camera.exposure_compensation_ev',
                tip = 'Stops over or under. Negatives are printed back to normal brightness, so this changes '
                    .. 'tone and colour more than brightness; slides get lighter or darker.' },
            { key = 'spk_lensBlur', title = 'Lens softness', default = 0, low = 0, high = 50, digits = 1,
                path = 'camera.lens_blur_um',
                tip = 'Blur on the film in micrometres. Your lens has already added its own; 5 is a typical film lens.' },
        } },
        { title = 'Development', controls = {
            { key = 'spk_filmContrast', title = 'Film contrast', default = 1, low = 0.5, high = 2, digits = 2,
                path = 'film_render.density_curve_gamma', tip = '1 is the film as made.' },
            { key = 'spk_filmTime', title = 'Developing time', default = 'standard', needs = { 'filmTimes' },
                items = timeItems(filmOf), follows = { 'spk_film' },
                path = 'film_render.development_time', convert = timeOf(filmOf),
                tip = 'For black-and-white films measured at several times. Longer gives more contrast.' },
        } },
    } },
    { title = 'Print', sections = {
        { title = 'Enlarger', controls = {
            { key = 'spk_printBrightness', title = 'Brightness', default = 0, low = -2, high = 2, digits = 2, needs = printing,
                path = 'enlarger.print_exposure',
                convert = function(value) return 2 ^ -value end,    -- more light makes a darker print
                tip = 'Stops.' },
            { key = 'spk_yellow', title = 'Yellow filter', default = 0, low = -60, high = 60, digits = 0, needs = printing,
                path = 'enlarger.y_filter_shift', tip = 'More makes the print bluer.' },
            { key = 'spk_magenta', title = 'Magenta filter', default = 0, low = -60, high = 60, digits = 0, needs = printing,
                path = 'enlarger.m_filter_shift', tip = 'More makes the print greener.' },
            { key = 'spk_printFollows', title = 'Compensate for film exposure', default = true, needs = printing,
                path = 'enlarger.print_exposure_compensation',
                tip = 'Keeps the print at normal brightness when film exposure changes.' },
        } },
        { title = 'Print development', controls = {
            { key = 'spk_printContrast', title = 'Contrast', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor', tip = '1 is the paper as made.' },
            { key = 'spk_contrastFast', title = 'Fast layer', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor_fast',
                tip = "Contrast of the paper's most sensitive layer, which forms the print's highlights." },
            { key = 'spk_contrastSlow', title = 'Slow layers', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor_slow',
                tip = "Contrast of the less sensitive layers, which form the print's darker tones." },
            { key = 'spk_contrastRed', title = 'Red', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor_red' },
            { key = 'spk_contrastGreen', title = 'Green', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor_green' },
            { key = 'spk_contrastBlue', title = 'Blue', default = 1, low = 0.5, high = 2, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.gamma_factor_blue' },
            { key = 'spk_exhaustion', title = 'Tired developer', default = 0, low = 0, high = 1, digits = 2, needs = printing,
                path = 'print_render.density_curves_morph.developer_exhaustion',
                tip = 'Developer exhaustion: changes how the tones level off at both ends, and keeps mid-grey in place.' },
            { key = 'spk_printTime', title = 'Developing time', default = 'standard', needs = { 'printTimes' },
                items = timeItems(paperOf), follows = { 'spk_film', 'spk_paper' },
                path = 'print_render.development_time', convert = timeOf(paperOf),
                tip = 'For black-and-white print stock measured at several times.' },
        } },
    } },
    { title = 'Paper', sections = {
        { title = 'Preflash', controls = {
            { key = 'spk_preflash', title = 'Amount', default = 0, low = 0, high = 0.5, digits = 3, needs = printing,
                path = 'enlarger.preflash_exposure',
                tip = 'A brief even exposure of the paper before printing. Tones down highlights and darkens the print; '
                    .. 'raise Brightness to make up for it.' },
            { key = 'spk_preflashYellow', title = 'Yellow filter', default = 0, low = -50, high = 50, digits = 0, needs = printing,
                path = 'enlarger.preflash_y_filter_shift' },
            { key = 'spk_preflashMagenta', title = 'Magenta filter', default = 0, low = -50, high = 50, digits = 0, needs = printing,
                path = 'enlarger.preflash_m_filter_shift' },
        } },
        { title = 'Viewing glare', controls = {
            { key = 'spk_glare', title = 'Glare', default = true,
                path = { 'print_render.glare.active', 'film_render.glare.active' },
                tip = 'Light reflected off the surface, which lifts the blacks a little.' },
            { key = 'spk_glareAmount', title = 'Amount', default = 0.03, low = 0, high = 0.3, digits = 3, needs = { 'glare' },
                path = { 'print_render.glare.percent', 'film_render.glare.percent' } },
            { key = 'spk_glareRoughness', title = 'Unevenness', default = 0.7, low = 0, high = 1, digits = 2, needs = { 'glare' },
                path = { 'print_render.glare.roughness', 'film_render.glare.roughness' } },
            { key = 'spk_glareBlur', title = 'Softness', default = 0.5, low = 0, high = 5, digits = 2, needs = { 'glare' },
                path = { 'print_render.glare.blur', 'film_render.glare.blur' }, tip = 'Pixels.' },
        } },
    } },
    { title = 'Texture', sections = {
        { title = 'Grain', controls = {
            { key = 'spk_grain', title = 'Grain', default = true, path = 'film_render.grain.active' },
            { key = 'spk_grainSize', title = 'Size', default = 1, low = 0.25, high = 8, digits = 2, needs = { 'grain' },
                path = 'film_render.grain.agx_particle_area_um2',
                convert = function(value) return 0.2 * value end,   -- the engine's default area
                tip = "Particle area relative to the engine's default." },
            { key = 'spk_grainBlur', title = 'Softness', default = 0.65, low = 0, high = 3, digits = 2, needs = { 'grain' },
                path = 'film_render.grain.blur', tip = 'Pixels. Best judged at 100%.' },
            { key = 'spk_grainLayers', title = 'Sub-layers', default = 1, low = 1, high = 4, digits = 0, needs = { 'grain' },
                path = 'film_render.grain.n_sub_layers', convert = round, tip = 'How many layers of grain build up each colour. A subtle effect.' },
        } },
        { title = 'Halation and scatter', controls = {
            { key = 'spk_halation', title = 'Halation', default = 1, low = 0, high = 4, digits = 2,
                path = 'film_render.halation.halation_amount', tip = 'Red glow around highlights. 1 is the measured amount.' },
            { key = 'spk_halationSize', title = 'Halation size', default = 1, low = 0.1, high = 5, digits = 2,
                path = 'film_render.halation.halation_spatial_scale' },
            { key = 'spk_bounces', title = 'Reflections', default = 3, low = 1, high = 5, digits = 0,
                path = 'film_render.halation.halation_n_bounces', convert = round,
                tip = 'How many times light bounces inside the film base.' },
            { key = 'spk_bounceDecay', title = 'Reflection strength', default = 0.5, low = 0, high = 1, digits = 2,
                path = 'film_render.halation.halation_bounce_decay', tip = 'How much light survives each further bounce.' },
            { key = 'spk_halationKeepsGrey', title = 'Keep mid-grey in place', default = true,
                path = 'film_render.halation.halation_renormalize',
                tip = 'Off, halation only adds light, which also lifts the shadows slightly.' },
            { key = 'spk_scatter', title = 'Scatter', default = 1, low = 0, high = 3, digits = 2,
                path = 'film_render.halation.scatter_amount', tip = 'Light spreading within the emulsion: softens fine detail.' },
            { key = 'spk_scatterSize', title = 'Scatter size', default = 1, low = 0.1, high = 5, digits = 2,
                path = 'film_render.halation.scatter_spatial_scale' },
        } },
        { title = 'Highlight boost', controls = {
            { key = 'spk_boost', title = 'Boost', default = 0, low = 0, high = 6, digits = 1,
                path = 'film_render.halation.boost_ev',
                tip = 'Stops. Restores the brightness of clipped lights so that they glow as they would on film.' },
            { key = 'spk_boostStart', title = 'Starts at', default = 4, low = 0, high = 8, digits = 1, needs = { 'boost' },
                path = 'film_render.halation.protect_ev', tip = 'Stops above mid-grey.' },
            { key = 'spk_boostRamp', title = 'Ramp', default = 0.3, low = 0, high = 1, digits = 2, needs = { 'boost' },
                path = 'film_render.halation.boost_range', tip = 'How quickly the boost comes in.' },
        } },
    } },
    { title = 'Colour', sections = {
        { title = 'Colour couplers', controls = {
            { key = 'spk_couplers', title = 'Amount', default = 1, low = 0, high = 2, digits = 2,
                path = 'film_render.dir_couplers.amount',
                tip = 'Interaction between the dye layers: more gives stronger colour separation and saturation.' },
            { key = 'spk_couplersSame', title = 'Within a layer', default = 1, low = 0, high = 2, digits = 2,
                path = 'film_render.dir_couplers.inhibition_samelayer', tip = 'More lowers contrast.' },
            { key = 'spk_couplersOther', title = 'Between layers', default = 1, low = 0, high = 2, digits = 2,
                path = 'film_render.dir_couplers.inhibition_interlayer', tip = 'More raises saturation.' },
            { key = 'spk_couplersSize', title = 'Edge effect size', default = 20, low = 0, high = 100, digits = 0,
                path = 'film_render.dir_couplers.diffusion_size_um',
                tip = 'Micrometres. How far couplers travel: affects apparent sharpness.' },
            { key = 'spk_couplersTail', title = 'Wide effect size', default = 200, low = 0, high = 400, digits = 0,
                path = 'film_render.dir_couplers.diffusion_tail_um', tip = 'Micrometres.' },
            { key = 'spk_couplersTailShare', title = 'Wide effect share', default = 0.06, low = 0, high = 1, digits = 2,
                path = 'film_render.dir_couplers.diffusion_tail_weight' },
        } },
        { title = 'Colour science', controls = {
            { key = 'spk_spectra', title = 'Spectra from', default = 'hanatos2025', path = 'settings.rgb_to_raw_method',
                tip = 'How colours are turned into the light spectra that expose the film.',
                items = {
                    { title = 'Hanatos 2025', value = 'hanatos2025' },
                    { title = 'Arctic 2026 (alpha)', value = 'arctic2026alpha02' },
                    { title = 'Mallett 2019 (sRGB colours only)', value = 'mallett2019' },
                } },
            { key = 'spk_window', title = 'Limit spectra to visible light', default = true, needs = { 'hanatos' },
                path = 'settings.apply_hanatos2025_adaptation_window',
                tip = "Hanatos 2025's adaptation window." },
            { key = 'spk_cat16', title = 'CAT16 white adaptation', default = true, path = 'settings.use_cat16',
                tip = 'Better blues and violets than the older CAT02.' },
            { key = 'spk_inputGamut', title = 'Extreme colours in', default = 'xy',
                path = 'io.input_gamut_compress.algorithm',
                tip = 'Brings impossible colours into range before they reach the film.',
                items = {
                    { title = 'Compress', value = 'xy' },
                    { title = 'Leave as they are', value = 'off' },
                } },
            { key = 'spk_outputGamut', title = 'Extreme colours out', default = 'cam16ucs',
                path = 'io.output_gamut_compress.algorithm',
                tip = 'Fits film colours into the output colour space.',
                items = {
                    { title = 'CAM16-UCS', value = 'cam16ucs' },
                    { title = 'OkLCh', value = 'oklch' },
                    { title = 'OkLrab', value = 'oklrab' },
                    { title = 'ACES gamut compression', value = 'aces_rgc' },
                    { title = 'Clip', value = 'off' },
                } },
        } },
    } },
    { title = 'Lens filter', sections = {
        { title = 'Diffusion filter on the camera', controls = diffusionFilter(
            'spk_diffusion', 'camera.diffusion_filter', 'lensFilter', {}, 'Highlights glow into the shadows.') },
    } },
    { title = 'Print filter', sections = {
        { title = 'Diffusion filter on the enlarger', controls = diffusionFilter(
            'spk_printDiffusion', 'enlarger.diffusion_filter', 'printFilter', printing,
            'When printing from a negative, shadows glow into the highlights.') },
    } },
    { title = 'Scan', sections = {
        { title = 'Scanner', controls = {
            { key = 'spk_scanBlur', title = 'Softness', default = 0, low = 0, high = 5, digits = 2,
                path = 'scanner.lens_blur', tip = 'Pixels.' },
            { key = 'spk_sharpenRadius', title = 'Sharpen radius', default = 0.7, low = 0, high = 3, digits = 2,
                path = 'scanner.unsharp_mask.1', tip = 'Pixels. Best judged at 100%.' },
            { key = 'spk_sharpenAmount', title = 'Sharpen amount', default = 0.7, low = 0, high = 2, digits = 2,
                path = 'scanner.unsharp_mask.2' },
            { key = 'spk_whiteCorrection', title = 'Set the white point', default = false, path = 'scanner.white_correction' },
            { key = 'spk_whiteLevel', title = 'White level', default = 0.98, low = 0.5, high = 1, digits = 3,
                needs = { 'whitePoint' }, path = 'scanner.white_level' },
            { key = 'spk_blackCorrection', title = 'Set the black point', default = false, path = 'scanner.black_correction' },
            { key = 'spk_blackLevel', title = 'Black level', default = 0.01, low = 0, high = 0.5, digits = 3,
                needs = { 'blackPoint' }, path = 'scanner.black_level' },
        } },
        { title = 'Output', controls = {
            { key = 'spk_space', title = 'Colour space', default = 'sRGB', context = 'dialog',
                items = {
                    { title = 'sRGB', value = 'sRGB' },
                    { title = 'ProPhoto RGB', value = 'ProPhotoRGB' },
                } },
            { key = 'spk_precision', title = 'Precision', default = 'fast',
                tip = 'Reference is several times slower and needs much more memory. Previews are always fast.',
                items = {
                    { title = 'Fast (GPU)', value = 'fast' },
                    { title = 'Reference (CPU, slow)', value = 'reference' },
                } },
        } },
    } },
}

--- True when everything the control needs is in place.
function Parameters.applies(control, settings)
    for _, name in ipairs(control.needs or {}) do
        if not Parameters.conditions[name].test(settings) then return false end
    end
    return true
end

--- Call `action` with every control.
function Parameters.each(action)
    for _, tab in ipairs(Parameters.tabs) do
        for _, section in ipairs(tab.sections) do
            for _, control in ipairs(section.controls) do action(control) end
        end
    end
end

return Parameters
