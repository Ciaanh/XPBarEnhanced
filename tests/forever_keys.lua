-- Forever's regional unique names: characters are "Given Family", realms are hidden. The key is
-- the full name; the data of the old "Given-Realm" or "Given-" key is carried over once; a family
-- name unknown at load gives a provisional key, resolved at PLAYER_LOGIN.
local H = dofile((arg[1] or ".") .. "/tests/harness.lua")

H.interface = 16001
H.player.name, H.player.realm, H.player.level = "Malgraanh", "", 3
H.player.surname = "Eyrafnir"
function RegionalUniqueNamesEnabled() return true end
function UnitNameUnmodified() return H.player.name, H.player.surname end

local old7, old10, blank = "Malgraanh-Realm 7 PvE", "Malgraanh-Realm 10 RP", "Malgraanh-"
local db = {
    sessionData = {
        [old7] = { lastLevel = 2, lastUpdate = 1000 },
        [old10] = { lastLevel = 2, lastUpdate = 500 },
        [blank] = { lastLevel = 3, lastUpdate = 2000, realTotalTime = 50000 },
        ["Other-Realm 7 PvE"] = { lastLevel = 5 },
    },
    killXPData = {
        [blank] = { samples = { {level = 3, base = 50}, {level = 3, base = 52} } },
    },
    reputationSessionData = { [old7] = { factionID = 72 } },
    characterProfileKeys = { [blank] = "Leveller" },
    profiles = { Leveller = {} },
}
local Addon = H.Load(db)
H.Login()
local saved = XPBarEnhancedDB

H.Section("Key")
H.Check("the full name", Addon.Database:GetPlayerKey(), "Malgraanh Eyrafnir")

H.Section("Migration")
H.Check("the old key at the current level wins", saved._regionalKeyMigrated["Malgraanh Eyrafnir"], blank)
H.Check("its session comes along (the total played time)",
    (saved.sessionData["Malgraanh Eyrafnir"].realTotalTime or 0) >= 50000, true)
H.Check("its kill samples", #saved.killXPData["Malgraanh Eyrafnir"].samples, 2)
H.Check("the profile assignment follows", saved.characterProfileKeys["Malgraanh Eyrafnir"], "Leveller")
H.Check("the old entries stay", saved.sessionData[blank] ~= nil and saved.sessionData[old7] ~= nil, true)
H.Check("another old key's store is not taken",
    (saved.reputationSessionData["Malgraanh Eyrafnir"] or {}).factionID, nil)
H.Reload()
H.Check("once: a reload carries nothing again", #XPBarEnhancedDB.killXPData["Malgraanh Eyrafnir"].samples, 2)
H.CheckNoErrors("no error")

H.Section("Family name known at login only")
H.player.name, H.player.surname, H.player.level = "Orsu", nil, 9
local late = {
    sessionData = { ["Orsu-Realm 7 PvE"] = { lastLevel = 8, lastUpdate = 1000, realTotalTime = 7000 } },
}
-- The load sees no family name; PLAYER_LOGIN does.
local ns = H.Load(late)
H.Check("provisional key at load", ns.Database:GetPlayerKey(), "Orsu")
H.player.surname = "Brightwood"
H.Login()
H.Check("resolved at login", ns.Database:GetPlayerKey(), "Orsu Brightwood")
H.Check("the old realm data came along",
    (XPBarEnhancedDB.sessionData["Orsu Brightwood"].realTotalTime or 0) >= 7000, true)
H.Check("nothing left under the provisional key", XPBarEnhancedDB.sessionData["Orsu"], nil)
H.CheckNoErrors("no error")

H.Section("Name shapes")
local split = ns.Database.SplitRegionalName
local g, f = split("Malgraanh", "Eyrafnir")
H.Check("given, family", g .. "|" .. f, "Malgraanh|Eyrafnir")
g, f = split("Malgraanh Eyrafnir", "Classic Beta PvE")
H.Check("the full name in the first return, a realm in the second", g .. "|" .. f, "Malgraanh|Eyrafnir")
g, f = split("Orsu", "")
H.Check("no family name", f, nil)

H.Section("Choosing between old keys")
local pick = ns.Database.MigrateToRegionalKey
local function Try(level)
    return pick({
        sessionData = {
            ["Ciaanh-A"] = { lastLevel = 12, lastUpdate = 5 },
            ["Ciaanh-B"] = { lastLevel = 30, lastUpdate = 1 },
        },
    }, "Ciaanh Stormwind", level)
end
H.Check("level 20: the level 12 character", Try(20), "Ciaanh-A")
H.Check("level 35: the level 30 character", Try(35), "Ciaanh-B")
H.Check("level unknown: the higher level", Try(nil), "Ciaanh-B")
H.Check("a beta full-name key matches", pick({sessionData = {["Ciaanh Stormwind-Beta"] = {}}}, "Ciaanh Stormwind", 10), "Ciaanh Stormwind-Beta")
H.Check("no old key: nothing", pick({sessionData = {}}, "New Name", 10), nil)
H.Check("a key without a family name is no regional key", pick({sessionData = {["X-A"] = {}}}, "X", 10), nil)

H.Section("Other clients keep Name-Realm")
RegionalUniqueNamesEnabled = nil
H.interface = 120107
H.player.name, H.player.realm = "Tester", "Realm"
ns = H.Load(nil)
H.Check("Retail key", ns.Database:GetPlayerKey(), "Tester-Realm")
H.Done()
