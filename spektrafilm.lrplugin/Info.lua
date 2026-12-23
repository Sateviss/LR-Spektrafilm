return {
    LrSdkVersion = 13.0,
    LrSdkMinimumVersion = 10.0,
    LrToolkitIdentifier = 'dev.sateviss.spektrafilm',
    LrPluginName = 'spektrafilm',
    LrPluginInfoUrl = 'https://github.com/andreavolpato/spektrafilm',
    LrPluginInfoProvider = 'PluginInfo.lua',

    -- Library > Plug-in Extras, and File > Plug-in Extras (reachable from Develop).
    LrLibraryMenuItems = {
        { title = 'Film Simulation...', file = 'FilmDialog.lua', enabledWhen = 'photosSelected' },
        { title = 'Repeat Last Film Simulation', file = 'RepeatLast.lua', enabledWhen = 'photosSelected' },
    },
    LrExportMenuItems = {
        { title = 'Film Simulation...', file = 'FilmDialog.lua', enabledWhen = 'photosSelected' },
        { title = 'Repeat Last Film Simulation', file = 'RepeatLast.lua', enabledWhen = 'photosSelected' },
    },

    LrExportFilterProvider = {
        title = 'Film Simulation (spektrafilm)',
        file = 'FilmExportFilter.lua',
        id = 'spektrafilm',
    },

    VERSION = { major = 0, minor = 1, revision = 0 },
}
