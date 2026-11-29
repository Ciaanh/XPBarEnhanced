-- History: played time by hour and weekday, XP credited by Session (quests, kills, other), rested
-- XP used, quests accepted / turned in / abandoned (time taken, gold, colour), world quests apart,
-- the best-paying quests, the time per level, the characters list, the Retail / Classic
-- QUEST_ACCEPTED argument shapes, reset, and the window.
local H = dofile((arg[1] or ".") .. "/tests/harness.lua")

H.player.level = 20
H.player.max = 10000
local Addon = H.Load(nil)
H.Login()
local History = Addon.History

H.Section("Quest colour")
-- No GetQuestDifficultyColor: the Classic quest log's thresholds.
H.Check("5 above is red", History.QuestColor(25), "red")
H.Check("3 above is orange", History.QuestColor(23), "orange")
H.Check("2 below is yellow", History.QuestColor(18), "yellow")
H.Check("3 below, no green range, is grey", History.QuestColor(17), "grey")
GetQuestGreenRange = function() return 5 end
H.Check("3 below within the green range is green", History.QuestColor(17), "green")
H.Check("an unknown level is no colour", History.QuestColor(nil), nil)
-- The game's own colour wins, read back through QuestDifficultyColors.
QuestDifficultyColors = {impossible = {}, verydifficult = {}, difficult = {}, standard = {}, trivial = {}}
local askedScaling
GetQuestDifficultyColor = function(level, isScaling)
    askedScaling = isScaling
    return level >= 20 and QuestDifficultyColors.difficult or QuestDifficultyColors.standard
end
H.Check("the game's colour is used (Retail's -4 yellow band)", History.QuestColor(16), "green")
H.Check("a scaling quest asks the game as scaling", History.QuestColor(20, true) == "yellow" and askedScaling, true)
GetQuestDifficultyColor, QuestDifficultyColors, GetQuestGreenRange = nil, nil, nil

H.Section("Played time")
local data = History:Get()
H.Check("starts empty", data.seconds, 0)
local at = os.time({year = 2026, month = 11, day = 11, hour = 22, min = 5}) -- a Wednesday
History:AddPlayed(600, at)
H.Check("hour counted", data.hours[22], 600)
H.Check("weekday counted (Wednesday = 4)", data.days[4], 600)
H.Check("total counted", data.seconds, 600)
local before = data.seconds
H.Advance(65)
H.Check("the ticker counts played time", data.seconds > before, true)
H.Advance(10)
before = data.seconds
H.Fire("PLAYER_LOGOUT")
H.Check("logout counts the time since the last tick", data.seconds > before, true)
H.CheckNoErrors("no error")

H.Section("XP and kills")
H.player.xp = 400
H.Fire("PLAYER_XP_UPDATE", "player")
H.Check("a gain is added", data.xp.quest + data.xp.other, 400)
H.Check("a rate needs 5 minutes recorded", History:GetXPPerHour() ~= nil, true)
COMBATLOG_XPGAIN_FIRSTPERSON = "%s dies, you gain %d experience."
COMBATLOG_XPGAIN_EXHAUSTION1 = "%s dies, you gain %d experience. (%s exp %s bonus)"
Addon.KillXP.ResetPatterns()
H.Fire("CHAT_MSG_COMBAT_XP_GAIN", "Boar dies, you gain 300 experience.")
H.player.xp = 700
H.Fire("PLAYER_XP_UPDATE", "player")
local quest, kills, other = History:GetXPSplit()
H.Check("the kill's XP counts as kills", kills, 300)
H.Check("the rest of other stays other", other, data.xp.other - 300)
H.Check("the split adds up", quest + kills + other, data.xp.quest + data.xp.other)
local questBefore = data.xp.quest
History:OnXPReclassified(100)
H.Check("a gain moved to quests by Session moves here too", data.xp.quest, questBefore + 100)
local _, _, bonus = Addon.KillXP.Parse("Boar dies, you gain 300 experience. (+150 exp Rested bonus)")
H.Check("a rested kill line still reports its bonus", bonus, 150)

H.Section("Rested used")
H.player.rested = 1000
History:OnRestedCheck() -- baseline
H.player.rested = 850
H.player.xp = 1000
H.Fire("PLAYER_XP_UPDATE", "player")
H.Check("a drop of the pool is rested used", data.xp.rested, 150)
H.player.rested = 1200
H.Fire("UPDATE_EXHAUSTION")
H.Check("resting adds nothing", data.xp.rested, 150)
H.player.rested = 1100
H.Fire("UPDATE_EXHAUSTION")
H.Check("a drop seen by UPDATE_EXHAUSTION counts", data.xp.rested, 250)
H.player.rested = nil
H.player.xp = 1500
H.Fire("PLAYER_XP_UPDATE", "player")
H.Check("a gain that empties the pool counts what was left", data.xp.rested, 1350)

H.Section("Quests")
C_QuestLog.GetQuestDifficultyLevel = function(id) return id == 1 and 23 or 20 end
H.Fire("QUEST_ACCEPTED", 1)
H.Fire("QUEST_ACCEPTED", 7, 2) -- the Classic shape: log index, then id
H.Check("two accepted", data.quests.accepted, 2)
H.Fire("QUEST_ACCEPTED", 1)
H.Check("accepting the same id again is not counted twice", data.quests.accepted, 2)
H.Advance(120)
C_QuestLog.GetTitleForQuestID = function(id) return id == 1 and "Boars of the Hills" or nil end
H.Fire("QUEST_TURNED_IN", 1, 900, 12345)
H.Check("turned in", data.quests.turnedIn, 1)
H.Check("gold counted", data.quests.money, 12345)
H.Check("colour counted", data.quests.orange, 1)
H.CheckNear("time taken", History:GetAverageQuestSeconds(), 120, 5)
H.Fire("QUEST_TURNED_IN", 99, 100, 0)
H.Check("a quest taken before the addon counts, untimed", data.quests.turnedIn, 2)
H.CheckNear("and leaves the average alone", History:GetAverageQuestSeconds(), 120, 5)

H.Section("Best-paying quests")
H.Check("the best quest is first", data.best[1] and data.best[1].xp, 900)
H.Check("with its title", data.best[1] and data.best[1].title, "Boars of the Hills")
for id = 200, 215 do
    H.Fire("QUEST_TURNED_IN", id, id, 0)
end
H.Check("ten are kept", #data.best, 10)
H.Check("still sorted, the best first", data.best[1].xp, 900)
H.Check("the smallest dropped", data.best[10].xp, 207)

H.Section("Abandoned, removed and task quests")
local turnedIn = data.quests.turnedIn
H.Fire("QUEST_ACCEPTED", 50)
H.Fire("QUEST_REMOVED", 50)
H.Advance(10)
H.Check("an abandoned quest leaves pending", data.pending[50], nil)
H.Check("and counts as abandoned", data.quests.abandoned, 1)
H.Fire("QUEST_ACCEPTED", 51)
H.Fire("QUEST_REMOVED", 51)
H.Fire("QUEST_TURNED_IN", 51, 100, 0)
H.Advance(10)
H.Check("a removal before the turn-in keeps the timing", data.quests.timedCount, 2)
H.Check("and is no abandon", data.quests.abandoned, 1)
local accepted = data.quests.accepted
C_QuestLog.IsWorldQuest = function(id) return id == 60 end
H.Fire("QUEST_ACCEPTED", 60)
H.Check("a world quest is not counted as accepted", data.quests.accepted, accepted)
turnedIn = data.quests.turnedIn
H.Fire("QUEST_TURNED_IN", 60, 500, 1000)
H.Check("nor as turned in", data.quests.turnedIn, turnedIn)
H.Check("it counts as a world / bonus quest", data.quests.tasks, 1)
H.Check("its gold still counts", data.quests.money, 13345)
C_QuestLog.IsWorldQuest = nil
-- Classic: no IsWorldQuest, C_TaskQuest.IsActive still asked.
C_TaskQuest = { IsActive = function(id) return id == 61 end }
H.Fire("QUEST_ACCEPTED", 61)
H.Check("a bonus objective is not accepted without IsWorldQuest", data.quests.accepted, accepted)
C_TaskQuest = nil
H.Fire("QUEST_TURNED_IN", 61, 100, 0)
H.Check("seen at accept, it is a task at turn-in too", data.quests.tasks, 2)

H.Section("Classic quest level and scaling")
local saved = C_QuestLog.GetQuestDifficultyLevel
C_QuestLog.GetQuestDifficultyLevel = nil
GetQuestLogTitle = function(index) return "Old Quest", index == 3 and 25 or 1 end
H.Fire("QUEST_ACCEPTED", 3, 70)
H.Check("the level comes from the Classic quest log", data.pending[70] and data.pending[70].level, 25)
H.Check("and the title", data.pending[70] and data.pending[70].title, "Old Quest")
GetQuestLogTitle = nil
C_QuestLog.GetQuestDifficultyLevel = saved
C_QuestLog.GetLogIndexForQuestID = function(id) return id == 80 and 4 or nil end
C_QuestLog.GetInfo = function(index) return index == 4 and {title = "Scaled", isScaling = true} or nil end
H.Fire("QUEST_ACCEPTED", 80)
H.Fire("QUEST_TURNED_IN", 80, 10, 0)
H.Check("a scaling quest is counted as such", data.quests.scaling, 1)
C_QuestLog.GetLogIndexForQuestID = nil
C_QuestLog.GetInfo = function() return nil end

H.Section("Time per level")
local session = Addon.Session:GetCurrent()
session.realLevelTime = 3000
session.lastTimePlayedRequest = H.epoch - 600
session.levelTimeExact = true
H.player.level = 21
H.Fire("PLAYER_LEVEL_UP", 21)
local entry = data.levels[#data.levels]
H.Check("the level left is recorded", entry and entry.level, 20)
H.CheckNear("with the time it took", entry and entry.seconds, 3600, 2)
H.Check("exact when Session's level time was", entry and entry.exact, true)
H.Advance(900)
H.player.level = 22
H.Fire("PLAYER_LEVEL_UP", 22)
entry = data.levels[#data.levels]
H.Check("the next level counts from the ding", entry and entry.level, 21)
H.CheckNear("its time", entry and entry.seconds, 900, 2)

H.Section("Characters")
local db = Addon.Database:GetDB()
db.historyData["Alt - Realm"] = { seconds = 7200, xp = { quest = 1000, other = 1000 } }
local chars = History:GetCharacters()
H.Check("both characters are listed", #chars, 2)
H.Check("the most played first", chars[1].key, "Alt - Realm")
H.CheckNear("with its rate", chars[1].rate, 1000, 0.01)
H.Check("the current one is marked", chars[2].current, true)

H.Section("History tab")
-- A stand-in for the XML Stats window: its inset, the Session tab's children
-- and the two methods the tab switch calls.
local stats = CreateFrame("Frame", "XPBarEnhancedStatsFrame", UIParent)
stats.InsetBg = CreateFrame("Frame", nil, stats)
local sessionKids = {}
for _, key in ipairs({"HeroXPPerHour", "HeroTimeToLevel", "ChartPanel", "SummaryStrip", "DetailHeader", "LevelDetail"}) do
    local child = CreateFrame("Frame", nil, stats)
    local shown = true
    child.Show = function() shown = true end
    child.Hide = function() shown = false end
    child.IsShown = function() return shown end
    stats[key], sessionKids[key] = child, child
end
local restored = 0
stats.IsDetailExpanded = function() return false end
stats.SetDetailExpanded = function() restored = restored + 1 end
local Page = Addon.HistoryPage
Page:Initialize()
H.Check("opens on the Session tab", Page:GetTab(), "session")
H.Check("the page starts hidden", Page.page:IsShown(), false)
Page:SelectTab("history")
H.Check("the History tab is remembered", Addon.db.statsTab, "history")
H.Check("it hides the Session children", sessionKids.ChartPanel:IsShown(), false)
Page.page.IsShown = function() return true end
Page:Refresh()
H.CheckNoErrors("the page builds and refreshes")
H.Check("the best quests are listed", Page.page.BestRows[1] and Page.page.BestRows[1].Left:GetText(), "1. Boars of the Hills")
H.Check("the levels are listed, the last first", Page.page.LevelRows[1] and Page.page.LevelRows[1].Left:GetText(), "Level 21 to 22")
H.Check("the content grows past the window", Page.page.Content:GetHeight() > 488, true)
Page:SelectTab("session")
H.Check("back on Session, its children show", sessionKids.ChartPanel:IsShown(), true)
H.Check("and the Details layout is put back", restored > 0, true)

H.Section("Reset")
History:Reset()
data = History:Get()
H.Check("quests cleared", data.quests.turnedIn, 0)
H.Check("best quests cleared", #data.best, 0)
H.Check("levels cleared", #data.levels, 0)
H.Check("time cleared", data.seconds, 0)
H.Check("the other character is kept", db.historyData["Alt - Realm"] ~= nil, true)
H.CheckNoErrors("no error after reset")
H.Done()
