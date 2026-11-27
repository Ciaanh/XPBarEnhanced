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
-- REGIONAL UNIQUE NAMES (Forever)
-------------------------------------------------------------------
-- Forever names characters "Given Family", unique across the region, and
-- hides the realms (several internal ones back a ruleset; GetRealmName() is
-- mostly empty). The key there is the full name. The family name can be
-- missing while the client has not cached it: the key is then provisional
-- (the given name alone) and resolved again at PLAYER_LOGIN.

-- Every per-character store. A store absent from the database is skipped.
local PER_CHARACTER_STORES = {
    "sessionData", "reputationSessionData", "housingSessionData", "honorSessionData",
    "professionSessionData", "killXPData", "historyData",
}
-- Kill samples kept per character (KillXP's KEEP).
local KILL_SAMPLES_KEEP = 20

local function PlainString(value)
    if issecretvalue and issecretvalue(value) then return nil end
    if type(value) ~= "string" or value == "" then return nil end
    return value
end

local function PlainNumber(value)
    if issecretvalue and issecretvalue(value) then return nil end
    return type(value) == "number" and value or nil
end

---Whether the client names characters regionally (Forever).
function Database.UsesRegionalNames()
    local enabled = rawget(_G, "RegionalUniqueNamesEnabled")
    if not enabled then return false end
    local ok, on = pcall(enabled)
    return ok and on == true
end

---Given and family names from a name API's two returns. The game gives
---either "Given Family" in the first (the player, on the beta: the second is
---then a realm) or "Given", "Family".
---@return string|nil given, string|nil family
function Database.SplitRegionalName(name, second)
    name, second = PlainString(name), PlainString(second)
    if not name then return nil, nil end
    local given, family = name:match("^(%S+)%s+(.+)$")
    if given then return given, family end
    return name, second
end

---The player's regional key: "Given Family", or the given name alone
---(provisional) while the family name is unknown.
---@return string|nil key, boolean complete
local function RegionalPlayerKey()
    local read = rawget(_G, "UnitNameUnmodified") or rawget(_G, "UnitFullName") or UnitName
    local ok, name, second = pcall(read, "player")
    if not ok then return nil, false end
    local given, family = Database.SplitRegionalName(name, second)
    if not given then return nil, false end
    if family then return given .. " " .. family, true end
    return given, false
end

---Put the data of `fromKey` under `toKey`: a store `toKey` lacks takes the
---entry, kill samples are merged, the profile assignment follows.
---@param keep boolean leave the `fromKey` entries in place
local function CarryOver(db, fromKey, toKey, keep)
    for _, storeKey in ipairs(PER_CHARACTER_STORES) do
        local store = db[storeKey]
        local old = type(store) == "table" and store[fromKey] or nil
        if type(old) == "table" and next(old) ~= nil then
            local current = store[toKey]
            if type(current) ~= "table" or next(current) == nil then
                store[toKey] = old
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
        if not keep and type(store) == "table" then
            store[fromKey] = nil
        end
    end
    local profiles = db.characterProfileKeys
    if type(profiles) == "table" then
        if profiles[toKey] == nil and profiles[fromKey] ~= nil then
            profiles[toKey] = profiles[fromKey]
        end
        if not keep then profiles[fromKey] = nil end
    end
end

---Once per regional key, carry the data of the key this character had before:
---"Given-Realm" (the realm keys) or "Given-" (an empty realm). With several,
---the old character at or below the current level with the highest level
---wins, then the most recent. The old entries stay where they are.
---@param db table
---@param playerKey string "Given Family"
---@param level number|nil the character's level now
---@return string|nil oldKey the key whose data was carried over
function Database.MigrateToRegionalKey(db, playerKey, level)
    if type(db) ~= "table" or type(playerKey) ~= "string" then return nil end
    local given = playerKey:match("^(%S+)%s+%S")
    if not given then return nil end
    db._regionalKeyMigrated = type(db._regionalKeyMigrated) == "table" and db._regionalKeyMigrated or {}
    local done = db._regionalKeyMigrated
    if done[playerKey] ~= nil then return nil end

    local candidates, seen = {}, {}
    local function consider(key)
        if type(key) ~= "string" or key == playerKey or seen[key] then return end
        local oldName = key:match("^(.-)%-.*$")
        if oldName == given or oldName == playerKey then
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
    CarryOver(db, oldKey, playerKey, true)
    done[playerKey] = oldKey
    return oldKey
end

local function PlayerLevel()
    local level = PlainNumber(UnitLevel and UnitLevel("player"))
    return (level and level > 0) and level or nil
end

---Work out the player's key: the regional full name where the client uses
---regional names, "Name-Realm" elsewhere.
---@return string key, boolean complete
local function ResolvePlayerKey()
    if Database.UsesRegionalNames() then
        local key, complete = RegionalPlayerKey()
        if key then return key, complete end
    end
    local playerName = GetSafePlayerName()
    local realmName = GetRealmName() or "Unknown"
    return string.format("%s-%s", playerName, realmName), true
end

---PLAYER_LOGIN: a provisional regional key (the family name was not known at
---load) is resolved again; what was written under it moves to the full key.
function Database:RefreshPlayerKey()
    if Database._keyComplete ~= false then return end
    local provisional = Addon.playerKey
    local key, complete = ResolvePlayerKey()
    if not complete or key == provisional then return end
    local db = self:GetDB()
    if provisional then
        CarryOver(db, provisional, key, false)
    end
    Addon.playerKey = key
    Database._keyComplete = true
    Database.MigrateToRegionalKey(db, key, PlayerLevel())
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
    local key, complete = ResolvePlayerKey()
    Addon.playerKey = key
    Database._keyComplete = complete
    if complete and Database.UsesRegionalNames() then
        Database.MigrateToRegionalKey(Addon.db, key, PlayerLevel())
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
        local key, complete = ResolvePlayerKey()
        Addon.playerKey = key
        Database._keyComplete = complete
    end
    return Addon.playerKey
end

return Database
