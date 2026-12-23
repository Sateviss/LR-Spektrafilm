-- Plug-in Extras > Repeat Last Film Simulation: no dialog, last used settings.

local LrApplication = import 'LrApplication'
local LrDialogs = import 'LrDialogs'
local LrFunctionContext = import 'LrFunctionContext'
local LrPrefs = import 'LrPrefs'

local Batch = require 'Batch'
local Engine = require 'Engine'
local Settings = require 'Settings'

LrFunctionContext.postAsyncTaskWithContext('Repeat film simulation', function(context)
    LrDialogs.attachErrorDialogToFunctionContext(context)
    local problem = Engine.problem()
    if problem then
        LrDialogs.message('spektrafilm is not ready', problem, 'critical')
        return
    end
    local photos = Batch.stills(LrApplication.activeCatalog():getTargetPhotos())
    if #photos > 0 then Batch.run(context, photos, Settings.snapshot(LrPrefs.prefsForPlugin())) end
end)
