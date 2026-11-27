-- XP Bar Enhanced - Database.lua
-- Simplified database management

---@class Database
---@field Initialize fun(self: Database) Initialize the database with defaults
---@field GetDB fun(self: Database): table Get the root saved-variables table
---@field GetSessionData fun(self: Database): table Get the session data table
---@field GetPlayerKey fun(self: Database): string Get the player-realm key

local Addon = XPBarEnhanced
Addon.Database = Addon.Database or {}

local Database = Addon.Database

-- Resolve the player's character name for the per-character storage key.
-- Forever is realmless and identifies characters by first + last name, so only
-- that flavor uses UnitFullName. Other clients keep their normal UnitName path.
local function GetSafePlayerName()
    if Addon.Client == Addon.Clients.FOREVER and UnitFullName then
        local fullName = UnitFullName("player")
        if type(fullName) == "string" and fullName ~= "" then
            return fullName
        end
    end

    local unitName = UnitName and UnitName("player")
    if type(unitName) == "string" and unitName ~= "" then
        return unitName
    end

    if C_PlayerInfo and C_PlayerInfo.GetName and PlayerLocation and PlayerLocation.CreateFromUnit then
        local ok, name = pcall(function()
            return C_PlayerInfo.GetName(PlayerLocation:CreateFromUnit("player"))
        end)
        if ok and type(name) == "string" and name ~= "" then
            return name
        end
    end
    return UnitName("player") or "Unknown"
end

-------------------------------------------------------------------
-- REALMLESS FOREVER: carry the old "Name-Realm" data over
-------------------------------------------------------------------

-- Every per-character store. A store absent from the database is skipped.
local PER_CHARACTER_STORES = {
    "sessionData", "reputationSessionData", "housingSessionData", "honorSessionData",
    "professionSessionData", "killXPData", "historyData",
}
-- Kill samples kept per character (KillXP's KEEP).
local KILL_SAMPLES_KEEP = 20

local function Plain(value)
    if issecretvalue and issecretvalue(value) then return nil end
    return value
end

---Forever moved to region-wide unique names: GetRealmName() is empty and the
---key became "Name-", which left every store under the old "Name-Realm" keys.
---Once per new key, pick the old key this character had and carry its data:
---a store the new key does not have yet takes the old entry, kill samples are
---merged, and the profile assignment follows. The old entries stay where they
---are. With the same name on several old realms, the old character at or
---below the current level with the highest level wins, then the most recent.
---@param db table
---@param playerKey string the new, realmless key
---@param level number|nil the character's level now
---@return string|nil oldKey the key whose data was carried over
function Database.MigrateRealmlessKey(db, playerKey, level)
    if type(db) ~= "table" or type(playerKey) ~= "string" then return nil end
    local name = playerKey:match("^(.-)%-$")
    if not name or name == "" then return nil end
    db._realmlessMigrated = type(db._realmlessMigrated) == "table" and db._realmlessMigrated or {}
    local done = db._realmlessMigrated
    if done[playerKey] ~= nil then return nil end
    local first = name:match("^(%S+)") or name

    -- Old keys of this name, across every store and the profile assignments.
    local candidates, seen = {}, {}
    local function consider(key)
        if type(key) ~= "string" or seen[key] then return end
        local oldName, realm = key:match("^(.-)%-(.+)$")
        if realm and realm ~= "" and (oldName == name or oldName == first) then
            seen[key] = true
            table.insert(candidates, key)
        end
    end
    for _, storeKey in ipairs(PER_CHARACTER_STORES) do
        if type(db[storeKey]) == "table" then
            for key in pairs(db[storeKey]) do consider(key) end
        end
    end
    if type(db.characterProfileKeys) == "table" then
        for key in pairs(db.characterProfileKeys) do consider(key) end
    end
    if #candidates == 0 then
        done[playerKey] = false
        return nil
    end

    local sessions = type(db.sessionData) == "table" and db.sessionData or {}
    local function facts(key)
        local s = type(sessions[key]) == "table" and sessions[key] or {}
        return tonumber(s.lastLevel) or 0, tonumber(s.lastUpdate) or 0
    end
    table.sort(candidates, function(a, b)
        local la, ua = facts(a)
        local lb, ub = facts(b)
        if level then
            local fitA, fitB = la <= level, lb <= level
            if fitA ~= fitB then return fitA end
        end
        if la ~= lb then return la > lb end
        if ua ~= ub then return ua > ub end
        return a < b
    end)
    local oldKey = candidates[1]

    for _, storeKey in ipairs(PER_CHARACTER_STORES) do
        local store = db[storeKey]
        local old = type(store) == "table" and store[oldKey] or nil
        if type(old) == "table" then
            local current = store[playerKey]
            if type(current) ~= "table" or next(current) == nil then
                store[playerKey] = old
            elseif storeKey == "killXPData" and type(old.samples) == "table" then
                local merged = {}
                for _, sample in ipairs(old.samples) do table.insert(merged, sample) end
                for _, sample in ipairs(type(current.samples) == "table" and current.samples or {}) do
                    table.insert(merged, sample)
                end
                while #merged > KILL_SAMPLES_KEEP do table.remove(merged, 1) end
                current.samples = merged
            end
        end
    end
    local profiles = db.characterProfileKeys
    if type(profiles) == "table" and profiles[playerKey] == nil and profiles[oldKey] ~= nil then
        profiles[playerKey] = profiles[oldKey]
    end

    done[playerKey] = oldKey
    return oldKey
end

-------------------------------------------------------------------
-- INITIALIZATION
-------------------------------------------------------------------

function Database:Initialize()
    -- Create database if it doesn't exist
    if type(XPBarEnhancedDB) ~= "table" then
        XPBarEnhancedDB = {}
    end

    -- Leveller gained showKillsToLevelText in 1.3.1. Settings saved on Leveller
    -- before that lack the key, would read its default (off) and show as
    -- Custom from the update on. Before the merge, which fills the key in.
    local function MigrateLeveller(settings)
        if type(settings) == "table" and settings.readoutPreset == "leveller"
            and settings.showKillsToLevelText == nil then
            settings.showKillsToLevelText = true
        end
    end
    MigrateLeveller(XPBarEnhancedDB)
    if type(XPBarEnhancedDB.profiles) == "table" then
        for _, profile in pairs(XPBarEnhancedDB.profiles) do
            MigrateLeveller(profile)
        end
    end

    -- Merge defaults if Utils available
    local Utils = Addon.Utils
    local defaults = Addon.defaults
    if Utils and Utils.MergeDefaults and defaults then
        Utils.MergeDefaults(XPBarEnhancedDB, defaults)
    end

    -- Set addon database reference
    Addon.db = XPBarEnhancedDB

    -- Optional profile system storage.
    local function ensureTable(key)
        if type(Addon.db[key]) ~= "table" then
            Addon.db[key] = {}
        end
    end

    ensureTable("profiles")
    ensureTable("characterProfileKeys")

    if Addon.db.secondaryBarPosition ~= nil and type(Addon.db.secondaryBarPosition) ~= "table" then
        Addon.db.secondaryBarPosition = nil
    end

    if Addon.db.secondaryBarPosition
        and Addon.db.secondaryBarPosition.relativeTo == "SecondaryStatusTrackingBarContainer"
        and Addon.db.secondaryBarPosition.point == "CENTER"
        and Addon.db.secondaryBarPosition.relativePoint == "CENTER"
        and (Addon.db.secondaryBarPosition.x or 0) == 0
        and (Addon.db.secondaryBarPosition.y or 0) == 0 then
        Addon.db.secondaryBarPosition = {
            point = "BOTTOM",
            relativeTo = "UIParent",
            relativePoint = "BOTTOM",
            x = 0,
            y = 34,
        }
    end

    -- Migrate single secondaryBarPosition to per-style secondaryBarPositions table.
    -- Runs once; after migration the old key is removed.
    if Addon.db.secondaryBarPosition then
        if not Addon.db.secondaryBarPositions then
            local style = Addon.db.barStyle or "flat"
            Addon.db.secondaryBarPositions = { [style] = Addon.db.secondaryBarPosition }
        end
        Addon.db.secondaryBarPosition = nil
    end

    ensureTable("secondaryBarPositions")
    ensureTable("sessionData")
    ensureTable("reputationSessionData")
    ensureTable("housingSessionData")
    ensureTable("honorSessionData")
    ensureTable("professionSessionData")
    ensureTable("killXPData")
    ensureTable("historyData")

    -- Set player key
    local playerName = GetSafePlayerName()
    local realmName = GetRealmName() or "Unknown"
    Addon.playerKey = string.format("%s-%s", playerName, realmName)

    if Addon.Client == Addon.Clients.FOREVER and realmName == "" then
        local level = Plain(UnitLevel and UnitLevel("player"))
        level = (type(level) == "number" and level > 0) and level or nil
        Database.MigrateRealmlessKey(Addon.db, Addon.playerKey, level)
    end

    -- Backward-compatible migration from older activeProfile experiments.
    if Addon.db.activeProfile ~= nil then
        Addon.db.characterProfileKeys[Addon.playerKey] = Addon.db.activeProfile
        Addon.db.activeProfile = nil
    end
end

-------------------------------------------------------------------
-- DATABASE ACCESS
-------------------------------------------------------------------

---Return the root saved-variables database table
function Database:GetDB()
    return Addon.db or {}
end

---Return the per-character subtable of a session store, migrating any legacy
---flat (account-wide) data to the current character once. Session stores are
---keyed by player-realm so alts do not inherit each other's played time.
local function getPerCharacterTable(db, storeKey)
    db[storeKey] = db[storeKey] or {}
    local store = db[storeKey]
    db._migrationFlags = db._migrationFlags or {}
    local migrations = db._migrationFlags
    local playerKey = Database:GetPlayerKey()

    if not migrations[storeKey] then
        -- Legacy layout: session fields stored directly on the store table.
        if store.sessionStart ~= nil or store.lastUpdate ~= nil then
            local legacy = {}
            for k, v in pairs(store) do
                legacy[k] = v
                store[k] = nil
            end
            store[playerKey] = legacy
        end
        migrations[storeKey] = true
    end

    store[playerKey] = store[playerKey] or {}
    return store[playerKey]
end

---Return the session data table stored in the database
function Database:GetSessionData()
    return getPerCharacterTable(self:GetDB(), "sessionData")
end

---Return the reputation session data table stored in the database
function Database:GetReputationSessionData()
    return getPerCharacterTable(self:GetDB(), "reputationSessionData")
end

---Return the housing session data table stored in the database
function Database:GetHousingSessionData()
    return getPerCharacterTable(self:GetDB(), "housingSessionData")
end

---Return the honor session data table stored in the database
function Database:GetHonorSessionData()
    return getPerCharacterTable(self:GetDB(), "honorSessionData")
end

---Return the profession session data table stored in the database
function Database:GetProfessionSessionData()
    return getPerCharacterTable(self:GetDB(), "professionSessionData")
end

---Return the kill XP samples table stored in the database
function Database:GetKillXPData()
    return getPerCharacterTable(self:GetDB(), "killXPData")
end

---Return the lifetime history table (played time, XP, quests) of this character
function Database:GetHistoryData()
    return getPerCharacterTable(self:GetDB(), "historyData")
end

---Return the cached player/realm key used for per-character storage
function Database:GetPlayerKey()
    -- Generate playerKey on-demand if not yet initialized
    if not Addon.playerKey then
        local playerName = GetSafePlayerName()
        local realmName = GetRealmName() or "Unknown"
        Addon.playerKey = string.format("%s-%s", playerName, realmName)
    end
    return Addon.playerKey
end

return Database
