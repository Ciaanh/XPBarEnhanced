-- XP Bar Enhanced - Session.lua
-- Manages player session data such as XP gained and time played

---@class SessionData
---@field sessionStart number Unix timestamp when session started
---@field sessionXP number Legacy field preserved for SavedVariables compatibility
---@field gainedXP number Total XP gained this session
---@field sessionAccumTime number Persisted elapsed session seconds used to preserve session continuity across /reload
---@field lastXP number Last recorded current XP
---@field maxXP number Last recorded max XP for level
---@field lastLevel number Last recorded player level (baseline for XP gain computation)
---@field realTotalTime number Total time played on character, as of lastTimePlayedRequest
---@field realLevelTime number Time played at current level, as of lastTimePlayedRequest
---@field lastTimePlayedRequest number Anchor the two times above are carried forward from: the last TIME_PLAYED_MSG, ding, login or logout
---@field levelTimeExact boolean|nil realLevelTime is the game's own figure (a TIME_PLAYED_MSG or a ding seen), not a lower bound
---@field levelTimeLevel number|nil The level realLevelTime belongs to
---@field lastUpdate number Timestamp of last session update
---@field startLevel number Player level when session started
---@field levelsGained number Number of levels gained this session

---@class Session
---@field eventFrame? Frame Event handler frame
---@field GetCurrent fun(self: Session): SessionData|nil Get current session data
---@field Initialize fun(self: Session) Initialize session tracking
---@field Reset fun(self: Session) Reset session data
---@field RecordXPGain fun(self: Session, xpGained: number) Record an XP gain
---@field OnXPUpdate fun(self: Session) Handle PLAYER_XP_UPDATE event
---@field OnLevelUp fun(self: Session, newLevel: number) Handle PLAYER_LEVEL_UP event
---@field OnTimePlayed fun(self: Session, totalTime: number, levelTime: number) Handle TIME_PLAYED_MSG

local Addon = XPBarEnhanced
Addon.Session = Addon.Session or {}

local Session = Addon.Session
local Utils = Addon.Utils
local timePlayedTicker
local PENDING_QUEST_TURNIN_WINDOW_SECONDS = 3

-- Seconds after a login before the opt-in played-time request goes out.
local TIME_PLAYED_LOGIN_DELAY = 5

local function IsSecret(value)
    return (issecretvalue and issecretvalue(value)) and true or false
end

local function SafeNumber(value)
    if IsSecret(value) then
        return nil
    end
    return tonumber(value)
end

-- How long a recorded gain stays consumable by ContextBuilder. OnQuestTurnedIn's
-- delayed OnXPUpdate(true) records a gain whose broadcast is suppressed, so a
-- record can outlive the event that produced it; without this bound that gain
-- resurfaces as a spurious flash on the next consuming build, which may be a
-- style switch or a colour change minutes later.
local LAST_GAIN_MAX_AGE_SECONDS = 2

-- Cap on the persisted gain history. Gains closer together than
-- GAIN_MERGE_SECONDS share one entry, so an hour is at most 720 entries and
-- the 1h rate window always fits.
local GAINS_HISTORY_CAP = 1000
local GAIN_MERGE_SECONDS = 5

local function PurgeExpiredPendingQuestTurnIns(list, now)
    local i = 1
    while i <= #list do
        local entry = list[i]
        if not entry or (entry.expiresAt and entry.expiresAt <= now) then
            table.remove(list, i)
        else
            i = i + 1
        end
    end
end

function Session:_QueuePendingQuestTurnIn(questID)
    self._pendingQuestTurnIns = self._pendingQuestTurnIns or {}
    local now = time()
    PurgeExpiredPendingQuestTurnIns(self._pendingQuestTurnIns, now)
    self._pendingQuestTurnIns[#self._pendingQuestTurnIns + 1] = {
        questID = questID,
        queuedAt = now,
        expiresAt = now + PENDING_QUEST_TURNIN_WINDOW_SECONDS,
    }
end

-- How long a gain credited to "other" can still turn out to be a quest's: on
-- Forever, QUEST_TURNED_IN comes after the PLAYER_XP_UPDATE of its reward.
local RECLASSIFY_WINDOW_SECONDS = 2

---Remember a gain just credited to "other", with the history entry it went to.
function Session:_NoteOtherGain(amount, level, entry)
    local now = time()
    local recent = self._recentOtherGains or {}
    local i = 1
    while i <= #recent do
        if now - recent[i].at > RECLASSIFY_WINDOW_SECONDS then
            table.remove(recent, i)
        else
            i = i + 1
        end
    end
    table.insert(recent, { amount = amount, level = level, entry = entry, at = now })
    self._recentOtherGains = recent
end

---Move `gain` from "other" to "quest": the session's split, its history entry
---(a quest entry of its own), and History's split.
local function moveGainToQuest(session, gain)
    local amount = gain.amount
    session.otherXP = math.max(0, (session.otherXP or 0) - amount)
    session.questXP = (session.questXP or 0) + amount
    local history = session.gainsHistory or {}
    local entry = gain.entry
    if entry then
        entry.amount = (entry.amount or 0) - amount
        if entry.amount <= 0 then
            for i = #history, 1, -1 do
                if history[i] == entry then
                    table.remove(history, i)
                    break
                end
            end
        end
    end
    table.insert(history, {
        timestamp = time(),
        amount = amount,
        source = "quest",
        level = gain.level,
    })
    session.gainsHistory = history
    if Addon.History and Addon.History.OnXPReclassified then
        Addon.History:OnXPReclassified(amount)
    end
end

---QUEST_TURNED_IN after its reward's XP update: if a gain credited to "other"
---in the last seconds is the quest's reward (one gain of exactly that XP, or
---all of them adding up to it), it becomes quest XP.
---@param xpReward number
---@return boolean moved
function Session:_ReclassifyRecentGain(xpReward)
    local session = self:GetCurrent()
    local recent = self._recentOtherGains
    if not session or not recent or #recent == 0 then
        return false
    end
    local now = time()
    local live, sum = {}, 0
    for _, gain in ipairs(recent) do
        if now - gain.at <= RECLASSIFY_WINDOW_SECONDS then
            table.insert(live, gain)
            sum = sum + gain.amount
        end
    end
    local chosen
    for i = #live, 1, -1 do
        if live[i].amount == xpReward then
            chosen = { live[i] }
            break
        end
    end
    if not chosen and #live > 1 and sum == xpReward then
        chosen = live
    end
    if not chosen then
        return false
    end
    for _, gain in ipairs(chosen) do
        moveGainToQuest(session, gain)
        for i = #recent, 1, -1 do
            if recent[i] == gain then table.remove(recent, i) end
        end
    end
    return true
end

function Session:_ConsumePendingQuestTurnInForXPGain()
    self._pendingQuestTurnIns = self._pendingQuestTurnIns or {}
    local now = time()
    PurgeExpiredPendingQuestTurnIns(self._pendingQuestTurnIns, now)
    if #self._pendingQuestTurnIns == 0 then
        return false
    end
    table.remove(self._pendingQuestTurnIns, 1)
    return true
end

-------------------------------------------------------------------
-- SESSION HELPERS
-------------------------------------------------------------------

---@param session SessionData
local function ensureSessionDefaults(session)
    session.sessionStart = session.sessionStart or time()
    session.sessionXP = session.sessionXP or 0
    session.gainedXP = session.gainedXP or 0
    session.sessionAccumTime = session.sessionAccumTime or 0
    session.lastXP = session.lastXP or UnitXP("player") or 0
    session.maxXP = session.maxXP or UnitXPMax("player") or 0
    session.lastLevel = session.lastLevel or UnitLevel("player") or 1
    session.realTotalTime = session.realTotalTime or 0
    session.realLevelTime = session.realLevelTime or 0
    session.lastTimePlayedRequest = session.lastTimePlayedRequest or 0
    session.lastUpdate = session.lastUpdate or time()
    session.startLevel = session.startLevel or (UnitLevel("player") or 1)
    session.levelsGained = session.levelsGained or 0
    session.gainsHistory = session.gainsHistory or {}
    session.levelUpTimestamps = session.levelUpTimestamps or {}
    -- Retired recent-gains window; drop what older versions stored.
    session.recentGains = nil
    session.questXP = session.questXP or 0
    session.otherXP = session.otherXP or 0
end

---@param session SessionData
local function updateSessionAccumTime(session)
    local elapsed = time() - (session.sessionStart or time())
    if elapsed < 0 then
        elapsed = 0
    end
    session.sessionAccumTime = elapsed
end

---@param session SessionData
local function resetSessionProgress(session)
    local now = time()
    session.sessionStart = now
    session.sessionAccumTime = 0
    session.sessionXP = 0
    session.gainedXP = 0
    session.startLevel = UnitLevel("player") or 1
    session.levelsGained = 0
    session.lastUpdate = now
    session.gainsHistory = {}
    session.levelUpTimestamps = {}
    session.questXP = 0
    session.otherXP = 0
end

-- Number of entries dropped in one go when a history list overflows its cap.
local HISTORY_TRIM_BLOCK = 50

--- Trim a history list back under its cap, a block at a time.
--- `table.remove(list, 1)` is O(n) and used to run on every single gain once the
--- list reached its cap. Trimming in blocks pays that cost once per 50 gains
--- instead. Deliberately not a ring buffer: `gainsHistory` is persisted to
--- SavedVariables, so a head index would need a migration for existing saved
--- arrays while block trimming needs none.
---@param list table Array of history entries
---@param cap number Maximum length before trimming
local function trimHistory(list, cap)
    local count = #list
    local overflow = count - cap
    if overflow <= 0 then
        return
    end

    local removeCount = math.max(overflow, HISTORY_TRIM_BLOCK)
    if removeCount > count then
        removeCount = count
    end

    -- One compaction pass, rather than removeCount separate O(n) removals.
    for i = 1, count - removeCount do
        list[i] = list[i + removeCount]
    end
    for i = count - removeCount + 1, count do
        list[i] = nil
    end
end

--- Credit an XP gain to the session: totals, the legacy alias, the source split
--- and the histories.
---
--- This is the single writer of `session.sessionXP`. That field is a
--- SavedVariables-compatibility alias of `gainedXP` and used to be assigned in
--- four separate places -- four chances for the two to drift apart.
---
--- A gain within GAIN_MERGE_SECONDS of the last entry, from the same source at
--- the same level, is added to that entry instead of starting one: the source
--- split the Stats chart draws stays exact, and a fast pull doesn't fill the
--- history with one entry per kill.
---@param session SessionData
---@param amount number XP to credit; non-positive amounts are ignored
---@param source string "quest" or "other"
---@param level number|nil Level stamped on the history entry
---@return table|nil entry The recorded history entry, or nil if nothing was credited
local function creditGain(session, amount, source, level)
    if not session or not amount or amount <= 0 then
        return nil
    end

    session.gainedXP = (session.gainedXP or 0) + amount
    session.sessionXP = session.gainedXP

    if source == "quest" then
        session.questXP = (session.questXP or 0) + amount
    else
        session.otherXP = (session.otherXP or 0) + amount
    end

    if Addon.History and Addon.History.OnXPGain then
        Addon.History:OnXPGain(amount, source)
    end

    local now = time()
    level = level or UnitLevel("player") or 1
    session.gainsHistory = session.gainsHistory or {}

    local last = session.gainsHistory[#session.gainsHistory]
    if last and last.source == source and last.level == level
        and now - (last.timestamp or 0) < GAIN_MERGE_SECONDS then
        last.amount = (last.amount or 0) + amount
        return last
    end

    local entry = {
        timestamp = now,
        amount = amount,
        source = source,
        level = level,
    }

    table.insert(session.gainsHistory, entry)
    trimHistory(session.gainsHistory, GAINS_HISTORY_CAP)

    return entry
end

-------------------------------------------------------------------
-- XP DELTA HANDOFF
-- One tracker owns the XP delta. ContextBuilder used to keep a second, private
-- baseline advanced on a different set of events and fed to ComputeGain with a
-- different arity, so the two could take different branches of the same function
-- on the same event -- and context.xpGained, which decides the gain flash, came
-- from the private one.
-------------------------------------------------------------------

--- Record the gain just credited, for one-shot consumption by ContextBuilder.
--- Module-scoped, never written into the session table: `GetCurrent` returns
--- per-character SavedVariables and preserves unknown fields, so a record parked
--- there would survive logout. This state's lifetime is the UI session.
---@param gained number
---@param preLevelXP number XP at the previous baseline
---@param preLevelMax number xpMax at the previous baseline
---@param didLevelUp boolean
function Session:_StoreLastGain(gained, preLevelXP, preLevelMax, didLevelUp)
    self._lastGain = {
        gained = gained or 0,
        preLevelXP = preLevelXP or 0,
        preLevelMax = preLevelMax or 0,
        didLevelUp = didLevelUp or false,
        at = time(),
    }
end

--- The gain credited by the most recent OnXPUpdate/OnLevelUp, consumed once.
--- Clearing on read is what stops a second consumer double-counting it.
---
--- Nothing pending returns `0` against Session's own current baseline, never nil:
--- a consuming build with no XP event behind it is routine, since
--- `XPBAR:BROADCAST_UPDATE` is a consuming event and both `BarManager:SetStyle`
--- and `Colors:NotifyColorsChanged` emit it. Returning nil there would produce
--- `xpBefore = 0` contexts and a bar that renders briefly empty on a style switch.
---@return number gained
---@return number preLevelXP
---@return number preLevelMax
---@return boolean didLevelUp
function Session:ConsumeLastGain()
    local session = self:GetCurrent()
    local baselineXP = (session and session.lastXP) or UnitXP("player") or 0
    local baselineMax = (session and session.maxXP) or UnitXPMax("player") or 0

    local pending = self._lastGain
    self._lastGain = nil

    if not pending or (time() - (pending.at or 0)) > LAST_GAIN_MAX_AGE_SECONDS then
        return 0, baselineXP, baselineMax, false
    end

    return pending.gained, pending.preLevelXP, pending.preLevelMax, pending.didLevelUp
end

-------------------------------------------------------------------
-- SESSION MANAGEMENT
-------------------------------------------------------------------

---Return the currently active session table, or nil if DB unavailable
function Session:GetCurrent()
    local Database = Addon.Database
    if not Database then
        return nil
    end

    local session = Database:GetSessionData()
    ensureSessionDefaults(session)

    return session
end

function Session:Initialize()
    self:GetCurrent()
    self._pendingQuestTurnIns = {}
    -- External event ownership is centralized in EventRouter.
end

function Session:OnEnteringWorld(isInitialLogin, isReloadingUI)
    local session = self:GetCurrent()
    if not session then
        return
    end

    -- Before the rebaseline below overwrites lastLevel, which names the level
    -- of SavedVariables older than levelTimeLevel.
    if isInitialLogin or isReloadingUI then
        self:_CheckLevelTimeLevel(session)
    end

    if isInitialLogin then
        resetSessionProgress(session)
        -- The level and total times were brought up to the logout by
        -- OnLogout; move the anchor to now so the time offline is not counted.
        session.lastTimePlayedRequest = time()
    elseif isReloadingUI then
        if Addon.Config and Addon.Config:GetOptionValue("resetOnReload") then
            resetSessionProgress(session)
        else
            local persistedElapsed = time() - (session.sessionStart or time())
            if persistedElapsed < 0 then
                persistedElapsed = 0
            end
            local accumTime = math.max(session.sessionAccumTime or 0, persistedElapsed)
            session.sessionAccumTime = accumTime
            session.sessionStart = time() - accumTime
        end
    end

    if isInitialLogin or isReloadingUI then
        self:_Rebaseline(session)
    end

    updateSessionAccumTime(session)

    -- Played time is only asked for with requestPlayedTime on, once a login,
    -- while the level time is not exact; every other answer (the player's own
    -- /played, another addon's request) is taken as it comes.
    if isInitialLogin then
        self:EnsureTimePlayed(TIME_PLAYED_LOGIN_DELAY)
    end
end

---@param session SessionData
function Session:_Rebaseline(session)
    session.lastXP = UnitXP("player")
    session.maxXP = UnitXPMax("player")
    session.lastLevel = UnitLevel("player") or 1
    self._pendingQuestTurnIns = {}
    -- Belt-and-braces. Both already die with the UI session because they live
    -- on the module rather than in the SavedVariables-backed session table,
    -- but the rebaseline invalidates them either way: a boundary or gain
    -- recorded against the old baseline means nothing against this one.
    self._pendingLevelBoundary = nil
    self._lastGain = nil
end

--- Start a new session now (the minimap button's Shift+click): progress, rate
--- history and the XP baseline. The level and total times keep counting from
--- their anchor: they are the game's figures, not the session's. Going through
--- the login path instead moved the anchor to now and dropped the time since.
function Session:ResetProgress()
    local session = self:GetCurrent()
    if not session then
        return
    end
    resetSessionProgress(session)
    self:_Rebaseline(session)
    updateSessionAccumTime(session)
    self:EmitUpdate()
end

--- The saved level time belongs to the level it was counted at. A different
--- level now means levels were gained with the addon off, or on another
--- machine: count again from here, as a lower bound. SavedVariables from
--- before levelTimeLevel existed name their level through lastLevel, and
--- their level time was never carried to the logout, so it is a lower bound
--- too.
---@param session SessionData
function Session:_CheckLevelTimeLevel(session)
    local level = UnitLevel("player") or 1
    local savedLevel = session.levelTimeLevel or session.lastLevel
    if session.levelTimeLevel == nil then
        session.levelTimeExact = false
    end
    if savedLevel ~= level then
        session.realLevelTime = 0
        session.levelTimeExact = false
    end
    session.levelTimeLevel = level
end

--- Carry the level and total times forward to now and move the anchor here.
--- PLAYER_LOGOUT fires on /reload too, so the times also survive a reload
--- and a logout without any TIME_PLAYED_MSG. An anchor of 0 is a store that
--- has none yet (a fresh character, or one emptied by hand): there is nothing
--- to carry, and `now - 0` would add the whole epoch.
function Session:OnLogout()
    local session = self:GetCurrent()
    if not session then
        return
    end
    local now = time()
    local anchor = session.lastTimePlayedRequest or 0
    if anchor > 0 then
        local since = math.max(0, now - anchor)
        session.realLevelTime = (session.realLevelTime or 0) + since
        session.realTotalTime = (session.realTotalTime or 0) + since
    end
    session.lastTimePlayedRequest = now
end

function Session:OnXPUpdate(suppressBroadcast)
    local session = self:GetCurrent()
    if not session then
        return
    end

    local currentXP = UnitXP("player") or 0
    local maxXP = UnitXPMax("player") or 0
    local currentLevel = UnitLevel("player") or 1
    local lastXP = session.lastXP or currentXP
    local lastMax = session.maxXP or maxXP
    local lastLevel = session.lastLevel or currentLevel

    -- Use centralized XPCalculations module for XP gain computation
    local XPCalc = Addon.XPCalculations
    local gained, didLevelUp, ambiguousDecrease =
        XPCalc.ComputeGain(currentXP, maxXP, lastXP, lastMax, lastLevel, currentLevel)

    if ambiguousDecrease then
        -- XP fell with neither the level nor the xpMax moving. The likely cause is
        -- a boundary between two levels that share an xpMax, arriving before
        -- UnitLevel caught up -- but a data reset looks identical from here, so
        -- credit nothing yet and park the boundary for PLAYER_LEVEL_UP to confirm.
        --
        -- newXP has to be captured: the true gain across the boundary is
        -- (lastMax - lastXP) + currentXP, the old level's remainder *plus* the
        -- progress already made into the new level, and the rebaseline below is
        -- about to bury that progress under the new baseline.
        local previous = self._pendingLevelBoundary
        self._pendingLevelBoundary = {
            lastXP = lastXP,
            lastMax = lastMax,
            newXP = currentXP,
            at = time(),
            -- Multi-level jump before PLAYER_LEVEL_UP consumed the first boundary:
            -- fold the older one in rather than overwriting it, which would drop
            -- its remainder silently. Per-level PLAYER_LEVEL_UP accounting is the
            -- documented primary path here, so this is genuinely an edge case.
            carried = previous
                and ((previous.lastMax - previous.lastXP) + previous.newXP + (previous.carried or 0))
                or nil,
        }
    elseif gained > 0 then
        -- A normally-credited gain proves no boundary is outstanding. Clearing
        -- here stops a stale flag crediting a phantom remainder at the next ding.
        self._pendingLevelBoundary = nil
    end

    session.lastXP = currentXP
    session.maxXP = maxXP
    session.lastLevel = currentLevel
    session.lastUpdate = time()
    updateSessionAccumTime(session)

    -- Track gain source and record in history
    if gained > 0 then
        local source = self:_ConsumePendingQuestTurnInForXPGain() and "quest" or "other"
        local entry = creditGain(session, gained, source, currentLevel)
        if source == "other" then
            self:_NoteOtherGain(gained, currentLevel, entry)
        end
    end

    -- Hand the delta to ContextBuilder. Must precede the broadcast below, which is
    -- what consumes it.
    self:_StoreLastGain(gained, lastXP, lastMax, didLevelUp)

    -- Session is the single source of XP events; broadcast to all registered bars
    if not suppressBroadcast and Addon.EventBus and Addon.EventBus.Emit and XPBarContextBuilder then
        Addon.EventBus:Emit(
            Addon.EventNames.XPBAR_BROADCAST_UPDATE,
            XPBarContextBuilder.BuildContext("PLAYER_XP_UPDATE")
        )
    end
end

function Session:OnLevelUp(level)
    local session = self:GetCurrent()
    if not session then
        return
    end

    -- UnitLevel can still report the old level during PLAYER_LEVEL_UP, so trust
    -- whichever source is highest.
    local currentLevel = math.max(UnitLevel("player") or 0, tonumber(level) or 0)
    if currentLevel == 0 then
        currentLevel = 1
    end

    -- Credit the remainder of the previous level. There are two entry conditions
    -- and they are mutually exclusive by construction:
    --
    --   1. A pending ambiguous boundary parked by OnXPUpdate. When it is set,
    --      OnXPUpdate has already rebaselined lastXP to the new level's progress,
    --      so the `lastXP > unitXP` guard below is false and cannot also fire.
    --   2. `lastXP > current XP` -- an unambiguous stale baseline, meaning we
    --      crossed a boundary the XP-update path has not yet rebaselined. When
    --      PLAYER_XP_UPDATE already handled the crossing it left lastXP == current
    --      XP, so this is skipped and no XP is double-counted.
    --
    -- Checking the flag first is what preserves the no-double-count invariant:
    -- the flag path must never fall through into the guard path.
    local unitXP = UnitXP("player") or 0
    local unitMax = UnitXPMax("player") or 0

    -- Captured before either branch mutates them; these describe the level just
    -- left and drive the level-up animation's first phase.
    local preLevelXP = session.lastXP or 0
    local preLevelMax = session.maxXP or unitMax

    local pending = self._pendingLevelBoundary
    local creditedXP = 0

    if pending then
        -- The ambiguous decrease was a real boundary after all. Credit the old
        -- level's remainder *plus* the progress into the new level that OnXPUpdate
        -- buried when it rebaselined.
        creditedXP = (pending.lastMax - pending.lastXP) + pending.newXP + (pending.carried or 0)
        preLevelXP = pending.lastXP
        preLevelMax = pending.lastMax
        self._pendingLevelBoundary = nil

        -- Deliberately no `session.lastXP = 0` rebaseline on this path. OnXPUpdate
        -- already set lastXP to the new level's progress and the credit above
        -- accounts for exactly that progress; zeroing it here would credit the
        -- same XP a second time at the next PLAYER_XP_UPDATE.
    elseif session.lastXP and session.maxXP and session.lastXP > unitXP then
        creditedXP = session.maxXP - session.lastXP
        -- Rebaseline to the start of the new level so the next PLAYER_XP_UPDATE
        -- credits new-level progress as an ordinary same-level gain.
        session.lastXP = 0
        session.maxXP = unitMax
    end

    if creditedXP > 0 then
        local source = self:_ConsumePendingQuestTurnInForXPGain() and "quest" or "other"
        local entry = creditGain(session, creditedXP, source, currentLevel)
        if source == "other" then
            self:_NoteOtherGain(creditedXP, currentLevel, entry)
        end
    end

    -- Hand the delta to ContextBuilder ahead of this function's broadcast.
    self:_StoreLastGain(creditedXP, preLevelXP, preLevelMax, true)

    -- Track levels gained this session
    session.levelsGained = (session.levelsGained or 0) + 1
    session.levelUpTimestamps = session.levelUpTimestamps or {}
    table.insert(session.levelUpTimestamps, time())

    -- Level time restarts at the ding: carried forward from here, so the level
    -- readouts keep running and the rate never counts the previous level's
    -- time against this level's XP. The total takes the time since the last
    -- reply first, since that anchor moves with it.
    local now = time()
    if (session.lastTimePlayedRequest or 0) > 0 then
        session.realTotalTime = (session.realTotalTime or 0) + math.max(0, now - session.lastTimePlayedRequest)
    end
    session.realLevelTime = 0
    session.lastTimePlayedRequest = now
    -- Counted from the ding itself: exact without asking the server.
    session.levelTimeExact = true
    session.levelTimeLevel = currentLevel

    -- Update current level state
    session.lastLevel = currentLevel
    session.lastUpdate = time()

    -- Notify dependent systems (consolidated from defunct AddOnLifecycle handlers)
    if Addon.QuestXP and Addon.QuestXP.InvalidateQuestCache then
        Addon.QuestXP:InvalidateQuestCache()
    end
    if Addon.BarManager and Addon.BarManager.OnLevelUp then
        Addon.BarManager:OnLevelUp(level)
    end
    if Addon.Stats and Addon.Stats.OnLevelUp then
        Addon.Stats:OnLevelUp()
    end

    -- Broadcast update to all bars
    if Addon.EventBus and Addon.EventBus.Emit and XPBarContextBuilder then
        Addon.EventBus:Emit(
            Addon.EventNames.XPBAR_BROADCAST_UPDATE,
            XPBarContextBuilder.BuildContext("PLAYER_LEVEL_UP", currentLevel)
        )
    end
end

function Session:OnTimePlayed(totalTime, levelTime)
    local session = self:GetCurrent()
    if not session then
        return
    end

    -- Stored and added to later: never a secret. A reply without a readable
    -- level time changes nothing, so the count since the anchor is not lost.
    totalTime, levelTime = SafeNumber(totalTime), SafeNumber(levelTime)
    if levelTime then
        local now = time()
        if totalTime then
            session.realTotalTime = totalTime
        else
            session.realTotalTime = (session.realTotalTime or 0)
                + math.max(0, now - (session.lastTimePlayedRequest or now))
        end
        session.realLevelTime = levelTime
        session.lastTimePlayedRequest = now
        -- Whoever asked (our opt-in request, the player's /played, another
        -- addon), the reply is the game's own figure.
        session.levelTimeExact = true
        session.levelTimeLevel = UnitLevel("player") or session.levelTimeLevel
    end

    -- Hand TIME_PLAYED_MSG back to the chat frames on the next frame, once
    -- every listener has seen this reply.
    C_Timer.After(0, function()
        Session:ClearTimePlayedRequest()
    end)

    -- Notify Stats module (consolidated from defunct AddOnLifecycle handler)
    local stats = Addon.Stats
    if stats and stats.OnTimePlayed then
        xpcall(stats.OnTimePlayed, Utils.ReportError, stats, totalTime, levelTime)
    end
end

-- Ensure completed-quest cache and session XP are refreshed after a quest is turned in.
-- Delay slightly to allow the server/game to update the quest/completion state.
function Session:OnQuestTurnedIn(questID, xpReward)
    if not questID then
        return
    end

    -- The reward's XP may already be credited, to "other" (Forever sends
    -- QUEST_TURNED_IN after the XP update): move it. A quest that gives no XP
    -- queues nothing, or it would take the next kill's XP. Otherwise queue the
    -- turn-in so the next XP gain is attributed to quests; entries expire
    -- quickly to avoid stale quest attribution.
    xpReward = SafeNumber(xpReward)
    if xpReward and xpReward > 0 and self:_ReclassifyRecentGain(xpReward) then
        -- Credited already.
    elseif xpReward ~= 0 then
        self:_QueuePendingQuestTurnIn(questID)
    end

    local function RefreshCompletedQuests()
        -- Ensure session XP baseline is up-to-date (XP gains from quest may have triggered PLAYER_XP_UPDATE
        -- before the completed flag became available). Also ensure the centralized quest cache is invalidated
        -- so UI and other services can refresh based on the latest quest state.
        Session:OnXPUpdate(true)

        -- Touch session timestamps so UI/data consumers will refresh.
        local session = Session:GetCurrent()
        if session then
            session.lastUpdate = time()
        end

        -- Rebuild the quest cache so totals reflect the new quest state. The
        -- rebuild emits QUEST_LOG_UPDATE itself once the cache is fresh; a
        -- broadcast here as well rebuilt the cache a second time, 0.1 s early.
        if Addon.QuestXP and Addon.QuestXP.Rebuild then
            xpcall(Addon.QuestXP.Rebuild, Utils.ReportError, Addon.QuestXP, 0.1)
        else
            if Addon.QuestXP and Addon.QuestXP.InvalidateQuestCache then
                xpcall(Addon.QuestXP.InvalidateQuestCache, Utils.ReportError, Addon.QuestXP)
            end
            Session:EmitUpdate("QUEST_LOG_UPDATE")
        end
    end

    -- Small delay: the quest history/completed flag may not be instantly available.
    if C_Timer and C_Timer.After then
        C_Timer.After(0.1, RefreshCompletedQuests)
    else
        RefreshCompletedQuests()
    end
end

function Session:OnRestedChanged()
    -- Rested/exhaustion state changed; notify all bars via EventBus
    self:EmitUpdate("UPDATE_EXHAUSTION")
end

---Emit a fresh XP broadcast from the session layer.
--- All modules (BarManager, Config, Options) that need to trigger an XP redraw
--- MUST call this instead of building a context locally — keeps context ownership in Session.
---@param reason string Event label used as context.event
function Session:EmitUpdate(reason)
    if Addon.EventBus and Addon.EventBus.Emit and XPBarContextBuilder then
        Addon.EventBus:Emit(
            Addon.EventNames.XPBAR_BROADCAST_UPDATE,
            XPBarContextBuilder.BuildContext(reason or "XPBAR:BROADCAST_UPDATE")
        )
    end
end

function Session:RefreshSessionTimes()
    local session = self:GetCurrent()
    if not session then
        return
    end

    session.lastUpdate = time()
end

-------------------------------------------------------------------
-- TIME PLAYED MANAGEMENT
-------------------------------------------------------------------

-- The chat frames print TIME_PLAYED_MSG from their own event handler
-- (ChatFrameUtil.DisplayTimePlayed calls AddMessage directly), so no chat
-- message filter can hide it. While the addon's own request is in flight, the
-- event is unregistered from the chat frames that listen for it, and handed
-- back once the reply is in. A /played typed by the player is left alone.
local mutedChatFrames = {}

local function MuteTimePlayedChat()
    local count = rawget(_G, "NUM_CHAT_WINDOWS") or 10
    for i = 1, count do
        local frame = rawget(_G, "ChatFrame" .. i)
        if frame and frame.IsEventRegistered and frame:IsEventRegistered("TIME_PLAYED_MSG") then
            frame:UnregisterEvent("TIME_PLAYED_MSG")
            mutedChatFrames[#mutedChatFrames + 1] = frame
        end
    end
end

local function RestoreTimePlayedChat()
    for i = #mutedChatFrames, 1, -1 do
        mutedChatFrames[i]:RegisterEvent("TIME_PLAYED_MSG")
        mutedChatFrames[i] = nil
    end
end

function Session:ClearTimePlayedRequest()
    if timePlayedTicker then
        timePlayedTicker:Cancel()
        timePlayedTicker = nil
    end
    Addon.state.requestingTimePlayed = false
    RestoreTimePlayedChat()
end

local timePlayedRequestToken = 0

--- Ask the server for played time, with the reply kept out of chat.
---@param delay number|nil Seconds before the request goes out (default 0.5)
function Session:RequestTimePlayed(delay)
    if Addon.state.requestingTimePlayed then
        return
    end

    self:ClearTimePlayedRequest()
    Addon.state.requestingTimePlayed = true
    timePlayedRequestToken = timePlayedRequestToken + 1
    local token = timePlayedRequestToken

    local function fireRequest()
        timePlayedTicker = nil
        MuteTimePlayedChat()
        RequestTimePlayed()
        -- Safety timeout: if TIME_PLAYED_MSG never arrives, give the chat
        -- frames their event back so a lost reply can't mute /played for good.
        if C_Timer and C_Timer.After then
            C_Timer.After(5, function()
                if token == timePlayedRequestToken and Addon.state.requestingTimePlayed then
                    Session:ClearTimePlayedRequest()
                end
            end)
        end
    end

    -- Deferred so a burst of callers issues one request.
    if C_Timer and C_Timer.NewTimer then
        timePlayedTicker = C_Timer.NewTimer(delay or 0.5, fireRequest)
    else
        fireRequest()
    end
end

--- Request played time only when the player opted in (requestPlayedTime) and
--- the level time is not exact yet. The level time is counted by the addon
--- from the ding, carried across /reload and logout, and set by any played
--- time reply, so with the option off nothing is ever requested.
---@param delay number|nil Seconds before the request goes out
function Session:EnsureTimePlayed(delay)
    if not (Addon.Config and Addon.Config:GetOptionValue("requestPlayedTime")) then
        return
    end
    local session = self:GetCurrent()
    if session and session.levelTimeExact then
        return
    end
    self:RequestTimePlayed(delay)
end

-------------------------------------------------------------------
-- SESSION STATS (for backward compatibility)
-------------------------------------------------------------------
-- TIME TO LEVEL HELPER
-------------------------------------------------------------------

---Compute time to level based on session XP rate and remaining XP
function Session:GetTimeToLevel()
    local currentXP = UnitXP("player")
    local maxXP = UnitXPMax("player")

    if not maxXP or maxXP <= 0 then
        return 0
    end

    -- Use centralized XP/hour calculation
    local xpPerHour = 0
    if self and self.GetXPPerHour then
        xpPerHour = self:GetXPPerHour() or 0
    end

    local remainingXP = (maxXP or 0) - (currentXP or 0)
    if xpPerHour > 0 and remainingXP > 0 then
        return math.floor((remainingXP / xpPerHour) * 3600)
    end

    return 0
end

---Time played at the current level, carried forward to now (0 when unknown),
---and whether that is the game's own figure. When it is not, the time is a
---lower bound: counted since the addon last saw a ding or a played time reply.
---@return number levelSeconds
---@return boolean exact
function Session:GetLevelSeconds()
    local session = self:GetCurrent()
    if not session then
        return 0, false
    end
    local seconds = Addon.TimeCalculations.AdjustedLevelTime(session.realLevelTime, session.lastTimePlayedRequest)
    return seconds, session.levelTimeExact == true
end

---Return XP per hour. Every XP/hour readout uses this, through
---TimeCalc.CalculateXPPerHour, so bar, tooltip and Stats window agree.
---Measured over the xpRateWindow setting; until the session has something to
---measure, the rate over the level so far stands in, but only when the level
---time is exact: a lower bound would make it read high.
function Session:GetXPPerHour()
    local session = self:GetCurrent()
    if not session then
        return 0
    end

    local TimeCalc = Addon.TimeCalculations
    local window = Addon.Config and Addon.Config:GetOptionValue("xpRateWindow")
    local levelSeconds, exact = self:GetLevelSeconds()
    local fallback = exact and TimeCalc.LevelRate(UnitXP("player") or 0, levelSeconds) or 0
    local rate = TimeCalc.CalculateXPPerHour(
        session.gainsHistory,
        session.sessionStart,
        session.gainedXP or 0,
        window,
        fallback
    )
    return math.floor(rate)
end

return Session
