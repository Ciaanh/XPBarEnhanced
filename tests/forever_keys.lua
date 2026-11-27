-- Forever's region-wide names: GetRealmName() is empty and the key became "Name-". The data of
-- the old "Name-Realm" key is carried over once: stores the new key lacks, kill samples merged,
-- the profile assignment; with the same name on two old realms, the level decides.
local H = dofile((arg[1] or ".") .. "/tests/harness.lua")

H.interface = 16001
H.player.name, H.player.realm, H.player.level = "Orsu", "", 9

local old7, old10 = "Orsu-Realm 7 PvE", "Orsu-Realm 10 RP"
local db = {
    sessionData = {
        [old7] = { lastLevel = 8, lastUpdate = 1000, realTotalTime = 50000 },
        [old10] = { lastLevel = 40, lastUpdate = 2000, questXP = 99999 },
        ["Other-Realm 7 PvE"] = { lastLevel = 5 },
    },
    killXPData = {
        [old7] = { samples = { {level = 8, base = 50}, {level = 8, base = 52} } },
        ["Orsu-"] = { samples = { {level = 9, base = 60} } },
    },
    reputationSessionData = { [old7] = { factionID = 72 } },
    characterProfileKeys = { [old7] = "Leveller" },
    profiles = { Leveller = {} },
}
local Addon = H.Load(db)
H.Login()

H.Section("Key")
H.Check("Forever resolved", Addon.Client, Addon.Clients.FOREVER)
H.Check("the realmless key", Addon.Database:GetPlayerKey(), "Orsu-")

H.Section("Migration")
local saved = XPBarEnhancedDB
H.Check("the old character at or below the level wins", saved._realmlessMigrated["Orsu-"], old7)
H.Check("a store the new key lacked takes the old entry", saved.reputationSessionData["Orsu-"].factionID, 72)
H.Check("the session comes along (the total played time)", (saved.sessionData["Orsu-"].realTotalTime or 0) >= 50000, true)
local samples = saved.killXPData["Orsu-"].samples
H.Check("kill samples are merged", #samples, 3)
H.Check("the old ones first", samples[1].base, 50)
H.Check("the profile assignment follows", saved.characterProfileKeys["Orsu-"], "Leveller")
H.Check("the old entries stay", saved.sessionData[old7] ~= nil, true)

H.Section("Once")
local ns = H.Reload()
H.Check("the reload keeps the merged samples as they are", #XPBarEnhancedDB.killXPData["Orsu-"].samples, 3)
H.CheckNoErrors("no error")

H.Section("Choosing between realms")
local pick = H.ns.Database.MigrateRealmlessKey
local function Try(level)
    local copy = {
        sessionData = {
            ["Ciaanh-A"] = { lastLevel = 12, lastUpdate = 5 },
            ["Ciaanh-B"] = { lastLevel = 30, lastUpdate = 1 },
        },
    }
    return pick(copy, "Ciaanh-", level)
end
H.Check("level 20: the level 12 character", Try(20), "Ciaanh-A")
H.Check("level 35: the level 30 character", Try(35), "Ciaanh-B")
H.Check("level unknown: the higher level", Try(nil), "Ciaanh-B")
H.Check("a name with a surname matches its first name", pick({sessionData = {["Ciaanh-A"] = {}}}, "Ciaanh Brightwood-", 10), "Ciaanh-A")
H.Check("no old key: nothing", pick({sessionData = {}}, "New-", 10), nil)
H.Check("a key with a realm is left alone", pick({sessionData = {["X-A"] = {}}}, "X-B", 10), nil)
H.Done()
