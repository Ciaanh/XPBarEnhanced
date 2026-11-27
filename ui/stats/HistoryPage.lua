-- XP Bar Enhanced - HistoryPage.lua
-- The Stats window's History tab: lifetime figures from History.lua, laid out
-- as cards, two histograms (hours of the day, days of the week), share bars
-- and lists (best-paying quests, levels, characters), in a scroll frame.
-- Built in code, parented to the XML Stats window, which keeps the Session tab
-- (its own XML children). Two tab buttons hang under the window. Nothing here
-- is read from the game.

local Addon = XPBarEnhanced
local L = Addon.L or LibStub("AceLocale-3.0"):GetLocale("XPBarEnhanced")

Addon.HistoryPage = Addon.HistoryPage or {}
local HistoryPage = Addon.HistoryPage

local TABS = {"session", "history"}

-- The Stats window's own children, shown on the Session tab only.
local SESSION_KEYS = {"HeroXPPerHour", "HeroTimeToLevel", "ChartPanel", "SummaryStrip", "DetailHeader", "LevelDetail"}

-- The Stats window is 460 wide; BasicFrameTemplateWithInset's inset is 450,
-- the scroll frame leaves 24 px of it to its scroll bar: 426 for the content.
local PAD = 12
local CONTENT_W = 400
-- Window height on the History tab: the Session tab's with Details open (488
-- in Stats.lua), so switching tabs there does not resize the window. The page
-- scrolls past that.
local HISTORY_HEIGHT = 488
local REFRESH_SECONDS = 5

local HOURS_W = 218
local LABEL_W, VALUE_W = 130, 90
local TRACK_W = CONTENT_W - LABEL_W - 6 - VALUE_W - 8
local CARD_H = 46
local ROW_H = 18
local LEVELS_SHOWN = 20

-- Monday first, as the weekly chart reads; values are date("*t").wday (1 = Sunday).
local DAY_ORDER = {2, 3, 4, 5, 6, 7, 1}

local COLORS = {
    card = {0.95, 0.93, 0.88, 0.10},
    bar = {0.18, 0.70, 0.82, 0.95},
    quest = {0.95, 0.76, 0.25, 0.95},
    kills = {0.85, 0.35, 0.30, 0.95},
    other = {0.18, 0.70, 0.82, 0.95},
    grey = {0.62, 0.62, 0.62, 0.95},
    green = {0.25, 0.75, 0.25, 0.95},
    yellow = {1.00, 0.82, 0.00, 0.95},
    orange = {1.00, 0.50, 0.25, 0.95},
    red = {1.00, 0.10, 0.10, 0.95},
    track = {0.95, 0.93, 0.88, 0.08},
}

local function FormatNumber(value)
    local formatter = Addon.TextFormatter
    if formatter and formatter.FormatNumber then
        return formatter:FormatNumber(value, false)
    end
    return tostring(math.floor((value or 0) + 0.5))
end

-- The game's own coin text (icons, every language) where it exists.
local function FormatMoney(copper)
    copper = math.floor(copper or 0)
    local coins = rawget(_G, "GetCoinTextureString")
    if coins then
        local ok, text = pcall(coins, copper)
        if ok and type(text) == "string" then return text end
    end
    return string.format("%dg %ds %dc", math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100)
end

local function FormatSeconds(seconds)
    return Addon.Utils.FormatDuration(seconds or 0)
end

-------------------------------------------------------------------
-- WIDGETS (placed by Layout, every refresh)
-------------------------------------------------------------------

local function Place(region, parent, x, y)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
end

local function Heading(parent, text)
    local fs = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    fs:SetText(text)
    return fs
end

local function SmallCaps(parent, text)
    local fs = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    fs:SetText(string.upper(text))
    return fs
end

local function Note(parent, text)
    local fs = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    fs:SetWidth(CONTENT_W)
    fs:SetJustifyH("LEFT")
    fs:SetText(text)
    return fs
end

local function Card(parent, label, w)
    local card = CreateFrame("Frame", nil, parent)
    card:SetSize(w, CARD_H)
    local bg = card:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(unpack(COLORS.card))
    card.Label = card:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    card.Label:SetPoint("TOPLEFT", 7, -6)
    card.Label:SetPoint("RIGHT", -5, 0)
    card.Label:SetJustifyH("LEFT")
    card.Label:SetWordWrap(false)
    card.Label:SetText(label)
    card.Value = card:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    card.Value:SetPoint("BOTTOMLEFT", 7, 8)
    card.Value:SetPoint("RIGHT", -5, 0)
    card.Value:SetJustifyH("LEFT")
    card.Value:SetWordWrap(false)
    return card
end

-- A row: label, a track with a fill, and "count (pct %)".
local function ShareBar(parent, label, color)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(CONTENT_W, 16)
    row.Label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.Label:SetPoint("LEFT", 0, 0)
    row.Label:SetWidth(LABEL_W)
    row.Label:SetJustifyH("LEFT")
    row.Label:SetWordWrap(false)
    row.Label:SetText(label)
    row.Track = row:CreateTexture(nil, "BACKGROUND")
    row.Track:SetPoint("LEFT", LABEL_W + 6, 0)
    row.Track:SetSize(TRACK_W, 10)
    row.Track:SetColorTexture(unpack(COLORS.track))
    row.Fill = row:CreateTexture(nil, "ARTWORK")
    row.Fill:SetPoint("LEFT", row.Track, "LEFT", 0, 0)
    row.Fill:SetHeight(10)
    row.Fill:SetColorTexture(unpack(color))
    row.Value = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.Value:SetPoint("RIGHT", 0, 0)
    row.Value:SetWidth(VALUE_W)
    row.Value:SetJustifyH("RIGHT")
    return row
end

-- The track's width is a constant: GetWidth() can read 0 before the first layout.
local function SetShare(row, count, total)
    local share = (total > 0) and count / total or 0
    row.Value:SetText(string.format("%s (%d %%)", FormatNumber(count), math.floor(share * 100 + 0.5)))
    if TRACK_W * share >= 1 then
        row.Fill:SetWidth(TRACK_W * share)
        row.Fill:Show()
    else
        row.Fill:Hide()
    end
end

-- A list row: a left text that is clipped, and two right-aligned columns.
local function ListRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(CONTENT_W, ROW_H)
    row.Right = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.Right:SetPoint("RIGHT", 0, 0)
    row.Right:SetWidth(110)
    row.Right:SetJustifyH("RIGHT")
    row.Right:SetWordWrap(false)
    row.Mid = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.Mid:SetPoint("RIGHT", row.Right, "LEFT", -6, 0)
    row.Mid:SetWidth(80)
    row.Mid:SetJustifyH("RIGHT")
    row.Mid:SetWordWrap(false)
    row.Left = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.Left:SetPoint("LEFT", 0, 0)
    row.Left:SetPoint("RIGHT", row.Mid, "LEFT", -6, 0)
    row.Left:SetJustifyH("LEFT")
    row.Left:SetWordWrap(false)
    return row
end

local function AcquireRow(pool, parent, index)
    pool[index] = pool[index] or ListRow(parent)
    return pool[index]
end

local function HideRowsFrom(pool, index)
    for i = index, #pool do pool[i]:Hide() end
end

local function Histogram(parent, title, n, width, height)
    local box = CreateFrame("Frame", nil, parent)
    box:SetSize(width, height + 30)
    box.Title = box:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    box.Title:SetPoint("TOPLEFT", 0, 0)
    box.Title:SetText(string.upper(title))
    box.Plot = CreateFrame("Frame", nil, box)
    box.Plot:SetPoint("TOPLEFT", 0, -16)
    box.Plot:SetSize(width, height)
    box.n, box.height = n, height
    box.bars, box.captions = {}, {}
    local slot = width / n
    for i = 1, n do
        local bar = box.Plot:CreateTexture(nil, "ARTWORK")
        bar:SetColorTexture(unpack(COLORS.bar))
        bar:SetPoint("BOTTOMLEFT", box.Plot, "BOTTOMLEFT", (i - 1) * slot + slot * 0.15, 0)
        bar:SetWidth(slot * 0.7)
        bar:SetHeight(1)
        bar:Hide()
        box.bars[i] = bar
        local cap = box:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
        cap:SetPoint("TOP", box.Plot, "BOTTOMLEFT", (i - 0.5) * slot, -3)
        box.captions[i] = cap
    end
    return box
end

local function SetHistogram(box, values)
    local peak = 0
    for i = 1, box.n do
        if (values[i] or 0) > peak then peak = values[i] end
    end
    for i = 1, box.n do
        local v = values[i] or 0
        if peak > 0 and v > 0 then
            box.bars[i]:SetHeight(math.max(2, v / peak * box.height))
            box.bars[i]:Show()
        else
            box.bars[i]:Hide()
        end
    end
end

-------------------------------------------------------------------
-- PAGE
-------------------------------------------------------------------

local BUCKET_LABELS = {
    grey = "HISTORY_GREY", green = "HISTORY_GREEN", yellow = "HISTORY_YELLOW",
    orange = "HISTORY_ORANGE", red = "HISTORY_RED",
}

local function BuildPage(stats)
    local page = CreateFrame("Frame", nil, stats)
    local inset = stats.InsetBg or stats
    page:SetPoint("TOPLEFT", inset, "TOPLEFT", 0, 0)
    page:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", 0, 0)
    page:Hide()

    local scroll = CreateFrame("ScrollFrame", nil, page, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", page, "TOPLEFT", 0, -4)
    scroll:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -24, 4)
    local c = CreateFrame("Frame", nil, scroll)
    c:SetSize(CONTENT_W + 2 * PAD, HISTORY_HEIGHT)
    scroll:SetScrollChild(c)
    page.Scroll, page.Content = scroll, c

    -- 24 hour bars get ~9 px each, the 7 days ~23 px: room for a "Wed" caption.
    page.Hours = Histogram(c, L["HISTORY_HOURS_PLAYED"], 24, HOURS_W, 52)
    page.Days = Histogram(c, L["HISTORY_DAYS_OF_WEEK"], 7, CONTENT_W - HOURS_W - 16, 52)
    for i = 1, 24 do
        page.Hours.captions[i]:SetText((i - 1) % 3 == 0 and string.format(L["HISTORY_HOUR_FMT"], i - 1) or "")
    end
    for i, wday in ipairs(DAY_ORDER) do
        page.Days.captions[i]:SetText(L["HISTORY_DAY_" .. wday])
    end

    local cw = math.floor((CONTENT_W - 18) / 4)
    local wide = 2 * cw + 6
    page.cw = cw

    page.XPHeading = Heading(c, L["HISTORY_EXPERIENCE"])
    page.XPGained = Card(c, L["HISTORY_XP_GAINED"], cw)
    page.XPPerHour = Card(c, L["HISTORY_XP_PER_HOUR"], cw)
    page.RestedUsed = Card(c, L["HISTORY_RESTED_USED"], cw)
    page.Recorded = Card(c, L["HISTORY_TIME_RECORDED"], cw)
    page.QuestShare = ShareBar(c, L["HISTORY_QUEST_XP"], COLORS.quest)
    page.KillShare = ShareBar(c, L["HISTORY_KILL_XP"], COLORS.kills)
    page.OtherShare = ShareBar(c, L["HISTORY_OTHER_XP"], COLORS.other)

    page.QuestHeading = Heading(c, L["HISTORY_QUESTS"])
    page.Accepted = Card(c, L["HISTORY_ACCEPTED"], cw)
    page.TurnedIn = Card(c, L["HISTORY_TURNED_IN"], cw)
    page.Abandoned = Card(c, L["HISTORY_ABANDONED"], cw)
    page.Tasks = Card(c, L["HISTORY_TASKS"], cw)
    page.AverageTime = Card(c, L["HISTORY_AVERAGE_QUEST_TIME"], wide)
    page.QuestGold = Card(c, L["HISTORY_QUEST_GOLD"], wide)
    page.ColourCaption = SmallCaps(c, L["HISTORY_QUEST_COLOURS"])
    page.Buckets = {}
    for _, bucket in ipairs(Addon.History.BUCKETS) do
        page.Buckets[bucket] = ShareBar(c, L[BUCKET_LABELS[bucket]], COLORS[bucket])
    end
    page.ScalingNote = Note(c, L["HISTORY_SCALING_NOTE"])

    page.BestHeading = Heading(c, L["HISTORY_BEST_QUESTS"])
    page.BestEmpty = Note(c, L["HISTORY_NONE_YET"])
    page.BestRows = {}

    page.LevelsHeading = Heading(c, L["HISTORY_LEVELS"])
    page.LevelsEmpty = Note(c, L["HISTORY_NONE_YET"])
    page.LevelRows = {}

    page.CharsHeading = Heading(c, L["HISTORY_CHARACTERS"])
    page.CharRows = {}

    page.Footer = Note(c, L["HISTORY_NOTE"])

    -- Refreshed every few seconds while the tab is on screen only.
    page:SetScript("OnShow", function()
        HistoryPage:Refresh()
        if C_Timer and C_Timer.NewTicker and not HistoryPage._ticker then
            HistoryPage._ticker = C_Timer.NewTicker(REFRESH_SECONDS, function() HistoryPage:Refresh() end)
        end
    end)
    page:SetScript("OnHide", function()
        if HistoryPage._ticker then
            HistoryPage._ticker:Cancel()
            HistoryPage._ticker = nil
        end
    end)
    return page
end

local function BuildTabs(stats)
    local tabs = {}
    local previous
    for _, key in ipairs(TABS) do
        local tab = CreateFrame("Button", nil, stats, "UIPanelButtonTemplate")
        tab:SetSize(96, 22)
        if previous then
            tab:SetPoint("LEFT", previous, "RIGHT", 4, 0)
        else
            tab:SetPoint("TOPLEFT", stats, "BOTTOMLEFT", 10, 2)
        end
        tab:SetText(L[key == "history" and "STATS_TAB_HISTORY" or "STATS_TAB_SESSION"])
        tab:SetScript("OnClick", function() HistoryPage:SelectTab(key) end)
        tabs[key] = tab
        previous = tab
    end
    return tabs
end

function HistoryPage:GetTab()
    local tab = Addon.db and Addon.db.statsTab
    return tab == "history" and "history" or "session"
end

---Show one tab of the Stats window; remembered across sessions.
---@param tab string "session" or "history"
function HistoryPage:SelectTab(tab)
    tab = tab == "history" and "history" or "session"
    if Addon.db then Addon.db.statsTab = tab end
    self:ApplyTab()
end

function HistoryPage:ApplyTab()
    local stats, page = self.stats, self.page
    if not stats or not page then return end
    local history = self:GetTab() == "history"
    for _, key in ipairs(SESSION_KEYS) do
        if stats[key] and not history then
            stats[key]:Show()
        elseif stats[key] then
            stats[key]:Hide()
        end
    end
    if history then
        page:Show()
        stats:SetHeight(HISTORY_HEIGHT)
    else
        page:Hide()
        -- Puts the Details section and the window height back as the Session tab left them.
        if stats.SetDetailExpanded then
            stats:SetDetailExpanded(stats.IsDetailExpanded and stats:IsDetailExpanded())
        end
    end
    for key, button in pairs(self.tabs or {}) do
        if key == self:GetTab() then button:LockHighlight() else button:UnlockHighlight() end
    end
end

-------------------------------------------------------------------
-- REFRESH: values, then the layout (the lists change its height)
-------------------------------------------------------------------

local function FillBest(page, data, c, y)
    local rows = page.BestRows
    local best = data.best
    if #best == 0 then
        Place(page.BestEmpty, c, PAD, y)
        page.BestEmpty:Show()
        HideRowsFrom(rows, 1)
        return y - 18
    end
    page.BestEmpty:Hide()
    for i, quest in ipairs(best) do
        local row = AcquireRow(rows, c, i)
        local title = quest.title or string.format(L["HISTORY_QUEST_ID_FMT"], quest.id or 0)
        row.Left:SetText(string.format("%d. %s", i, title))
        row.Mid:SetText(FormatNumber(quest.xp) .. " " .. L["HISTORY_XP_SUFFIX"])
        row.Right:SetText((quest.money or 0) > 0 and FormatMoney(quest.money) or "")
        Place(row, c, PAD, y)
        row:Show()
        y = y - ROW_H
    end
    HideRowsFrom(rows, #best + 1)
    return y
end

local function FillLevels(page, data, c, y)
    local rows = page.LevelRows
    local levels = data.levels
    if #levels == 0 then
        Place(page.LevelsEmpty, c, PAD, y)
        page.LevelsEmpty:Show()
        HideRowsFrom(rows, 1)
        return y - 18
    end
    page.LevelsEmpty:Hide()
    local shown = 0
    for i = #levels, math.max(1, #levels - LEVELS_SHOWN + 1), -1 do
        local entry = levels[i]
        shown = shown + 1
        local row = AcquireRow(rows, c, shown)
        row.Left:SetText(string.format(L["HISTORY_LEVEL_FMT"], entry.level, entry.level + 1))
        if entry.seconds then
            row.Mid:SetText((entry.exact and "" or "~") .. FormatSeconds(entry.seconds))
        else
            row.Mid:SetText("-")
        end
        row.Right:SetText(entry.at and date("%Y-%m-%d", entry.at) or "")
        Place(row, c, PAD, y)
        row:Show()
        y = y - ROW_H
    end
    HideRowsFrom(rows, shown + 1)
    return y
end

local function FillCharacters(page, c, y)
    local rows = page.CharRows
    local chars = Addon.History:GetCharacters()
    for i, char in ipairs(chars) do
        local row = AcquireRow(rows, c, i)
        -- Forever's realmless keys end in "-".
        local name = char.key:gsub("%-$", "")
        if char.current then name = "|cFFFFD100" .. name .. "|r" end
        row.Left:SetText(name)
        row.Mid:SetText(FormatSeconds(char.seconds))
        row.Right:SetText(char.rate and (FormatNumber(char.rate) .. " " .. L["HISTORY_PER_HOUR_SUFFIX"]) or "-")
        Place(row, c, PAD, y)
        row:Show()
        y = y - ROW_H
    end
    HideRowsFrom(rows, #chars + 1)
    return y
end

function HistoryPage:Refresh()
    local page = self.page
    if not page or not page:IsShown() then return end
    local History = Addon.History
    local data = History and History:Get()
    if not data then return end
    local c, cw = page.Content, page.cw

    local hours, days = {}, {}
    for h = 0, 23 do hours[h + 1] = data.hours[h] end
    for i, wday in ipairs(DAY_ORDER) do days[i] = data.days[wday] end
    SetHistogram(page.Hours, hours)
    SetHistogram(page.Days, days)

    local quest, kills, other = History:GetXPSplit()
    local total = quest + kills + other
    page.XPGained.Value:SetText(FormatNumber(total))
    local rate = History:GetXPPerHour()
    page.XPPerHour.Value:SetText(rate and FormatNumber(rate) or "-")
    page.RestedUsed.Value:SetText(FormatNumber(data.xp.rested))
    page.Recorded.Value:SetText(FormatSeconds(data.seconds))
    SetShare(page.QuestShare, quest, total)
    SetShare(page.KillShare, kills, total)
    SetShare(page.OtherShare, other, total)

    local q = data.quests
    page.Accepted.Value:SetText(FormatNumber(q.accepted))
    page.TurnedIn.Value:SetText(FormatNumber(q.turnedIn))
    page.Abandoned.Value:SetText(FormatNumber(q.abandoned))
    page.Tasks.Value:SetText(FormatNumber(q.tasks))
    local average = History:GetAverageQuestSeconds()
    page.AverageTime.Value:SetText(average and FormatSeconds(average) or "-")
    page.QuestGold.Value:SetText(FormatMoney(q.money))
    local colored = 0
    for _, bucket in ipairs(History.BUCKETS) do colored = colored + q[bucket] end
    for _, bucket in ipairs(History.BUCKETS) do
        SetShare(page.Buckets[bucket], q[bucket], colored)
    end

    -- Layout, top to bottom.
    local y = -6
    Place(page.Hours, c, PAD, y)
    Place(page.Days, c, PAD + HOURS_W + 16, y)
    y = y - 100

    Place(page.XPHeading, c, PAD, y); y = y - 24
    Place(page.XPGained, c, PAD, y)
    Place(page.XPPerHour, c, PAD + (cw + 6), y)
    Place(page.RestedUsed, c, PAD + 2 * (cw + 6), y)
    Place(page.Recorded, c, PAD + 3 * (cw + 6), y)
    y = y - CARD_H - 10
    for _, row in ipairs({page.QuestShare, page.KillShare, page.OtherShare}) do
        Place(row, c, PAD, y); y = y - ROW_H
    end
    y = y - 12

    Place(page.QuestHeading, c, PAD, y); y = y - 24
    Place(page.Accepted, c, PAD, y)
    Place(page.TurnedIn, c, PAD + (cw + 6), y)
    Place(page.Abandoned, c, PAD + 2 * (cw + 6), y)
    Place(page.Tasks, c, PAD + 3 * (cw + 6), y)
    y = y - CARD_H - 6
    Place(page.AverageTime, c, PAD, y)
    Place(page.QuestGold, c, PAD + 2 * (cw + 6), y)
    y = y - CARD_H - 10
    Place(page.ColourCaption, c, PAD, y); y = y - 16
    for _, bucket in ipairs(History.BUCKETS) do
        Place(page.Buckets[bucket], c, PAD, y); y = y - ROW_H
    end
    if q.scaling > 0 then
        Place(page.ScalingNote, c, PAD, y - 2)
        page.ScalingNote:Show()
        y = y - 30
    else
        page.ScalingNote:Hide()
    end
    y = y - 12

    Place(page.BestHeading, c, PAD, y); y = y - 24
    y = FillBest(page, data, c, y) - 12

    Place(page.LevelsHeading, c, PAD, y); y = y - 24
    y = FillLevels(page, data, c, y) - 12

    Place(page.CharsHeading, c, PAD, y); y = y - 24
    y = FillCharacters(page, c, y) - 10

    Place(page.Footer, c, PAD, y)
    y = y - 40
    c:SetHeight(-y)
end

---Open the Stats window on the History tab, or close it when that tab is already on screen.
function HistoryPage:Toggle()
    local stats = self.stats
    if not stats then return end
    if stats:IsShown() and self:GetTab() == "history" then
        stats:Hide()
        return
    end
    self:SelectTab("history")
    if not stats:IsShown() and Addon.Stats and Addon.Stats.Toggle then
        Addon.Stats:Toggle()
    end
end

function HistoryPage:Initialize()
    local stats = _G["XPBarEnhancedStatsFrame"]
    if not stats or self.page then return end
    self.stats = stats
    self.page = BuildPage(stats)
    self.tabs = BuildTabs(stats)
    -- After the window's own OnShow, which lays out the Session tab.
    stats:HookScript("OnShow", function() HistoryPage:ApplyTab() end)
    self:ApplyTab()
end

return HistoryPage
