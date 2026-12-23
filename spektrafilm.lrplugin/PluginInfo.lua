-- The plug-in's page in the Plug-in Manager: is it ready, and who made what.

local LrHttp = import 'LrHttp'

local Engine = require 'Engine'

local function link(f, title, url)
    return f:push_button { title = title, action = function() LrHttp.openUrlInBrowser(url) end }
end

return {
    sectionsForTopOfDialog = function(f)
        return {
            {
                title = 'Film simulation',
                f:static_text {
                    title = Engine.problem() or 'Ready. Use Library or File > Plug-in Extras > Film Simulation, '
                        .. 'or add "Film Simulation" under Post-Process Actions in the Export dialog.',
                    width_in_chars = 70, height_in_lines = 3, wrap = true,
                },
                f:static_text {
                    title = 'Film modeling powered by spektrafilm, by Andrea Volpato (GPLv3; film profiles '
                        .. 'CC BY-SA 4.0), running on the spektrafilm-rs engine by turbasvin (GPLv3).',
                    width_in_chars = 70, height_in_lines = 3, wrap = true,
                },
                f:row {
                    link(f, 'spektrafilm', 'https://github.com/andreavolpato/spektrafilm'),
                    link(f, 'spektrafilm-rs', 'https://github.com/turbasvin/spektrafilm-rs'),
                },
            },
        }
    end,
}
