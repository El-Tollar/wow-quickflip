-- QuickFlip window: Missions (what to do now) and Settings.
local ADDON, ns = ...
local Money = ns.Money

local W, H, ROWS, ROW_H = 600, 616, 11, 40
local TABS = { { "steps", "Missions" }, { "session", "Session" }, { "stats", "Stats" }, { "settings", "Settings" } }
local LIGHTS = { green = { 0.2, 0.85, 0.3 }, yellow = { 1, 0.82, 0.1 }, red = { 0.9, 0.2, 0.2 }, grey = { 0.4, 0.4, 0.45 } }

local win, rows, tabButtons, settingsPanel = nil, {}, {}, nil
local tab, offset, list, dirty = "steps", 0, {}, true
local shown = ROWS                  -- rows the list has on the current tab

local function Num(n)
  n = math.floor(n or 0)
  local s = tostring(n)
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""))
end

---------------------------------------------------------------- step types
-- Every kind of line in the Missions list: its name, its colour (the bar at the left of the line
-- and the label in its title), what it is, and what its button does. Shown when you point at a
-- line.
local TYPES = {
  post = { "SELL  (Post / Repost / Exit)", 1, 0.82, 0, "Stock in your bags that should be on the auction house.",
    "The button posts it at the price shown. REPOST: it came back unsold and was re-priced. EXIT: the new price is under what you paid." },
  mail = { "MAILBOX", 0.4, 0.73, 1, "Something of yours is waiting in the mailbox: a sale to book, or unsold goods that came back.",
    "Open the mailbox and take it. The line clears by itself." },
  vendor = { "VENDOR DEAL", 0, 0.8, 1, "Listed on the auction house for less than any vendor pays for it. The profit is certain.",
    "Open shows the buy page with the quantity set. Then sell it to any vendor." },
  range = { "RANGE BUY", 0.2, 1, 0.6, "A good sitting in the cheap part of its usual price range, with a record of selling back up.",
    "Open shows the buy page with the quantity set. The slowest and least certain kind of buy." },
  wall = { "WALL BUY", 0.4, 1, 0.8, "A few units listed well under the price where most of the stock sits (the wall).",
    "Open shows the buy page with the quantity set. They are reposted just under the wall." },
  run = { "NPC RUN  /  WORLD TOUR", 0.8, 0.6, 1, "Goods a vendor sells for less than they fetch on the auction house, as one whole run sized to your gold and bag room. NPC RUN stays in your capital; WORLD TOUR (a setting, or /qf tour) goes to vendors anywhere.",
    "Accept adds the run. GO lines then lead you from vendor to vendor." },
  go = { "GO  (a stop of your vendor run)", 0.8, 0.6, 1, "Where to walk next, and what to buy there.",
    "Mark puts the vendor on your map. At the vendor, the QuickFlip button above the vendor window buys everything in one click." },
  info = { "TO DO", 0.6, 0.6, 0.6, "Something to do by hand. The line says what.", nil },
}
ns.TYPES = TYPES

local function StepType(s)
  if s.kind == "buy" then return s.tag == "vendor" and "vendor" or s.tag or "range" end
  if s.kind == "collect" then return "mail" end
  if s.kind == "npcstop" then return "go" end
  if s.kind == "npcbest" then return "run" end
  return TYPES[s.kind] and s.kind or "info"
end

---------------------------------------------------------------- rows for each tab
local function StepRows()
  local out = {}
  for _, s in ipairs(ns.Steps()) do
    local r = { title = s.title, sub = s.sub, id = s.id, button = s.button, type = StepType(s) }
    if s.kind == "buy" then
      -- with a plan: opens with its quantity. Without one ("Check"): opens, reads the live
      -- listings, then sets the quantity and says what to do
      local plan = s.cand.plan
      r.onClick = function() ns.OpenBuy(s.id, plan and plan.units or 1, s.cand.name, plan and plan.yoloTarget, s.vendor, nil, s.wall) end
    elseif s.kind == "post" then
      if not s.locked and not s.button:find("^Posting") then r.onClick = function() ns.Post(s) end end
    elseif s.kind == "npc" then
      r.onClick = function() ns.Route(s.run) end
    elseif s.kind == "npcbest" then
      r.onClick = function() ns.AcceptBest() end
    elseif s.kind == "npcstop" then
      r.onClick = function() ns.MarkStopAt(s.index) end
    end
    out[#out + 1] = r
  end
  local hold = ns.Hold()
  if hold then
    table.insert(out, 1, { title = "|cffff9933HOLDING BACK|r  no new buys for now", sub = hold })
  elseif #out == 0 then
    local st = ns.stats
    local why
    if st.tracked == 0 then why = "No goods read yet. Open the auction house and leave it open while it scans."
    elseif st.learned == 0 then why = "Still learning the price ranges: each good needs about an hour of readings."
    elseif ns.Waiting() > 0 then why = ("%d goods look right on price and are being checked. They show up here once confirmed."):format(ns.Waiting())
    else why = "No good is cheap enough with a proven record of selling back up at the moment." end
    out[1] = { title = "|cff999999Nothing to do right now|r", sub = why }
  end
  return out
end

local function SessionRows()
  local out = {}
  local S, s = ns.S, ns.Session()
  -- only checked goods are listed and counted; the ones still to check are a number in the header
  local unchecked, cost, profit = 0, 0, 0
  for _, r in ipairs(s.rows) do
    local p = r.plan
    if p and p.est then unchecked = unchecked + 1
    elseif p then cost, profit = cost + p.cost, profit + p.profit end
  end
  out[1] = { title = ("|cffffd100SESSION|r  put %s of %s to work  -  profit %s if it all sells"):format(Money(cost), Money(s.budget), Money(profit)),
    sub = ("%d goods have enough history  -  %d more being checked  -  buy each row, collect the mail, post from Missions"):format(s.ready, unchecked) }
  for _, r in ipairs(s.rows) do
    local p = r.plan
    if p and p.est then
      -- a maybe: counted in the header, not listed
    elseif p then
      out[#out + 1] = { id = r.id, title = ("|cff33ff99BUY|r  %d x %s for %s"):format(p.units, r.name, Money(p.cost)),
        sub = ("repost at %s  -  it was at or above that in %d%% of the hours watched  -  profit %s even after one expiry"):format(
          Money(p.target), math.floor(p.above * 100 + 0.5), Money(p.profit)),
        button = "Open", onClick = function() ns.OpenBuy(r.id, p.units, r.name, nil, nil, true) end }
    end
  end
  if #out == 1 and unchecked > 0 then
    out[2] = { title = "|cff999999Nothing confirmed yet|r", sub = ("%d goods look right on price and are being checked; rows appear here as they are confirmed."):format(unchecked) }
  elseif #out == 1 then
    local why
    if s.ready == 0 then why = ("No good has %d hours of readings over 12h yet. Scans from Crafter's Journal count too."):format(S.sessMinSlots)
    elseif s.budget <= 0 then why = "No gold free: it is all in unsold stock."
    else why = ("Nothing is cheap enough right now for paid + %d%% to be a price it reaches in %d%% of hours."):format(S.markup, S.sessMinAbove) end
    out[2] = { title = "|cff999999Nothing to buy this session|r", sub = why }
  end
  return out
end

---------------------------------------------------------------- painting
local function PaintRaw()
  if not (win and win:IsShown()) then return end
  dirty = false
  local today, week, all, stock, proj, goods = ns.Summary()
  local function sign(v) return (v >= 0 and "|cff33ff99+" or "|cffff6060") .. Money(v) .. "|r" end
  local pendUnits, pendGold = ns.Pending()
  win.summary:SetText(("Profit today %s   7 days %s   all %s   -   stock held %s"):format(sign(today), sign(week), sign(all), Money(stock)))
  win.proj:SetText(goods > 0 and ("Projected profit from current stock: %s   |cff999999(%d goods, if each sells at its posting price)|r"):format(sign(proj), goods)
    or "|cff999999Projected profit from current stock: nothing held|r")
  win.pending:SetText(pendUnits > 0 and ("|cff33ff99sold, awaiting payment: %d units, about %s|r"):format(pendUnits, Money(pendGold)) or "")
  win.status:SetText(ns.Status())
  win.cps:SetText(ns.CPS())
  win.away:SetText(("%s: %dh posts"):format(ns.MODE_NAMES[ns.S.mode] or "Playing", ns.DUR_HOURS[ns.S.mode] or 2))
  -- the Session tab only exists while Session is switched on (Settings); the others close up
  local sessionOn = ns.S.session == 1
  if tab == "session" and not sessionOn then tab = "steps" end
  local nth, count = 0, sessionOn and #tabButtons or #tabButtons - 1
  local pitch = (W - 22) / count
  for _, b in ipairs(tabButtons) do
    if b.key == tab then b:LockHighlight() else b:UnlockHighlight() end
    b:SetShown(b.key ~= "session" or sessionOn)
    if b:IsShown() then
      b:SetWidth(pitch - 1.5)
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", 11 + nth * pitch, -72)
      nth = nth + 1
    end
  end
  if tab == "settings" then
    for _, r in ipairs(rows) do r:Hide() end
    settingsPanel:Show()
    settingsPanel.Load()
    return
  end
  settingsPanel:Hide()
  if tab == "session" then list = SessionRows()
  elseif tab == "stats" then list = ns.StatsRows()
  else list = StepRows() end
  local skip = 0
  shown = ROWS
  offset = math.max(0, math.min(offset, #list - shown))
  for i = 1, ROWS do
    local r, d = rows[i], i > skip and list[offset + i - skip] or nil
    if d then
      r.data = d
      r.title:SetText(d.title or "")
      r.sub:SetText(d.sub or "")
      local c = d.light and LIGHTS[d.light]
      if c then r.light:SetColorTexture(c[1], c[2], c[3], 1); r.light:Show() else r.light:Hide() end
      local t = d.type and TYPES[d.type]
      if t then r.bar:SetColorTexture(t[2], t[3], t[4], 1); r.bar:Show() else r.bar:Hide() end
      r.title:SetPoint("TOPLEFT", c and 26 or 8, -5)
      -- rows without a button use the full width (the Stats lines are long)
      local width = d.button and (W - 150) or (W - 44)
      r.title:SetWidth(width)
      r.sub:SetWidth(width)
      if d.button then
        r.btn:SetText(d.button)
        if d.onClick then r.btn:Enable() else r.btn:Disable() end
        r.btn:Show()
      else
        r.btn:Hide()
      end
      r:Show()
    else
      r.data = nil
      r:Hide()
    end
  end
  win.page:SetText(#list > shown and ("%d-%d of %d (scroll)"):format(offset + 1, math.min(#list, offset + shown), #list) or "")
end

local function Paint()
  local tabNow = tab
  if not ns.Guard("window, " .. tabNow .. " tab", PaintRaw) then dirty = false end   -- don't redraw a broken tab 5x a second
end

function ns.Refresh() dirty = true end

---------------------------------------------------------------- settings
-- Grouped by what they act on. Each group is a page, picked from the list on the left; each
-- setting has a line saying what it does. { key, label, lowest, highest, what it does };
-- a 0-1 setting is drawn as a tick box.
local GROUPS = {
  { "Goods to watch", "Which goods the addon follows at all. Everything else is ignored.", {
    { "minListed", "Fewest units listed", 1, 10000000, "Only goods with at least this many units on the auction house." },
    { "scanGoodsOnly", "Scan stackable categories only", 0, 1, "Skips gear and other one-off items, so each scan is faster." },
    { "noVendorGoods", "Vendor goods: only under vendor price", 0, 1, "A good a vendor sells is bought on the auction house only for less than the vendor charges." },
    { "noAmmo", "Never buy ammunition", 0, 1, "Bullets and arrows are left out of every buy type, vendor runs included." },
  } },
  { "Range and lights", "How the green / yellow / red light of a good is decided.", {
    { "windowHours", "Range looks back (hours)", 1, 72, "The lowest and highest price over this many hours make the range." },
    { "greenPct", "Green up to (% of range)", 1, 99, "Green = cheap: the price sits in the bottom part of its range." },
    { "yellowPct", "Yellow up to (% of range)", 1, 100, "Yellow up to here, red above." },
    { "macroHours", "Wider view (hours)", 6, 168, "The longer window used to see whether a good or the market is sliding." },
  } },
  { "Proof before buying", "A green light is not enough: the good must have shown it sells back up.", {
    { "minFlushRate", "Sold back up in at least (% of dips)", 0, 100, "After past dips to the buy level, the resale price had to be reached while a post is up: 2, 8 or 24 hours, as set by the Playing / Sleeping / Leaving button." },
    { "minEntries", "...over at least (dips seen)", 1, 50, "How many past dips are needed before the record counts." },
    { "trendDropPct", "Skip a good that slid (%)", 1, 100, "No buy while its last 2 hours sit this far under its wider-view middle." },
    { "marketDropPct", "Stop all buys if market slid (%)", 1, 100, "No buys at all while the typical good is this far under its middle." },
    { "minProfit", "Smallest profit per buy (silver)", 0, 100000, "A buy expected to make less than this in total is not shown." },
  } },
  { "Money limits", "How much of your gold may be tied up.", {
    { "goldPct", "Most gold in one good (%)", 1, 100, "Share of everything you own (cash, unsold stock, sales awaiting payment) a single good may take." },
    { "maxStockPct", "Most gold in unsold stock (%)", 1, 100, "All buying stops when unsold stock reaches this share of your gold." },
    { "volShare", "Most units (% of daily volume)", 1, 100, "Never hold more of a good than this share of what trades in a day." },
    { "cut", "Auction house cut (%)", 0, 50, "5 on your faction's house, 15 on the cross-faction one." },
  } },
  { "Selling", "The price your stock is posted at, and what happens when it comes back unsold.", {
    { "markup", "Post at paid + (%)", 1, 500, "10 leaves about 4.5% after a 5% cut." },
    { "sellCapPct", "...but no higher than (% of range)", 1, 100, "The posting price never sits above this point of the range." },
    { "sellHours", "Returned stock: sell within (hours)", 1, 48, "Stock that expired is re-priced to go within this long." },
    { "sellDemandPct", "...trusting this much volume (%)", 1, 100, "Measured volume overstates real demand; this share of it is counted." },
    { "exitLossPct", "Most loss on returned stock (%)", 0, 100, "0 = never post under what you paid. Higher lets stuck stock go at a loss." },
  } },
  { "Track record", "Each good you posted gets a score from 0 to 100 from how it actually sold.", {
    { "scoreMin", "Lowest score still bought", 0, 100, "A good scoring under this is not bought again. New goods start at 60." },
    { "wDemand", "Weight: how much sold", 0, 100, "Share of the units you listed that the market took." },
    { "wSpeed", "Weight: how fast", 0, 100, "How quickly it sold." },
    { "wProfit", "Weight: profit", 0, 100, "What it made per unit." },
    { "wExpiry", "Weight: expiries", 0, 100, "How often posts came back unsold." },
  } },
  { "NPC runs", "Goods bought from a vendor in your capital and resold on the auction house.", {
    { "npc", "Show NPC steps", 0, 1, "Turns the whole feature on or off." },
    { "npcMargin", "Margin over vendor price (%)", 1, 500, "The auction price, after the cut, must beat the vendor price by this much." },
    { "npcDiscount", "Your vendor discount (%)", 0, 50, "Applied to list prices of vendors you haven't opened yet." },
    { "npcPerMin", "Least silver per minute of buying", 0, 100000, "Drops offers that take too long to click through for what they earn." },
    { "npcWorld", "World tour: vendors anywhere", 0, 1, "Off: runs stay in your capital. On: goods only sold elsewhere come in, and the route goes from vendor to vendor across the world and back to the auction house." },
    { "tourStop", "World tour: least profit per stop (silver)", 0, 100000, "A stop outside your capital carrying less than this is left out, and its bag room goes to other goods." },
  } },
  { "Other buy types", "Extra kinds of step, each with its own switch.", {
    { "vendor", "VENDOR: listed under vendor value", 0, 1, "Buy on the auction house, sell straight to any vendor for more." },
    { "vendorMin", "VENDOR: smallest profit (silver)", 0, 100000, "A VENDOR step making less than this is not shown." },
    { "wall", "WALL: small lots under the wall", 0, 1, "Buy the few cheap units listed well under where the real volume sits." },
    { "wallDepthPct", "WALL: where the wall is (%)", 1, 50, "The wall is the price where this share of all listed units has been passed." },
    { "yoloHours", "WALL: lot sells within (hours)", 1, 48, "A WALL lot may be no bigger than what sells in this long." },
  } },
  { "Session", "The Session tab: put a set amount of gold to work in one go.", {
    { "session", "Use the Session tab", 0, 1, "Off: the tab is hidden and no session plan is worked out." },
    { "sessBudgetPct", "Gold it may use (%)", 1, 100, "Share of your gold (cash and unsold stock) a session may commit." },
    { "sessGoodPct", "Most in one good (%)", 1, 100, "Share of your gold a single good may take in a session." },
    { "sessMinAbove", "Hours at resale price (%)", 1, 99, "The resale price must have been reached in this share of the hours watched." },
    { "sessHours", "Looks back (hours)", 12, 168, "How much history a session judges a good on." },
  } },
  { "Scanner", "How often the addon asks the auction house for prices.", {
    { "passGap", "Seconds between scans", 5, 600, "A full scan of the followed goods starts this often." },
    { "reqGap", "Seconds between checks", 0, 30, "Pause between two reads of a single good's listings." },
    { "checkRetry", "Retry a check after (seconds)", 1, 30, "A read with no answer is asked again after this long." },
    { "alert", "Alert on a new buy step", 0, 1, "Sound, chat line and taskbar flash." },
  } },
}

local function BuildSettings(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetPoint("TOPLEFT", 12, -108)
  p:SetPoint("BOTTOMRIGHT", -12, 30)
  local SIDE = 140
  local boxes, checks, pages, buttons = {}, {}, {}, {}

  local function Pick(n)
    for i, page in ipairs(pages) do
      page:SetShown(i == n)
      if i == n then buttons[i]:LockHighlight() else buttons[i]:UnlockHighlight() end
    end
    p.picked = n
  end

  for g, group in ipairs(GROUPS) do
    local tabBtn = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
    tabBtn:SetSize(SIDE - 8, 24)
    tabBtn:SetPoint("TOPLEFT", 0, -(g - 1) * 27)
    tabBtn:SetText(group[1])
    tabBtn:SetScript("OnClick", function() Pick(g) end)
    buttons[g] = tabBtn

    local page = CreateFrame("Frame", nil, p)
    page:SetPoint("TOPLEFT", SIDE + 6, 0)
    page:SetPoint("BOTTOMRIGHT", 0, 30)
    local head = page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    head:SetPoint("TOPLEFT", 0, -2)
    head:SetText(group[1])
    local intro = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    intro:SetPoint("TOPLEFT", 0, -24)
    intro:SetWidth(W - SIDE - 40)
    intro:SetJustifyH("LEFT")
    intro:SetText(group[2])

    for i, fd in ipairs(group[3]) do
      local key, label, lo, hi, help = fd[1], fd[2], fd[3], fd[4], fd[5]
      local y = -58 - (i - 1) * 44
      local fs = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      fs:SetPoint("TOPLEFT", 0, y - 4)
      fs:SetText(label)
      local sub = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      sub:SetPoint("TOPLEFT", 0, y - 21)
      sub:SetWidth(W - SIDE - 40)
      sub:SetJustifyH("LEFT")
      sub:SetWordWrap(false)
      sub:SetText(help)
      if lo == 0 and hi == 1 then
        local cb = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", 300, y + 2)
        cb:SetScript("OnClick", function(self)
          ns.S[key] = self:GetChecked() and 1 or 0
          ns.SettingsChanged()
        end)
        checks[key] = cb
      else
        local eb = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
        eb:SetSize(64, 20)
        eb:SetPoint("TOPLEFT", 306, y)
        eb:SetAutoFocus(false)
        eb:SetMaxLetters(9)
        local function save(self)
          local v = tonumber(self:GetText())
          if v and v >= lo and v <= hi then
            ns.S[key] = v
            ns.SettingsChanged()
          end
          self:SetText(tostring(ns.S[key]))
          self:ClearFocus()
        end
        eb:SetScript("OnEnterPressed", save)
        eb:SetScript("OnEditFocusLost", save)
        eb:SetScript("OnEscapePressed", function(self) self:SetText(tostring(ns.S[key])); self:ClearFocus() end)
        local range = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        range:SetPoint("LEFT", eb, "RIGHT", 6, 0)
        range:SetText(("%d - %d"):format(lo, hi))
        boxes[key] = eb
      end
    end
    pages[g] = page
  end

  local note = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  note:SetPoint("BOTTOMLEFT", SIDE + 6, 4)
  note:SetText("Type a value and press Enter. Changes apply at once.")
  local reset = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  reset:SetSize(130, 22)
  reset:SetPoint("BOTTOMRIGHT", -4, 0)
  reset:SetText("Reset this page")
  reset:SetScript("OnClick", function()
    for _, fd in ipairs(GROUPS[p.picked or 1][3]) do
      if ns.DEFAULTS[fd[1]] ~= nil then ns.S[fd[1]] = ns.DEFAULTS[fd[1]] end
    end
    ns.SettingsChanged()
    p.Load(true)
  end)
  function p.Load(force)
    for key, eb in pairs(boxes) do
      if force or not eb:HasFocus() then eb:SetText(tostring(ns.S[key])) end
    end
    for key, cb in pairs(checks) do cb:SetChecked(ns.S[key] == 1) end
  end
  Pick(1)
  p:Hide()
  return p
end

---------------------------------------------------------------- window
local function Build()
  win = CreateFrame("Frame", "QuickFlipFrame", UIParent)
  win:SetSize(W, H)
  win:SetFrameStrata("HIGH")
  win:SetClampedToScreen(true)
  win:SetMovable(true)
  win:EnableMouse(true)
  win:RegisterForDrag("LeftButton")
  win:SetScript("OnDragStart", win.StartMoving)
  win:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    ns.db.win = { point, relPoint, x, y }
  end)
  local saved = ns.db.win
  if saved then
    win:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
  elseif AuctionHouseFrame then
    win:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 6, 0)
  else
    win:SetPoint("CENTER")
  end

  local bg = win:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.06, 0.07, 0.09, 0.96)

  local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 12, -10)
  title:SetText("QuickFlip")
  local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)

  win.summary = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.summary:SetPoint("TOPLEFT", 12, -34)
  win.summary:SetWidth(W - 24)
  win.summary:SetJustifyH("LEFT")
  win.summary:SetWordWrap(false)
  win.proj = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.proj:SetPoint("TOPLEFT", 12, -50)
  win.proj:SetWidth(W - 24)
  win.proj:SetJustifyH("LEFT")
  win.proj:SetWordWrap(false)
  -- on the title line, so the profit line below never runs out of the window
  win.pending = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.pending:SetPoint("TOPLEFT", 120, -15)
  win.pending:SetWidth(W - 320)
  win.away = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
  win.away:SetSize(150, 22)
  win.away:SetPoint("TOPRIGHT", -34, -8)
  win.away:SetScript("OnClick", function() ns.NextMode(); Paint() end)
  win.pending:SetJustifyH("LEFT")
  win.pending:SetWordWrap(false)
  win.status = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  win.status:SetPoint("BOTTOMLEFT", 12, 10)
  win.status:SetWidth(W - 220)
  win.status:SetJustifyH("LEFT")
  win.status:SetWordWrap(false)
  win.page = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  win.page:SetPoint("BOTTOMRIGHT", -12, 24)
  win.cps = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  win.cps:SetPoint("BOTTOMRIGHT", -12, 10)
  win.cps:SetJustifyH("RIGHT")

  for i, t in ipairs(TABS) do
    local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
    b:SetSize(71, 24)
    b:SetPoint("TOPLEFT", 11 + (i - 1) * 72.5, -72)
    b:SetText(t[2])
    b.key = t[1]
    b:SetScript("OnClick", function() tab, offset = t[1], 0; Paint() end)
    tabButtons[i] = b
  end

  for i = 1, ROWS do
    local r = CreateFrame("Frame", nil, win)
    r:SetSize(W - 24, ROW_H - 2)
    r:SetPoint("TOPLEFT", 12, -106 - (i - 1) * ROW_H)
    r:EnableMouse(true)
    local rbg = r:CreateTexture(nil, "BACKGROUND")
    rbg:SetAllPoints()
    rbg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.05 or 0.025)
    r.bg = rbg
    r.bar = r:CreateTexture(nil, "BORDER")
    r.bar:SetPoint("TOPLEFT", 0, 0)
    r.bar:SetPoint("BOTTOMLEFT", 0, 0)
    r.bar:SetWidth(4)
    r.light = r:CreateTexture(nil, "ARTWORK")
    r.light:SetSize(12, 12)
    r.light:SetPoint("LEFT", 8, 0)
    r.title = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    r.title:SetPoint("TOPLEFT", 8, -5)
    r.title:SetWidth(W - 150)
    r.title:SetJustifyH("LEFT")
    r.title:SetWordWrap(false)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.sub:SetPoint("TOPLEFT", r.title, "BOTTOMLEFT", 0, -3)
    r.sub:SetWidth(W - 150)
    r.sub:SetJustifyH("LEFT")
    r.sub:SetWordWrap(false)
    r.btn = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.btn:SetSize(86, 24)
    r.btn:SetPoint("RIGHT", -6, 0)
    r.btn:SetScript("OnClick", function()
      local d = r.data
      if d and d.onClick then ns.Guard("button: " .. tostring(d.button), d.onClick); Paint() end
    end)
    r:SetScript("OnEnter", function(self)
      local d = self.data
      if not (d and GameTooltip) then return end
      local t = d.type and TYPES[d.type]
      local item = d.id and GameTooltip.SetItemByID
      if not (t or item) then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      if item then GameTooltip:SetItemByID(d.id) end
      -- what kind of line this is and what its button does
      if t then
        if item then GameTooltip:AddLine(" ") end
        GameTooltip:AddLine(t[1], t[2], t[3], t[4])
        GameTooltip:AddLine(t[5], 1, 1, 1, true)
        if t[6] then GameTooltip:AddLine(t[6], 0.7, 0.7, 0.7, true) end
      end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    rows[i] = r
  end

  settingsPanel = BuildSettings(win)

  win:EnableMouseWheel(true)
  win:SetScript("OnMouseWheel", function(_, delta)
    offset = math.max(0, math.min(offset - delta * 3, math.max(0, #list - shown)))
    Paint()
  end)
  local acc = 0
  win:SetScript("OnUpdate", function(_, elapsed)
    acc = acc + elapsed
    if acc >= (dirty and 0.2 or 1) then acc = 0; Paint() end
  end)
  win:SetScript("OnShow", Paint)
end

function ns.Show()
  if not ns.db then return end
  if not win then Build() end
  win:Show()
  Paint()
end

---------------------------------------------------------------- the vendor run panel
-- A small panel of its own, on screen whether or not the QuickFlip window or the auction house
-- is open: the stops of your vendor run in walking order. Drag it anywhere.
local routePanel
local RW = 340

local function BuildRoutePanel()
  local p = CreateFrame("Frame", "QuickFlipRoute", UIParent)
  p:SetSize(RW, 60)
  p:SetFrameStrata("MEDIUM")
  p:SetMovable(true)
  p:EnableMouse(true)
  p:SetClampedToScreen(true)
  p:RegisterForDrag("LeftButton")
  p:SetScript("OnDragStart", p.StartMoving)
  p:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    ns.db.routePos = { point, relPoint, x, y }
  end)
  local saved = ns.db.routePos
  if saved then p:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
  else p:SetPoint("RIGHT", UIParent, "RIGHT", -240, 80) end
  local bg = p:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.06, 0.07, 0.09, 0.9)
  p.title = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  p.title:SetPoint("TOPLEFT", 8, -7)
  p.clear = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  p.clear:SetSize(60, 18)
  p.clear:SetPoint("TOPRIGHT", -6, -5)
  p.clear:SetText("Clear")
  p.clear:SetScript("OnClick", function() ns.ClearRoute() end)
  p.hint = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  p.hint:SetPoint("BOTTOMLEFT", 8, 6)
  p.hint:SetText("Click a stop: mark it again.  Right-click: drop it.")
  p.lines = {}
  routePanel = p
end

function ns.PaintRoute()
  if not ns.db then return end
  local route = ns.NpcRoute()
  if #route == 0 then
    if routePanel then routePanel:Hide() end
    return
  end
  if not routePanel then BuildRoutePanel() end
  local p = routePanel
  local total = 0
  local y = -28
  for i, stop in ipairs(route) do
    local b = p.lines[i]
    if not b then
      b = CreateFrame("Button", nil, p)
      b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
      b:SetScript("OnClick", function(self, button)
        if button == "RightButton" then ns.DropStop(self.index) else ns.MarkStopAt(self.index) end
      end)
      local hl = b:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      hl:SetColorTexture(1, 1, 1, 0.08)
      b.head = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      b.head:SetPoint("TOPLEFT", 0, 0)
      b.head:SetWidth(RW - 16)
      b.head:SetJustifyH("LEFT")
      b.head:SetWordWrap(false)
      b.body = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      b.body:SetPoint("TOPLEFT", 12, -15)
      b.body:SetWidth(RW - 28)
      b.body:SetJustifyH("LEFT")
      b.body:SetWordWrap(true)
      p.lines[i] = b
    end
    b.index = i
    local parts = {}
    for _, g in ipairs(stop.goods) do
      parts[#parts + 1] = ("%d x %s"):format(g.units, g.name)
      total = total + g.cost
    end
    b.head:SetText(("%s%d. %s|r  |cff999999%s%s|r"):format(i == 1 and "|cff33ff99> " or "|cffffffff", i, stop.npc or "a vendor",
      stop.zone or "?", stop.x and (" %.0f, %.0f"):format(stop.x * 100, stop.y * 100) or ""))
    b.body:SetText(table.concat(parts, ", "))
    local h = 17 + math.max(12, b.body:GetStringHeight() or 12)
    b:ClearAllPoints()
    b:SetPoint("TOPLEFT", 8, y)
    b:SetSize(RW - 16, h)
    b:Show()
    y = y - h - 5
  end
  for i = #route + 1, #p.lines do p.lines[i]:Hide() end
  local slots = ns.Promised()
  p.title:SetText(("QuickFlip %s  |cffffffff%s, %d of %d free slots|r"):format(ns.S.npcWorld == 1 and "world tour" or "vendor run", Money(total), slots, ns.FreeSlots()))
  p:SetHeight(-y + 22)
  p:Show()
end

SLASH_QUICKFLIP1, SLASH_QUICKFLIP2 = "/quickflip", "/qf"
--   /qf              open or close the window
--   /qf list         your open flips, with what is listed / in the bags
--   /qf drop <name>  stop tracking a flip (part of the name, or the item id). A good with
--                    an open flip is never bought again until it is gone: this frees it.
--   /qf tour         world tour on or off: vendor runs that leave your capital
--   /qf help         this list
SlashCmdList.QUICKFLIP = function(msg)
  if not ns.db then return end
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  if cmd == "" then
    if win and win:IsShown() then win:Hide() else ns.Show() end
  elseif cmd == "list" then
    local list = ns.Positions()
    if #list == 0 then ns.Print("No open flips.") return end
    ns.Print(("%d open flips:"):format(#list))
    for _, p in ipairs(list) do
      ns.Print(("  [%d] %s  -  %d of %d unsold, paid %s each, target %s  -  %d listed, %d in bags  -  held %.1fh"):format(
        p.id, p.name, p.open, p.units, Money(p.avg), Money(p.target or 0), p.listed, p.bags, (time() - (p.at or time())) / 3600))
    end
  elseif cmd == "drop" then
    if rest == "" then ns.Print("Usage: /qf drop <part of the name, or the item id>  (see /qf list)") return end
    local id, hits = tonumber(rest), {}
    for _, p in ipairs(ns.Positions()) do
      if (id and p.id == id) or (not id and p.name:lower():find(rest:lower(), 1, true)) then hits[#hits + 1] = p end
    end
    if #hits == 0 then ns.Print(("No open flip matches \"%s\". See /qf list."):format(rest))
    elseif #hits > 1 then
      ns.Print(("%d flips match \"%s\": be more precise, or use the id in brackets."):format(#hits, rest))
      for _, p in ipairs(hits) do ns.Print(("  [%d] %s"):format(p.id, p.name)) end
    else
      ns.Guard("/qf drop", ns.Drop, hits[1].id)
    end
  elseif cmd == "ban" then
    if rest == "" then ns.Print("Usage: /qf ban <exact item name or item id>  (see /qf bans)") return end
    ns.Guard("/qf ban", ns.Ban, rest)
  elseif cmd == "unban" then
    if rest == "" then ns.Print("Usage: /qf unban <item name or item id>  (see /qf bans)") return end
    ns.Guard("/qf unban", ns.Unban, rest)
  elseif cmd == "tour" then
    ns.S.npcWorld = ns.S.npcWorld == 1 and 0 or 1
    ns.Guard("/qf tour", ns.SettingsChanged)
    ns.Print(ns.S.npcWorld == 1 and "|cffcc99ffWorld tour ON:|r vendor runs now go to vendors anywhere in the world. Leave the auction house open for a scan, then Accept the WORLD TOUR line."
      or "World tour off: vendor runs stay in your capital.")
  elseif cmd == "bans" then
    local list = ns.Bans and ns.Bans() or {}
    if #list == 0 then ns.Print("No manually banned goods.") return end
    ns.Print(("%d banned good(s): %s"):format(#list, table.concat(list, ", ")))
  else
    ns.Print("/qf  window  |  /qf list  open flips  |  /qf drop <name|id>  |  /qf ban <name|id>  |  /qf unban <name|id>  |  /qf bans  |  /qf tour  world tour on/off")
  end
end
