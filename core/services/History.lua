-- XP Bar Enhanced - History.lua
-- Lifetime statistics kept per character, for the Stats window's History tab:
-- when the character is played (hours of the day, days of the week), XP gained
-- (quests, kills, other) and rested XP used, the quests accepted, turned in and
-- abandoned (time taken, gold, the colour the quest log gave them), the quests
-- that paid the most XP and the time each level took. Nothing here is sent
-- anywhere; /xpbe resethistory clears it.

local Addon = XPBarEnhanced
Addon.History = Addon.History or {}

local History = Addon.History

-- Seconds between two counts of played time. A tick longer than MAX_TICK
-- (the client was suspended) is counted as MAX_TICK.
local TICK_SECONDS = 30
local MAX_TICK = 90
-- A quest accepted and never turned in (abandoned) is forgotten after this.
local PENDING_MAX_AGE = 30 * 24 * 3600
-- A turn-in slower than this is not a quest worked on in one go; it counts as
-- a quest but not towards the average time.
local MAX_QUEST_SECONDS = 7 * 24 * 3600
-- Seconds QUEST_REMOVED waits for the QUEST_TURNED_IN of the same quest.
local REMOVED_DELAY = 5
-- How many quests the best-paying list keeps, and how many levels the timeline.
local BEST_KEEP = 10
local LEVELS_KEEP = 100

-- The quest log's colours (QuestDifficultyColors keys) and the buckets they count in.
local COLOR_BUCKETS = {
    impossible = "red",
    verydifficult = "orange",
    difficult = "yellow",
    standard = "green",
    trivial = "grey",
}
History.BUCKETS = {"grey", "green", "yellow", "orange", "red"}

local function Store()
    return Addon.Database and Addon.Database.GetHistoryData and Addon.Database:GetHistoryData() or nil
end

local function Ensure(store)
    store.startedAt = store.startedAt or time()
    store.seconds = store.seconds or 0
    store.hours = store.hours or {}
    store.days = store.days or {}
    for h = 0, 23 do store.hours[h] = store.hours[h] or 0 end
    for d = 1, 7 do store.days[d] = store.days[d] or 0 end
    store.xp = store.xp or {}
    local xp = store.xp
    xp.quest = xp.quest or 0
    xp.other = xp.other or 0
    xp.kills = xp.kills or 0
    xp.rested = xp.rested or 0
    store.quests = store.quests or {}
    local q = store.quests
    q.accepted = q.accepted or 0
    q.turnedIn = q.turnedIn or 0
    q.abandoned = q.abandoned or 0
    q.tasks = q.tasks or 0
    q.money = q.money or 0
    q.timedCount = q.timedCount or 0
    q.timedSeconds = q.timedSeconds or 0
    q.scaling = q.scaling or 0
    for _, bucket in ipairs(History.BUCKETS) do q[bucket] = q[bucket] or 0 end
    store.best = store.best or {}
    store.levels = store.levels or {}
    store.pending = store.pending or {}
    return store
end

---The character's history, with every field present (nil when the database is not ready).
---@return table|nil
function History:Get()
    local store = Store()
    return store and Ensure(store) or nil
end

local function IsSecret(value)
    return (issecretvalue and issecretvalue(value)) and true or false
end

local function Plain(value)
    if IsSecret(value) or type(value) ~= "number" then return nil end
    return value
end

local function PlainString(value)
    if IsSecret(value) or type(value) ~= "string" or value == "" then return nil end
    return value
end

-------------------------------------------------------------------
-- QUEST FACTS
-------------------------------------------------------------------

---Quest colour bucket with the thresholds of the Classic clients' quest log,
---for a client without GetQuestDifficultyColor.
local function FallbackBucket(questLevel, playerLevel)
    local diff = questLevel - playerLevel
    if diff >= 5 then return "red" end
    if diff >= 3 then return "orange" end
    if diff >= -2 then return "yellow" end
    local greenRange = 0
    local getRange = rawget(_G, "GetQuestGreenRange") or rawget(_G, "UnitQuestTrivialLevelRange")
    if getRange then
        local ok, range = pcall(getRange, "player")
        if ok and type(range) == "number" then greenRange = range end
    end
    if -diff <= greenRange then return "green" end
    return "grey"
end

---The colour the quest log gives a quest of `questLevel`, as a bucket: the
---game's own GetQuestDifficultyColor (whose thresholds differ between clients,
---and for quests that scale with the character), read back through
---QuestDifficultyColors; the Classic thresholds where the client has neither.
---@param questLevel number|nil
---@param isScaling boolean|nil
---@return string|nil bucket "grey", "green", "yellow", "orange" or "red"; nil when the level is unknown
function History.QuestColor(questLevel, isScaling)
    if type(questLevel) ~= "number" or questLevel <= 0 then
        return nil
    end
    local getColor = rawget(_G, "GetQuestDifficultyColor")
    local colors = rawget(_G, "QuestDifficultyColors")
    if getColor and type(colors) == "table" then
        local ok, color = pcall(getColor, questLevel, isScaling and true or false)
        if ok and color then
            for key, bucket in pairs(COLOR_BUCKETS) do
                if colors[key] == color then
                    return bucket
                end
            end
        end
    end
    local playerLevel = UnitLevel("player")
    if type(playerLevel) ~= "number" then
        return nil
    end
    return FallbackBucket(questLevel, playerLevel)
end

---What the quest log says of a quest still in it: level, whether it scales
---with the character, title. Retail and Forever read C_QuestLog; the Classic
---clients the legacy GetQuestLogTitle at `logIndex`.
local function QuestFacts(questID, logIndex)
    local facts = {}
    local log = C_QuestLog
    if log and questID then
        if log.GetQuestDifficultyLevel then
            local ok, level = pcall(log.GetQuestDifficultyLevel, questID)
            if ok and Plain(level) and level > 0 then facts.level = level end
        end
        if log.GetLogIndexForQuestID and log.GetInfo then
            local ok, index = pcall(log.GetLogIndexForQuestID, questID)
            if ok and Plain(index) then
                local okInfo, info = pcall(log.GetInfo, index)
                if okInfo and type(info) == "table" then
                    facts.scaling = info.isScaling == true
                    facts.title = facts.title or PlainString(info.title)
                end
            end
        end
        if log.GetTitleForQuestID then
            local ok, title = pcall(log.GetTitleForQuestID, questID)
            if ok then facts.title = facts.title or PlainString(title) end
        end
    end
    local LegacyGetQuestLogTitle = rawget(_G, "GetQuestLogTitle")
    if LegacyGetQuestLogTitle and type(logIndex) == "number" and logIndex > 0 then
        local ok, title, level = pcall(LegacyGetQuestLogTitle, logIndex)
        if ok then
            facts.title = facts.title or PlainString(title)
            if not facts.level and Plain(level) and level > 0 then facts.level = level end
        end
    end
    return facts
end

---A quest's title when the log no longer holds it (Retail and Forever).
local function TitleOf(questID)
    local log = C_QuestLog
    if log and log.GetTitleForQuestID then
        local ok, title = pcall(log.GetTitleForQuestID, questID)
        if ok then return PlainString(title) end
    end
end

---World quests and bonus objectives are "accepted" by entering their area, so
---they are kept out of Accepted, Turned in, the timing and the colours.
local function IsTaskQuest(questID)
    if History._taskIDs and History._taskIDs[questID] then
        return true
    end
    local log, task = C_QuestLog, C_TaskQuest
    local checks = {
        log and log.IsWorldQuest,
        log and log.IsQuestTask,
        task and task.IsActive,
    }
    for i = 1, 3 do
        local fn = checks[i]
        if fn then
            local ok, yes = pcall(fn, questID)
            if ok and yes == true then return true end
        end
    end
    return false
end

-------------------------------------------------------------------
-- PLAYED TIME
-------------------------------------------------------------------

---Count `seconds` of play at the current local hour and weekday.
---@param seconds number
---@param at number|nil timestamp, default now
function History:AddPlayed(seconds, at)
    local store = self:Get()
    if not store or type(seconds) ~= "number" or seconds <= 0 then return end
    local now = (rawget(_G, "date") or os.date)("*t", at or time())
    store.hours[now.hour] = store.hours[now.hour] + seconds
    store.days[now.wday] = store.days[now.wday] + seconds
    store.seconds = store.seconds + seconds
end

function History:Tick()
    local clock = GetTime()
    local last = self._lastTick or clock
    self._lastTick = clock
    self:AddPlayed(math.min(clock - last, MAX_TICK))
end

---PLAYER_LOGOUT (and /reload): count the time since the last tick, which the
---ticker would otherwise drop.
function History:OnLogout()
    if self._initialized then
        self:Tick()
    end
end

-------------------------------------------------------------------
-- XP
-------------------------------------------------------------------

---Called by Session for every XP gain it credits.
---@param amount number
---@param source string "quest" or "other"
function History:OnXPGain(amount, source)
    local store = self:Get()
    if not store or type(amount) ~= "number" or amount <= 0 then return end
    local key = source == "quest" and "quest" or "other"
    store.xp[key] = store.xp[key] + amount
end

---Called by Session when a gain it credited to "other" turns out to be a
---quest's reward (QUEST_TURNED_IN after the XP update, on Forever).
---@param amount number
function History:OnXPReclassified(amount)
    local store = self:Get()
    if not store or type(amount) ~= "number" or amount <= 0 then return end
    local moved = math.min(amount, store.xp.other)
    store.xp.other = store.xp.other - moved
    store.xp.quest = store.xp.quest + moved
end

---Called by KillXP for every kill line: the XP the line reports, rested bonus
---included. Session credits the same XP as "other"; the window shows kills
---apart from the rest of "other".
---@param amount number
function History:OnKillXP(amount)
    local store = self:Get()
    if not store or type(amount) ~= "number" or amount <= 0 then return end
    store.xp.kills = store.xp.kills + amount
end

---Kill XP and the rest of "other" (gathering, exploration, dungeon ends...).
---Kills seen in a chat line that was secret are counted in the rest.
---@return number quest, number kills, number other
function History:GetXPSplit()
    local store = self:Get()
    if not store then return 0, 0, 0 end
    local kills = math.min(store.xp.kills, store.xp.other)
    return store.xp.quest, kills, store.xp.other - kills
end

local function RestedPool()
    if not GetXPExhaustion then return nil end
    local ok, pool = pcall(GetXPExhaustion)
    if ok then return Plain(pool) end
end

---PLAYER_XP_UPDATE and UPDATE_EXHAUSTION: the rested pool only shrinks when a
---gain uses it (kills, and on Retail gathering and more), so every drop is
---rested XP used. It grows while resting; a nil pool (none left, max level) is
---a new baseline.
function History:OnRestedCheck()
    local store = self:Get()
    if not store then return end
    local pool = RestedPool()
    local last = self._restedLast
    if pool and last and pool < last then
        store.xp.rested = store.xp.rested + (last - pool)
    elseif not pool and last and last > 0 and self._xpChanged then
        -- The pool ran out on this gain: the rest of it was used.
        store.xp.rested = store.xp.rested + last
    end
    self._restedLast = pool
    self._xpChanged = nil
end

---PLAYER_XP_UPDATE: an XP change, then the rested check.
function History:OnXPUpdate()
    self._xpChanged = true
    self:OnRestedCheck()
end

-------------------------------------------------------------------
-- LEVELS
-------------------------------------------------------------------

---PLAYER_LEVEL_UP, before Session restarts the level time: the time the level
---just left took, from Session's level time (exact when the game's /played or
---a ding started it, else counted from the addon's first sight of the level).
---@param newLevel number|nil
function History:OnLevelUp(newLevel)
    local store = self:Get()
    if not store then return end
    newLevel = Plain(newLevel)
    local session = Addon.Session and Addon.Session.GetCurrent and Addon.Session:GetCurrent()
    local from = (session and session.lastLevel) or (newLevel and newLevel - 1)
    if not from or from <= 0 or (newLevel and from >= newLevel) then
        from = newLevel and newLevel - 1 or nil
    end
    if not from or from <= 0 then return end
    local seconds, exact = nil, false
    local TimeCalc = Addon.TimeCalculations
    if session and TimeCalc and TimeCalc.AdjustedLevelTime then
        seconds = TimeCalc.AdjustedLevelTime(session.realLevelTime, session.lastTimePlayedRequest)
        exact = session.levelTimeExact == true
        if seconds <= 0 then seconds = nil end
    end
    table.insert(store.levels, { level = from, seconds = seconds, exact = exact, at = time() })
    while #store.levels > LEVELS_KEEP do
        table.remove(store.levels, 1)
    end
end

-------------------------------------------------------------------
-- QUESTS
-------------------------------------------------------------------

---QUEST_ACCEPTED: Retail and Forever pass the quest id alone, the Classic
---clients the log index then the quest id.
function History:OnQuestAccepted(a, b)
    local store = self:Get()
    a, b = Plain(a), Plain(b)
    local questID = (b and b > 0) and b or a
    local logIndex = (b and b > 0) and a or nil
    if not store or not questID or questID <= 0 then return end
    if store.pending[questID] then return end
    if IsTaskQuest(questID) then
        self._taskIDs = self._taskIDs or {}
        self._taskIDs[questID] = true
        return
    end
    store.quests.accepted = store.quests.accepted + 1
    local facts = QuestFacts(questID, logIndex)
    store.pending[questID] = { at = time(), level = facts.level, scaling = facts.scaling, title = facts.title }
end

---QUEST_REMOVED: an abandoned quest leaves `pending` and counts as abandoned.
---A turn-in removes the quest too, maybe before QUEST_TURNED_IN, so the entry
---is dropped a little later, and only if that turn-in has not already taken it.
function History:OnQuestRemoved(questID)
    questID = Plain(questID)
    local store = self:Get()
    if not store or not questID then return end
    local entry = store.pending[questID]
    if not entry then return end
    C_Timer.After(REMOVED_DELAY, function()
        local now = History:Get()
        if now and now.pending[questID] == entry then
            now.pending[questID] = nil
            now.quests.abandoned = now.quests.abandoned + 1
        end
    end)
end

---Keep the BEST_KEEP quests that paid the most XP.
local function RecordBest(store, questID, xp, money, title)
    if type(xp) ~= "number" or xp <= 0 then return end
    local best = store.best
    local last = best[#best]
    if #best >= BEST_KEEP and last and last.xp >= xp then return end
    table.insert(best, { id = questID, xp = xp, money = money or 0, title = title, at = time() })
    table.sort(best, function(x, y) return x.xp > y.xp end)
    while #best > BEST_KEEP do
        table.remove(best)
    end
end

---QUEST_TURNED_IN(questID, xpReward, moneyReward)
function History:OnQuestTurnedIn(questID, xpReward, money)
    local store = self:Get()
    questID, xpReward, money = Plain(questID), Plain(xpReward), Plain(money)
    if not store or not questID then return end
    local q = store.quests
    if type(money) == "number" and money > 0 then
        q.money = q.money + money
    end

    local entry = store.pending[questID]
    store.pending[questID] = nil

    if not entry and IsTaskQuest(questID) then
        q.tasks = q.tasks + 1
        if self._taskIDs then self._taskIDs[questID] = nil end
        return
    end

    q.turnedIn = q.turnedIn + 1
    if entry and entry.at then
        local took = time() - entry.at
        if took >= 0 and took <= MAX_QUEST_SECONDS then
            q.timedCount = q.timedCount + 1
            q.timedSeconds = q.timedSeconds + took
        end
    end

    local facts = entry or QuestFacts(questID)
    local bucket = History.QuestColor(facts.level, facts.scaling)
    if bucket then
        q[bucket] = q[bucket] + 1
        if facts.scaling then
            q.scaling = q.scaling + 1
        end
    end

    RecordBest(store, questID, xpReward, money, (entry and entry.title) or TitleOf(questID))
end

---Forget quests accepted long ago and never turned in.
function History:PrunePending()
    local store = self:Get()
    if not store then return end
    local limit = time() - PENDING_MAX_AGE
    for questID, entry in pairs(store.pending) do
        if type(entry) ~= "table" or (entry.at or 0) < limit then
            store.pending[questID] = nil
        end
    end
end

function History:Reset()
    local db = Addon.Database and Addon.Database:GetDB()
    if db and db.historyData then
        db.historyData[Addon.Database:GetPlayerKey()] = nil
    end
    self:Get()
    self._restedLast = RestedPool()
    if Addon.HistoryPage and Addon.HistoryPage.Refresh then
        Addon.HistoryPage:Refresh()
    end
end

-------------------------------------------------------------------
-- READ SIDE (the window, the tooltips)
-------------------------------------------------------------------

local function RatePerHour(store)
    if not store or (store.seconds or 0) < 300 then return nil end
    local xp = store.xp or {}
    return ((xp.quest or 0) + (xp.other or 0)) / (store.seconds / 3600)
end

---Lifetime XP per hour played, from the time the addon recorded; nil before 5 minutes.
function History:GetXPPerHour()
    return RatePerHour(self:Get())
end

---Average seconds a quest took from accepting to turning in; nil when none was timed.
function History:GetAverageQuestSeconds()
    local store = self:Get()
    if not store or store.quests.timedCount <= 0 then return nil end
    return store.quests.timedSeconds / store.quests.timedCount
end

---Every character with a history, most played first.
---@return table[] rows {key, seconds, xp, rate, current}
function History:GetCharacters()
    local db = Addon.Database and Addon.Database:GetDB()
    local rows = {}
    if not db or type(db.historyData) ~= "table" then return rows end
    local current = Addon.Database:GetPlayerKey()
    for key, store in pairs(db.historyData) do
        if type(store) == "table" and type(key) == "string" then
            local xp = type(store.xp) == "table" and store.xp or {}
            table.insert(rows, {
                key = key,
                seconds = store.seconds or 0,
                xp = (xp.quest or 0) + (xp.other or 0),
                rate = RatePerHour(store),
                current = key == current,
            })
        end
    end
    table.sort(rows, function(x, y)
        if x.seconds ~= y.seconds then return x.seconds > y.seconds end
        return x.key < y.key
    end)
    return rows
end

-------------------------------------------------------------------
-- LIFECYCLE
-------------------------------------------------------------------

function History:Initialize()
    if self._initialized then return end
    self._initialized = true
    self:Get()
    self:PrunePending()
    self._restedLast = RestedPool()
    self._lastTick = GetTime()
    self._ticker = C_Timer.NewTicker(TICK_SECONDS, function() History:Tick() end)
end

return History
