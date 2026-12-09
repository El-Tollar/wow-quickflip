-- QuickFlip: flip cheap, high-volume stackable goods inside their own recent price range.
--
--   * While the auction house is open it repeats a browse search and records, for every cheap
--     good with a lot listed, the lowest price and the quantity (10-minute buckets, 3 days kept).
--   * Each good gets a light from where its price sits in its range over the last hours:
--     green = low in the range (buy), yellow = middle, red = high.
--   * A green good becomes a BUY step when buying it and reposting it 10% higher still lands at
--     or under the 70% point of the range.
--   * Steps, in order: POST what is in your bags, COLLECT from the mailbox, BUY.
--     Clicking BUY opens the good in the game's own auction window with the quantity filled in.
--     Clicking POST asks once, then posts at what you paid + 10%.
--   * Purchases are recorded when the game confirms them; sales are read from mailbox invoices.
--
-- The game requires your click for every purchase and every post.
local ADDON, ns = ...
local AH = C_AuctionHouse
local f = CreateFrame("Frame")

local BUCKET = 600                  -- seconds per history bucket
local KEEP_DAYS = 7                 -- history kept per good
local DUR_HOURS = { 2, 8, 24 }      -- listing length for duration codes 1 / 2 / 3 on this game
                                    -- (it was written as 12 / 24 / 48, the modern-interface lengths:
                                    -- wrong here - "1" has been posting for 2 hours all along)
local LADDER_FRESH = 45             -- seconds a live price ladder stays usable
local MAX_CANDIDATES = 8            -- green goods checked live each pass
local ARMED = 900                   -- seconds a clicked BUY step keeps counting purchases as flips

local DEFAULTS = {
  minListed = 600,    -- only goods with at least this many units listed
  windowHours = 8,    -- the "recent" range looks back this far
  greenPct = 30,      -- green at or under this point of the range
  yellowPct = 60,     -- yellow up to this point, red above
  sellCapPct = 70,    -- the repost price may not be above this point of the range
  markup = 10,        -- % added to what you paid
  minFlushRate = 70,  -- the repost price must have been reached while a post is up (2 / 8 / 24h, see mode)
                      -- in at least this % of the past trips from the buy level
  minEntries = 3,     -- ...over at least this many trips
  macroHours = 24,    -- the wider view used to decide when to hold back
  trendDropPct = 8,   -- hold a good whose last 2h sit this % under its macro middle
  marketDropPct = 5,  -- hold everything when the typical good is this % under its macro middle
  maxStockPct = 90,   -- hold everything when unsold stock reaches this % of your gold
  exitHours = 24,     -- stock older than this is reposted at the market (never under break-even)
  scanGoodsOnly = 1,  -- 1 = scan only the categories that hold stackable goods (faster scans)
  reqGap = 2,         -- seconds between two automatic checks
  checkRetry = 3,     -- a check with no answer after this many seconds is asked again (like Refresh)
  npc = 1,            -- 1 = show NPC steps: goods a vendor sells that resell for more on the auction house
  npcMargin = 20,     -- % the auction price must leave over the vendor price, after the cut
  noVendorGoods = 1,  -- 1 = never buy a vendor-sold good on the auction house at the vendor's price or more
  noAmmo = 1,         -- 1 = never buy ammunition (bullets, arrows): bulky to carry, slow to sell
  npcPerMin = 30,     -- an NPC buy must earn this many silver per minute spent clicking it through at the vendor
  npcDiscount = 10,   -- your vendor discount in %, applied to list prices taken from Crafter's Journal
  npcWorld = 0,       -- 1 = world tour: vendors anywhere in the world, not only in your capital
  tourStop = 100,     -- world tour: a stop outside your capital must bring this many silver of profit
  scoreMin = 40,      -- a good with a track record under this score is not bought
  wDemand = 40,       -- score weights: how much of what you list the market takes
  wSpeed = 25,        -- ...how fast it sells
  wProfit = 25,       -- ...what it makes per unit
  wExpiry = 10,       -- ...how often posts come back
  sellHours = 8,      -- stock that came back is priced to sell within this many hours
  sellDemandPct = 50, -- ...counting on this % of the measured daily volume (it overstates real demand)
  exitLossPct = 0,    -- an EXIT may lose up to this % of what you paid (0 = never under break-even)
  yolo = 0,           -- (retired buy type: always 0)
  yoloHours = 8,      -- a WALL lot may be no bigger than what sells in this long (at your share)
  vendor = 1,         -- 1 = show VENDOR steps: goods listed under what a vendor pays for them
  vendorMin = 20,     -- silver of profit for a VENDOR step to be worth showing
  wall = 1,           -- 1 = show WALL steps: small lots listed well under where the real volume sits
  wallDepthPct = 10,  -- the wall is the price at which this % of all listed units has been passed
  alert = 1,          -- 1 = sound, chat line and taskbar flash when a new buy step appears
  session = 0,         -- 1 = the Session tab and its plan are in use
  sessBudgetPct = 100, -- Session: % of your gold (cash + unsold stock) it may put to work
  sessGoodPct = 20,   -- Session: % of your gold one good may take
  sessMinAbove = 30,  -- Session: the repost price must have been reached in at least this % of hours watched
  sessHours = 72,     -- Session: how far back it looks
  sessMinSlots = 8,   -- Session: hours of readings a good needs (spread over 12h or more)
  goldPct = 15,       -- % of everything you own (cash, unsold stock, sales awaiting payment) one good may hold
  volShare = 25,      -- % of the good's estimated daily volume you may hold
  minProfit = 20,     -- silver of total profit for a BUY step to be worth showing
  mode = 1,           -- how long posts stay up: 1 = Playing (2h), 2 = Sleeping (8h), 3 = Leaving (24h)
  cut = 5,            -- auction house cut in % (15 on the cross-faction house)
  passGap = 20,       -- seconds between scan passes
  minBuckets = 6,     -- 10-minute buckets needed before a good gets a light
  minSpanHours = 1,   -- ...spread over at least this many hours
  autoShow = true,    -- open the window with the auction house
}

local db, me, S, H                  -- account data, this character, settings, this faction's history
local V                             -- id -> what a vendor sells it for and where (learned by visiting vendors)
local npcRuns = {}                  -- current NPC buys worth making
local npcArm = {}                   -- id -> { t, plan }  the NPC step you asked a route for
local ahOpen = false
local market = {}                   -- id -> { min, qty, at }  latest browse row
local ladders = {}                  -- id -> { at, tiers = { {p, q}, ... } }  live listings, yours left out
local owned = {}                    -- id -> { listed, pending, low }  your auctions
local bands = {}                    -- id -> cached range
local stackable = {}                -- id -> true / false
local skipDrop = {}                 -- id -> units you bought (not counted as other people's demand)
local watch, cands = {}, {}         -- every tracked good with its light; the green ones worth buying
local armed = {}                    -- id -> when you clicked its BUY step
local yolos = {}                    -- current YOLO buyouts
local yoloArm = {}                  -- id -> { t, target }  the repost price of the YOLO step you clicked
local vend = {}                     -- id -> { name, vendor, seen, plan }  goods listed under vendor price
local vendorArm = {}                -- id -> when you clicked its VENDOR step
local vcount = {}                   -- id -> when its sighting was last counted
local merchantSnap                  -- bag counts when the merchant window opened
local noRead = {}                   -- id -> when a check of it last went unanswered after every retry
local mailItems = {}                -- id -> units actually sitting in the mailbox (counted from the mail itself)
local mailKnown, mailMore = false, false   -- the mailbox has been read this session; it holds more than it shows
local ownedKnown = false            -- your auctions have been read this session
local mailReadAt, ownedReadAt = 0, 0 -- when each was last read (GetTime)
local gapSeen = {}                  -- id -> { n, since }  units found nowhere, and since when

-- Units of a good waiting in the mailbox, and whether that is a count or a guess.
--   * mailbox read this session: counted from the mail's own attachments (plus what you have
--     bought since) - exact
--   * otherwise, if your auctions have been read: what is neither listed nor in your bags.
--     That is only a guess: units that SOLD while you were away look the same until the
--     mailbox is opened and the sale is booked.
--   * neither read yet (just logged in): unknown, so nothing is claimed
local function InMail(id, open, listed, pend, bags)
  if mailKnown then return math.min(mailItems[id] or 0, open), true end
  if ownedKnown then return math.max(0, open - listed - pend - bags), false end
  return 0, false
end
local walls = {}                    -- id -> { w, at }  where the volume sat when its listings were last read
local wallFeed = {}                 -- current WALL buys
local alerted = {}                  -- step -> when it was last on the list (new ones make a sound)
local dists = {}                    -- id -> cached hourly price distribution (Session)
local sess = { rows = {}, budget = 0, cost = 0, profit = 0, ready = 0 }   -- the current Session plan
local stats = { tracked = 0, learned = 0, passes = 0 }
local quote, posting, want
ns.stats, ns.DEFAULTS, ns.DUR_HOURS = stats, DEFAULTS, DUR_HOURS

---------------------------------------------------------------- helpers
local function Print(m) DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99QuickFlip:|r " .. m) end
ns.Print = Print

-- Error capture: the event handler, the scan loop, the window and its buttons all run through
-- Guard. An error is saved (with where it happened, the call stack and how often) in
-- QuickFlipDB.errors, written to disk on the next /reload or logout, and the rest of the addon
-- keeps running. Each distinct error is announced in chat once.
local errWhere = "?"
local function OnError(err)
  local msg = tostring(err)
  local list = QuickFlipDB and QuickFlipDB.errors
  if not list then return msg end
  for _, e in ipairs(list) do
    if e.msg == msg and e.where == errWhere then
      e.n, e.last = e.n + 1, time()
      return msg
    end
  end
  list[#list + 1] = { where = errWhere, msg = msg, n = 1, t = time(), last = time(),
    stack = debugstack and debugstack(2, 14, 0) or nil }
  while #list > 40 do table.remove(list, 1) end
  Print(("|cffff6060error in %s|r (saved): %s"):format(errWhere, msg))
  return msg
end
local function Guard(where, fn, ...)
  local outer = errWhere
  errWhere = where
  local ok, result = xpcall(fn, OnError, ...)
  errWhere = outer                                -- a guarded call inside another keeps the outer label
  return ok, result
end
ns.Guard = Guard

local function Money(c)
  c = math.floor((c or 0) + 0.5)
  local neg = c < 0
  if neg then c = -c end
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local t
  if g > 0 then t = ("%dg %02ds"):format(g, s)
  elseif s > 0 then t = ("%ds %02dc"):format(s, k)
  else t = k .. "c" end
  return (neg and "-" or "") .. t
end
ns.Money = Money

local function Refresh() if ns.Refresh then ns.Refresh() end end

local GetInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local function ItemName(id)
  local n = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (GetInfo and GetInfo(id))
  if n and n ~= "" then return n end
  if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
  return nil
end

-- stackable goods are "commodities": the kind the auction house sells by quantity
local function Stackable(id)
  local v = stackable[id]
  if v ~= nil then return v end
  local stack = C_Item and C_Item.GetItemMaxStackSizeByID and C_Item.GetItemMaxStackSizeByID(id)
  if not stack and GetInfo then stack = select(8, GetInfo(id)) end
  if not stack then ItemName(id) return nil end       -- not loaded yet: ask, and try again next pass
  stackable[id] = stack > 1
  return stackable[id]
end

-- what a vendor pays for one, or nil while the game hasn't loaded the item
local function VendorPrice(id)
  if not GetInfo then return nil end
  return (select(11, GetInfo(id)))
end

-- the normal bags plus the reagent bag (bag 5 on Forever), where trade goods land
local function LastBag()
  return math.max(NUM_TOTAL_EQUIPPED_BAG_SLOTS or 0, (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or 0, NUM_BAG_SLOTS or 4)
end

-- Units actually sitting in your bags, cached in memory between BAG_UPDATE events so UI
-- refreshes and steps don't rescan every bag slot dozens of times per second.
local function BagCount(id)
  local CC = C_Container
  if not (CC and CC.GetContainerItemInfo) then
    if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(id) or 0 end
    return (GetItemCount and GetItemCount(id)) or 0
  end
  local cache = ns.bagCache
  if not cache then
    cache = {}
    for bag = 0, LastBag() do
      for slot = 1, (CC.GetContainerNumSlots(bag) or 0) do
        local sid = CC.GetContainerItemID(bag, slot)
        if sid then
          local info = CC.GetContainerItemInfo(bag, slot)
          if not (info and info.isBound) then
            cache[sid] = (cache[sid] or 0) + ((info and info.stackCount) or 1)
          end
        end
      end
    end
    ns.bagCache = cache
  end
  return cache[id] or 0
end

local function FindInBags(id)
  local CC = C_Container
  if not CC then return nil end
  local last = LastBag()
  for bag = 0, last do
    for slot = 1, (CC.GetContainerNumSlots(bag) or 0) do
      if CC.GetContainerItemID(bag, slot) == id then return bag, slot end
    end
  end
end

-- The listing length in force, picked by what you are about to do:
--   Playing  (2h)  you'll be back within a couple of hours to collect and reprice
--   Sleeping (8h)  heading to bed, back in the morning
--   Leaving  (24h) away for longer
-- The mode number is the game's own duration code (1 / 2 / 3).
local MODE_NAMES = { "Playing", "Sleeping", "Leaving" }
ns.MODE_NAMES = MODE_NAMES
local function ListDur() return S.mode end
ns.ListDur = ListDur
-- The time a good is given to sell back up is the time your posts stay up: a record of
-- climbing within 2 hours says nothing about a post that stays 24, and the other way round.
local function FlushH() return DUR_HOURS[S.mode] or 2 end
function ns.NextMode()
  S.mode = S.mode % 3 + 1
  wipe(bands)
  ns.Print(("%s: posts now go up for %dh."):format(MODE_NAMES[S.mode], DUR_HOURS[S.mode]))
  if ns.Refresh then ns.Refresh() end
end

local function Deposit(id, qty)
  if AH and AH.CalculateCommodityDeposit then
    local ok, d = pcall(AH.CalculateCommodityDeposit, id, ListDur(), qty)
    if ok and type(d) == "number" then return d end
  end
  return 0
end

-- what a unit bought at `cost` is reposted at
local function Target(cost) return math.ceil(cost * (1 + S.markup / 100)) end

---------------------------------------------------------------- price history
local function Observe(id, price, qty, now)
  local h = H[id]
  if not h then
    -- only goods with a lot listed are worth remembering, whatever they cost (a little slack
    -- so a good hovering around the limit keeps its history)
    if qty < S.minListed * 0.5 and not (V and V[id] and not V[id].limited) then return end
    h = { t = {}, lo = {}, hi = {}, q = {}, s = {} }
    H[id] = h
  end
  local n = #h.t
  local b = now - now % BUCKET
  if h.t[n] ~= b then
    n = n + 1
    h.t[n], h.lo[n], h.hi[n], h.q[n], h.s[n] = b, price, price, qty, 0
  else
    if price < h.lo[n] then h.lo[n] = price end
    if price > h.hi[n] then h.hi[n] = price end
    h.q[n] = qty
  end
  -- units that left the listings since the last look (within 5 minutes) count as sold.
  -- Your own purchases are taken out; a drop of more than half is treated as a cancel.
  local m = market[id]
  if m then
    if now - m.at <= 300 and qty < m.qty then
      local drop = m.qty - qty
      local skip = skipDrop[id] or 0
      if skip > 0 then
        local used = math.min(skip, drop)
        drop, skipDrop[id] = drop - used, skip - used
      end
      if drop > 0 and drop <= m.qty * 0.5 then h.s[n] = h.s[n] + drop end
    end
    m.min, m.qty, m.at = price, qty, now
  else
    market[id] = { min = price, qty = qty, at = now }
  end
end

local function PruneHistory()
  local cut = time() - KEEP_DAYS * 86400
  for id, h in pairs(H) do
    local first = 1
    while h.t[first] and h.t[first] < cut do first = first + 1 end
    if first > #h.t then H[id] = nil
    elseif first > 1 then
      for _, k in ipairs({ "t", "lo", "hi", "q", "s" }) do
        local old, new = h[k], {}
        for i = first, #old do new[#new + 1] = old[i] end
        h[k] = new
      end
    end
  end
end

local function Median(v)
  local n = #v
  if n == 0 then return nil end
  table.sort(v)
  local m = math.floor((n + 1) / 2)
  return n % 2 == 1 and v[m] or (v[m] + v[m + 1]) / 2
end

-- the price at a point of the range (0 = low, 100 = high)
local function Level(b, pct) return b.low + (b.high - b.low) * pct / 100 end

-- the most a unit may cost: inside the green zone, and cheap enough that paid + markup
-- still lands at or under the sell cap of the range
local function Ceiling(b)
  return math.floor(math.min(Level(b, S.greenPct), Level(b, S.sellCapPct) / (1 + S.markup / 100)))
end

-- Everything known about a good from its history:
--   * the range over the last hours (low, high) and how many units a day leave the listings.
--     The single lowest and highest readings are dropped once there are enough, so one
--     mispriced listing doesn't stretch the range.
--   * the wider view: its middle price over the macro window, the middle of the last 2 hours,
--     and its lowest price before the last hour (to spot a good that is making new lows).
--   * the flush record: every past time the price was at the buy level, did it reach the
--     repost price within the flush time? When the cheapest listing is at or above your
--     price, everything cheaper has gone, so that is when your stock sells.
local function Band(id, now)
  local h = H[id]
  if not h then return nil end
  local n = #h.t
  local c = bands[id]
  if c and c.n == n and now - c.at < 120 then return c end
  c = { n = n, at = now }
  bands[id] = c
  local from, macroFrom = now - S.windowHours * 3600, now - S.macroHours * 3600
  local v, mids, recent = {}, {}, {}
  local first, last, sold, cnt, macroFirst, priorLow = nil, nil, 0, 0, nil, nil
  for i = 1, n do
    local t = h.t[i]
    if t >= macroFrom then
      macroFirst = macroFirst or t
      local mid = (h.lo[i] + h.hi[i]) / 2
      mids[#mids + 1] = mid
      if t >= now - 7200 then recent[#recent + 1] = mid end
      if t < now - 3600 and (not priorLow or h.lo[i] < priorLow) then priorLow = h.lo[i] end
    end
    if t >= from then
      first, last, cnt = first or t, t, cnt + 1
      v[#v + 1], v[#v + 2] = h.lo[i], h.hi[i]
      sold = sold + h.s[i]
    end
  end
  -- Back after a night away, the last windowHours hold only the readings made since you logged
  -- in: too few for a range, so for the first hour no good had one and nothing was offered.
  -- The range is then taken from the last 24 hours (c.wide), until the recent readings are
  -- enough again.
  if (cnt < S.minBuckets or (last - first) < S.minSpanHours * 3600) and S.windowHours < 24 then
    from = now - 24 * 3600
    v, first, last, cnt = {}, nil, nil, 0
    for i = 1, n do
      local t = h.t[i]
      if t >= from then
        first, last, cnt = first or t, t, cnt + 1
        v[#v + 1], v[#v + 2] = h.lo[i], h.hi[i]
      end
    end
    c.wide = true
  end
  c.buckets = cnt
  -- Units leaving the listings per day, measured over 3 days of readings, not the last few
  -- minutes: two readings scaled up to a day turned one cancelled lot into "6,000 sold a day".
  -- It still counts cancelled and reposted listings as sales, so it is capped at twice what is
  -- listed and is only an upper bound on real demand.
  local vsold, vcnt, mids72 = 0, 0, {}
  for i = 1, n do
    if h.t[i] >= now - 72 * 3600 then
      vsold, vcnt = vsold + h.s[i], vcnt + 1
      mids72[#mids72 + 1] = (h.lo[i] + h.hi[i]) / 2
    end
  end
  c.volBuckets = vcnt
  c.perDay = vcnt > 0 and math.min(vsold / (vcnt * BUCKET / 86400), (h.q[n] or 0) * 2) or 0
  if #mids72 >= 12 then c.med72 = Median(mids72) end
  if cnt < S.minBuckets or (last - first) < S.minSpanHours * 3600 then c.thin = true return c end
  table.sort(v)
  local trim = #v >= 20 and 1 or 0
  c.low, c.high = v[1 + trim], v[#v - trim]
  -- the wider view needs at least 6 hours of it
  if macroFirst and last - macroFirst >= 6 * 3600 and #mids >= 12 then
    c.med, c.recent, c.priorLow = Median(mids), Median(recent), priorLow
  end
  -- Fair historical anchor (lower of 24h and 72h medians) to reject artificial price walls
  c.fair = (c.med and c.med72 and math.min(c.med, c.med72)) or c.med or c.med72
  -- Flush record at a buy level E: of the past times the price was at or under E, how often
  -- did it reach E + markup within the flush time?
  local win = FlushH() * 3600
  local function Flush(E)
    local T, tries, hits, times, i = Target(E), 0, 0, {}, 1
    while i <= n do
      if h.lo[i] <= E then
        local t0, j, hit, seen = h.t[i], i + 1, nil, false
        while j <= n and h.t[j] <= t0 + win do
          seen = true
          if h.hi[j] >= T then hit = j break end
          j = j + 1
        end
        if hit then
          tries, hits = tries + 1, hits + 1
          times[#times + 1] = (h.t[hit] - t0) / 60
          i = hit + 1
        elseif seen and h.t[n] >= t0 + win then
          tries, i = tries + 1, j                 -- watched the whole window: it never got there
        else
          i = i + 1                               -- not watched (auction house closed) or not over yet
        end
      else
        i = i + 1
      end
    end
    return tries, hits, Median(times)
  end
  -- The buy level is not a fixed point of the range. It is the HIGHEST price from which the
  -- good has reliably climbed the markup in time: 13 levels are tried, from the top one that
  -- still leaves room for the markup under the range's high, down to the range's low.
  -- ...and never above the middle of the range: one spike in the history (a good at 19s that
  -- was once listed at 4g) must not turn "buy low" into "buy at 3g 95s". The top level is
  -- judged against the 90th percentile of the readings, not the highest one.
  local p90, mid = v[math.max(1, math.floor(#v * 0.9))], v[math.ceil(#v / 2)]
  local top = math.min(math.floor(p90 / (1 + S.markup / 100)), math.floor(mid))
  c.flushN, c.flushHit = 0, 0
  if top < c.low then
    c.narrow = true                               -- the whole range is thinner than the markup
  else
    for k = 12, 0, -1 do
      local E = math.floor(c.low + (top - c.low) * k / 12)
      local tries, hits, med = Flush(E)
      if tries >= S.minEntries and hits / tries >= S.minFlushRate / 100 then
        c.ceiling, c.target, c.flushN, c.flushHit, c.flushMin = E, Target(E), tries, hits, med
        break
      end
      if tries > c.flushN then c.flushN, c.flushHit = tries, hits end   -- best-watched level, for the reason shown
    end
  end
  return c
end

-- Session view of a good: its price hour by hour over the last days (one value per hour
-- watched, so a long scanning session doesn't outweigh a single snapshot), sorted.
--   maxTarget = the highest price it sat at or above in at least sessMinAbove% of those hours
--   ceiling   = the most a unit may cost so that paid + markup is still at or under maxTarget
--   priorLow  = its lowest price before the last hour (under that = a new low: leave it)
local function Dist(id, now)
  local h = H[id]
  if not h then return nil end
  local n = #h.t
  local c = dists[id]
  if c and c.n == n and now - c.at < 300 then return c end
  c = { n = n, at = now }
  dists[id] = c
  local from = now - S.sessHours * 3600
  local sum, cnt, order, priorLow = {}, {}, {}, nil
  for i = 1, n do
    local t = h.t[i]
    if t >= from then
      local slot = t - t % 3600
      if not sum[slot] then sum[slot], cnt[slot] = 0, 0; order[#order + 1] = slot end
      sum[slot], cnt[slot] = sum[slot] + (h.lo[i] + h.hi[i]) / 2, cnt[slot] + 1
      if t < now - 3600 and (not priorLow or h.lo[i] < priorLow) then priorLow = h.lo[i] end
    end
  end
  c.slots = #order
  if #order < S.sessMinSlots or order[#order] - order[1] < 12 * 3600 then c.thin = true return c end
  local v = {}
  for _, slot in ipairs(order) do v[#v + 1] = sum[slot] / cnt[slot] end
  table.sort(v)
  c.v, c.priorLow = v, priorLow
  c.maxTarget = v[math.max(1, math.min(#v, math.floor(#v * (1 - S.sessMinAbove / 100)) + 1))]
  c.ceiling = math.floor(c.maxTarget / (1 + S.markup / 100))
  return c
end

-- the share of hours watched in which the good was at or above `price`
local function Above(d, price)
  local n = 0
  for i = #d.v, 1, -1 do
    if d.v[i] >= price then n = n + 1 else break end
  end
  return n / #d.v
end

-- where a price sits in the range, 0-100 (can be outside when the price just broke out)
local function Position(b, price)
  if b.high <= b.low then return 50 end
  return (price - b.low) / (b.high - b.low) * 100
end

---------------------------------------------------------------- positions and ledger
-- ammunition: item class 6 (projectiles)
function ns.IsAmmo(id)
  local get = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if not get then return false end
  local ok, _, _, _, _, _, class = pcall(get, id)
  return ok and class == 6
end

local function OpenUnits(id, npc)
  if S.noAmmo == 1 and ns.IsAmmo(id) then return 1e9 end   -- banned: same answer, so no buy of any type
  -- A good a vendor sells without limit is never bought on the auction house at the vendor's
  -- price or more: whoever lists it can restock from the vendor for less than you paid them.
  if not npc and S.noVendorGoods == 1 then
    local vp, m = ns.VendorSold(id), market[id]
    if vp and not (m and m.min < vp) then return 1e9 end
  end
  -- One active lot at a time, EXCEPT when a proven seller (>= 85% sold, or tiny remainder <= 50s)
  -- only has a few crumbs left: deduct the remainder from the cap instead of blocking new buys.
  local p, bags = me.pos[id], BagCount(id)
  if p then
    local open = p.units - p.sold
    if open > 0 then
      local remCost = p.units > 0 and (p.cost * open / p.units) or 0
      local isCrumb = p.sold > 0 and (open <= p.units * 0.15 or (open <= p.units * 0.25 and remCost <= 5000))
      if not isCrumb then return 1e9 end
      return math.max(open, bags)
    end
  end
  if bags > 0 then
    local unitEst = (market[id] and market[id].min) or 10000
    if bags * unitEst <= 5000 then return bags end
    return 1e9
  end
  return 0
end

-- Sold units awaiting AH mailbox payout (~1h delay), adjusted for any sales already collected
-- at the mailbox since the auction list was last read. Persisted in me.pendingById across /reload.
function ns.EffPending(id, p)
  p = p or (me and me.pos and me.pos[id])
  if not p then return 0, 0 end
  local open = math.max(0, (p.units or 0) - (p.sold or 0))
  if open <= 0 then return 0, 0 end
  local pb = me and me.pendingById and me.pendingById[id]
  if pb and (pb.qty or 0) > 0 then
    local booked = math.max(0, (p.sold or 0) - (pb.soldBase or p.sold or 0))
    local q = math.min(open, math.max(0, pb.qty - booked))
    if q <= 0 then return 0, 0 end
    return q, math.floor((pb.gold or 0) * (q / pb.qty) + 0.5)
  end
  local o = owned[id]
  if o and (o.pending or 0) > 0 then
    local q = math.min(open, o.pending)
    return q, math.floor((o.pendingGold or 0) * (q / o.pending) + 0.5)
  end
  return 0, 0
end

-- what the unsold units cost you, across every good (excluding units already sold awaiting payout)
local function StockHeld()
  local stock = 0
  for id, p in pairs(me.pos) do
    local pend = ns.EffPending(id, p)
    local unsold = math.max(0, (p.units - p.sold) - pend)
    if p.units > 0 and unsold > 0 then stock = stock + p.cost * unsold / p.units end
  end
  return stock
end

-- p = this entry's effect on flip profit (nil for sales of things you didn't flip)
-- entry: { time, kind, name, qty, gold, profit effect or false, unit price or false, when it sold or false }
local function Ledger(kind, name, qty, gold, p, unit, soldAt)
  local e = me.ledger
  e[#e + 1] = { time(), kind, name or "?", qty or 1, math.floor(gold or 0), p and math.floor(p) or false,
    unit and math.floor(unit) or false, soldAt and math.floor(soldAt) or false }
  while #e > 2000 do table.remove(e, 1) end
  if p then me.profit = (me.profit or 0) + math.floor(p) end
end

local function ClosePosition(id, dropped)
  local p = me.pos[id]
  if not p then return end
  local costSold = p.units > 0 and p.cost * p.sold / p.units or 0
  local c = me.closed
  -- everything needed to judge the flip later: which kind of step it came from, prices, how
  -- many times it was posted and expired, and when it was bought, first posted and sold
  c[#c + 1] = { name = p.name, units = p.sold, bought = p.units, at = time(), opened = p.at, dropped = dropped or nil, yolo = p.yolo, wall = p.wall,
    kind = p.kind, cost = math.floor(costSold), proceeds = math.floor(p.proceeds), deposits = math.floor(p.depPaid - p.depBack),
    target = p.target, posts = p.posts or 0, expired = p.expired or 0, cancelled = p.cancelled or 0,
    firstPost = p.firstPost, soldAt = p.lastSale,
    profit = math.floor(p.proceeds - costSold - (p.depPaid - p.depBack)) }
  while #c > 200 do table.remove(c, 1) end
  me.pos[id] = nil
  if me.pendingById then me.pendingById[id] = nil end
  if owned[id] then owned[id].pending, owned[id].pendingGold = 0, 0 end
end

---------------------------------------------------------------- track record per good
-- What your own trades in a good have shown, kept by name:
--   posts, posted (units, counting a unit again each time it is reposted), hours (time on the
--   market), sold (units), sales and secs (for the typical time from post to sale), profit and
--   cost (of the units sold), expired (posts that came back), depLost (copper of deposits lost
--   on expired posts), postVal (total listed value across posts, to weigh deposit bleed).
-- Old results fade: everything in REC_FIELDS halves every 7 days, while rawPosts / rawSold /
-- dryPosts / rawExp / coolUntil track exact state so time decay never causes amnesia.
local REC_FIELDS = { "posts", "posted", "hours", "sold", "sales", "secs", "profit", "cost", "expired", "depLost", "postVal" }
local function Rec(name)
  local r = me.rec[name]
  local now = time()
  if not r then
    r = { t = now, rawPosts = 0, rawSold = 0, dryPosts = 0, rawExp = 0, coolHits = 0 }
    for _, k in ipairs(REC_FIELDS) do r[k] = 0 end
    me.rec[name] = r
  elseif now - (r.t or now) > 3600 then
    local fade = 0.5 ^ ((now - r.t) / (7 * 86400))
    for _, k in ipairs(REC_FIELDS) do r[k] = (r[k] or 0) * fade end
    r.t = now
  end
  return r
end

local function RecPost(name, qty, dur, dep, price)
  local r, now = Rec(name), time()
  r.posted = r.posted + qty
  r.postVal = (r.postVal or 0) + qty * (price or 0)
  -- several lots of one good posted within 10 minutes are one post, on the market once
  if now - (r.lastPost or 0) > 600 then
    r.posts, r.hours = r.posts + 1, r.hours + (DUR_HOURS[dur] or 2)
    r.rawPosts = (r.rawPosts or 0) + 1
    r.dryPosts = (r.dryPosts or 0) + 1
  end
  r.lastDep = dep or r.lastDep
  r.lastPost = now
end

local function RecSale(name, n, profit, cost, secs)
  local r = Rec(name)
  r.sold, r.profit, r.cost = r.sold + n, r.profit + profit, r.cost + cost
  r.rawSold = (r.rawSold or 0) + n
  if secs and secs >= 0 then r.sales, r.secs = r.sales + 1, r.secs + secs end
  -- a profitable sale rehabilitates the good at once (an exit at a loss does not)
  if profit > 0 then
    r.dryPosts, r.coolHits, r.coolUntil = 0, 0, nil
  end
end

-- Units of a good your listings sold per hour on the market: demand as you actually met it.
local function SoldPerHour(r) return r.hours > 0 and r.sold / r.hours or 0 end

-- The score, 0-100. Volume-aware and deposit-aware:
--   demand  units sold per hour x the selling window, against your usual lot
--   speed   typical time from post to sale: full marks inside the flush time, none at 12h
--   profit  net result (sales profit minus lost deposits) against lot cost
--   expiry  weighs gold lost to deposits (65%) and expired post rate (35%), so 1c deposits
--           aren't punished like 1g deposits
-- Returns the score and the record (nil when the good has never been posted).
local function GoodScore(name)
  local r = me.rec and me.rec[name]
  local effPosts = r and math.max(r.posts or 0, math.min(4, r.rawPosts or 0)) or 0
  if not r or effPosts < 0.5 then return 60, nil end
  local posts = math.max(1, r.posts or 1)
  local lot = r.posted / posts
  local demand = math.min(1, SoldPerHour(r) * S.sellHours / math.max(1, lot))
  local speed, profit = 0, 0.30
  if r.sales >= 0.5 then
    local h = r.secs / r.sales / 3600
    local f = FlushH()
    speed = math.max(0, math.min(1, 1 - (h - f) / math.max(f, 12 - f)))
  elseif r.sold > 0 then
    speed = 0.5                                    -- sold, but when isn't known
  end
  local depLost = r.depLost or 0
  local avgLotVal = (r.postVal or 0) > 0 and (r.postVal / posts) or math.max(1, r.cost or 10000)
  if r.sold > 0 and r.cost > 0 then
    local m = (r.profit - depLost) / r.cost
    profit = m >= 0 and (0.5 + math.min(0.5, m / 0.05 * 0.5)) or (0.5 + math.max(-0.5, m / 0.10 * 0.5))
  elseif depLost > 0 then
    local bleed = depLost / math.max(1, avgLotVal)
    profit = math.max(0, 0.35 - math.min(0.35, bleed / 0.08 * 0.35))
  end
  local expRate = math.min(1, (r.expired or 0) / posts)
  local depDrag = math.min(1, (depLost / math.max(1, avgLotVal)) / 0.06)
  local expiry = 1 - (0.35 * expRate + 0.65 * depDrag)
  local wsum = math.max(1, S.wDemand + S.wSpeed + S.wProfit + S.wExpiry)
  local raw = (demand * S.wDemand + speed * S.wSpeed + profit * S.wProfit + expiry * S.wExpiry) / wsum
  local trust = effPosts / (effPosts + 4)
  return math.floor((0.6 * (1 - trust) + raw * trust) * 100 + 0.5), r
end
ns.GoodScore = GoodScore

-- Dynamic profile for a good:
--   tier:     "banned" | "cooldown" | "probe" | "cautious" | "cruise" | "boost"
--   sizeMult: lot-size multiplier (0.35 probe -> 1.0 cruise -> 1.30 boost; 0.20 when struggling)
--   extraPct: extra margin points demanded on sluggish goods (0 on healthy/new goods)
function ns.GoodProfile(name, id)
  local bans = me and me.bans
  if bans and ((id and bans[id]) or (name and name ~= "" and bans[name:lower()])) then
    return { tier = "banned", score = 0, sizeMult = 0, extraPct = 0, why = "banned (/qf unban to allow)" }
  end
  local score, r = GoodScore(name)
  local now = time()
  if not r then
    return { tier = "probe", score = 60, sizeMult = 0.35, extraPct = 0 }
  end
  -- Check or trigger temporary cooldown after repeated dry posts (never permanent: retries automatically).
  -- Profitable goods are never paused; near-free deposits (<50c) get 5 dry posts before pausing.
  local dry, rawExp, rawPosts = r.dryPosts or 0, r.rawExp or 0, r.rawPosts or math.floor((r.posts or 0) + 0.5)
  local rawSold = r.rawSold or math.floor((r.sold or 0) + 0.5)
  local netLoss = (r.profit or 0) <= (r.depLost or 0)
  local minDry = (r.depLost or 0) >= 50 and 3 or 5
  if not (r.coolUntil and r.coolUntil > now) and netLoss and (rawSold == 0 or score < S.scoreMin) then
    local triggerExp = dry >= minDry and rawExp >= 2 and rawExp > (r.lastCoolExp or 0)
    local triggerDry = dry >= (minDry + 1) and score < S.scoreMin and rawPosts >= (r.lastCoolPost or 0) + 2
    if triggerExp or triggerDry then
      r.coolHits = (r.coolHits or 0) + 1
      local hrs = r.coolHits == 1 and 18 or (r.coolHits == 2 and 48 or 96)
      r.coolUntil = math.max(r.lastPost or now, now - 3600) + hrs * 3600
      r.lastCoolExp, r.lastCoolPost = rawExp, rawPosts
    end
  end
  if r.coolUntil and r.coolUntil > now then
    local leftH = math.max(0.1, (r.coolUntil - now) / 3600)
    return { tier = "cooldown", score = score, sizeMult = 0, extraPct = 15, coolHours = leftH,
      why = ("cooling down %.1fh (%d dry posts; retries automatically)"):format(leftH, dry) }
  end
  -- Risk premium on margin: healthy/new goods pay normal markup; sluggish ones must offer a deeper discount
  local extra = 0
  if score < 60 then extra = math.min(18, (60 - score) * 0.45) end
  if dry >= 2 then extra = math.max(extra, math.min(15, (dry - 1) * 4)) end
  extra = math.floor(extra * 10 + 0.5) / 10
  -- Progressive lot sizing: Probe -> Cautious -> Cruise -> Boost
  local mult, tier
  if rawSold <= 0 then
    tier = "probe"
    mult = rawPosts >= 1 and 0.25 or 0.35
  elseif score >= 78 and rawPosts >= 2 and r.posted > 0 and (r.sold / r.posted) >= 0.75 then
    tier = "boost"
    mult = 1.30
  elseif score < 55 or dry >= 2 then
    tier = "cautious"
    mult = 0.20 + math.min(1, math.max(0, score - 35) / 20) * 0.50
  else
    tier = "cruise"
    mult = 0.75 + (score - 55) / 23 * 0.30
  end
  return { tier = tier, score = score, sizeMult = mult, extraPct = extra, r = r }
end

function ns.ReqMarkup(name, basePct)
  local prof = ns.GoodProfile(name)
  local scale = basePct > S.markup and (basePct / math.max(1, S.markup)) or 1
  return basePct + math.min(25, prof.extraPct * math.min(1.5, scale))
end

-- Only manual bans and active temporary cooldowns block a good outright; low-scoring goods
-- stay eligible at smaller probe sizes and higher required margins.
local function PoorRecord(name, id)
  local prof = ns.GoodProfile(name, id)
  return prof.why
end

-- The most units worth holding of a good, from what it has actually absorbed: units sold per
-- hour x the selling window. If nearly everything you listed sold, real demand was higher than
-- you tested, so the cap is allowed to grow. Nil until there are 2 posts with a sale to go on.
local function LearnedCap(name)
  local r = me.rec and me.rec[name]
  if not r or (r.rawPosts or r.posts or 0) < 2 or r.hours <= 0 or (r.sold or 0) <= 0 then return nil end
  local cap = SoldPerHour(r) * S.sellHours
  if r.posted > 0 and r.sold / r.posted >= 0.85 then cap = cap * 1.6 end
  return cap
end

-- how many units a plan may take, after the dynamic sizing profile has had its say
local function RecordCap(name, id, cap, npc)
  if cap <= 0 then return 0 end
  local prof = ns.GoodProfile(name, id)
  if prof.sizeMult <= 0 then return 0 end
  local learned = LearnedCap(name)
  if learned then cap = math.min(cap, math.max(1, math.floor(learned)) - OpenUnits(id, npc)) end
  if cap <= 0 then return 0 end
  return math.max(1, math.floor(cap * prof.sizeMult + 0.5))
end

function ns.Records()
  local out = {}
  if not (me and me.rec) then return out end
  for name, r in pairs(me.rec) do
    if (r.posts or 0) >= 0.25 or (r.rawPosts or 0) >= 1 then
      local prof = ns.GoodProfile(name)
      out[#out + 1] = { name = name, score = prof.score, tier = prof.tier, sizeMult = prof.sizeMult,
        extraPct = prof.extraPct, coolHours = prof.coolHours, r = r,
        perWindow = SoldPerHour(r) * S.sellHours,
        hours = r.sales >= 0.5 and r.secs / r.sales / 3600 or nil }
    end
  end
  table.sort(out, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.name < b.name end)
  return out
end

function ns.Drop(id)
  local p = me.pos[id]
  if not p then return end
  Print(("Stopped tracking %s (%d of %d sold)."):format(p.name, p.sold, p.units))
  ClosePosition(id, true)
  Refresh()
end

-- When buying a fresh lot of a good that still has a small unsold remainder from a mostly-sold
-- position, book the already-sold share into me.closed first so the new lot starts clean.
function ns.RolloverPos(id)
  local p = me.pos[id]
  if not (p and p.sold > 0 and p.units > p.sold) then return end
  local pendQ, pendG = ns.EffPending(id, p)
  local open = p.units - p.sold
  local remCost = p.cost * open / p.units
  local name = p.name
  p.units, p.cost = p.sold, p.cost - remCost
  ClosePosition(id)
  me.pos[id] = { name = name, units = open, cost = remCost, sold = 0, proceeds = 0,
    depPaid = 0, depBack = 0, at = time() }
  if pendQ > 0 and me.pendingById then
    me.pendingById[id] = { qty = math.min(open, pendQ), gold = pendG, soldBase = 0 }
  end
end

local function RecordBuy(id, qty, total)
  ns.RolloverPos(id)
  local name = ItemName(id) or ("item " .. id)
  local p = me.pos[id]
  if not p then
    p = { name = name, units = 0, cost = 0, sold = 0, proceeds = 0, depPaid = 0, depBack = 0, at = time() }
    me.pos[id] = p
  end
  p.units, p.cost, p.last = p.units + qty, p.cost + total, time()
  p.target, p.yolo, p.wall = Target(p.cost / p.units), nil, nil
  -- bought from a YOLO or WALL step: repost at the planned price (under the next listing / the wall)
  local y = yoloArm[id]
  yoloArm[id] = nil
  if y and GetTime() - y.t < ARMED and y.target >= p.target then
    p.target = y.target
    if y.wall then p.wall = true else p.yolo = true end
  end
  -- which kind of step this came from, for the scoreboard
  p.kind = (p.wall and "wall") or (p.yolo and "yolo") or (want and want.id == id and want.kind) or "manual"
  -- a signal you acted on can't be scored from the market any more: your own listing moves it
  for i = #me.signals, 1, -1 do
    local s = me.signals[i]
    if s.id == id then
      if not s.res then s.acted = true end
      break
    end
  end
  Ledger("buy", name, qty, -total, nil, total / qty)
  me.boughtNames[name] = total / qty
  me.buyCredit[name] = (me.buyCredit[name] or 0) + qty
  mailItems[id] = (mailItems[id] or 0) + qty      -- a purchase is delivered to the mailbox
  skipDrop[id] = (skipDrop[id] or 0) + qty
  ladders[id] = nil
  Print(("|cff33ff99Bought|r %d x %s for %s (%s each). Collect it from the mailbox, then post it at %s."):format(
    qty, name, Money(total), Money(total / qty), Money(p.target)))
end

local function RecordSale(name, bid, deposit, consignment, count, soldAt)
  local id, p
  for pid, pos in pairs(me.pos) do if pos.name == name then id, p = pid, pos break end end
  local cash = bid + deposit - consignment
  local n = p and math.min(count, p.units - p.sold) or 0
  if n <= 0 then
    Ledger("sale (not a flip)", name, count, cash, nil, bid / count, soldAt)
    return
  end
  local share = n / count
  local net, back = (bid - consignment) * share, deposit * share
  p.sold, p.proceeds, p.depBack = p.sold + n, p.proceeds + net, p.depBack + back
  p.lastSale = soldAt or time()
  local profit = net + back - p.cost / p.units * n
  Ledger("sale", name, n, cash * share, profit, bid / count, soldAt)
  RecSale(name, n, profit, p.cost / p.units * n, p.lastPost and ((soldAt or time()) - p.lastPost) or nil)
  if n < count then Ledger("sale (not a flip)", name, count - n, cash * (1 - share), nil, bid / count, soldAt) end
  Print(("|cff33ff99Sold|r %d x %s for %s: %s%s profit."):format(n, name, Money(net), profit >= 0 and "+" or "", Money(profit)))
  if p.sold >= p.units then ClosePosition(id) end
end

-- Mailbox invoices. A mail has no ID, so each one is recognised by its contents plus the moment
-- it expires. A mail seen before is never counted again, across visits and reloads.
-- "Auction expired: <item>" in the game's own language, as a pattern
local EXPIRED = AUCTION_EXPIRED_MAIL_SUBJECT
  and ("^" .. (AUCTION_EXPIRED_MAIL_SUBJECT:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%s", "(.+)")) .. "$")

-- "Auction successful: <item>" in the game's own language, as a pattern
local SOLD = AUCTION_SOLD_MAIL_SUBJECT
  and ("^" .. (AUCTION_SOLD_MAIL_SUBJECT:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%s", "(.+)")) .. "$")

-- True the first time a mail is met. A mail has no ID, so it is recognised by its contents
-- plus the moment it expires: the same mail has the same contents and doesn't expire later
-- than the one already met (reading a mail can shorten its life; a newer one of the same kind
-- always expires later).
--   used:      within one pass over the inbox, each remembered mail can match one mail only
--   collected: the mail is being collected right now; each remembered mail can be claimed by
--              one collected mail only (so two identical sales collected one after the other
--              are both counted)
local function MailIsNew(key, exp, used, collected)
  local seen, hit = me.seen, nil
  for k, s in ipairs(seen) do
    if not (used and used[k]) and not (collected and s.c) and s.k == key then
      if exp and s.e then
        if exp <= s.e + 120 and (not hit or s.e < seen[hit].e) then hit = k end
      elseif not exp and not s.e then hit = k break end
    end
  end
  if hit then
    if used then used[hit] = true end
    if collected then seen[hit].c = true end
    return false
  end
  seen[#seen + 1] = { k = key, e = exp, a = time(), c = collected or nil }
  if used then used[#seen] = true end
  return true
end

-- One mail: book it if it is an auction sale or an expired auction not met before.
-- Returns "wait" when it is a sale mail whose details the game hasn't loaded yet. That happens:
-- the details arrive a moment after the mail is listed, and a mail collected before then was
-- never booked. This is why sales went missing.
local function ReadMail(i, now, used, collected)
  local ok, itype, name, _, bid, _, deposit, consignment, _, _, _, count = pcall(GetInboxInvoiceInfo, i)
  local subject, left
  if GetInboxHeaderInfo then
    local _, _, _, subj, _, _, days = GetInboxHeaderInfo(i)
    subject, left = subj, days
  end
  local exp = type(left) == "number" and math.floor(now + left * 86400) or nil
  if ok and itype == "seller" and name then
    bid, deposit, consignment, count = bid or 0, deposit or 0, consignment or 0, count or 1
    if MailIsNew(table.concat({ name, bid, deposit, consignment, count }, "|"), exp, used, collected) then
      -- auction mail lasts 30 days, so its age says when the sale happened
      RecordSale(name, bid, deposit, consignment, count, exp and (exp - 30 * 86400) or now)
      return "sale"
    end
    return nil
  end
  if ok and itype == "buyer" and name then
    -- An "auction won" mail. Purchases the addon recorded when they happened have left a credit
    -- for this good; the mail uses it up. Units beyond the credit were bought without being
    -- recorded. If the addon had signalled that good in the day before, or has bought it
    -- before, they are logged now and its cost remembered, so the stock is recognised in your
    -- bags. (Only for purchases made since this was added: older mails have no credit to use.)
    bid, count = bid or 0, count or 1
    local when = exp and (exp - 30 * 86400) or now
    if MailIsNew(table.concat({ "won", name, bid, count }, "|"), exp, used, collected) and when >= (me.creditSince or now) then
      local credit = me.buyCredit[name] or 0
      local known = math.min(credit, count)
      me.buyCredit[name] = credit - known
      local extra = count - known
      local wanted = me.boughtNames[name] ~= nil
      if not wanted then
        for i = #me.signals, 1, -1 do
          local sg = me.signals[i]
          if sg.t < when - 86400 then break end
          if sg.name == name and sg.t <= when then wanted = true break end
        end
      end
      if extra > 0 and wanted and count > 0 then
        local cost = bid * extra / count
        me.boughtNames[name] = cost / extra
        Ledger("buy (found in the mail)", name, extra, -cost, nil, cost / extra)
        Print(("Found a purchase that wasn't recorded: %d x %s for %s. It will be offered for sale from your bags."):format(extra, name, Money(cost)))
        return "buy"
      end
    end
    return nil
  end
  if type(subject) ~= "string" then return nil end
  local item = EXPIRED and subject:match(EXPIRED)
  if item then
    -- a lot of more than one comes back as "Malachite (800)": the count is not part of the name
    local lot = item
    item = (item:gsub("%s*%(%d+%)$", ""))
    if MailIsNew("expired|" .. lot, exp, used, collected) then
      for _, pos in pairs(me.pos) do
        if pos.name == item then
          pos.expired = (pos.expired or 0) + 1
          -- (no ledger line: a good posted in 50 lots wrote 50 of them every time it came back,
          -- which pushed a day of real entries out of the 2,000 the ledger keeps)
          local r = Rec(item)
          r.expired = r.expired + 1
          r.rawExp = (r.rawExp or 0) + 1
          local oneDep = (pos.posts or 0) > 0 and (pos.depPaid / pos.posts) or (r.lastDep or 0)
          r.depLost = (r.depLost or 0) + math.max(0, oneDep)
          return "expired"
        end
      end
    end
    return nil
  end
  if SOLD and subject:match(SOLD) and not (ok and itype) then return "wait" end
end

local mailRetry = 0
local function ScanMail()
  if not (me and GetInboxNumItems and GetInboxInvoiceInfo) then return end
  local now, used, waiting = time(), {}, 0
  -- what is physically in the mailbox, counted from each mail's attachments
  local shown, total = GetInboxNumItems()
  wipe(mailItems)
  mailKnown, mailMore, mailReadAt = true, (total or 0) > (shown or 0), GetTime()
  for i = 1, (shown or 0) do
    if GetInboxItem then
      for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
        local okItem, _, itemID, _, units = pcall(GetInboxItem, i, a)
        if okItem and itemID then mailItems[itemID] = (mailItems[itemID] or 0) + (units or 1) end
      end
    end
    if ReadMail(i, now, used) == "wait" then waiting = waiting + 1 end
  end
  local seen = me.seen
  for k = #seen, 1, -1 do
    local s = seen[k]
    if (s.e and s.e < now - 3600) or (not s.e and now - s.a > 31 * 86400) then table.remove(seen, k) end
  end
  -- some sale mails have no details yet: look again in half a second (up to 10 times)
  stats.mailWaiting = waiting
  if waiting > 0 and mailRetry < 10 then
    mailRetry = mailRetry + 1
    C_Timer.After(0.5, function() Guard("mail re-read", ScanMail) end)
  elseif waiting == 0 then
    mailRetry = 0
  end
  Refresh()
end

-- The last chance to book a sale: the moment its mail is collected (by you, by "Open all", or
-- by another addon). Whatever the game knows about that mail is read then.
local lastTake = { t = 0 }
local function MailCollected(i)
  if not me or type(i) ~= "number" then return end
  Guard("mail collected", function()
    -- The same mail can be taken from several times in a row (once per attachment, or a retry
    -- by a mail addon). Only the first call reads it: a second one found its record already
    -- claimed, took the mail for a new one and counted the purchase again. Same slot, same
    -- subject, same number of mails = the mail hasn't left yet.
    local shown, total = GetInboxNumItems()
    local subj = GetInboxHeaderInfo and select(4, GetInboxHeaderInfo(i))
    local key = table.concat({ i, tostring(subj), tostring(shown), tostring(total) }, "|")
    local t = GetTime()
    if lastTake.k == key and t - lastTake.t < 10 then lastTake.t = t return end
    local what = ReadMail(i, time(), nil, true)
    if what ~= "wait" then lastTake.k, lastTake.t = key, t end
    if what == "wait" and stats.diag then stats.diag.mailMissed = (stats.diag.mailMissed or 0) + 1 end
    if what then Refresh() end
  end)
end
if hooksecurefunc then
  for _, fn in ipairs({ "TakeInboxMoney", "AutoLootMailItem", "TakeInboxItem", "DeleteInboxItem" }) do
    if type(_G[fn]) == "function" then pcall(hooksecurefunc, fn, MailCollected) end
  end
end

---------------------------------------------------------------- lights and buy plans
local function Light(b, price)
  if not b or b.thin then return "grey" end
  local pos = Position(b, price)
  if pos <= S.greenPct or (b.ceiling and price <= b.ceiling) then return "green" end
  if pos <= S.yellowPct then return "yellow" end
  return "red"
end

-- Reasons to leave a green good alone for now: it is making new lows, or sliding.
local function HoldReason(b, price)
  if b.priorLow and price < b.priorLow then
    return ("it is at a new low for the last %dh"):format(S.macroHours)
  end
  if b.med and b.recent and b.recent < b.med * (1 - S.trendDropPct / 100) then
    return ("it is sliding: %d%% under its %dh middle"):format(math.floor((1 - b.recent / b.med) * 100 + 0.5), S.macroHours)
  end
end

-- no buying more of something you already can't sell
local function StuckReason(id, now)
  local p = me.pos[id]
  if p and p.units > p.sold and now - (p.last or p.at) > FlushH() * 2 * 3600 then
    return "you still hold unsold units from an earlier buy"
  end
end

-- Scoring: every time a good qualifies, note it and check later whether the repost price was
-- reached inside the flush time. "held" = it qualified but a hold rule stopped the BUY step,
-- so you can see whether the hold rules are saving you or costing you.
local function Signal(w, kind, now, target, win)
  local sig = me.signals
  for i = #sig, 1, -1 do
    local s = sig[i]
    if s.id == w.id then
      if not s.res or now - s.t < s.win then return end
      break
    end
  end
  sig[#sig + 1] = { id = w.id, name = w.name, t = now, target = target or w.band.target, kind = kind,
    win = win or FlushH() * 3600 }
  while #sig > 500 do table.remove(sig, 1) end
end

local function ResolveSignals(now)
  for _, s in ipairs(me.signals) do
    if not s.res then
      local m = market[s.id]
      if now <= s.t + s.win then
        if m and now - m.at < 180 and m.min >= s.target then s.res, s.dt = "hit", now - s.t end
      else
        -- time is up: look at what was recorded meanwhile. Nothing recorded = can't tell.
        local h, seen = H[s.id], false
        s.res = "unknown"
        if h then
          for i = 1, #h.t do
            local t = h.t[i]
            if t > s.t and t <= s.t + s.win then
              seen = true
              if h.hi[i] >= s.target then s.res, s.dt = "hit", t - s.t break end
            end
          end
        end
        if s.res == "unknown" and seen then s.res = "miss" end
      end
    end
  end
end

-- Gold one good may still take. Its share is counted on everything you own - cash, unsold
-- stock at cost, sales awaiting payment - not on the cash in your bags: counted on cash, the
-- share shrank with every buy, until no lot was big enough to be worth a step. Never more
-- than the cash at hand, nor than the limit on unsold stock.
local function GoodBudget(invested, money, stock)
  local _, pend = ns.Pending()
  return math.min((money + stock + (pend or 0)) * S.goldPct / 100 - invested,
    (money + stock) * S.maxStockPct / 100 - stock, money)
end

-- how many units to buy, walking the live listings from the cheapest up to the ceiling
local function PlanBuy(c)
  local L = ladders[c.id]
  if not L or GetTime() - L.at > 300 then return nil end   -- too old to plan from: wait for a fresh read
  local p = me.pos[c.id]
  local cap = RecordCap(c.name, c.id, math.floor(c.band.perDay * S.volShare / 100) - OpenUnits(c.id))
  local invested = p and p.cost * (p.units - p.sold) / p.units or 0
  local money, stock = GetMoney(), StockHeld()
  local gold = GoodBudget(invested, money, stock)
  local units, cost = 0, 0
  for _, t in ipairs(L.tiers) do
    if t.p > c.ceiling then break end
    local take = math.min(t.q, cap - units, math.floor((gold - cost) / t.p))
    if take <= 0 then break end
    units, cost = units + take, cost + take * t.p
  end
  local plan = { units = units, cost = cost }
  if units > 0 then
    local reqM = ns.ReqMarkup(c.name, S.markup)
    plan.target = math.max(c.band.target or 0, math.ceil((cost / units) * (1 + reqM / 100)))
    plan.deposit = Deposit(c.id, units)
    -- counted as if one listing expires first, AND gross profit must cover at least 3x deposit
    plan.profit = math.floor(units * plan.target * (1 - S.cut / 100)) - cost - plan.deposit
    if plan.deposit > 0 and plan.profit < plan.deposit * 2 then plan.units, plan.profit = 0, 0 end
  end
  return plan
end

-- YOLO: no price history. Look for a block of the cheapest listings you can buy out whole, so
-- that the next listing becomes the floor, and repost 1c under that next listing. It must fit
-- your gold limits, still pay the markup, and be small enough to sell in the YOLO time at your
-- share of the good's volume. Returns the most profitable such block, or nil.
local function YoloPlan(id, b, L)
  local tiers = L.tiers
  if #tiers < 2 then return nil end
  local p = me.pos[id]
  local invested = p and p.cost * (p.units - p.sold) / p.units or 0
  local money, stock = GetMoney(), StockHeld()
  local budget = GoodBudget(invested, money, stock)
  local cap = math.floor(b.perDay * S.yoloHours / 24 * S.volShare / 100) - OpenUnits(id)
  local cut, units, cost, best = S.cut / 100, 0, 0, nil
  for k = 1, #tiers - 1 do
    units, cost = units + tiers[k].q, cost + tiers[k].q * tiers[k].p
    if cost > budget or units > cap then break end
    local resale = tiers[k + 1].p - 1
    if resale >= Target(cost / units) then
      local dep = Deposit(id, units)
      local profit = math.floor(units * resale * (1 - cut)) - cost - dep
      if profit >= S.minProfit * 100 and (not best or profit > best.profit) then
        best = { units = units, cost = cost, target = resale, yoloTarget = resale, profit = profit, deposit = dep,
          upTo = tiers[k].p, nextAt = tiers[k + 1].p }
      end
    end
  end
  return best
end

local searchQ = {}
local lead = {}                     -- id -> true: a found lead (queued at the front), not a background refresh
-- first: put it at the front. soft: at the front, but an ordinary check, not an urgent lead.
local function QueueSearch(id, first, soft)
  if first and not soft then lead[id] = true end
  for i, x in ipairs(searchQ) do
    if x == id then
      if not first then return end
      table.remove(searchQ, i)
      break
    end
  end
  if not first then searchQ[#searchQ + 1] = id return end
  -- urgent leads stay together at the very front; an ordinary front-of-queue check goes
  -- right behind them, never ahead of one
  local at = 1
  if soft then
    while searchQ[at] and lead[searchQ[at]] do at = at + 1 end
  end
  table.insert(searchQ, at, id)
end

-- VENDOR: every listed unit priced under what a vendor pays, as far as your gold goes.
local function VendorPlan(vendor, L)
  local units, cost, money = 0, 0, GetMoney()
  for _, t in ipairs(L.tiers) do
    if t.p >= vendor then break end
    local take = math.min(t.q, math.floor((money - cost) / t.p))
    if take <= 0 then break end
    units, cost = units + take, cost + take * t.p
  end
  if units <= 0 then return nil end
  return { units = units, cost = cost, profit = units * vendor - cost }
end

-- WALL: the cheapest listing is often a small lot someone dumped; the real price is where the
-- volume sits. The wall is the price at which wallDepthPct of all listed units has been passed.
local function WallPrice(L, listed)
  local total = 0
  for _, t in ipairs(L.tiers) do total = total + t.q end
  total = math.max(total, listed or 0)
  local need, cum = total * S.wallDepthPct / 100, 0
  for _, t in ipairs(L.tiers) do
    cum = cum + t.q
    if cum >= need then return t.p end
  end
end

-- Buy every lot priced far enough under the wall that reposting 1c under the wall is at least
-- the markup on each unit, within your gold and volume limits.
local function WallPlan(id, listed, perDay, L)
  local b = Band(id, time())
  if not (b and b.fair and b.fair > 0) then return nil end   -- no historical anchor yet: don't trust a wall
  local W = WallPrice(L, listed)
  if not W or #L.tiers == 0 then return nil end
  W = math.min(W, math.floor(b.fair * 2))                    -- cap absurd RMT / artificial walls at 2x fair median
  local resale = W - 1
  local fairCap = math.floor(b.fair * 1.05)                  -- never buy above historical median + 5% (blocks fake walls)
  if L.tiers[1].p > math.min(fairCap, math.floor(resale / (1 + S.markup / 100))) then return nil end
  local p = me.pos[id]
  local invested = p and p.cost * (p.units - p.sold) / p.units or 0
  local money, stock = GetMoney(), StockHeld()
  local budget = GoodBudget(invested, money, stock)
  -- Only goods with measured sales. With no sales seen there is no volume to size against, and
  -- "5% of what is listed" (the old fallback) let in goods with a lot listed and few buyers:
  -- those are the ones that sat unsold overnight.
  if (perDay or 0) <= 0 then return nil end
  local name = ItemName(id) or ""
  if PoorRecord(name, id) then return nil end
  local reqM = ns.ReqMarkup(name, S.markup)
  local maxUnit = math.min(fairCap, math.floor(resale / (1 + reqM / 100)))
  if L.tiers[1].p > maxUnit then return nil end
  local cap = RecordCap(name, id, math.floor(perDay * S.yoloHours / 24 * S.volShare / 100) - OpenUnits(id))
  local units, cost = 0, 0
  for _, t in ipairs(L.tiers) do
    if t.p > maxUnit then break end
    local take = math.min(t.q, cap - units, math.floor((budget - cost) / t.p))
    if take <= 0 then break end
    units, cost = units + take, cost + take * t.p
  end
  if units <= 0 then return nil end
  local dep = Deposit(id, units)
  local profit = math.floor(units * resale * (1 - S.cut / 100)) - cost - dep
  if profit < S.minProfit * 100 or (dep > 0 and profit < dep * 2) then return nil end
  return { units = units, cost = cost, target = resale, yoloTarget = resale, wall = W, profit = profit }
end

-- SELLING what you hold. Buyers take the cheapest units first, so a lot sells once everything
-- listed under it has been bought. Given how many units leave the listings in the time limit
-- (the demand), the best price is the highest one where the units ahead of you plus your own
-- still fit inside that demand. If you hold more than the market takes in that time, or no
-- sales have been measured, it goes 1c under the cheapest listing: the front of the queue.
-- Returns the price, the units listed ahead of you at that price, and the demand counted on.
local function SellPlan(id, qty, L)
  local tiers = L.tiers
  if #tiers == 0 then return nil end
  local b = Band(id, time())
  local perDay = b and (b.volBuckets or 0) >= 12 and b.perDay or 0
  local hours = math.min(S.sellHours, DUR_HOURS[ListDur()] or S.sellHours)
  local demand = perDay * hours / 24 * S.sellDemandPct / 100
  local price, ahead, cum = tiers[1].p - 1, 0, 0
  for _, t in ipairs(tiers) do
    if cum + qty > demand then break end
    price, ahead = t.p - 1, cum                    -- 1c under this tier: `cum` units are cheaper than you
    cum = cum + t.q
  end
  return math.max(1, price), ahead, demand, hours
end

-- Stock in your bags that the addon bought at some point but no longer has a flip open for
-- (its flip was closed, or more came back than was expected). Found by name, since that is
-- what the ledger keeps. Returns { { id, name, qty, cost (each, 0 if unknown) }, ... }.
local function Leftovers()
  local out = {}
  if not (me and me.boughtNames and C_Container and C_Container.GetContainerItemInfo) then return out end
  BagCount(0)                                     -- ensure ns.bagCache is populated
  for id, total in pairs(ns.bagCache or {}) do
    local name = ItemName(id)
    if name and me.boughtNames[name] then
      local pos = me.pos[id]
      local covered = pos and (pos.units - pos.sold) or 0
      local extra = total - covered
      if extra > 0 then out[#out + 1] = { id = id, name = name, qty = extra, cost = me.boughtNames[name] } end
    end
  end
  return out
end

-- NPC: buy from a vendor, sell on the auction house. People pay over the vendor price not to
-- make the trip, or because they don't know a vendor sells it. How many to buy: as many as the
-- market takes in the selling window at your share, as your gold allows, and as the good's
-- record allows - then halved until the price that lot would sell at (SellPlan) still leaves
-- the margin over what the vendor charges. Vendor prices are the ones you were shown, so any
-- discount you have is already in them.
-- Bag room. A vendor good takes one slot per full stack (bullets: 200 a slot, so 16,000 would
-- need 80). A vendor buy is never planned bigger than the free slots you have: the ordinary
-- bags, plus a special bag (ammo pouch, herb bag...) that takes this good, less the slots the
-- goods already in your vendor run will fill, less one kept free.
function ns.StackSize(id, v)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local stack = get and select(8, get(id))
  if stack and stack > 0 then return stack end
  -- not loaded yet: a cautious guess. Small, so a run is never planned bigger than the bags
  -- hold (20 planned more than fitted for goods stacking by 1 or 5); the item is loading and
  -- the next pass has its real stack size.
  return math.max(1, v and v.stack or 1)
end

-- Seconds the vendor button needs for a quantity: one purchase about every 0.4 s, each giving
-- what the vendor hands over at once (seen when you opened that vendor; before that, a stack),
-- plus a few seconds to open the window and click.
function ns.BuySecs(id, v, units)
  local per = math.max(1, v.perBuy or 0, v.stack or 1)
  if not v.perBuy then per = math.max(per, ns.StackSize(id, v)) end
  return 5 + math.ceil(units / per) * 0.4
end

function ns.FreeSlots(id)
  local CC = C_Container
  if not (CC and CC.GetContainerNumFreeSlots) then return 999 end
  local famOf = (C_Item and C_Item.GetItemFamily) or GetItemFamily
  local fam = id and famOf and famOf(id) or 0
  local isReagent = false
  if id then
    if GetInfo and select(17, GetInfo(id)) == true then isReagent = true
    else
      local getInst = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
      if getInst then
        local ok, _, _, _, _, _, classID = pcall(getInst, id)
        if ok and classID == 7 then isReagent = true end
      end
    end
  end
  local normalLast = NUM_BAG_SLOTS or 4
  local free = 0
  for bag = 0, LastBag() do
    local n, bagFam = CC.GetContainerNumFreeSlots(bag)
    if n and n > 0 then
      if bag > normalLast then
        if isReagent then free = free + n end       -- reagent bag (bag 5) only holds crafting reagents
      elseif not bagFam or bagFam == 0 or (fam and fam > 0 and bit and bit.band(fam, bagFam) ~= 0) then
        free = free + n
      end
    end
  end
  return free
end

-- slots and gold already promised to the other goods of your vendor run
function ns.Promised(except)
  local slots, gold = 0, 0
  for id, a in pairs(npcArm) do
    if id ~= except and type(a) == "table" and a.plan then
      slots = slots + math.ceil(a.plan.units / ns.StackSize(id, V and V[id]))
      gold = gold + a.plan.cost
    end
  end
  return slots, gold
end

-- Shrink a plan to the bag room and gold that are left (usedSlots / usedGold: taken by goods
-- being picked in the same pass). The profit shrinks in proportion, which is on the safe side:
-- a smaller lot sells at the same price or better.
function ns.FitPlan(id, v, plan, usedSlots, usedGold)
  local stackSize = ns.StackSize(id, v)
  local slots, gold = ns.Promised(id)
  local room = ns.FreeSlots(id) - slots - (usedSlots or 0) - 1
  local money = GetMoney() - gold - (usedGold or 0)
  local units = math.min(plan.units, room * stackSize, math.floor(money / v.p))
  local bundle = math.max(1, v.stack or 1)
  units = units - units % bundle
  if units <= 0 then return nil end
  return { units = units, cost = units * v.p, target = plan.target, profit = math.floor(plan.profit * units / plan.units),
    slots = math.ceil(units / stackSize), cut = units < plan.units or nil, secs = ns.BuySecs(id, v, units) }
end

local function NpcPlan(id, name, v, L)
  local b = Band(id, time())
  local perDay = b and (b.volBuckets or 0) >= 12 and b.perDay or 0
  if perDay <= 0 then return nil end
  local p = me.pos[id]
  local invested = p and p.cost * (p.units - p.sold) / p.units or 0
  local money, stock = GetMoney(), StockHeld()
  local budget = GoodBudget(invested, money, stock)
  local slotsTaken, goldTaken = ns.Promised(id)
  budget = math.min(budget - goldTaken, money - goldTaken)
  local stackSize = ns.StackSize(id, v)
  local room = ns.FreeSlots(id) - slotsTaken - 1
  local qty = RecordCap(name, id, math.floor(perDay * S.sellHours / 24 * S.volShare / 100) - OpenUnits(id, true), true)
  qty = math.min(qty, math.floor(budget / v.p), room * stackSize)
  local stack, cutK = math.max(1, v.stack or 1), 1 - S.cut / 100
  local need = v.p * (1 + ns.ReqMarkup(name, S.npcMargin) / 100) / cutK
  for _ = 1, 8 do
    qty = qty - qty % stack                       -- vendors sell in fixed bundles
    if qty < stack or qty <= 0 then return nil end
    local price, ahead, demand = SellPlan(id, qty, L)
    -- Cap isolated outlier spikes (e.g. a 20s ink listed once at 2g31s) against historical median
    if price and b and b.fair and b.fair > 0 then
      price = math.min(price, math.max(math.ceil(need * 1.15), math.floor(b.fair * 2.5)))
    end
    if price and price >= need then
      local cost, dep = qty * v.p, Deposit(id, qty)
      local profit = math.floor(qty * price * cutK) - cost - dep
      if profit >= S.minProfit * 100 and (dep <= 0 or profit >= dep * 2) then
        local secs = ns.BuySecs(id, v, qty)
        if profit * 60 / secs < S.npcPerMin * 100 then return nil end   -- too slow to buy for what it earns
        return { units = qty, cost = cost, target = price, profit = profit, ahead = ahead, demand = demand,
          slots = math.ceil(qty / stackSize), secs = secs }
      elseif profit < S.minProfit * 100 then
        return nil
      end
    end
    qty = math.floor(qty / 2)
  end
end

-- called for every stackable good in a scan: note the ones whose cheapest listing is under
-- vendor price, and read their live listings first (these go fast)
local function VendorCheck(id, price)
  local vp, v = VendorPrice(id), vend[id]
  if vp == nil then stats.noVendorRun = (stats.noVendorRun or 0) + 1 end   -- not loaded yet this pass
  if vp and vp > 0 and price < vp then
    local name = ItemName(id)
    if not name then return end
    if not v then v = { name = name }; vend[id] = v end
    v.vendor, v.seen = vp, GetTime()
    -- an urgent read, but: not again for 10 minutes once its listings showed too little to be
    -- worth a step, and at most 4 per scan. Dozens of goods have a unit or two listed under
    -- vendor price; reading every one of them, every scan, kept the next scan from starting.
    local L = ladders[id]
    if (not L or GetTime() - L.at > 60) and not (v.poorAt and GetTime() - v.poorAt < 600)
      and (stats.vleads or 0) < 4 then
      stats.vleads = (stats.vleads or 0) + 1
      QueueSearch(id, true)
    end
  elseif v then
    vend[id] = nil
  end
end

-- SESSION: put your gold to work in one go. Every good whose current price is low enough that
-- paid + markup is a price it has often been at gets ranked by expected return per gold, and
-- the budget is spread over the best of them, each within its own gold and volume limits.
-- Goods at a new low, or that you already hold unsold, are left out.
local function BuildSession(now, gt)
  local rows = sess.rows
  wipe(rows)
  sess.cost, sess.profit, sess.ready = 0, 0, 0
  local money, stock = GetMoney(), StockHeld()
  local budget = math.max(0, math.min(money, (money + stock) * S.sessBudgetPct / 100 - stock))
  sess.budget = budget
  local cut, pool = S.cut / 100, {}
  for _, w in ipairs(watch) do
    if not w.savedAt then
      local d = Dist(w.id, now)
      if d and not d.thin then
        sess.ready = sess.ready + 1
        local reqM = ns.ReqMarkup(w.name, S.markup)
        local effCeil = math.floor(d.maxTarget / (1 + reqM / 100))
        if w.price <= effCeil and not (d.priorLow and w.price < d.priorLow) and not StuckReason(w.id, now) then
          -- only goods with measured sales (at least half an hour of back-to-back scans);
          -- no estimate means no buy, not a guess from how much is listed
          local perDay = w.band and (w.band.volBuckets or 0) >= 12 and w.band.perDay or 0
          local capU = perDay > 0 and not PoorRecord(w.name, w.id)
            and RecordCap(w.name, w.id, math.floor(perDay * S.sellHours / 24 * S.volShare / 100) - OpenUnits(w.id)) or 0
          if capU > 0 then
            local T = math.ceil(w.price * (1 + reqM / 100))
            pool[#pool + 1] = { id = w.id, name = w.name, price = w.price, dist = d, effCeil = effCeil, reqM = reqM, capU = capU,
              score = (T * (1 - cut) - w.price) / w.price * Above(d, T) }
          end
        end
      end
    end
  end
  table.sort(pool, function(a, b) return a.score > b.score end)
  local left = budget
  for i = 1, math.min(#pool, 8) do
    local c = pool[i]
    local L = ladders[c.id]
    local p = me.pos[c.id]
    local invested = p and p.cost * (p.units - p.sold) / p.units or 0
    local lim = math.min(left, (money + stock) * S.sessGoodPct / 100 - invested)
    if L and gt - L.at <= 300 then
      local units, cost = 0, 0
      for _, t in ipairs(L.tiers) do
        if t.p > (c.effCeil or c.dist.ceiling) then break end
        local take = math.min(t.q, c.capU - units, math.floor((lim - cost) / t.p))
        if take <= 0 then break end
        units, cost = units + take, cost + take * t.p
      end
      if units > 0 then
        local target = math.ceil((cost / units) * (1 + (c.reqM or S.markup) / 100))
        local dep = Deposit(c.id, units)
        local profit = math.floor(units * target * (1 - cut)) - cost - dep
        if profit >= S.minProfit * 100 and (dep <= 0 or profit >= dep * 2) then
          rows[#rows + 1] = { id = c.id, name = c.name, price = c.price,
            plan = { units = units, cost = cost, target = target, profit = profit, above = Above(c.dist, target) } }
          left = left - cost
          sess.cost, sess.profit = sess.cost + cost, sess.profit + profit
        end
      end
    else
      -- listings not read: an estimate at the scan price, so the whole plan shows at once.
      -- Check reads them and replaces it with the real quantity and cost.
      local units = math.min(c.capU, math.floor(lim / c.price))
      if units > 0 then
        local cost, target = units * c.price, Target(c.price)
        local profit = math.floor(units * target * (1 - cut)) - cost
        rows[#rows + 1] = { id = c.id, name = c.name, price = c.price,
          plan = { units = units, cost = cost, target = target, profit = profit, above = Above(c.dist, target), est = true } }
        left = left - cost
        sess.cost, sess.profit = sess.cost + cost, sess.profit + profit
      end
    end
  end
end

function ns.Session() return sess end

local LIGHT_ORDER = { green = 1, yellow = 2, red = 3, grey = 4 }
local function Evaluate()
  if not me then return end
  local now, gt = time(), GetTime()
  ResolveSignals(now)
  -- the queue of checks is rebuilt from scratch each time, so it never holds goods that have
  -- stopped being candidates (urgent leads stay)
  for i = #searchQ, 1, -1 do
    if not lead[searchQ[i]] then table.remove(searchQ, i) end
  end
  wipe(watch)
  wipe(cands)
  local tracked, learned, devs = 0, 0, {}
  for id, h in pairs(H) do
    -- a live reading from this session, or (before the first scan) the last saved one, shown grey
    local m, n = market[id], #h.t
    local fresh = m and now - m.at < 180
    local price, qty = fresh and m.min or h.lo[n], fresh and m.qty or h.q[n]
    if price and qty and qty >= S.minListed then
      local name = ItemName(id)
      if name then
        tracked = tracked + 1
        local b = Band(id, now)
        local w = { id = id, name = name, price = price, listed = qty, band = b,
          light = fresh and Light(b, price) or "grey", savedAt = not fresh and h.t[n] or nil }
        if fresh and b and not b.thin then
          learned = learned + 1
          w.pos, w.perDay = Position(b, price), b.perDay
          if b.med then devs[#devs + 1] = price / b.med - 1 end
        end
        watch[#watch + 1] = w
      end
    end
  end
  stats.tracked, stats.learned = tracked, learned

  -- the macro view: where the typical good sits against its own middle, and how loaded you are
  stats.index = #devs >= 5 and Median(devs) or nil
  local money, stock = GetMoney(), StockHeld()
  stats.hold = nil
  if stats.index and stats.index <= -S.marketDropPct / 100 then
    stats.hold = ("the whole market is %d%% under its %dh middle"):format(math.floor(-stats.index * 100 + 0.5), S.macroHours)
  elseif stock > 0 and stock >= (money + stock) * S.maxStockPct / 100 then
    stats.hold = ("you hold %s of unsold stock (limit %d%% of your gold)"):format(Money(stock), S.maxStockPct)
  end

  -- a green good becomes a BUY step only with a proven flush record and no reason to hold
  for _, w in ipairs(watch) do
    local b = w.band
    if w.light == "green" then
      local reqM = ns.ReqMarkup(w.name, S.markup)
      local effCeil = b.ceiling and math.min(b.ceiling, math.floor((b.target or Target(b.ceiling)) / (1 + reqM / 100))) or nil
      local why
      if b.narrow then
        why = ("its whole range is under %d%% wide"):format(S.markup)
      elseif not b.ceiling and b.flushN < S.minEntries then
        why = ("only %d of %d trips seen so far"):format(b.flushN, S.minEntries)
      elseif not b.ceiling then
        why = ("climbed %d%% only %d of %d times within %dh"):format(S.markup, b.flushHit, b.flushN, FlushH())
      elseif w.price > effCeil then
        why = ("buy level with risk margin (+%.0f%%) is %s or less"):format(reqM, Money(effCeil))
      elseif b.perDay <= 0 then
        why = "no sales seen yet"
      else
        why = PoorRecord(w.name, w.id)
      end
      local hold = not why and (HoldReason(b, w.price) or StuckReason(w.id, now) or stats.hold) or nil
      w.why = why or (hold and ("holding: " .. hold)) or nil
      if not why then
        Signal(w, hold and "held" or "buy", now)
        if not hold then
          local room = RecordCap(w.name, w.id, math.floor(b.perDay * S.volShare / 100) - OpenUnits(w.id))
          if room > 0 then
            cands[#cands + 1] = { id = w.id, name = w.name, now = w.price, ceiling = effCeil, band = b,
              score = w.price * (reqM / 100) * room }
          end
        end
      end
    end
  end

  -- old stock waiting in your bags needs the live price to exit at
  if ahOpen then
    for id, p in pairs(me.pos) do
      -- anything of yours sitting in the bags needs the live price, to say what to post it at
      if BagCount(id) > 0 and p.units > p.sold then
        local L = ladders[id]
        if not L or gt - L.at > 120 then QueueSearch(id, true, true) end
      end
    end
    for _, e in ipairs(Leftovers()) do
      do
        local L = ladders[e.id]
        if not L or gt - L.at > 120 then QueueSearch(e.id, true, true) end
      end
    end
  end

  table.sort(watch, function(a, b)
    if a.light ~= b.light then return LIGHT_ORDER[a.light] < LIGHT_ORDER[b.light] end
    local va, vb = (a.perDay or 0) * a.price, (b.perDay or 0) * b.price
    if va ~= vb then return va > vb end
    return a.listed > b.listed
  end)
  table.sort(cands, function(a, b) return a.score > b.score end)
  for i = #cands, MAX_CANDIDATES + 1, -1 do cands[i] = nil end
  for _, c in ipairs(cands) do
    local L = ladders[c.id]
    -- no background read: the step shows at once, and Check reads the live listings when you
    -- click it (the game only lets a request through every few seconds, so reading every
    -- candidate in advance meant the answers were stale by the time they were all in)
    c.plan = PlanBuy(c)
  end

  -- YOLO: read the live listings of the busiest goods in turn (a few per pass) and keep the
  -- best buyouts. The hold rules still apply.
  wipe(yolos)
  if S.yolo == 1 and ahOpen and not stats.hold then
    local pool, isCand = {}, {}
    for _, c in ipairs(cands) do isCand[c.id] = true end
    for _, w in ipairs(watch) do
      local b = w.band
      if not w.savedAt and b and (b.buckets or 0) >= 3 and (b.perDay or 0) > 0 and not isCand[w.id]
        and not HoldReason(b, w.price) and not StuckReason(w.id, now) then
        pool[#pool + 1] = w
      end
    end
    table.sort(pool, function(a, b) return a.band.perDay * a.price > b.band.perDay * b.price end)
    local asked = 0
    for i = 1, math.min(#pool, 30) do
      local w = pool[i]
      local L = ladders[w.id]
      if L and gt - L.at <= 300 then
        local plan = YoloPlan(w.id, w.band, L)
        if plan then
          yolos[#yolos + 1] = { id = w.id, name = w.name, band = w.band, plan = plan }
          Signal(w, "yolo", now, plan.yoloTarget, S.yoloHours * 3600)
          if gt - L.at > LADDER_FRESH then QueueSearch(w.id) end
        end
      elseif asked < 6 then
        asked = asked + 1
        QueueSearch(w.id)
      end
    end
    table.sort(yolos, function(a, b) return a.plan.profit > b.plan.profit end)
    for i = #yolos, 5, -1 do yolos[i] = nil end
  end

  -- VENDOR sightings not confirmed by a recent scan are dropped
  for id, v in pairs(vend) do
    if S.vendor ~= 1 or not ahOpen or gt - v.seen > 120 then vend[id] = nil end
  end

  -- WALL: each scan gives every good's cheapest price. Against the wall last read for that
  -- good, a price far enough under it means a cheap lot has appeared: read it straight away.
  -- Walls move slowly, so the oldest few are re-read each pass.
  wipe(wallFeed)
  if S.wall == 1 and ahOpen and not stats.hold then
    local stale = {}
    for _, w in ipairs(watch) do
      -- (a good whose last 2 hours sit well under its 24h middle is sliding: a cheap lot there
      -- is the price falling, not a bargain)
      local sliding = w.band and w.band.med and w.band.recent and w.band.recent < w.band.med * (1 - S.trendDropPct / 100)
      if not w.savedAt and not sliding and not StuckReason(w.id, now) and not PoorRecord(w.name, w.id) then
        local k, L = walls[w.id], ladders[w.id]
        local fair = w.band and w.band.fair
        if k and gt - k.at <= 900 and fair and fair > 0 then
          local reqM = ns.ReqMarkup(w.name, S.markup)
          local effW = math.min(k.w, math.floor(fair * 2))
          local maxBuy = math.min(math.floor(fair * 1.05), math.floor((effW - 1) / (1 + reqM / 100)))
          if w.price <= maxBuy then
            local read = L and gt - L.at <= 120
            local sold = w.band and (w.band.volBuckets or 0) >= 12 and w.band.perDay or 0
            local plan = read and WallPlan(w.id, w.listed, sold, L) or nil
            if plan then
              wallFeed[#wallFeed + 1] = { id = w.id, name = w.name, plan = plan }
              Signal(w, "wall", now, plan.target, S.yoloHours * 3600)
            elseif not read then
              -- not read yet: shown at once from the scan price, Check reads it when you click
              wallFeed[#wallFeed + 1] = { id = w.id, name = w.name, price = w.price, wallAt = k.w }
            end
          end
        else
          stale[#stale + 1] = w
        end
      end
    end
    table.sort(stale, function(a, b)
      return (walls[a.id] and walls[a.id].at or 0) < (walls[b.id] and walls[b.id].at or 0)
    end)
    for i = 1, math.min(#stale, 6) do QueueSearch(stale[i].id) end
    -- read ones first by profit, then unread ones by how far under the wall they are
    local function rank(x) return x.plan and (1e9 + x.plan.profit) or (x.wallAt / math.max(1, x.price)) end
    table.sort(wallFeed, function(a, b) return rank(a) > rank(b) end)
    for i = #wallFeed, 9, -1 do wallFeed[i] = nil end
  end

  -- NPC: vendor goods whose cheapest auction listing, after the cut, is far enough over the
  -- vendor price. The quantity and the selling price need the good's live listings.
  wipe(npcRuns)
  if S.npc == 1 and V and ahOpen and not stats.hold then
    local cutK = 1 - S.cut / 100
    for id, known in pairs(V) do
      local v = ns.RunVendor(id)                  -- (the vendor of the city you are in)
      local m = market[id]
      local name = ItemName(id) or known.name
      local reqNpc = name and ns.ReqMarkup(name, S.npcMargin) or S.npcMargin
      if v and not v.limited and m and now - m.at < 180 and m.min * cutK >= v.p * (1 + reqNpc / 100) then
        -- never a second helping: while units of this good from an earlier buy are still unsold
        -- (listed, in the mail or in your bags), it isn't offered again
        if name and not PoorRecord(name, id) and not StuckReason(id, now) and (OpenUnits(id, true) < 1e8 or npcArm[id]) then
          local L = ladders[id]
          local run = { id = id, name = name, v = v, now = m.min }
          if L and gt - L.at <= 300 then run.plan = NpcPlan(id, name, v, L) end
          if run.plan or not L or gt - L.at > 300 then npcRuns[#npcRuns + 1] = run end
        end
      end
    end
    table.sort(npcRuns, function(a, b) return (a.plan and a.plan.profit or 0) > (b.plan and b.plan.profit or 0) end)
    for i = #npcRuns, S.npcWorld == 1 and 31 or 13, -1 do npcRuns[i] = nil end
  end

  if S.session == 1 then BuildSession(now, gt) else wipe(sess.rows) end

  -- Automatic checks: every candidate gets its live listings read, one after another with a
  -- pause between them (see the scan loop). Never-read ones go to the front in order of
  -- interest; ones read more than 2 minutes ago go to the back for a refresh. A good whose
  -- check went unanswered after every retry is left alone for 2 minutes.
  if ahOpen then
    local fresh, stale, seen = {}, {}, {}
    local function consider(id)
      if seen[id] or (noRead[id] and gt - noRead[id] < 120) then return end
      seen[id] = true
      local L = ladders[id]
      if not L then fresh[#fresh + 1] = id
      elseif gt - L.at > 120 then stale[#stale + 1] = id end
    end
    for _, c in ipairs(cands) do consider(c.id) end
    for _, y in ipairs(wallFeed) do consider(y.id) end
    for _, r in ipairs(sess.rows) do consider(r.id) end
    for _, r in ipairs(npcRuns) do consider(r.id) end
    for i = #fresh, 1, -1 do QueueSearch(fresh[i], true, true) end
    for _, id in ipairs(stale) do QueueSearch(id) end
  end
end

function ns.Market() return watch end

-- The steps, in the order to do them: post what's in your bags, collect the mail, buy.
function ns.Steps()
  local out = {}
  if not me then return out end
  local cut = S.cut / 100
  for id, p in pairs(me.pos) do
    local open, bags, o = p.units - p.sold, BagCount(id), owned[id]
    local listed, pend = o and o.listed or 0, (ns.EffPending(id, p))
    local avg = p.cost / p.units
    -- (not "open - listed": the auction list is only as fresh as your last visit, and units
    -- that expired and came back were still counted as listed, so they got no step)
    local canPost = math.min(bags, open - pend)
    if canPost > 0 then
      -- What to post it at. The first time, the planned price. Once it has come back unsold,
      -- the live market decides:
      -- (SellPlan): the highest price likely to sell within the time limit. It is labelled by
      -- what that means for you - REPOST (still a profit), EXIT (a loss inside your limit),
      -- EXIT AT A LOSS (beyond it) - but it is always given: stock that came back has to go.
      local target, even = p.target or Target(avg), math.ceil(avg / (1 - cut))
      local postQty, sliceHold = canPost, false
      local price, label, note, button, locked, rowOrder = target, "|cffffd100POST|r", "", "Post", false, 1
      local gt = GetTime()
      local L = ladders[id]
      if L and gt - L.at > 300 then L = nil end
      local back = (p.posts or 0) >= 1
      local unanswered = noRead[id] and gt - noRead[id] < 120
      local liq, ahead, demand, hours
      if L then liq, ahead, demand, hours = SellPlan(id, canPost, L) end
      -- Demand slicing on meaningful-deposit goods: never pay deposit up front on units beyond
      -- what the market absorbs in one listing window; keep the rest parked in your bags for free.
      if liq then
        local fullDep = Deposit(id, canPost)
        if fullDep >= 500 and fullDep >= canPost * liq * 0.02 then
          local sliceCap = (demand and demand > 0 and demand < canPost) and math.max(5, math.ceil(demand))
            or ((not demand or demand <= 0) and canPost > 20 and math.max(10, math.ceil(canPost / 4))) or nil
          if sliceCap and sliceCap < canPost then
            if listed >= math.max(1, math.floor(sliceCap * 0.5)) then
              sliceHold = true                    -- an active slice is already up on the AH: wait for it
            else
              postQty = math.min(canPost, math.max(1, sliceCap - listed))
              liq, ahead, demand, hours = SellPlan(id, postQty, L)
            end
          end
        end
      end
      if not sliceHold then
        if liq then
          local floor = math.ceil(avg * (1 - S.exitLossPct / 100) / (1 - cut))
          local how
          if demand <= 0 then how = "no sales measured for it yet: front of the queue, 1c under the cheapest"
          elseif demand < postQty then how = ("more than sells in %dh (about %d): front of the queue, expect part of it back"):format(hours, demand)
          else how = ("priced to sell within %dh: %d ahead of you, about %d bought in that time"):format(hours, ahead, demand) end
          if postQty < canPost then
            how = ("slice %d of %d to save deposits (%d kept free in bags)  -  %s"):format(postQty, canPost, canPost - postQty, how)
          end
          if liq >= target then
            price, note = liq, "  -  the market is above your plan  -  " .. how
          elseif not back and p.kind == "npc" and liq >= even then
            -- Unlimited NPC-sold good: if a competitor posted lower while you walked to the vendor,
            -- undercut on the very first post (as long as it stays profitable) instead of expiring above them.
            price, p.target = liq, liq
            label = "|cffffd100POST|r"
            note = "  -  adjusted to live market after vendor walk  -  " .. how
          elseif back and liq >= even then
            price, label, note = liq, "|cffffd100REPOST|r", "  -  " .. how
          elseif back and liq >= floor then
            price, label, note = liq, "|cffff9933EXIT|r", "  -  " .. how
          elseif back then
            -- under your loss limit, but it has to go: the price that sells, with the loss shown
            price, label, note = liq, "|cffff6060EXIT AT A LOSS|r", "  -  " .. how
          end
        elseif not ahOpen then
          locked, button = true, "Open AH"
          if back then label = "|cff999999REPOST|r" end
          note = "  -  open the auction house so QuickFlip can check the live price first"
        elseif not unanswered then
          locked, button = true, "Reading..."
          if back then label = "|cff999999REPOST|r" end
          QueueSearch(id, true, true)
          note = back and "  -  came back unsold: reading live market price (button unlocks when ready)..."
            or "  -  checking live market price before posting (unlocks in a few seconds)..."
        elseif back then
          note = "  -  no active listings found on the AH: using your target price"
        end
        local dep = Deposit(id, postQty)
        local vp = VendorPrice(id) or 0
        local netEach = price * (1 - cut)
        local unitDep = postQty > 0 and (dep / postQty) or 0
        local sunkDep = math.max(0, (p.depPaid or 0) - (p.depBack or 0))
        -- Stop-Bleed circuit breaker: lock ruinous reposts when vendor cash beats risk-adjusted AH,
        -- or when deposits eat a huge chunk of the remaining value after repeated failures.
        if not locked and (liq or unanswered) then
          local vendorBetter = vp > 0 and (netEach <= vp or ((p.posts or 0) >= 2 and netEach - unitDep * 1.5 <= vp))
          local depBleed = (p.posts or 0) >= 2 and dep >= 100 and netEach > 0
            and (dep >= postQty * netEach * 0.22 or (sunkDep + dep >= open * netEach * 0.40 and dep >= postQty * netEach * 0.10))
          if vendorBetter or depBleed then
            locked, button, rowOrder = true, vp > 0 and "Vendor" or "Hold", 1.8
            label = "|cffff4040STOP BLEED|r"
            note = vp > 0
              and ("  -  stop reposting! Sell to any NPC vendor for %s (%s each, auto-booked) or /qf drop %d"):format(Money(canPost * vp), Money(vp), id)
              or ("  -  deposit (%s) is bleeding this lot dry (%s already paid): /qf drop %d to hold manually"):format(Money(dep), Money(sunkDep), id)
          elseif vp > 0 and vp > netEach then
            note = ("  -  a vendor pays more: %s each"):format(Money(vp))
          end
        end
        local depWarn = (not locked and dep > 0 and postQty * price > 0 and dep >= postQty * price * 0.15) and " |cffff6060(heavy deposit!)|r" or ""
        local result = postQty * (netEach - avg)
        local rowTitle
        if label:find("STOP BLEED") then
          rowTitle = ("%s  %d x %s  (AH %s vs deposit %s)"):format(label, canPost, p.name, Money(price), Money(dep))
        elseif locked then
          rowTitle = ("%s  %d x %s  |cff999999(analyzing market...)|r"):format(label, postQty, p.name)
        else
          rowTitle = ("%s  %d x %s at %s each"):format(label, postQty, p.name, Money(price))
        end
        out[#out + 1] = { kind = "post", id = id, name = p.name, qty = postQty, price = price, order = rowOrder, locked = locked,
          title = rowTitle,
          sub = ("paid %s each  -  %s when sold %s  -  deposit %s%s%s"):format(Money(avg),
            result >= 0 and "profit" or "|cffff6060loss|r", Money(math.abs(result)), Money(dep), depWarn, note),
          button = (posting and posting.id == id) and "Posting..." or button }
      end
    end
    local missing, exact = InMail(id, open, listed, pend, bags)
    if missing > 0 and exact then
      out[#out + 1] = { kind = "collect", id = id, order = 2,
        title = ("|cff66bbffMAILBOX|r  collect %d x %s"):format(missing, p.name),
        sub = mailMore and "counted in your mailbox (it holds more mail than it shows: there may be more after you collect)"
          or "counted in your mailbox" }
    elseif missing > 0 then
      out[#out + 1] = { kind = "collect", id = id, order = 2,
        title = ("|cff66bbffMAILBOX|r  %d x %s sold or came back"):format(missing, p.name),
        sub = "not listed and not in your bags: open the mailbox to book the sales and collect what returned" }
    end
    -- Units found nowhere (not listed, not awaiting payment, not in the bags or the mailbox)
    -- have sold; AutoBook books them by itself, so no step is shown for them.
  end
  for _, c in ipairs(cands) do
    local plan = c.plan
    -- only checked goods are listed: an unchecked one is a maybe, and most maybes fall through
    if plan and plan.units > 0 and plan.profit >= S.minProfit * 100 then
      out[#out + 1] = { kind = "buy", tag = "range", id = c.id, cand = c, order = 3, profit = plan.profit,
        title = ("|cff33ff99RANGE|r  buy %d x %s for %s"):format(plan.units, c.name, Money(plan.cost)),
        sub = ("%s each or less  -  repost at %s  -  profit %s even after one expiry  -  flushed %d of %d times%s"):format(
          Money(c.ceiling), Money(plan.target), Money(plan.profit), c.band.flushHit, c.band.flushN,
          c.band.flushMin and (", typically in %d min"):format(math.floor(c.band.flushMin + 0.5)) or ""),
        button = "Open" }
    end
  end
  -- VENDOR: riskless and gone in seconds, so these come first
  local gt = GetTime()
  for id, v in pairs(vend) do
    local L, plan = ladders[id], v.plan
    if plan and L and gt - L.at <= 60 and plan.profit >= S.vendorMin * 100 then
      out[#out + 1] = { kind = "buy", tag = "vendor", id = id, vendor = true, cand = { name = v.name, plan = plan }, order = 0.5, profit = plan.profit,
        title = ("|cff00ccffVENDOR|r  buy %d x %s for %s"):format(plan.units, v.name, Money(plan.cost)),
        sub = ("listed under what a vendor pays (%s each)  -  sell them to any vendor for %s  -  profit %s"):format(
          Money(v.vendor), Money(plan.units * v.vendor), Money(plan.profit)),
        button = "Open" }
    end
  end
  for id, v in pairs(me.vendor) do
    local bags = math.min(BagCount(id), v.qty)
    if bags > 0 then
      out[#out + 1] = { kind = "info", id = id, order = 1.5,
        title = ("|cff00ccffVENDOR|r  sell %d x %s to any vendor"):format(bags, v.name),
        sub = ("worth %s there  -  you paid %s"):format(Money(bags * v.price), Money(v.cost * bags / v.qty)) }
    end
    local inMail = mailKnown and math.min(mailItems[id] or 0, v.qty - bags) or (v.qty - bags)
    if inMail > 0 then
      out[#out + 1] = { kind = "collect", id = id, order = 2,
        title = ("|cff66bbffMAILBOX|r  collect %d x %s"):format(inMail, v.name),
        sub = "bought under vendor price: collect it, then sell it to any vendor" }
    end
  end
  for _, y in ipairs(wallFeed) do
    local plan = y.plan
    if plan then
      out[#out + 1] = { kind = "buy", tag = "wall", wall = true, id = y.id, cand = y, order = 3.2, profit = plan.profit,
        title = ("|cff66ffccWALL|r  buy %d x %s for %s"):format(plan.units, y.name, Money(plan.cost)),
        sub = ("small lots under the wall at %s  -  repost at %s  -  profit %s even after one expiry"):format(
          Money(plan.wall), Money(plan.target), Money(plan.profit)),
        button = "Open" }
    end
  end
  for _, y in ipairs(yolos) do
    local plan = y.plan
    out[#out + 1] = { kind = "buy", tag = "yolo", id = y.id, cand = y, order = 3.5, profit = plan.profit,
      title = ("|cffff66ccYOLO|r  buy %d x %s for %s"):format(plan.units, y.name, Money(plan.cost)),
      sub = ("every listing up to %s  -  repost at %s (next listing is %s)  -  profit %s even after one expiry  -  ~%d a day leave"):format(
        Money(plan.upTo), Money(plan.target), Money(plan.nextAt), Money(plan.profit), math.floor(y.band.perDay)),
      button = "Open" }
  end
  -- NPC runs: where to go, what to buy, what it should sell for
  -- your vendor run, stop by stop, in the order to walk it
  for i, stop in ipairs(ns.NpcRoute()) do
    local parts = {}
    for _, g in ipairs(stop.goods) do parts[#parts + 1] = ("%d x %s (%s)"):format(g.units, g.name, Money(g.cost)) end
    out[#out + 1] = { kind = "npcstop", index = i, order = 3.05 + i / 1000,
      title = ("|cffcc99ffGO %d|r  %s  -  %s%s"):format(i, stop.npc or "a vendor", stop.zone or "?",
        stop.x and (" (%.1f, %.1f)"):format(stop.x * 100, stop.y * 100) or ""),
      sub = table.concat(parts, ", ") .. "  -  the button at the vendor buys them",
      button = "Mark" }
  end
  -- The vendor run is offered whole, and only from vendors that have been fully checked (see
  -- ns.BestSet): until then there is simply no line, so a single good never sends you off
  -- before the rest of what that vendor sells is known.
  do
    local set, profit, slots, gold = ns.BestSet()
    if #set >= 1 then
      local parts, vendors, nv, unsure = {}, {}, 0, false
      for _, e in ipairs(set) do
        parts[#parts + 1] = ("%d x %s%s"):format(e.plan.units, e.run.name, e.run.v.unconf and " |cffff9933?|r" or "")
        if e.run.v.unconf then unsure = true end
        local who = e.run.v.npc or "?"
        if not vendors[who] then vendors[who], nv = true, nv + 1 end
      end
      local taken = ns.Promised()
      out[#out + 1] = { kind = "npcbest", order = 3.09, cost = gold, profit = profit,
        title = ("|cffcc99ff%s|r  %d goods from %d vendors for %s  -  profit %s  -  %d of your %d free bag slots"):format(
          (S.npcWorld == 1 and "WORLD TOUR" or "NPC RUN") .. (next(npcArm) and ", MORE" or ""), #set, nv, Money(gold), Money(profit), slots, math.max(0, ns.FreeSlots() - taken)),
        sub = table.concat(parts, ", ") .. (unsure and "  -  |cffff9933?|r = vendor and price from the Classic list, not yet seen on Forever" or ""),
        button = "Accept" }
    end
  end
  -- stock in your bags the addon once bought but has no flip open for
  for _, e in ipairs(Leftovers()) do
    local L = ladders[e.id]
    if L and GetTime() - L.at > 300 then L = nil end
    local liq, ahead, demand, hours
    if L then liq, ahead, demand, hours = SellPlan(e.id, e.qty, L) end
    if liq then
      local netEach = liq * (1 - cut)
      local dep = Deposit(e.id, e.qty)
      local vp = VendorPrice(e.id) or 0
      local bleed = (vp > 0 and netEach - (dep / math.max(1, e.qty)) <= vp)
        or (dep >= 100 and netEach > 0 and dep >= e.qty * netEach * 0.25)
      if bleed then
        out[#out + 1] = { kind = "post", id = e.id, name = e.name, qty = e.qty, price = liq, order = 1.85, locked = true,
          title = ("|cffff4040STOP BLEED|r  %d x %s  (AH %s vs deposit %s)"):format(e.qty, e.name, Money(liq), Money(dep)),
          sub = vp > 0 and ("leftover worth %s at any NPC vendor (%s each) - safer than paying %s deposit"):format(Money(e.qty * vp), Money(vp), Money(dep))
            or ("leftover deposit (%s) is too high for its %s value: sell to a vendor instead"):format(Money(dep), Money(e.qty * liq)),
          button = "Vendor" }
      else
        local result = e.qty * (netEach - e.cost)
        out[#out + 1] = { kind = "post", id = e.id, name = e.name, qty = e.qty, price = liq, order = 1.2, leftover = e,
          title = ("|cffffd100SELL|r  %d x %s at %s each"):format(e.qty, e.name, Money(liq)),
          sub = ("%s  -  %s"):format(
            e.cost > 0 and ("bought at %s each: %s %s"):format(Money(e.cost), result >= 0 and "profit" or "|cffff6060loss|r", Money(math.abs(result)))
              or "left in your bags from an earlier flip",
            (demand <= 0 and "no sales measured: 1c under the cheapest")
              or (demand < e.qty and ("more than sells in %dh (about %d): front of the queue"):format(hours, demand))
              or ("priced to sell within %dh: %d ahead of you, about %d bought in that time"):format(hours, ahead, demand)),
          button = (posting and posting.id == e.id) and "Posting..." or "Post" }
      end
    elseif ahOpen and noRead[e.id] and GetTime() - noRead[e.id] < 120 and e.cost > 0 then
      local fallbackP = Target(e.cost)
      out[#out + 1] = { kind = "post", id = e.id, name = e.name, qty = e.qty, price = fallbackP, order = 1.2, leftover = e,
        title = ("|cffffd100SELL|r  %d x %s at %s each"):format(e.qty, e.name, Money(fallbackP)),
        sub = ("bought at %s each  -  no active listings found on the AH: using paid + %d%%"):format(Money(e.cost), S.markup),
        button = (posting and posting.id == e.id) and "Posting..." or "Post" }
    else
      if ahOpen and not (noRead[e.id] and GetTime() - noRead[e.id] < 120) then QueueSearch(e.id, true, true) end
      out[#out + 1] = { kind = "post", id = e.id, name = e.name, qty = e.qty, order = 1.2, locked = true,
        title = ("|cff999999SELL|r  %d x %s  |cff999999(analyzing market...)|r"):format(e.qty, e.name),
        sub = ahOpen and "left from an earlier flip: reading live market price (button unlocks when ready)..." or "left from an earlier flip: open the auction house for a price",
        button = ahOpen and "Reading..." or "Open AH" }
    end
  end
  -- a buy whose average price reaches what a vendor charges for the good is not offered
  if S.noVendorGoods == 1 then
    for i = #out, 1, -1 do
      local row = out[i]
      local plan = row.kind == "buy" and not row.vendor and row.cand and row.cand.plan
      local vp = plan and plan.units and plan.units > 0 and plan.cost and ns.VendorSold(row.id)
      if vp and plan.cost / plan.units >= vp then table.remove(out, i) end
    end
  end
  for _, row in ipairs(out) do
    if row.kind == "buy" and row.cand and row.cand.name and not row.vendor then
      local prof = ns.GoodProfile(row.cand.name, row.id)
      local r = prof.r
      local tag = prof.tier == "boost" and "boost 130%" or (prof.tier == "probe" and ("probe %d%%"):format(math.floor(prof.sizeMult * 100 + 0.5))
        or (prof.extraPct > 0 and ("+%0.0f%% risk margin"):format(prof.extraPct) or prof.tier))
      row.sub = ("%s  -  %s"):format(row.sub, r and ("score %d [%s] (%d/%d sold)"):format(prof.score, tag, r.sold, r.posted) or ("new [%s]"):format(tag))
    end
  end
  -- just logged in: neither the mailbox nor your auctions have been read, so where your
  -- stock is can't be known yet. Say so, instead of guessing.
  if not mailKnown and not ownedKnown and next(me.pos) then
    out[#out + 1] = { kind = "info", order = 0,
      title = "|cffffd100START HERE|r  open the mailbox, then the auction house",
      sub = "the mailbox books what sold and shows what came back; the auction house shows what is still listed" }
  end
  table.sort(out, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    if a.profit and b.profit and a.profit ~= b.profit then return a.profit > b.profit end
    return a.title < b.title
  end)
  return out
end

-- Stop counting units that are gone (used, given away, sold some way the addon didn't see).
-- They are taken out of the position together with what they cost, as if never bought, and
-- the write-off is logged. Profit on the rest is unaffected; a real loss on these is not shown.
-- the price a good's units were last listed at: remembered from the post, else found in the
-- ledger, else the target
function ns.ListedPrice(id)
  local p = me.pos[id]
  if not p then return 0 end
  if p.lastPrice then return p.lastPrice end
  for i = #me.ledger, 1, -1 do
    local e = me.ledger[i]
    if e[3] == p.name and e[2] == "post" and e[7] then return e[7] end
  end
  return p.target or Target(p.cost / p.units)
end

-- Book units that are gone as sold at the price they were listed at (less the cut), with the
-- deposit still outstanding on them returned, as a sale does.
function ns.BookSold(id, n, auto)
  local p = me.pos[id]
  if not p then return end
  gapSeen[id] = nil
  local open = p.units - p.sold
  n = math.min(n, open)
  if n <= 0 then return end
  local price, avg = ns.ListedPrice(id), p.cost / p.units
  local net = n * price * (1 - S.cut / 100)
  local back = math.max(0, p.depPaid - p.depBack) * n / open
  p.sold, p.proceeds, p.depBack, p.lastSale = p.sold + n, p.proceeds + net, p.depBack + back, time()
  local profit = net + back - avg * n
  Ledger(auto and "sale (booked from listing)" or "sale (booked by hand)", p.name, n, net + back, profit, price, time())
  RecSale(p.name, n, profit, avg * n, nil)        -- (when it sold isn't known)
  Print(("|cff33ff99%s|r %d x %s as sold at %s each (the price they were listed at): %s%s."):format(
    auto and "Booked automatically:" or "Booked", n, p.name, Money(price), profit >= 0 and "+" or "", Money(profit)))
  if p.sold >= p.units then ClosePosition(id) end
  Refresh()
end

-- Sales the mailbox never showed are booked without a click, but only when it is safe:
--   * the mailbox was read AFTER your auctions were last read. Anything that expired or was
--     cancelled since that auction list is then sitting in the mailbox and has been counted,
--     so units found nowhere can only have sold. (The other way round - auction list newer
--     than the mailbox - an expired lot not yet seen in the mail would look sold.)
--   * the mailbox shows all its mail, and no sale mail is still waiting for its details
--   * the same number of units has been missing for 15 seconds, so stock in flight between
--     the mailbox and your bags isn't mistaken for a sale
local function AutoBook()
  if not me then return end
  local safe = mailKnown and ownedKnown and not mailMore and (stats.mailWaiting or 0) == 0
    and mailReadAt > ownedReadAt and not posting
  local t = GetTime()
  local gaps, open, missing = {}, 0, 0
  for id, p in pairs(me.pos) do
    local gap = 0
    if safe then
      local o = owned[id]
      gap = (p.units - p.sold) - (o and o.listed or 0) - (o and o.pending or 0) - BagCount(id) - (mailItems[id] or 0)
    end
    gaps[id] = gap
    if p.units > p.sold then open = open + 1 end
    if gap > 0 then missing = missing + 1 end
  end
  -- most of your goods missing at the same moment is not a run of sales nobody saw: the list
  -- of your auctions is wrong. Nothing is booked from it.
  local distrust = missing > 3 and missing * 2 > open
  for id, gap in pairs(gaps) do
    if distrust then gap = 0 end
    local g = gapSeen[id]
    if gap <= 0 then
      gapSeen[id] = nil
    elseif not g or g.n ~= gap then
      gapSeen[id] = { n = gap, since = t }
    elseif t - g.since >= 15 then
      ns.BookSold(id, gap, true)
    end
  end
end
ns.AutoBook = AutoBook

-- users/<character>.lua carries a character's own record (stock, ledger, mail memory, track
-- record) from one computer to another. It replaces what this computer has for that character
-- only when it is newer: each computer stamps the record when the game saves it (logout or
-- /reload), and the file carries the stamp of the save it was made from. A record with no
-- stamp but with trades in it dates from before stamps existed: it is never replaced.
function ns.ImportUser(who)
  local u = ns.Users and ns.Users[who]
  if not (u and type(u.at) == "number" and type(u.data) == "table") then return end
  local mine = db.chars[who]
  local have = 0
  if mine then
    have = mine.savedAt or (((mine.ledger and #mine.ledger > 0) or (mine.pos and next(mine.pos))) and math.huge) or 0
  end
  if u.at <= have then return end
  u.data.savedAt = u.at
  db.chars[who] = u.data
  if type(u.settings) == "table" then
    for k, v in pairs(u.settings) do S[k] = v end
  end
  Print(("Loaded this character's record saved on %s from the addon folder (stock, ledger, settings)."):format(date("%d/%m %H:%M", u.at)))
end

-- A sale booked from the listing is a deduction: the units were found nowhere. When your
-- auctions, read in full, still show units of that good that no position accounts for, the
-- deduction was wrong: the sale is taken back - its profit removed, the units held again at
-- what they cost. Only bookings of the last 26 hours can still be listed (a post lasts 24).
function ns.UndoBooked()
  if not me then return end
  local now, spare, units, gone = time(), nil, 0, 0
  for i = #me.ledger, 1, -1 do
    local e = me.ledger[i]
    if e[1] < now - 26 * 3600 then break end
    if e[2] == "sale (booked from listing)" and (e[4] or 0) > 0 then
      if not spare then
        spare = {}                                -- name -> { id, listed units with no position behind them }
        for id, o in pairs(owned) do
          local p = me.pos[id]
          local free = o.listed - (p and (p.units - p.sold) or 0)
          local name = free > 0 and (p and p.name or ItemName(id))
          if name then spare[name] = { id = id, n = free } end
        end
      end
      local s = spare[e[3]]
      if s and s.n > 0 then
        local qty, gold, profit = e[4], e[5] or 0, e[6] or 0
        local r = math.min(qty, s.n)
        local share = r / qty
        local cost = (gold - profit) * share      -- (what was booked = proceeds; less the profit = cost)
        local p = me.pos[s.id]
        if p and p.sold >= r then
          p.sold, p.proceeds = p.sold - r, math.max(0, p.proceeds - gold * share)
        elseif p then
          p.units, p.cost = p.units + r, p.cost + cost
        else
          me.pos[s.id] = { name = e[3], units = r, cost = cost, sold = 0, proceeds = 0, depPaid = 0, depBack = 0,
            at = e[1], last = e[1], target = e[7] or nil, lastPrice = e[7] or nil }
        end
        local back = math.floor(profit * share)
        me.profit = (me.profit or 0) - back
        e[4], e[5], e[6] = qty - r, math.floor(gold * (1 - share)), profit - back
        if e[4] <= 0 then e[2], e[6] = "sale (booked from listing, taken back)", false end
        s.n, units, gone = s.n - r, units + r, gone + back
      end
    end
  end
  if units > 0 then
    Print(("Took back sales booked by mistake: %d units are still listed. %s of profit removed; they count as stock again."):format(units, Money(gone)))
    Refresh()
  end
end

function ns.WriteOff(id, n)
  local p = me.pos[id]
  if not p then return end
  n = math.min(n, p.units - p.sold)
  if n <= 0 then return end
  local avg = p.cost / p.units
  p.units, p.cost = p.units - n, p.cost - avg * n
  Ledger("written off", p.name, n, 0, nil, avg)
  Print(("Wrote off %d x %s (%s at cost). They are no longer counted."):format(n, p.name, Money(avg * n)))
  if p.units <= 0 then me.pos[id] = nil
  elseif p.sold >= p.units then ClosePosition(id) end
  Refresh()
end

function ns.Positions()
  local out = {}
  if not me then return out end
  for id, p in pairs(me.pos) do
    local o, m = owned[id], market[id]
    local pend, pendG = ns.EffPending(id, p)
    out[#out + 1] = { id = id, name = p.name, open = p.units - p.sold, units = p.units, avg = p.cost / p.units,
      target = p.target, listed = o and o.listed or 0, bags = BagCount(id), now = m and m.min, at = p.at,
      pending = pend, pendingGold = pendG }
  end
  table.sort(out, function(a, b) return a.at > b.at end)
  return out
end

function ns.Summary()
  if not me then return 0, 0, 0, 0, 0, 0 end
  local now, today, week, stock = time(), 0, 0, 0
  local midnight = now - (tonumber(date("%H", now)) * 3600 + tonumber(date("%M", now)) * 60 + tonumber(date("%S", now)))
  for i = #me.ledger, 1, -1 do
    local e = me.ledger[i]
    if e[1] < now - 7 * 86400 then break end
    if e[6] then
      week = week + e[6]
      if e[1] >= midnight then today = today + e[6] end
    end
  end
  -- what the unsold units would add if each sold at the price it is posted (or to be posted)
  -- at: the same sum a sale is booked with, cut taken off. Deposits are left out: a sale
  -- gives them back, an expiry loses them.
  local proj, goods = 0, 0
  for id, p in pairs(me.pos) do
    local pend = ns.EffPending(id, p)
    local open = math.max(0, (p.units - p.sold) - pend)
    if open > 0 then
      local cost = p.cost * open / p.units
      stock, goods = stock + cost, goods + 1
      proj = proj + open * ns.ListedPrice(id) * (1 - S.cut / 100) - cost
    end
  end
  return today, week, me.profit or 0, stock, math.floor(proj), goods
end

-- Sales the auction house shows as sold but hasn't paid out yet (payment takes about an hour),
-- for goods you are flipping: units, and the amount the auction window shows.
function ns.Pending()
  local units, gold = 0, 0
  if not me then return units, gold end
  for id, p in pairs(me.pos) do
    local u, g = ns.EffPending(id, p)
    units, gold = units + u, gold + g
  end
  return units, gold
end

function ns.Data() return me, db end

-- Scoreboard: how the signals turned out, and how the real flips went.
function ns.Score()
  local agg = { buy = { n = 0, hit = 0, times = {} }, held = { n = 0, hit = 0, times = {} },
    yolo = { n = 0, hit = 0, times = {} }, wall = { n = 0, hit = 0, times = {} } }
  local per, goods, open = {}, {}, 0
  local flips = {}
  for _, k in ipairs({ "range", "session", "yolo", "wall", "manual", "leftover", "npc" }) do
    flips[k] = { n = 0, profit = 0, hours = {}, posts = 0, expired = 0 }
  end
  if not me then return agg, goods, open, flips end
  for _, s in ipairs(me.signals) do
    local a = agg[s.kind]
    if s.acted then                               -- scored by the real flip instead
    elseif not s.res then open = open + 1
    elseif a and (s.res == "hit" or s.res == "miss") then
      a.n = a.n + 1
      local g = per[s.name]
      if not g then g = { name = s.name, n = 0, hit = 0 }; per[s.name] = g; goods[#goods + 1] = g end
      g.n = g.n + 1
      if s.res == "hit" then
        a.hit, g.hit = a.hit + 1, g.hit + 1
        a.times[#a.times + 1] = (s.dt or 0) / 60
      end
    end
  end
  for _, a in pairs(agg) do a.median = Median(a.times) end
  table.sort(goods, function(x, y) if x.n ~= y.n then return x.n > y.n end return x.name < y.name end)
  for _, c in ipairs(me.closed) do
    if not c.dropped then
      local fl = flips[c.kind or ""] or (c.wall and flips.wall) or (c.yolo and flips.yolo) or flips.range
      fl.n, fl.profit = fl.n + 1, fl.profit + (c.profit or 0)
      fl.posts, fl.expired = fl.posts + (c.posts or 0), fl.expired + (c.expired or 0)
      -- time on the market: from the first post to the sale (older records only have buy to close)
      local from, to = c.firstPost or c.opened, c.soldAt or c.at
      if from and to and to >= from then fl.hours[#fl.hours + 1] = (to - from) / 3600 end
    end
  end
  for _, fl in pairs(flips) do fl.median = Median(fl.hours) end
  return agg, goods, open, flips
end

function ns.Hold() return stats.hold end

---------------------------------------------------------------- buying (in the game's own window)
local function BuyDisplay()
  local buy = AuctionHouseFrame and AuctionHouseFrame.CommoditiesBuyFrame
  if not (buy and buy:IsShown()) then return nil end
  return buy.BuyDisplay or (buy.GetBuyDisplay and buy:GetBuyDisplay())
end

-- put the planned quantity in the buy page; the game resets it to 1 when results arrive,
-- so it is re-applied for a couple of seconds and then left alone (your own edits stick)
local function ApplyQuantity()
  local w = want
  if not w or (w.stopAt and GetTime() > w.stopAt) then return end
  local d = BuyDisplay()
  if not d then return end
  if d.GetQuantitySelected then
    local ok, cur = pcall(d.GetQuantitySelected, d)
    if ok and cur == w.qty then w.stopAt = w.stopAt or GetTime() + 2 return end
  end
  local ok
  if d.SetQuantitySelected then ok = pcall(d.SetQuantitySelected, d, w.qty)
  elseif d.QuantityInput and d.QuantityInput.SetQuantity then ok = pcall(d.QuantityInput.SetQuantity, d.QuantityInput, w.qty) end
  if ok then w.stopAt = w.stopAt or GetTime() + 2 end
end

-- The listings changed under an open step and it no longer holds: say so loudly and leave the
-- buy page, so the planned quantity isn't bought at the wrong price.
local function BlockGone(id)
  want, yoloArm[id] = nil, nil
  if not BuyDisplay() then return end
  Print(("|cffff6060%s: nothing is listed at a price that pays right now. Nothing to buy - the buy page was closed.|r"):format(ItemName(id) or "That good"))
  if PlaySound then PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
  local fr = AuctionHouseFrame
  if fr and fr.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
    pcall(fr.SetDisplayMode, fr, AuctionHouseFrameDisplayMode.Buy)
  end
end

-- Opening a good's buy page. The game only lets an auction house request through every few
-- seconds, and one sent too early is dropped without a word: the buy page then sits on
-- "Searching..." for ever. So:
--   * the addon stops its own requests the moment you click (the scan loop checks `opening`)
--   * the page is opened only once the game says it will accept a request
--   * if no listings are back 2.5 seconds later, it does what you would do by hand: back out
--     and open the good again, up to 4 times
local opening                       -- { id, name, tries, at }
local TryOpen
local function GameReady() return not AH.IsThrottledMessageSystemReady or AH.IsThrottledMessageSystemReady() end
local function LeaveBuyPage()
  local fr = AuctionHouseFrame
  if fr and fr.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
    pcall(fr.SetDisplayMode, fr, AuctionHouseFrameDisplayMode.Buy)
  end
end
function TryOpen()
  local o = opening
  if not (o and ahOpen) then opening = nil return true end
  if GetTime() - o.at > 25 then
    opening = nil
    Print(("|cffff6060%s: the auction house didn't answer.|r Click Check again in a few seconds."):format(o.name))
    return true
  end
  if not GameReady() then
    if not o.said then o.said = true; Print(("%s: waiting a moment for the auction house to accept the request..."):format(o.name)) end
    C_Timer.After(0.25, TryOpen)
    return true
  end
  local fr, ok = AuctionHouseFrame, false
  if fr and fr.SelectBrowseResult and AH.MakeItemKey then
    ok = pcall(fr.SelectBrowseResult, fr, { itemKey = AH.MakeItemKey(o.id), minPrice = 0, totalQuantity = 0, containsOwnerItem = false })
  end
  if not (ok and BuyDisplay()) then opening = nil return false end
  o.tries = o.tries + 1
  local n = o.tries
  for _, delay in ipairs({ 0.2, 0.6, 1.2, 2, 3 }) do C_Timer.After(delay, ApplyQuantity) end
  C_Timer.After(2.5, function()
    if opening ~= o or o.tries ~= n then return end      -- answered, or already retried
    if n >= 4 then
      opening = nil
      Print(("|cffff6060%s: still no listings after %d tries.|r Use the window's Back button and click Check again."):format(o.name, n))
      return
    end
    LeaveBuyPage()
    C_Timer.After(0.3, TryOpen)
  end)
  return true
end

-- Open a good in the auction window, ready to buy `qty`. From then on, purchases of that good
-- count as flips for a while (see ARMED).
function ns.OpenBuy(id, qty, name, yoloTarget, vendor, session, wall)
  if not ahOpen then Print("Open the auction house first.") return end
  qty = math.max(1, qty or 1)
  armed[id] = GetTime()
  yoloArm[id] = yoloTarget and { t = GetTime(), target = yoloTarget, wall = wall } or nil
  vendorArm[id] = vendor and GetTime() or nil
  -- a step (not a plain look from the Market tab) is re-checked against the live listings
  -- every time they refresh while the buy page is open
  local kind = (session and "session") or (vendor and "vendor") or (wall and "wall") or (yoloTarget and "yolo") or nil
  if not kind then
    for _, c in ipairs(cands) do if c.id == id then kind = "range" end end
  end
  want = { id = id, qty = qty, kind = kind }
  -- from here the addon sends nothing of its own until the listings are in (see TryOpen)
  opening = { id = id, name = name or ItemName(id) or "that good", tries = 0, at = GetTime() }
  if TryOpen() then return end
  -- couldn't open the buy page directly: search it by name instead
  local fr = AuctionHouseFrame
  name = name or ItemName(id)
  local bar = fr and fr.SearchBar
  if name and bar and bar.SetSearchText and bar.StartSearch then
    pcall(bar.SetSearchText, bar, name)
    pcall(bar.StartSearch, bar)
    Print(("Searched %s. Open it and set the quantity to %d."):format(name, qty))
  else
    Print(("Search %s in the auction house and buy %d."):format(name or ("item " .. id), qty))
  end
end

-- Follow every commodity purchase the game makes, whichever window started it:
-- quantity from the request, price from the game's quote, recorded when it succeeds.
if hooksecurefunc and AH then
  if AH.StartCommoditiesPurchase then
    pcall(hooksecurefunc, AH, "StartCommoditiesPurchase", function(id, qty) quote = { id = id, qty = qty } end)
  end
  if AH.ConfirmCommoditiesPurchase then
    pcall(hooksecurefunc, AH, "ConfirmCommoditiesPurchase", function(id, qty)
      if quote and quote.id == id then quote.qty, quote.confirmed = qty, true end
    end)
  end
end

local function OnPurchaseSucceeded()
  local q = quote
  quote = nil
  if not (me and q and q.confirmed and q.total and q.qty and q.qty > 0) then return end
  -- bought from a VENDOR step, and really under vendor price: it goes to a vendor, not back up
  local va, vp = vendorArm[q.id], VendorPrice(q.id)
  if va and GetTime() - va < ARMED and vp and q.total < q.qty * vp then
    vendorArm[q.id] = nil
    local name = ItemName(q.id) or ("item " .. q.id)
    local v = me.vendor[q.id]
    if not v then v = { name = name, qty = 0, cost = 0 }; me.vendor[q.id] = v end
    v.qty, v.cost, v.price = v.qty + q.qty, v.cost + q.total, vp
    Ledger("vendor buy", name, q.qty, -q.total)
    mailItems[q.id] = (mailItems[q.id] or 0) + q.qty
    skipDrop[q.id] = (skipDrop[q.id] or 0) + q.qty
    ladders[q.id], vend[q.id] = nil, nil
    if want and want.id == q.id then want = nil end
    Print(("|cff33ff99Bought|r %d x %s for %s. Collect it from the mailbox and sell it to any vendor for %s (%s profit)."):format(
      q.qty, name, Money(q.total), Money(q.qty * vp), Money(q.qty * vp - q.total)))
    Refresh()
    return
  end
  local a = armed[q.id]
  if not (me.pos[q.id] or (a and GetTime() - a < ARMED)) then return end   -- not a flip: your own shopping
  RecordBuy(q.id, q.qty, q.total)
  if want and want.id == q.id then want = nil end
  QueueSearch(q.id)
  Refresh()
end

-- The vendor run. Every NPC step you accept is kept (saved, so it survives leaving the auction
-- house and a /reload) until you buy it, drop it, or two hours pass. The accepted goods are
-- turned into a list of stops:
--   * which vendor for each good: of the vendors known to sell it in this city, the one that
--     covers the most accepted goods at once (fewer stops), the nearest on a tie;
--   * in which order: the shortest path from where you stand through every stop (every order
--     is tried up to 7 stops, nearest-next beyond that).
-- The first stop is marked on the map; buying there moves the mark to the next one.
-- World tour (a setting): the same run, with vendors anywhere in the world.
--   * goods no vendor of your capital sells come in, at the list price with no discount (your
--     standing with a far-off vendor's faction isn't known); a good your capital sells is still
--     bought there;
--   * which vendor, and in which order: stops are added one at a time, each where it lengthens
--     the path least for the profit it carries, on a path that starts where you stand and ends
--     at the auction house you left from;
--   * a stop outside your capital must carry a least profit (a setting), or its goods are left
--     out and the bag room goes to the others;
--   * accepted goods are kept six hours instead of two.
local function NpcKeep() return S and S.npcWorld == 1 and 21600 or 7200 end
local routeCache, routeMarked, routeUid
local spotMemo = {}                -- NPC id -> where it stands in the world

-- The city NPC runs stay in: the city of your faction you are in (Orgrimmar, Thunder Bluff,
-- Undercity; Stormwind, Ironforge, Darnassus). Outside all of them: the last one you were in,
-- and before any, your capital.
ns.CITIES = { Horde = { [1454] = true, [1456] = true, [1458] = true }, Alliance = { [1453] = true, [1455] = true, [1457] = true } }
function ns.HomeMap()
  local gt = GetTime()
  if ns.homeMap and gt - (ns.homeAt or 0) < 2 then return ns.homeMap end
  local alli = ns.faction == "Alliance"
  local set = ns.CITIES[alli and "Alliance" or "Horde"]
  local here = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if here and set[here] and me then me.homeMap = here end
  local home = me and me.homeMap
  if not (home and set[home]) then home = alli and 1453 or 1454 end
  if ns.faction then ns.homeMap, ns.homeAt = home, gt end
  return home
end

-- Two vendor lists are read as one:
--   * Crafter's Journal's (the addon itself when loaded, else the copy in VendorData.lua): about
--     a hundred profession materials, checked on Forever;
--   * VendorList.lua: every vendor good of MetaForge's database, which for vendors is the
--     Classic one (vmangos). Wide, but not checked on Forever.
-- The first wins wherever it has something to say. A good whose price comes only from the
-- second is "unconfirmed": it is offered (marked with a ?), and what you see when you open
-- the vendor replaces it - or strikes it off, or drops it from the run if it costs more there.
local dbMerged, dbBase
local function VendorDB()
  local D = type(CraftersJournal) == "table" and CraftersJournal.Data
  if not (type(D) == "table" and type(D.MatVendors) == "table" and type(D.NPCs) == "table") then D = ns.VendorData end
  local L = ns.VendorList
  if not (type(D) == "table" and type(L) == "table" and type(L.MatVendors) == "table") then return D end
  if dbMerged and dbBase == D then return dbMerged end
  local m = { NPCs = {}, MatVendors = {}, VendorPrices = {}, Unconfirmed = {}, Bundles = type(L.Bundles) == "table" and L.Bundles or {} }
  local DP = type(D.VendorPrices) == "table" and D.VendorPrices or {}
  for k, v in pairs(L.NPCs) do m.NPCs[k] = v end
  for k, v in pairs(D.NPCs) do m.NPCs[k] = v end
  for id, sellers in pairs(L.MatVendors) do
    m.MatVendors[id], m.VendorPrices[id], m.Unconfirmed[id] = sellers, L.VendorPrices[id], true
  end
  for id, sellers in pairs(D.MatVendors) do
    m.MatVendors[id] = sellers                    -- (who sells it: the Forever list)
    if DP[id] then m.VendorPrices[id], m.Unconfirmed[id] = DP[id], nil end
  end
  dbMerged, dbBase = m, D
  return m
end

-- What a vendor charges for this good, each, if one sells it without limit (nil if none does).
-- Either you have seen one do so, or the vendor list names one (anywhere, not just in your
-- capital; its list price less your discount). Limited-supply goods don't count.
function ns.VendorSold(id)
  -- (an unconfirmed good doesn't count: a Classic vendor price must not block a buy on Forever)
  local v = V and V[id]
  if v then return not v.limited and not v.unconf and v.p or nil end
  if ns.NOT_VENDOR[id] then return nil end
  local D = VendorDB()
  if not (type(D) == "table" and type(D.MatVendors) == "table" and D.MatVendors[id]) then return nil end
  if D.Unconfirmed and D.Unconfirmed[id] then return nil end
  local base = type(D.VendorPrices) == "table" and D.VendorPrices[id]
  return type(base) == "number" and base > 0 and base * (1 - S.npcDiscount / 100) or nil
end

-- The vendor a run in your home city is planned from. V[id] when it stands there; else, for
-- a good V[id] has in another city:
--   * the cheapest vendor of the home city you (or the shipped data) saw selling it without limit;
--   * else one the vendor list names there, at the list price (no discount assumed: your
--     standing there isn't known until you open it).
-- Remembered for ten seconds (ns.homeV), and forgotten whenever a vendor window is read.
function ns.HomeVendor(id)
  local v = V and V[id]
  local home = ns.HomeMap()
  if not v or v.map == home then return v end
  local gt = GetTime()
  if not ns.homeV or ns.homeVFor ~= home or gt - (ns.homeVAt or 0) > 10 then
    ns.homeV, ns.homeVFor, ns.homeVAt = {}, home, gt
  end
  local h = ns.homeV[id]
  if h ~= nil then return h or nil end
  h = false
  local seen = ns.Sellers(id)
  if seen then
    for npcID, s in pairs(seen) do
      if type(s) == "table" and not s.limited and s.map == home and s.x and s.y and s.p and (not h or s.p < h.p) then
        h = { p = s.p, stack = s.stack or 1, npc = s.npc, zone = s.zone, perBuy = s.perBuy, map = s.map, x = s.x, y = s.y,
          name = v.name, at = s.at, npcId = npcID }
      end
    end
  end
  if not h and not ns.NOT_VENDOR[id] then
    local D = VendorDB()
    local sellers = type(D) == "table" and type(D.MatVendors) == "table" and type(D.NPCs) == "table" and D.MatVendors[id]
    local base = sellers and type(D.VendorPrices) == "table" and D.VendorPrices[id]
    if type(sellers) == "table" and type(base) == "number" and base > 0 then
      local side, no = ns.faction == "Alliance" and "A" or "H", db.notSold and db.notSold[id]
      for _, npcID in ipairs(sellers) do
        local n = D.NPCs[npcID]
        if type(n) == "table" and (n[2] == side or n[2] == "") and n[3] == home and n[4] and n[5] and not (no and no[npcID]) then
          local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(home)
          h = { p = base, stack = D.Bundles and D.Bundles[id] or 1, npc = n[1], zone = (info and info.name) or "?",
            map = home, x = n[4], y = n[5], name = v.name, at = time(), seed = true, npcId = npcID,
            unconf = D.Unconfirmed and D.Unconfirmed[id] or nil }
          break
        end
      end
    end
  end
  ns.homeV[id] = h
  return h or nil
end

-- the vendor a run for this good is planned from: the home city's; on a world tour, failing
-- one there, the one known anywhere
function ns.RunVendor(id)
  return ns.HomeVendor(id) or (S.npcWorld == 1 and V and V[id]) or nil
end

-- a map position as yards in the world, so vendors on different maps can be compared
local function WorldPos(map, x, y)
  if not (map and x and y) then return nil end
  if C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D then
    local ok, cont, pos = pcall(C_Map.GetWorldPosFromMapPos, map, CreateVector2D(x, y))
    if ok and cont and pos and pos.GetXY then
      local wx, wy = pos:GetXY()
      if wx and wy then return { c = cont, x = wx, y = wy } end
    end
  end
  return { c = -map, x = x * 1000, y = y * 1000 }
end

local function Gap(a, b)
  if not (a and b) then return 5000 end
  if a.c ~= b.c then return 100000 end
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function PlayerSpot()
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  local pos = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
  if not (pos and pos.GetXY) then return nil, map end
  local x, y = pos:GetXY()
  return WorldPos(map, x, y), map
end

-- The NPC id of the vendor recorded for a good. Vendors you opened since this version carry
-- it; older records and shipped ones only have a name and the spot you stood on, so the id is
-- found from the vendor list: the nearest listed NPC on that map within about 20 yards,
-- looking first among those the list says sell this good. Remembered once found.
function ns.NpcIdOf(id, v)
  if v.npcId then return v.npcId end
  local D = VendorDB()
  if not (v.map and v.x and v.y and type(D) == "table" and type(D.NPCs) == "table") then return nil end
  local best, bestD
  local function try(npcID)
    local n = D.NPCs[npcID]
    if type(n) == "table" and n[3] == v.map and n[4] and n[5] then
      local d = math.abs(n[4] - v.x) + math.abs(n[5] - v.y)
      if d < 0.02 and (not bestD or d < bestD) then best, bestD = npcID, d end
    end
  end
  local sellers = type(D.MatVendors) == "table" and D.MatVendors[id]
  if type(sellers) == "table" then
    for _, npcID in ipairs(sellers) do try(npcID) end
  end
  if not best then
    for npcID in pairs(D.NPCs) do try(npcID) end
  end
  v.npcId = best
  return best
end

local function BuildRoute(arm)
  local now = time()
  local world = S.npcWorld == 1
  if not arm then
    arm = npcArm
    for id, a in pairs(npcArm) do
      local av = V and ns.RunVendor(id)
      if type(a) ~= "table" or not a.plan or now - (a.t or 0) > NpcKeep()
        or (not world and (av and av.map or a.map) ~= ns.HomeMap())
        or ns.NOT_VENDOR[id] or not av then npcArm[id] = nil end   -- (no vendor known for it any more: struck off)
    end
  end
  local spot, here = PlayerSpot()
  local home = world and me and type(me.ahSpot) == "table" and me.ahSpot or nil
  local D = VendorDB()
  local side = ns.faction == "Alliance" and "A" or "H"
  local cands, goods = {}, {}
  local function cand(npc, npcId, zone, map, x, y, id)
    -- by NPC id, not by name: the same vendor can be known under its name in two languages
    -- (seen on a French client, listed in English), and must still be one stop
    local key = npcId or npc or "?"
    local c = cands[key]
    if not c then
      if not zone and map and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(map)
        zone = info and info.name
      end
      local sp = npcId and spotMemo[npcId]
      if not sp then
        sp = WorldPos(map, x, y)
        if npcId then spotMemo[npcId] = sp end
      end
      c = { npc = npc, npcId = npcId, zone = zone, map = map, x = x, y = y, sells = {}, spot = sp }
      cands[key] = c
    end
    c.sells[id] = true
  end
  for id, a in pairs(arm) do
    goods[#goods + 1] = id
    local v = V and ns.RunVendor(id)
    if v then cand(v.npc, ns.NpcIdOf(id, v), v.zone, v.map, v.x, v.y, id)
    else cand(a.npc, a.npcId, a.zone, a.map, a.x, a.y, id) end
    -- other vendors the list names for it: those of your capital; on a world tour, for a good
    -- your capital doesn't sell, those anywhere (all at the same list price)
    local far = world and ((v and v.map) or a.map) ~= ns.HomeMap()
    local no = db.notSold and db.notSold[id]
    local sellers = D and D.MatVendors and D.MatVendors[id]
    if type(sellers) == "table" then
      for _, npcID in ipairs(sellers) do
        local n = D.NPCs[npcID]
        if type(n) == "table" and (n[2] == side or n[2] == "") and n[3] and (far or n[3] == ns.HomeMap()) and n[4] and n[5]
          and not (no and no[npcID]) then
          cand(n[1], npcID, nil, n[3], n[4], n[5], id)
        end
      end
    end
    -- and every vendor you (or the shipped data) saw selling it without limit, at the price the
    -- run was planned on or within 2% of it
    local seen = v and ns.Sellers(id)
    if seen then
      for npcID, s in pairs(seen) do
        if type(s) == "table" and not s.limited and s.map and s.x and s.y and (world or s.map == ns.HomeMap())
          and (s.p or math.huge) <= v.p * 1.02 then
          cand(s.npc, npcID, s.zone, s.map, s.x, s.y, id)
        end
      end
    end
  end
  -- fewest stops: keep taking the vendor that covers the most goods still without one
  local left, nleft, stops = {}, #goods, {}
  for _, id in ipairs(goods) do left[id] = true end
  while nleft > 0 do
    local best, bestN, bestD, bestAt
    for _, c in pairs(cands) do
      local n, worth = 0, 0
      for id in pairs(c.sells) do
        if left[id] then n, worth = n + 1, worth + math.max(1, arm[id].plan.profit or 1) end
      end
      if n > 0 and world then
        -- world tour: the yards this vendor adds to the path, at the place in it where it adds
        -- the fewest, for each copper of profit it carries (bestN: that ratio, lowest wins)
        local add, at = math.huge, 1
        for k = 1, #stops + 1 do
          local prev = k > 1 and stops[k - 1].spot or spot
          local nxt = stops[k] and stops[k].spot or home
          local d = ((prev or k > 1) and Gap(prev, c.spot) or 0)
          if nxt then d = d + Gap(c.spot, nxt) - ((prev or k > 1) and Gap(prev, nxt) or 0) end
          if d < add then add, at = d, k end
        end
        local score = (add + 30) / worth
        if not best or score < bestN then best, bestN, bestAt = c, score, at end
      elseif n > 0 then
        local d = Gap(spot, c.spot)
        if not best or n > bestN or (n == bestN and d < bestD) then best, bestN, bestD = c, n, d end
      end
    end
    if not best then break end
    local stop = { npc = best.npc, npcId = best.npcId, zone = best.zone, map = best.map, x = best.x, y = best.y,
      spot = best.spot, goods = {}, profit = 0 }
    for id in pairs(best.sells) do
      if left[id] then
        left[id], nleft = nil, nleft - 1
        local a = arm[id]
        stop.goods[#stop.goods + 1] = { id = id, units = a.plan.units, cost = a.plan.cost,
          name = (ItemName(id) or a.name or "?") .. (V and (ns.RunVendor(id) or {}).unconf and " |cffff9933?|r" or "") }
        stop.profit = stop.profit + (a.plan.profit or 0)
      end
    end
    table.sort(stop.goods, function(x, y) return x.id < y.id end)
    table.insert(stops, bestAt or (#stops + 1), stop)
  end
  -- shortest path through the stops, from where you stand (a world tour: and back to the
  -- auction house; past 7 stops it keeps the order they were slotted in)
  local n = #stops
  if n < 2 or (world and n > 7) then return stops end
  local order = {}
  if n <= 7 then
    local bestLen, perm, used = math.huge, {}, {}
    local function go(k, last, len)
      if len >= bestLen then return end
      if k > n then
        if home then len = len + Gap(last, home) end
        if len >= bestLen then return end
        bestLen = len
        for i = 1, n do order[i] = perm[i] end
        return
      end
      for i = 1, n do
        if not used[i] then
          used[i], perm[k] = true, i
          go(k + 1, stops[i].spot, len + ((last or k > 1) and Gap(last, stops[i].spot) or 0))
          used[i] = false
        end
      end
    end
    go(1, spot, 0)
  else
    local used, last = {}, spot
    for k = 1, n do
      local pick, pickD
      for i = 1, n do
        if not used[i] then
          local d = Gap(last, stops[i].spot)
          if not pick or d < pickD then pick, pickD = i, d end
        end
      end
      used[pick], order[k], last = true, pick, stops[pick].spot
    end
  end
  local out = {}
  for k = 1, n do out[k] = stops[order[k] or k] end
  return out
end

local function StopLine(stop)
  local parts = {}
  for _, g in ipairs(stop.goods) do parts[#parts + 1] = ("%d x %s"):format(g.units, g.name) end
  return ("%s in %s%s: %s"):format(stop.npc or "the vendor", stop.zone or "?",
    stop.x and (" (%.1f, %.1f)"):format(stop.x * 100, stop.y * 100) or "", table.concat(parts, ", "))
end

-- Mark a stop: Crafter's Journal's marking when it is loaded and knows the vendor (Shortest
-- Path's route if installed, else TomTom, else the map pin), else TomTom, else the map pin.
local function MarkStop(stop)
  local how
  if routeUid and TomTom and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, routeUid) end
  routeUid = nil
  local WP = type(CraftersJournal) == "table" and CraftersJournal.Waypoints
  if stop.npcId and type(WP) == "table" and type(WP.Mark) == "function" then
    local ok, res = pcall(WP.Mark, stop.npcId, true)
    if ok and res then how = "the route is marked (Crafter's Journal)" end
  end
  if not how and stop.map and stop.x and stop.y then
    if TomTom and TomTom.AddWaypoint then
      local ok, uid = pcall(TomTom.AddWaypoint, TomTom, stop.map, stop.x, stop.y, { title = "QuickFlip: " .. (stop.npc or "vendor"), from = "QuickFlip" })
      if ok then how, routeUid = "TomTom is pointing the way", uid end
    end
    if not how and C_Map and C_Map.SetUserWaypoint and UiMapPoint then
      local ok = pcall(function()
        C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(stop.map, stop.x, stop.y))
        if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
      end)
      if ok then how = "a pin is on your map" end
    end
  end
  Print(("|cffcc99ffNext stop:|r %s%s"):format(StopLine(stop), how and ("  -  " .. how) or ""))
end

-- the set of accepted goods changed (or you bought some): plan again, mark the first stop
local function RouteChanged(quiet)
  local had = routeCache and #routeCache or 0
  routeCache = BuildRoute()
  local first = routeCache[1]
  local key = first and ((first.npc or "?") .. "#" .. #first.goods)
  if first and key ~= routeMarked then MarkStop(first) end
  if not first and had > 0 and not quiet then
    if routeUid and TomTom and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, routeUid) end
    routeUid = nil
    Print("|cff33ff99Vendor run done.|r Go to the auction house: the Post missions are waiting.")
  end
  routeMarked = key
  if ns.PaintRoute then Guard("vendor run panel", ns.PaintRoute) end
  Refresh()
end

function ns.NpcRoute()
  if not routeCache then routeCache = BuildRoute() end
  return routeCache
end

-- the button of an NPC step: accept it into the vendor run, or drop it again
function ns.Route(run)
  if npcArm[run.id] then
    npcArm[run.id] = nil
  elseif run.plan then
    local plan = ns.FitPlan(run.id, run.v, run.plan)
    if not plan then
      Print(("|cffff6060Not added:|r no bag room or gold left for %s after the rest of your vendor run."):format(run.name))
      return
    end
    if plan.cut then
      Print(("%s: cut to %d (was %d) to fit the bag room and gold you have left."):format(run.name, plan.units, run.plan.units))
    end
    ns.Arm(run, plan)
    -- one trip per vendor: every other offer this vendor sells comes along, best profit per
    -- bag slot first, each as big as the bag room and gold still allow
    local same = {}
    for _, r in ipairs(npcRuns) do
      if r.id ~= run.id and r.plan and not npcArm[r.id] and r.v.npc and r.v.npc == run.v.npc then same[#same + 1] = r end
    end
    table.sort(same, function(a, b)
      return a.plan.profit / math.max(1, a.plan.slots or 1) > b.plan.profit / math.max(1, b.plan.slots or 1)
    end)
    local added = {}
    for _, r in ipairs(same) do
      local fit = ns.FitPlan(r.id, r.v, r.plan)
      if fit and fit.profit >= S.minProfit * 100 then
        ns.Arm(r, fit)
        added[#added + 1] = ("%d x %s"):format(fit.units, r.name)
      end
    end
    if #added > 0 then
      Print(("Also added from %s, same trip: %s."):format(run.v.npc, table.concat(added, ", ")))
    end
    local wait = ns.NpcPending()
    if #wait > 0 then
      Print(("|cffffcc00Wait before you leave:|r %d more vendor goods are still being checked (%s)."):format(#wait, table.concat(wait, ", ", 1, math.min(#wait, 4))))
    end
  end
  RouteChanged(true)
end

-- Vendor goods that look worth a run but whose listings haven't been read yet, so they have no
-- step so far. Leaving for the vendor now means a second trip when they show up.
function ns.NpcPending()
  local out, gt = {}, GetTime()
  for _, r in ipairs(npcRuns) do
    -- (a good whose read went unanswered after every retry isn't waited for)
    if not r.plan and not npcArm[r.id] and not (noRead[r.id] and gt - noRead[r.id] < 120) then out[#out + 1] = r.name end
  end
  return out
end

function ns.Arm(run, plan)
  local v = run.v
  ns.bestCache = nil
  if ahOpen and me then me.ahSpot = PlayerSpot() or me.ahSpot end   -- (where a world tour ends)
  npcArm[run.id] = { t = time(), name = run.name, npc = v.npc, npcId = v.npcId, zone = v.zone, map = v.map, x = v.x, y = v.y,
    plan = { units = plan.units, cost = plan.cost, target = plan.target, profit = plan.profit, slots = plan.slots, secs = plan.secs } }
end

-- The most profit your free bag slots (and gold) can carry: take the offers in order of profit
-- per bag slot, each as big as still fits, the last one cut down to the room that remains.
function ns.BestSet()
  local c = {}
  -- Nothing while the first scan since you opened the auction house is running: which goods
  -- qualify isn't known yet. After that, a vendor is left out for as long as one of its goods
  -- is still waiting to have its listings read (unless that read keeps going unanswered).
  if not (stats.lastPass and stats.openedAt and stats.lastPass >= stats.openedAt) then return c, 0, 0, 0 end
  local busy, gt = {}, GetTime()
  for _, r in ipairs(npcRuns) do
    if not r.plan and not npcArm[r.id] and not (noRead[r.id] and gt - noRead[r.id] < 120) then busy[r.v.npc or "?"] = true end
  end
  for _, r in ipairs(npcRuns) do
    if r.plan and not npcArm[r.id] and not busy[r.v.npc or "?"] then c[#c + 1] = r end
  end
  table.sort(c, function(a, b)
    return a.plan.profit / math.max(1, a.plan.slots or 1) > b.plan.profit / math.max(1, b.plan.slots or 1)
  end)
  local world = S.npcWorld == 1
  local bc = ns.bestCache
  if world and bc and gt - bc.t < 10 and bc.n == #c then return bc.out, bc.profit, bc.slots, bc.gold end
  -- World tour: the pick is routed, and a stop outside your capital that carries less profit
  -- than the setting asks is struck out with its goods; then the pick is made again, so the bag
  -- room they held goes to the next best goods. (Goods already accepted count towards a stop.)
  local skip = {}
  local out, usedSlots, usedGold, profit
  for _ = 1, 5 do
    out, usedSlots, usedGold, profit = {}, 0, 0, 0
    for _, r in ipairs(c) do
      local fit = not skip[r.id] and ns.FitPlan(r.id, r.v, r.plan, usedSlots, usedGold)
      if fit and fit.profit >= S.minProfit * 100 then
        out[#out + 1] = { run = r, plan = fit }
        usedSlots, usedGold, profit = usedSlots + fit.slots, usedGold + fit.cost, profit + fit.profit
      end
    end
    if not world or #out == 0 then break end
    local trial, struck = {}, false
    for id, a in pairs(npcArm) do
      if type(a) == "table" and a.plan then trial[id] = a end
    end
    for _, e in ipairs(out) do
      local v = e.run.v
      trial[e.run.id] = { name = e.run.name, npc = v.npc, npcId = v.npcId, zone = v.zone, map = v.map, x = v.x, y = v.y, plan = e.plan }
    end
    for _, stop in ipairs(BuildRoute(trial)) do
      if stop.map ~= ns.HomeMap() and stop.profit < S.tourStop * 100 then
        for _, g in ipairs(stop.goods) do
          if not npcArm[g.id] then skip[g.id], struck = true, true end
        end
      end
    end
    if not struck then break end
  end
  if world then ns.bestCache = { t = gt, n = #c, out = out, profit = profit, slots = usedSlots, gold = usedGold } end
  return out, profit, usedSlots, usedGold
end

function ns.AcceptBest()
  local set = ns.BestSet()
  for _, e in ipairs(set) do ns.Arm(e.run, e.plan) end
  RouteChanged(true)
end

function ns.MarkStopAt(i)
  local stop = ns.NpcRoute()[i]
  if stop then MarkStop(stop) end
end

function ns.DropStop(i)
  local stop = ns.NpcRoute()[i]
  if not stop then return end
  for _, g in ipairs(stop.goods) do npcArm[g.id] = nil end
  RouteChanged(true)
end

function ns.ClearRoute()
  wipe(npcArm)
  ns.bestCache = nil
  RouteChanged(true)
end

-- Crafter's Journal ships a table of who sells each profession material on Forever, where they
-- stand, and the list price. When that addon is loaded its data is readable from here, so the
-- vendor goods don't have to be learned one vendor at a time. For each good the vendor kept is
-- one of your faction: in the city you are in if there is one, else in your capital, else the
-- first listed. The price is the list price less your discount (a setting), and the entry is
-- marked as taken from there: opening the vendor yourself replaces it with what you are shown.
ns.NOT_VENDOR = { [4371] = true }      -- Bronze Tube
local function SeedVendors(faction)
  local D = VendorDB()
  if not (V and type(D) == "table" and type(D.MatVendors) == "table" and type(D.NPCs) == "table"
    and type(D.VendorPrices) == "table") then return 0 end
  local side = faction == "Alliance" and "A" or "H"
  local capital = side == "H" and 1454 or 1453
  local n = 0
  -- an earlier pick from the list for a good the list no longer has, or that is struck off
  for id, old in pairs(V) do
    if old.seed and (ns.NOT_VENDOR[id] or not D.MatVendors[id]) then V[id] = nil end
  end
  for id, sellers in pairs(D.MatVendors) do
    local base, old = D.VendorPrices[id], V[id]
    -- on the vendor lists, but only ever in limited supply (usually sold out): never a run
    if ns.NOT_VENDOR[id] then
      base = nil
      if old and old.seed then V[id] = nil end
    end
    if type(base) == "number" and base > 0 and type(sellers) == "table" and (not old or old.seed) then
      local best, rank, bestID
      for _, npcID in ipairs(sellers) do
        local npc = D.NPCs[npcID]
        local no = db.notSold and db.notSold[id]
        if type(npc) == "table" and (npc[2] == side or npc[2] == "") and not (no and no[npcID]) then
          -- only vendors in your capital: an NPC run never leaves the city of the auction house
          -- (a world tour does: for a good your capital doesn't sell, a vendor elsewhere)
          -- (and a good only another city of your faction sells: offered when you are there)
          local r = (npc[3] == capital and 3) or (ns.CITIES[faction == "Alliance" and "Alliance" or "Horde"][npc[3]] and npc[4] and npc[5] and 2)
            or (S.npcWorld == 1 and npc[3] and npc[4] and npc[5] and 1) or nil
          if r and (not rank or r > rank) then best, rank, bestID = npc, r, npcID end
        end
      end
      if best then
        local info = C_Map and C_Map.GetMapInfo and best[3] and C_Map.GetMapInfo(best[3])
        -- (the discount is your standing in your capital: elsewhere the list price is assumed)
        -- (stack: how many one purchase gives, for the goods sold several at a time)
        V[id] = { p = rank == 3 and base * (1 - S.npcDiscount / 100) or base, stack = D.Bundles and D.Bundles[id] or 1,
          npc = best[1], zone = (info and info.name) or "?",
          map = best[3], x = best[4], y = best[5], name = ItemName(id), at = time(), seed = true, npcId = bestID,
          unconf = D.Unconfirmed and D.Unconfirmed[id] or nil }
        n = n + 1
      elseif old then
        V[id] = nil                               -- an earlier pick outside the capital
      end
    end
  end
  return n
end
ns.SeedVendors = SeedVendors

-- Every vendor you open is remembered: what it sells, at what price (the price you are shown,
-- discount included), whether its stock is limited, and where it stands.
--   * V[id] is the vendor a run is planned from: one with unlimited stock before a limited one,
--     then the cheapest;
--   * db.sellers[faction][id][npc id] keeps every vendor seen selling the good, so the route can
--     go to whichever of them is on the way (at the same price). A vendor that no longer has
--     the good when you open it again is taken off.
local saidBuyHere, herePrice = {}, {}
function ns.Sellers(id)
  local all = db and db.sellers and ns.faction and db.sellers[ns.faction]
  return all and all[id]
end
local function LearnVendor(final)
  if not (V and GetMerchantNumItems and GetMerchantItemID) then return end
  local npc = (UnitName and UnitName("npc")) or "a vendor"
  local zone = (GetSubZoneText and GetSubZoneText() ~= "" and GetSubZoneText()) or (GetZoneText and GetZoneText()) or "?"
  local map, x, y
  if C_Map and C_Map.GetBestMapForUnit then
    map = C_Map.GetBestMapForUnit("player")
    local pos = map and C_Map.GetPlayerMapPosition(map, "player")
    if pos and pos.GetXY then x, y = pos:GetXY() end
  end
  local npcGuid = UnitGUID and UnitGUID("npc")
  local npcHere = npcGuid and tonumber((select(6, strsplit("-", npcGuid))))
  local here, repriced = {}, false
  for i = 1, GetMerchantNumItems() do
    local id = GetMerchantItemID(i)
    local price, stack, avail, extended, name
    local info = C_MerchantFrame and C_MerchantFrame.GetItemInfo and C_MerchantFrame.GetItemInfo(i)
    if info then name, price, stack, avail, extended = info.name, info.price, info.stackCount, info.numAvailable, info.hasExtendedCost
    elseif GetMerchantItemInfo then local _; name, _, price, stack, avail, _, _, extended = GetMerchantItemInfo(i) end
    if id and price and price > 0 and not extended then
      local each = price / math.max(1, stack or 1)
      herePrice[id] = each
      local old = V[id]
      local lim = (avail and avail >= 0) or nil
      local perBuy = GetMerchantItemMaxStack and GetMerchantItemMaxStack(i) or nil
      -- A run planned on a list price, and the vendor asks more: the plan is re-costed, or the
      -- good dropped if what it should sell for no longer leaves the margin.
      -- (planned on: what the plan costs each. Checked when that price was a list price, or
      -- came from a vendor of another city.)
      local a = npcArm[id]
      local was = a and a.plan and (a.plan.units or 0) > 0 and a.plan.cost / a.plan.units
      if was and (not old or old.seed or old.map ~= map) and each > was * 1.02 then
        if lim or (a.plan.target or 0) * (1 - S.cut / 100) < each * (1 + S.npcMargin / 100) then
          npcArm[id], repriced = nil, true
          Print(("|cffff6060%s costs %s here|r%s, not the %s your run was planned on: no longer worth it, dropped from your run."):format(
            name or ItemName(id) or "That good", Money(each), lim and " and is in limited stock" or "", Money(was)))
        else
          a.plan.cost, repriced = a.plan.units * each, true
          a.plan.profit = math.max(0, (a.plan.profit or 0) - a.plan.units * (each - was))
        end
      end
      if not old or old.seed or old.npc == npc or (old.limited and not lim) or (each <= old.p and (old.limited or not lim)) then
        V[id] = { p = each, stack = stack or 1, limited = lim, npc = npc, zone = zone, perBuy = perBuy,
          map = map, x = x, y = y, name = name or ItemName(id), at = time(), npcId = npcHere }
      end
      if npcHere and ns.faction then
        db.sellers = db.sellers or {}
        local all = db.sellers[ns.faction]
        if not all then all = {}; db.sellers[ns.faction] = all end
        all[id] = all[id] or {}
        all[id][npcHere] = { p = each, stack = stack or 1, limited = lim, npc = npc, zone = zone, perBuy = perBuy,
          map = map, x = x, y = y, at = time() }
      end
      here[id] = true
    end
  end
  -- The vendor list that ships with the addon is sometimes wrong: it names this vendor for a
  -- good that isn't in the window. Once the window has had time to fill (the last look after
  -- opening), such a good is struck off for this vendor for good, dropped from your vendor run,
  -- and given to another vendor of your capital if the list knows one.
  local guid = final and UnitGUID and UnitGUID("npc")
  local hereId = guid and tonumber((select(6, strsplit("-", guid))))
  local unfiltered = not GetMerchantFilter or not LE_LOOT_FILTER_ALL or GetMerchantFilter() == LE_LOOT_FILTER_ALL
  if hereId and unfiltered and GetMerchantNumItems() > 0 then
    local all = db.sellers and ns.faction and db.sellers[ns.faction]
    if all then
      for id, by in pairs(all) do
        if by[hereId] and not here[id] then by[hereId] = nil end
      end
    end
    local gone
    -- (the same for a vendor of the city you are in, named by the list while V[id] is elsewhere)
    for id in pairs(npcArm) do
      local hv = ns.homeV and ns.homeV[id]
      if hv and hv.seed and hv.npcId == hereId and not here[id] then
        db.notSold = db.notSold or {}
        db.notSold[id] = db.notSold[id] or {}
        db.notSold[id][hereId] = true
        ns.homeV[id] = nil
        gone = true
        if not ns.RunVendor(id) then
          npcArm[id] = nil
          Print(("|cffff6060%s is not sold here|r, whatever the vendor list said. Dropped from your run; this vendor won't be named for it again."):format(
            ItemName(id) or hv.name or "That good"))
        end
      end
    end
    for id, v in pairs(V) do
      if v.seed and v.npcId == hereId and not here[id] then
        db.notSold = db.notSold or {}
        db.notSold[id] = db.notSold[id] or {}
        db.notSold[id][hereId] = true
        V[id] = nil
        if npcArm[id] then
          npcArm[id] = nil
          Print(("|cffff6060%s is not sold here|r, whatever the vendor list said. Dropped from your run; this vendor won't be named for it again."):format(
            ItemName(id) or v.name or "That good"))
        end
        gone = true
      end
    end
    if gone then
      ns.homeV = nil
      SeedVendors(ns.faction)
      routeCache = nil
      Refresh()
    end
  end
  ns.homeV = nil                                  -- (what was just read here counts from now on)
  if repriced then
    routeCache = nil
    Refresh()
  end
  -- standing at a vendor you asked a route to: say what to buy
  for id, a in pairs(npcArm) do
    if here[id] and time() - a.t < NpcKeep() and a.plan and not saidBuyHere[id] then
      saidBuyHere[id] = true
      Print(("|cffcc99ffBuy here:|r %d x %s (%s): the QuickFlip button above this window buys them. Booked when you close it."):format(
        a.plan.units, ItemName(id) or V[id].name or "?", Money(a.plan.cost)))
    end
  end
end

-- What you bought from the vendor of an NPC step becomes a flip, at the vendor's price.
local function RecordNpcBuy(id, qty)
  local v, a = ns.RunVendor(id) or V[id], npcArm[id]
  if not (v and a) then return end
  ns.RolloverPos(id)
  local each = herePrice[id] or v.p
  local name, cost = ItemName(id) or v.name or ("item " .. id), qty * each
  local p = me.pos[id]
  if not p then
    p = { name = name, units = 0, cost = 0, sold = 0, proceeds = 0, depPaid = 0, depBack = 0, at = time() }
    me.pos[id] = p
  end
  p.units, p.cost, p.last, p.kind = p.units + qty, p.cost + cost, time(), "npc"
  p.target = math.max(a.plan and a.plan.target or 0, Target(p.cost / p.units))
  p.yolo, p.wall = nil, nil
  me.boughtNames[name] = each
  Ledger("buy (npc)", name, qty, -cost, nil, each)
  npcArm[id] = nil
  Print(("|cff33ff99Bought|r %d x %s from %s for %s. Post it at %s each."):format(qty, name, v.npc or "the vendor", Money(cost), Money(p.target)))
end

-- At the vendor of an NPC step, a button above the vendor window buys the whole planned
-- quantity with one click. It buys one purchase at a time and waits for each to land in your
-- bags before the next, counting what you actually hold, so a slow answer from the game can
-- never make it buy twice. It stops when the quantity is reached, the vendor window closes,
-- your gold runs out, or nothing arrives (bags full, vendor out of stock).
local npcBuy, npcButton
local UpdateNpcButton

local function MerchantIndex(id)
  for i = 1, (GetMerchantNumItems and GetMerchantNumItems() or 0) do
    if GetMerchantItemID(i) == id then return i end
  end
end

-- goods of an NPC step this vendor sells, and how many are still to buy
local function NpcWanted()
  local out = {}
  if not merchantSnap then return out end
  for id, a in pairs(npcArm) do
    if a.plan and not a.done and time() - a.t < NpcKeep() and MerchantIndex(id) then
      local need = a.plan.units - (BagCount(id) - (merchantSnap[id] or BagCount(id)))
      if need > 0 then out[#out + 1] = { id = id, need = need, name = ItemName(id) or (V[id] and V[id].name) or "?" } end
    end
  end
  table.sort(out, function(x, y) return x.id < y.id end)
  return out
end

-- Buying, the way Crafter's Journal does it: the whole quantity is cut into purchases up
-- front and they are sent one after another at a fixed pace, without waiting for each to land
-- in the bags (waiting is what made this slow). The purchases add up to exactly what is
-- needed, so nothing can be bought twice. After the last one, a check waits for everything to
-- arrive; if some never does (bags full, vendor out), it says so and buys nothing more by
-- itself: the button then shows what is still missing and one click asks for it.
--   * sold one by one: up to the vendor's maximum per purchase;
--   * sold in bundles: one bundle per purchase, or - only where this client has been seen to
--     count the quantity in units (20 asked, 20 received) - as many bundles as the vendor
--     hands over at once.
local BUY_GAP, BUY_WAITS = 0.35, 8

local function NpcQueue()
  local queue, money = {}, GetMoney()
  for _, w in ipairs(NpcWanted()) do
    local i = MerchantIndex(w.id)
    local info = C_MerchantFrame and C_MerchantFrame.GetItemInfo and C_MerchantFrame.GetItemInfo(i)
    local batch = math.max(1, (info and info.stackCount) or (V[w.id] and V[w.id].stack) or 1)
    local price = (info and info.price) or 0
    local most = math.max((GetMerchantItemMaxStack and GetMerchantItemMaxStack(i)) or batch, batch)
    local qty = w.need - w.need % batch
    if price > 0 then
      qty = math.min(qty, math.floor(money / price) * batch)
      money = money - qty / batch * price
    end
    if qty <= 0 then
      if w.need < batch then npcArm[w.id].done = true end   -- less than one bundle left: close enough
    else
      local per = most
      if batch > 1 then per = db.bundleRatio == 1 and math.max(batch, most - most % batch) or batch end
      local target = BagCount(w.id) + qty
      while qty > 0 do
        local n = math.min(qty, per)
        queue[#queue + 1] = { id = w.id, n = n, batch = batch }
        qty = qty - n
      end
      queue[#queue + 1] = { id = w.id, check = target, name = w.name, multi = batch > 1 and per > batch }
    end
  end
  return queue
end

local function NpcPump()
  local b = npcBuy
  if not b then return end
  local q = table.remove(b.queue, 1)
  if not q or not merchantSnap then
    npcBuy = nil
    if merchantSnap and not b.short then Print("|cff33ff99Vendor purchase complete.|r Close the window to book it.") end
    UpdateNpcButton()
    return
  end
  local delay = BUY_GAP
  if q.check then
    local have = BagCount(q.id)
    local short = q.check - have
    delay = 0.05
    if short > 0 and (q.waits or 0) < BUY_WAITS then
      q.waits = (q.waits or 0) + 1
      b.queue[#b.queue + 1] = q                   -- at the back: the other goods go on meanwhile
      delay = #b.queue > 1 and BUY_GAP or 1.0
    elseif short > 0 then
      b.short = true
      Print(("|cffff6060%d x %s did not arrive|r (bags full, or the vendor is out). The button buys the rest if you click it again."):format(short, q.name or "?"))
    elseif short < 0 and q.multi then
      db.bundleRatio = nil                        -- more came than asked: back to one bundle per purchase
    end
  else
    local i = MerchantIndex(q.id)
    if i then
      if q.batch > 1 and q.n == q.batch then BuyMerchantItem(i) else BuyMerchantItem(i, q.n) end
    end
  end
  UpdateNpcButton()
  C_Timer.After(delay, function() Guard("vendor purchase", NpcPump) end)
end

function UpdateNpcButton()
  local list = NpcWanted()
  if #list == 0 and not npcBuy then
    if npcButton then npcButton:Hide() end
    return
  end
  if not npcButton then
    npcButton = CreateFrame("Button", nil, UIParent, "UIPanelButtonTemplate")
    npcButton:SetSize(340, 30)
    npcButton:SetFrameStrata("DIALOG")
    npcButton:SetScript("OnClick", function()
      if npcBuy then return end
      local queue = NpcQueue()
      if #queue == 0 then UpdateNpcButton() return end
      npcBuy = { queue = queue }
      Guard("vendor purchase", NpcPump)
    end)
  end
  if npcBuy then
    npcButton:SetText(list[1] and ("QuickFlip: buying %s, %d to go..."):format(list[1].name, list[1].need) or "QuickFlip: waiting for the last ones...")
  else
    npcButton:SetText(("QuickFlip: buy %d x %s%s"):format(list[1].need, list[1].name,
      #list > 1 and (" (+%d more)"):format(#list - 1) or ""))
  end
  npcButton:ClearAllPoints()
  if MerchantFrame and MerchantFrame:IsVisible() then
    npcButton:SetPoint("BOTTOMLEFT", MerchantFrame, "TOPLEFT", 4, 2)
  else
    npcButton:SetPoint("TOP", UIParent, "TOP", 0, -120)   -- another addon draws the vendor window
  end
  npcButton:Show()
end

-- Vendor sales: compare your bags before and after the merchant window. Whatever left of a
-- good bought under vendor price was sold there, at the vendor's price.
local function MerchantOpened()
  merchantSnap = {}
  for id in pairs(me.vendor) do merchantSnap[id] = BagCount(id) end
  for id in pairs(me.pos) do merchantSnap[id] = merchantSnap[id] or BagCount(id) end
  for id in pairs(npcArm) do merchantSnap[id] = merchantSnap[id] or BagCount(id) end
  wipe(saidBuyHere)
  wipe(herePrice)
  Guard("learning a vendor", LearnVendor)
  Guard("vendor button", UpdateNpcButton)
  -- the vendor's list is often not filled in yet at this instant: look again shortly after
  local snap = merchantSnap
  for _, d in ipairs({ 0.3, 1, 2.5 }) do
    C_Timer.After(d, function()
      if merchantSnap ~= snap then return end
      Guard("learning a vendor", LearnVendor, d > 2)
      Guard("vendor button", UpdateNpcButton)
    end)
  end
end

local function MerchantUpdated()
  if not merchantSnap then return end
  LearnVendor()
  UpdateNpcButton()
end

local function MerchantClosed()
  local snap = merchantSnap
  merchantSnap = nil
  npcBuy = nil
  if npcButton then npcButton:Hide() end
  if not snap then return end
  local bought
  for id, before in pairs(snap) do
    -- more of an NPC-step good than before: you bought it here
    local gained = BagCount(id) - before
    local a = npcArm[id]
    if gained > 0 and a and time() - a.t < NpcKeep() then RecordNpcBuy(id, gained); bought = true end
    local v = me.vendor[id]
    local n = v and math.min(before - BagCount(id), v.qty) or 0
    if n > 0 then
      local gold, cost = n * v.price, v.cost * n / v.qty
      Ledger("vendor sale", v.name, n, gold, gold - cost)
      me.vstats.sold, me.vstats.made = me.vstats.sold + n, me.vstats.made + (gold - cost)
      Print(("|cff33ff99Sold to the vendor|r %d x %s for %s: +%s profit."):format(n, v.name, Money(gold), Money(gold - cost)))
      v.qty, v.cost = v.qty - n, v.cost - cost
      if v.qty <= 0 then me.vendor[id] = nil end
    end
    -- flip stock sold to the vendor (an exit when the vendor paid more than the auction):
    -- booked as a sale at the vendor's price, so the units stop showing as missing
    local p = me.pos[id]
    local left = before - BagCount(id) - n
    if p and left > 0 then
      local m = math.min(left, p.units - p.sold)
      local vp = VendorPrice(id) or 0
      if m > 0 then
        local gold, avg = m * vp, p.cost / p.units
        p.sold, p.proceeds, p.lastSale = p.sold + m, p.proceeds + gold, time()
        Ledger("sale to vendor", p.name, m, gold, gold - avg * m, vp, time())
        Print(("|cff33ff99Sold to the vendor|r %d x %s for %s: %s%s."):format(m, p.name, Money(gold),
          gold - avg * m >= 0 and "+" or "", Money(gold - avg * m)))
        if p.sold >= p.units then ClosePosition(id) end
      end
    end
  end
  if bought or (routeCache and #routeCache > 0) then RouteChanged() end
  Refresh()
end

---------------------------------------------------------------- posting
local wantOwned = false

local function PostFailed(p, why)
  if posting ~= p then return end
  posting = nil
  Print(("|cffff6060Not posted:|r %s - %s. Nothing was logged."):format(p.name, why))
  Refresh()
end

local function SendPost(p)
  p.at = GetTime()
  local ok, needsConfirm = pcall(AH.PostCommodity, p.loc, p.dur, p.qty, p.price)
  if not ok then PostFailed(p, tostring(needsConfirm)) return end
  if needsConfirm and AH.ConfirmPostCommodity then pcall(AH.ConfirmPostCommodity, p.loc, p.dur, p.qty, p.price) end
  C_Timer.After(8, function() PostFailed(p, "the auction house didn't confirm it") end)
  Refresh()
end

function ns.Post(row)
  if not ahOpen then Print("Open the auction house first.") return end
  if row.locked then Print("Wait a moment: QuickFlip is still reading the live market price for " .. (row.name or "this item") .. ".") return end
  if posting then return end
  local bag, slot = FindInBags(row.id)
  if not bag then Print("Couldn't find " .. row.name .. " in your bags.") return end
  -- post what is really here: the lower of what the step asked for, what is in the bags now,
  -- and what the game says it will accept. The rest shows up as a MAILBOX step.
  local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
  local qty = math.min(row.qty, BagCount(row.id))
  if AH.GetAvailablePostCount then
    local ok, most = pcall(AH.GetAvailablePostCount, loc)
    if ok and type(most) == "number" and most > 0 and most < qty then qty = most end
  end
  if qty <= 0 then Print("None of " .. row.name .. " in your bags to post.") return end
  if qty < row.qty then
    Print(("%s: only %d of %d are in your bags, so this posts %d. Collect the rest from the mailbox and post again."):format(row.name, qty, row.qty, qty))
  end
  -- (a leftover becomes a tracked position only once the game confirms the post: see
  -- OnAuctionCreated. Created here, a cancelled or refused post left phantom stock behind.)
  posting = { id = row.id, name = row.name, qty = qty, price = row.price, dur = ListDur(), at = GetTime(),
    loc = loc, dep = Deposit(row.id, qty), leftover = row.leftover and (row.leftover.cost or 0) or nil }
  StaticPopup_Show("QUICKFLIP_POST", ("%d x %s at %s each"):format(qty, row.name, Money(row.price)),
    ("%dh, deposit %s"):format(DUR_HOURS[posting.dur] or 2, Money(posting.dep)))
  Refresh()
end

-- your own posts in the game's sell tab are followed too (see OnAuctionCreated)
local manualPost
if hooksecurefunc and AH and AH.PostCommodity then
  pcall(hooksecurefunc, AH, "PostCommodity", function(loc, dur, qty, price)
    if posting and posting.sent then return end   -- the addon's own post
    local ok, id = pcall(function() return C_Item.GetItemID(loc) end)
    if ok and type(id) == "number" then manualPost = { id = id, qty = qty, price = price, dur = dur, at = GetTime() } end
  end)
end

local function OnAuctionCreated()
  local p = posting
  if not (p and p.sent) then
    -- a post you made yourself in the game's sell tab, of a good the addon is tracking:
    -- logged like any other, so its deposit and price are in the stats
    local mp = manualPost
    manualPost = nil
    local pos = mp and GetTime() - mp.at < 10 and me.pos[mp.id]
    if pos then
      local dep = 0
      if AH.CalculateCommodityDeposit then
        local ok, d = pcall(AH.CalculateCommodityDeposit, mp.id, mp.dur, mp.qty)
        if ok and type(d) == "number" then dep = d end
      end
      pos.depPaid = pos.depPaid + dep
      pos.posts, pos.firstPost, pos.lastPost = (pos.posts or 0) + 1, pos.firstPost or time(), time()
      pos.lastPrice = mp.price
      RecPost(pos.name, mp.qty, mp.dur, dep, mp.price)
      Ledger("post", pos.name, mp.qty, -dep, -dep, mp.price)
      wantOwned = true
      Refresh()
    end
    return
  end
  posting = nil
  -- a leftover from your bags, now really on the market: tracked from here on
  if p.leftover then
    local lp = me.pos[p.id]
    if not lp then
      me.pos[p.id] = { name = p.name, units = p.qty, cost = p.qty * p.leftover, sold = 0, proceeds = 0,
        depPaid = 0, depBack = 0, at = time(), last = time(), target = p.price, kind = "leftover" }
    else
      lp.units, lp.cost = lp.units + p.qty, lp.cost + p.qty * p.leftover
    end
  end
  local pos = me.pos[p.id]
  if pos then
    pos.depPaid = pos.depPaid + p.dep
    pos.posts, pos.firstPost, pos.lastPost = (pos.posts or 0) + 1, pos.firstPost or time(), time()
    pos.lastPrice = p.price
    RecPost(p.name, p.qty, p.dur, p.dep, p.price)
  end
  Ledger("post", p.name, p.qty, -p.dep, pos and -p.dep or nil, p.price)   -- every post, with its price and deposit
  local o = owned[p.id]
  if not o then o = { listed = 0, pending = 0 }; owned[p.id] = o end
  o.listed = (o.listed or 0) + p.qty
  Print(("|cff33ff99Posted|r %d x %s at %s each for %dh."):format(p.qty, p.name, Money(p.price), DUR_HOURS[p.dur] or 2))
  wantOwned = true
  Refresh()
end

if StaticPopupDialogs then
  StaticPopupDialogs["QUICKFLIP_POST"] = {
    text = "Post %s?\n\n%s",
    button1 = "Post", button2 = "Cancel",
    OnAccept = function()
      local p = posting
      if not p then return end
      p.sent = true
      SendPost(p)
    end,
    OnCancel = function()
      if posting and not posting.sent then posting = nil; Refresh() end
    end,
    timeout = 0, whileDead = false, hideOnEscape = true, preferredIndex = 3, enterClicksFirstButton = true,
  }
end

---------------------------------------------------------------- your auctions
local function ReadOwned()
  -- an update that arrives once the window is closed has nothing behind it: keep the last list
  if not ahOpen then return end
  wipe(owned)
  -- With many auctions the list arrives in pages: ask for the rest (this event fires again).
  -- Until the last page is in, the list is NOT known: counted as complete, every auction on a
  -- page still to come looked gone, and was booked as sold at the next mailbox visit.
  local complete = true
  if AH.HasFullOwnedAuctionResults then
    local ok, full = pcall(AH.HasFullOwnedAuctionResults)
    if ok and full == false then
      complete = false
      if AH.RequestMoreOwnedAuctionResults then pcall(AH.RequestMoreOwnedAuctionResults) end
    end
  end
  ownedKnown, ownedReadAt = complete, GetTime()
  for i = 1, (AH.GetNumOwnedAuctions and AH.GetNumOwnedAuctions() or 0) do
    local ok, info = pcall(AH.GetOwnedAuctionInfo, i)
    if ok and info and info.itemKey then
      local id, qty = info.itemKey.itemID, info.quantity or 1
      local o = owned[id]
      if not o then o = { listed = 0, pending = 0 }; owned[id] = o end
      if (info.status or 0) == 0 then
        o.listed = o.listed + qty
        local price = info.buyoutAmount
        if price and (not o.low or price < o.low) then o.low = price end
      else
        o.pending = o.pending + qty               -- sold, payment not in the mailbox yet
        -- what the auction window shows as the amount obtained (the game's own field; the
        -- exact figure is booked from the mailbox invoice when the payment arrives)
        -- (for a sold row this is already the total for the whole lot, not a price each:
        -- multiplying it by the quantity showed 310g for sales worth about 4g)
        o.pendingGold = (o.pendingGold or 0) + math.floor((info.bidAmount or info.buyoutAmount or 0) * (1 - S.cut / 100) + 0.5)
      end
    end
  end
  if complete then
    me.pendingById = {}
    for id, p in pairs(me.pos) do
      local o = owned[id]
      if o and (o.pending or 0) > 0 then
        me.pendingById[id] = { qty = o.pending, gold = o.pendingGold or 0, soldBase = p.sold or 0 }
      end
    end
    me.wealthRev = 2
    Guard("taking back wrong bookings", ns.UndoBooked)
    ns.SnapWealth()
  end
end

---------------------------------------------------------------- scanning (one request at a time)
local SORT = { { sortOrder = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0, reverseSort = false } }
local out                           -- the request we're waiting on: { kind, id, at }
local pass = { running = false, needMore = false, nextAt = 0, seen = {}, count = 0 }
local gen = 0

local function Ready() return not AH.IsThrottledMessageSystemReady or AH.IsThrottledMessageSystemReady() end

local function PassDone()
  pass.running, pass.needMore, out = false, false, nil
  pass.nextAt = GetTime() + S.passGap
  -- a filtered scan that found nothing means the filter isn't doing what was intended here
  if pass.filtered and pass.count == 0 and not stats.filterFailed then
    stats.filterFailed, stats.diag.filterFailed = true, "empty"
    Print("A scan limited to goods categories came back empty. Scanning everything instead.")
  end
  stats.diag.filtered = pass.filtered and 1 or 0
  stats.passes, stats.lastPass, stats.lastCount = stats.passes + 1, time(), pass.count
  stats.noVendor, stats.noVendorRun = stats.noVendorRun or 0, 0
  stats.diag.fullPass, stats.diag.lastGoods = stats.diag.fullPass + 1, pass.count
  stats.diag.scanSecs = (stats.diag.scanSecs or 0) + (GetTime() - (stats.scanStart or GetTime()))
  Evaluate()
  Refresh()
end

-- A scan row gives a good's cheapest price and how many units are listed in all - not how many
-- sit at each price. So a good that looks interesting still needs its listings read to know
-- how many units to buy and what they cost. This spots such a good the moment its row comes
-- in, and queues that read as urgent so it happens before the scan carries on.
local function Interesting(id, price, now)
  if not H[id] then return false end
  local gt, L = GetTime(), ladders[id]
  if (L and gt - L.at < 120) or (noRead[id] and gt - noRead[id] < 120) then return false end
  local b = Band(id, now)
  local hit = b and not b.thin and b.ceiling and price <= b.ceiling
  if not hit and S.wall == 1 and b and b.fair and b.fair > 0 then
    local k = walls[id]
    local effW = k and math.min(k.w, math.floor(b.fair * 2))
    hit = k and gt - k.at <= 900 and price <= math.min(math.floor(b.fair * 1.05), math.floor((effW - 1) / (1 + S.markup / 100)))
  end
  if not hit then return false end
  QueueSearch(id, true)
  return true
end

-- Any browse rows are good observations, whoever searched. Only our own search ends a pass.
local function OnBrowse(list)
  local now, found = time(), false
  for _, r in ipairs(list or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id and r.minPrice and r.minPrice > 0 and (r.totalQuantity or 0) > 0 and Stackable(id) then
      Observe(id, r.minPrice, r.totalQuantity, now)
      if pass.running and (pass.leads or 0) < 8 and Interesting(id, r.minPrice, now) then
        found, pass.leads = true, (pass.leads or 0) + 1
      end
      if S.vendor == 1 then VendorCheck(id, r.minPrice) end
      if pass.running and not pass.seen[id] then pass.seen[id] = true; pass.count = pass.count + 1 end
    end
  end
  if not (pass.running and out and out.kind == "browse") then return end
  if AH.HasFullBrowseResults and not AH.HasFullBrowseResults() then
    pass.needMore, out = true, nil
    -- interesting goods in this piece of the scan: put them on the list now; their listings
    -- are read before the next piece is asked for
    if found then Evaluate(); Refresh() end
  else
    PassDone()
  end
end

local function OnCommodityResults(id)
  if not id then return end
  -- The game fires this event with no rows when a search starts (it clears the old results
  -- first). That is "not answered yet", not "nothing listed": judging a step on it called
  -- every step off the moment its buy page opened.
  -- Keep waiting for the real answer (or the timeout): moving on here sent the next search
  -- at once, which replaced this one before its results arrived - rows sat on CHECKING.
  local count = AH.GetNumCommoditySearchResults and AH.GetNumCommoditySearchResults(id) or 0
  if count == 0 then stats.diag.emptyAnswers = stats.diag.emptyAnswers + 1 return end
  local tiers = {}
  for i = 1, count do
    local r = AH.GetCommoditySearchResultInfo(id, i)
    local q = r and r.unitPrice and ((r.quantity or 0) - (r.numOwnerItems or 0)) or 0
    if q > 0 then tiers[#tiers + 1] = { p = r.unitPrice, q = q } end
  end
  table.sort(tiers, function(a, b) return a.p < b.p end)
  for i = #tiers, 2, -1 do                        -- one tier per price
    if tiers[i].p == tiers[i - 1].p then
      tiers[i - 1].q = tiers[i - 1].q + tiers[i].q
      table.remove(tiers, i)
    end
  end
  ladders[id] = { at = GetTime(), tiers = tiers }
  if opening and opening.id == id then opening = nil end      -- the buy page has its listings
  if out and out.kind == "search" and out.id == id then
    stats.diag.searchOk = stats.diag.searchOk + 1
    stats.answered = stats.answered or {}
    stats.answered[#stats.answered + 1] = GetTime()   -- for the checks-per-second indicator
    stats.diag.searchSecs = stats.diag.searchSecs + (GetTime() - out.at)
    out = nil
  end
  for _, c in ipairs(cands) do if c.id == id then c.plan = PlanBuy(c) end end
  for i = #yolos, 1, -1 do
    local y = yolos[i]
    if y.id == id then
      y.plan = YoloPlan(id, y.band, ladders[id])
      if not y.plan then table.remove(yolos, i) end
    end
  end
  -- the step you opened, against these fresh listings: follow the block if it changed size,
  -- and call it off if it is gone
  -- a good seen under vendor price: how much of it really is, and count the sighting once
  local v = vend[id]
  if v then
    v.plan = VendorPlan(v.vendor, ladders[id])
    if not v.plan or v.plan.profit < S.vendorMin * 100 then
      v.poorAt = GetTime()                        -- remembered, so it isn't read again every scan
    end
    if v.plan and (not vcount[id] or GetTime() - vcount[id] > 600) then
      vcount[id] = GetTime()
      me.vstats.n, me.vstats.profit = me.vstats.n + 1, me.vstats.profit + v.plan.profit
    end
  end
  -- where the volume sits, from these listings; and the WALL buy for this good, if any
  local m = market[id]
  local W = WallPrice(ladders[id], m and m.qty)
  walls[id] = W and { w = W, at = GetTime() } or nil
  local found
  for i = #wallFeed, 1, -1 do if wallFeed[i].id == id then found = i end end
  local wplan
  if S.wall == 1 and H[id] and m and not stats.hold and not StuckReason(id, time()) then
    local b = Band(id, time())
    wplan = WallPlan(id, m.qty, b and (b.volBuckets or 0) >= 12 and b.perDay or 0, ladders[id])
  end
  if wplan then
    local name = ItemName(id)
    if found then wallFeed[found].plan = wplan
    elseif name then wallFeed[#wallFeed + 1] = { id = id, name = name, plan = wplan } end
  elseif found then
    table.remove(wallFeed, found)
  end
  if S.session == 1 then BuildSession(time(), GetTime()) end
  if want and want.id == id and want.kind then
    local plan
    if want.kind == "wall" then
      plan = wplan
    elseif want.kind == "session" then
      for _, r in ipairs(sess.rows) do
        if r.id == id and r.plan and not r.plan.est then plan = r.plan end
      end
    elseif want.kind == "vendor" then
      plan = vend[id] and vend[id].plan
    elseif want.kind == "yolo" then
      local b = Band(id, time())
      plan = b and YoloPlan(id, b, ladders[id])
    else
      for _, c in ipairs(cands) do if c.id == id then plan = c.plan end end
      if plan and plan.units <= 0 then plan = nil end
    end
    if plan then
      -- whatever is there now is the deal: fewer or more units than the scan suggested is fine
      if plan.units ~= want.qty then want.qty, want.stopAt = plan.units, nil end
      want.cost = plan.cost
      if want.told ~= plan.units then
        want.told = plan.units
        local after = want.kind == "vendor" and "Then sell them to any vendor."
          or ("Then repost at %s."):format(Money(plan.target or Target(plan.cost / plan.units)))
        Print(("|cff33ff99%s:|r buy %d for %s - the quantity is set, press Buy. %s"):format(
          ItemName(id) or "This good", plan.units, Money(plan.cost), after))
      end
      if want.kind == "yolo" or want.kind == "wall" then
        yoloArm[id] = { t = GetTime(), target = plan.yoloTarget, wall = want.kind == "wall" }
      end
    else
      BlockGone(id)
    end
  end
  if want and want.id == id then C_Timer.After(0, ApplyQuantity) end   -- after the game's own handler
  Refresh()
end

-- A buy step that wasn't on the list a minute ago: chat line, sound, taskbar flash.
local alertTick = 0
local function CheckAlerts()
  if S.alert ~= 1 then return end
  local now, fresh = GetTime(), nil
  for _, s in ipairs(ns.Steps()) do
    if s.kind == "buy" then
      local key = (s.tag or "") .. s.id
      if not alerted[key] or now - alerted[key] > 60 then fresh = fresh or s end
      alerted[key] = now
    end
  end
  if not fresh then return end
  Print("New mission: " .. fresh.title)
  if PlaySound then
    local kit = SOUNDKIT and (fresh.tag == "vendor" and SOUNDKIT.RAID_WARNING or SOUNDKIT.READY_CHECK)
    PlaySound(kit or 8960, "Master")
  end
  if FlashClientIcon then FlashClientIcon() end
end

local TickBody
local function Tick(g)
  if g ~= gen or not ahOpen then return end
  C_Timer.After(0.5, function() Tick(g) end)      -- the next tick is booked first: an error can't stop the loop
  Guard("scan loop", TickBody)
end
function TickBody()
  alertTick = alertTick + 1
  if alertTick % 4 == 0 then CheckAlerts() end
  local t = GetTime()
  -- stay quiet while you are on the buy page or a post is in flight
  stats.paused = BuyDisplay() ~= nil or opening ~= nil
  if stats.paused or (posting and t - posting.at < 9) then return end
  local d = stats.diag
  d.ticks = d.ticks + 1
  if out then
    stats.state = "answer"
    if t - out.at < (out.kind == "browse" and 12 or S.checkRetry) then return end
    d[out.kind .. "Timeout"] = (d[out.kind .. "Timeout"] or 0) + 1
    -- A check with no answer: do what the Refresh button does and ask again, straight away,
    -- up to 3 times in all. After that the good is left alone for 2 minutes.
    if out.kind == "search" then
      if (out.tries or 1) < 3 and AH.SendSearchQuery and AH.MakeItemKey then
        out.tries, out.at, stats.lastCheck = (out.tries or 1) + 1, t, t
        d.searchRetry = (d.searchRetry or 0) + 1
        pcall(AH.SendSearchQuery, AH.MakeItemKey(out.id), SORT, true)
        return
      end
      noRead[out.id] = t
    end
    if out.kind == "browse" then
      -- a scan that stopped part-way still read real prices: use them instead of throwing
      -- the pass away (which left the lists frozen until a whole scan got through)
      pass.running, pass.needMore, pass.nextAt, out = false, false, t + S.passGap, nil
      d.partialPass = d.partialPass + 1
      -- a filtered scan that never answered at all: twice in a row, and the filter is dropped
      if pass.filtered and pass.count == 0 then
        stats.filterMiss = (stats.filterMiss or 0) + 1
        if stats.filterMiss >= 2 and not stats.filterFailed then
          stats.filterFailed, d.filterFailed = true, "no answer"
          Print("Scans limited to goods categories got no answer. Scanning everything instead.")
        end
      end
      if pass.count > 0 then
        stats.lastPass, stats.lastCount = time(), pass.count
        Evaluate()
        Refresh()
      end
      return
    end
    out = nil
  end
  if not Ready() then stats.state = "rate"; d.rateTicks = d.rateTicks + 1 return end
  stats.state = "free"
  -- An urgent lead (an interesting good seen in the scan, or a VENDOR hit) is read as soon as
  -- the scan it was found in has finished - before anything else. NOT in the middle of a scan:
  -- measured on this client, a read sent between two pieces of a scan made the game end the
  -- scan early (113 goods instead of about 1000).
  if pass.running then
    -- a scan is in progress: ask for its next piece, and never sit idle in the middle of one
    if pass.needMore then
      pass.needMore, out, stats.lastSent, pass.idleAt = false, { kind = "browse", at = t }, t, nil
      if AH.RequestMoreBrowseResults then pcall(AH.RequestMoreBrowseResults) end
      return
    end
    pass.idleAt = pass.idleAt or t
    if t - pass.idleAt > 3 then
      -- running, nothing asked, nothing awaited: unstick it
      pass.idleAt = nil
      d.unstuck = (d.unstuck or 0) + 1
      if AH.HasFullBrowseResults and not AH.HasFullBrowseResults() then pass.needMore = true else PassDone() end
    end
    return
  end
  pass.idleAt = nil
  -- (urgent leads may hold the next scan back by 30 seconds at most)
  local leadNow = #searchQ > 0 and lead[searchQ[1]] and t - pass.nextAt < 30
  if leadNow and t - (stats.lastCheck or 0) >= S.reqGap
    and AH.SendSearchQuery and AH.MakeItemKey then
    local id = table.remove(searchQ, 1)
    lead[id] = nil
    out, stats.lastSent, stats.lastCheck = { kind = "search", id = id, at = t }, t, t
    d.searchSent, d.leadSent = d.searchSent + 1, (d.leadSent or 0) + 1
    if not pcall(AH.SendSearchQuery, AH.MakeItemKey(id), SORT, true) then out = nil end
    return
  end
  if leadNow then return end                                    -- a lead is waiting out the pause between checks
  if pass.needMore then
    pass.needMore, out, stats.lastSent = false, { kind = "browse", at = t }, t
    if AH.RequestMoreBrowseResults then pcall(AH.RequestMoreBrowseResults) end
    return
  end
  if pass.running then return end
  if wantOwned and AH.QueryOwnedAuctions then
    wantOwned, out, stats.lastSent = false, { kind = "owned", at = t }, t
    pcall(AH.QueryOwnedAuctions, SORT)
    return
  end
  -- Checks and scans take turns:
  --   * an urgent lead (a VENDOR hit) goes at once
  --   * otherwise a check goes out every reqGap seconds
  --   * a scan starts when it is due, but only after at least 5 checks have gone out since
  --     the last one (when that many are waiting), so a short scan interval can't starve them
  -- (a scan is never more than 60 seconds late, whatever is queued)
  local scanDue = t >= pass.nextAt and ((pass.checks or 0) >= 5 or #searchQ == 0 or t - pass.nextAt > 60)
  if #searchQ > 0 and not scanDue and t - (stats.lastCheck or 0) >= S.reqGap
    and AH.SendSearchQuery and AH.MakeItemKey then
    local id = table.remove(searchQ, 1)
    lead[id] = nil
    out, stats.lastSent, stats.lastCheck = { kind = "search", id = id, at = t }, t, t
    pass.checks = (pass.checks or 0) + 1
    d.searchSent = d.searchSent + 1
    if not pcall(AH.SendSearchQuery, AH.MakeItemKey(id), SORT, true) then out = nil end
    return
  end
  if scanDue and AH.SendBrowseQuery then
    pass.running, pass.count, pass.checks, pass.leads, stats.vleads = true, 0, 0, 0, 0
    stats.scanStart = t
    wipe(pass.seen)
    out, stats.lastSent = { kind = "browse", at = t }, t
    d.browseSent = d.browseSent + 1
    -- Only the categories that hold stackable goods (consumables, reagents, projectiles, trade
    -- goods), so the scan skips gear, recipes and the rest and finishes much sooner. If the game
    -- refuses the filtered request, or it comes back empty, the addon goes back to scanning
    -- everything for the rest of the session.
    local classes = {}
    pass.filtered = S.scanGoodsOnly == 1 and not stats.filterFailed
    if pass.filtered then
      for _, c in ipairs({ 0, 5, 6, 7 }) do classes[#classes + 1] = { classID = c } end
    end
    local ok, err = pcall(AH.SendBrowseQuery, { searchString = "", filters = {}, itemClassFilters = classes, sorts = SORT })
    if not ok and pass.filtered then
      stats.filterFailed, d.filterFailed = true, tostring(err)
      pass.running, out, pass.nextAt = false, nil, t + 2
      Print("The auction house refused a scan limited to goods categories. Scanning everything instead.")
    elseif not ok then
      pass.running, out, pass.nextAt = false, nil, t + 60
      stats.error = tostring(err)
    else
      stats.error = nil
    end
  end
end

function ns.Status()
  if not me then return "" end
  if not ahOpen then return "Open the auction house to scan." end
  if stats.error then return "|cffff6060Scan refused: " .. stats.error .. "|r" end
  local s
  if stats.paused then s = "Paused while the buy page is open"
  elseif pass.running then s = ("Scanning... %d goods read"):format(pass.count)
  elseif stats.lastPass then s = ("Last scan %ds ago"):format(time() - stats.lastPass)
  else s = "Starting the first scan..." end
  if #searchQ > 0 then s = ("%s, %d checks waiting"):format(s, #searchQ) end
  -- what the loop is doing this second, so a stall shows its cause
  if stats.state == "rate" then s = s .. " (held by the game's rate limit)"
  elseif stats.state == "answer" and out then s = ("%s (waiting %ds for the game to answer a %s)"):format(s, GetTime() - out.at, out.kind == "browse" and "scan" or "read") end
  local idx = stats.index and ("  -  market %+d%% vs its %dh middle"):format(math.floor(stats.index * 100 + 0.5), S.macroHours) or ""
  return ("%s  -  %d goods, %d with a light%s"):format(s, stats.tracked, stats.learned, idx)
end

-- Crafter's Journal keeps a price snapshot of every auction house scan it runs (lowest price
-- and units listed per item, 7 days). Its saved data is readable from here, so those snapshots
-- are folded into the history: each one is read once, and only for cheap high-volume goods.
local function ImportCJ(faction)
  local cj = CraftersJournalDB
  if not (H and type(cj) == "table" and type(cj.history) == "table") then return end
  db.cjSeen = db.cjSeen or {}
  local floor, add, n = time() - KEEP_DAYS * 86400, {}, 0
  for t in pairs(db.cjSeen) do if t < floor then db.cjSeen[t] = nil end end
  for key, list in pairs(cj.history) do
    if type(key) == "string" and key:find(faction, 1, true) and type(list) == "table" then
      for _, e in ipairs(list) do
        local t = type(e) == "table" and tonumber(e.time)
        if t and t > floor and type(e.snap) == "string" and not db.cjSeen[t] then
          db.cjSeen[t] = true
          n = n + 1
          local b = t - t % BUCKET
          -- ";itemID:lowest:auctions:median:units"
          for id, low, units in e.snap:gmatch(";(%d+):(%d+):%d+:%d+:(%d+)") do
            id, low, units = tonumber(id), tonumber(low), tonumber(units)
            if low > 0 and (H[id] or units >= S.minListed * 0.5) then
              local a = add[id]
              if not a then a = {}; add[id] = a end
              a[#a + 1] = { b, low, low, units, 0 }
            end
          end
        end
      end
    end
  end
  if n == 0 then return end
  -- history must stay in time order: merge the new readings with what is there
  for id, rows in pairs(add) do
    local h = H[id]
    if h then
      for i = 1, #h.t do rows[#rows + 1] = { h.t[i], h.lo[i], h.hi[i], h.q[i], h.s[i] } end
    end
    table.sort(rows, function(x, y) return x[1] < y[1] end)
    h = { t = {}, lo = {}, hi = {}, q = {}, s = {} }
    for _, r in ipairs(rows) do
      local k = #h.t
      if h.t[k] == r[1] then
        h.lo[k], h.hi[k], h.s[k] = math.min(h.lo[k], r[2]), math.max(h.hi[k], r[3]), h.s[k] + r[5]
      else
        k = k + 1
        h.t[k], h.lo[k], h.hi[k], h.q[k], h.s[k] = r[1], r[2], r[3], r[4], r[5]
      end
    end
    H[id] = h
  end
  wipe(bands)
  wipe(dists)
  Print(("Read %d auction house snapshot(s) from Crafter's Journal into the price history."):format(n))
end

-- SeedData.lua ships market data to start from: the price and volume history of the goods one
-- player's scans followed, and the vendors that player saw. Each version of it is folded in
-- once, for its own faction only, and only its readings from the last 7 days. Your own
-- readings are kept: where both have the same 10 minutes, the two are combined. A vendor you
-- have seen yourself is never replaced.
function ns.ImportSeed(faction)
  local seed = ns.Seed
  ns.Seed = nil                                   -- (a megabyte of text: not kept in memory)
  if not (H and V and type(seed) == "table" and seed.faction == faction) then return end
  db.seedAt = db.seedAt or {}
  if db.seedAt[faction] == seed.at then return end
  db.seedAt[faction] = seed.at
  local floor, goods = time() - KEEP_DAYS * 86400, 0
  for id, text in pairs(seed.hist) do
    local rows = {}
    for b, lo, hi, q, sold in text:gmatch("(%d+):(%d+):(%d+):(%d+):(%-?%d+);") do
      local t = seed.base + tonumber(b) * BUCKET
      if t > floor then rows[#rows + 1] = { t, tonumber(lo), tonumber(hi), tonumber(q), tonumber(sold) } end
    end
    if #rows > 0 then
      local h, mine = H[id], {}
      if h then
        for i = 1, #h.t do
          rows[#rows + 1] = { h.t[i], h.lo[i], h.hi[i], h.q[i], h.s[i] }
          mine[h.t[i]] = true
        end
      end
      table.sort(rows, function(x, y) return x[1] < y[1] end)
      h = { t = {}, lo = {}, hi = {}, q = {}, s = {} }
      for _, r in ipairs(rows) do
        local k = #h.t
        if h.t[k] == r[1] then
          -- the same 10 minutes from both: widest range; units sold are not added twice
          h.lo[k], h.hi[k] = math.min(h.lo[k], r[2]), math.max(h.hi[k], r[3])
          h.s[k] = math.max(h.s[k], r[5])
        else
          k = k + 1
          h.t[k], h.lo[k], h.hi[k], h.q[k], h.s[k] = r[1], r[2], r[3], r[4], r[5]
        end
      end
      H[id] = h
      goods = goods + 1
    end
  end
  local shops = 0
  for id, v in pairs(seed.vendors) do
    local old = V[id]
    if not old or old.seed then
      v.at, v.shared = time(), true
      V[id] = v
      shops = shops + 1
    end
  end
  -- every vendor the other player saw selling a good: added where you haven't seen that
  -- vendor sell it yourself
  if type(seed.sellers) == "table" then
    db.sellers = db.sellers or {}
    db.sellers[faction] = db.sellers[faction] or {}
    local all = db.sellers[faction]
    for id, by in pairs(seed.sellers) do
      all[id] = all[id] or {}
      for npcID, s in pairs(by) do
        local mine = all[id][npcID]
        if not mine or mine.shared then
          s.at, s.shared = time(), true
          all[id][npcID] = s
        end
      end
    end
  end
  wipe(bands)
  wipe(dists)
  if goods > 0 or shops > 0 then
    Print(("Loaded the shipped market data: price history for %d goods and %d vendor goods (read %s)."):format(
      goods, shops, date("%d/%m %H:%M", seed.at)))
  end
end

-- The Stats page: where things stand now, what happened today / this week / ever, how the
-- finished flips did, which goods made or lost the most, and how the scanner is running.
-- Everything comes from the ledger (every buy, post, sale and expiry) and the open positions.
function ns.StatsRows()
  local out = {}
  if not me then return out end
  local function add(title, sub) out[#out + 1] = { title = title, sub = sub or "" } end
  local function signed(v) return (v >= 0 and "|cff33ff99+" or "|cffff6060-") .. Money(math.abs(v)) .. "|r" end
  local now = time()
  local midnight = now - (tonumber(date("%H", now)) * 3600 + tonumber(date("%M", now)) * 60 + tonumber(date("%S", now)))

  -- where things stand
  local stock, goods, listed, listedValue, bags, mail, oldest = 0, 0, 0, 0, 0, 0, nil
  for id, p in pairs(me.pos) do
    local open, o = p.units - p.sold, owned[id]
    local pend = ns.EffPending(id, p)
    local unsold = math.max(0, open - pend)
    local l, b = o and o.listed or 0, math.min(BagCount(id), unsold)
    if unsold > 0 then goods, stock = goods + 1, stock + p.cost * unsold / p.units end
    listed, listedValue, bags = listed + l, listedValue + l * (p.target or 0), bags + b
    mail = mail + (InMail(id, open, l, pend, b))
    if unsold > 0 and (not oldest or p.at < oldest) then oldest = p.at end
  end
  local pendUnits, pendGold = ns.Pending()
  add(("|cffffd100NOW|r  cash %s  -  stock %s in %d goods  -  awaiting payment about %s"):format(
      Money(GetMoney()), Money(stock), goods, Money(pendGold)),
    ("%d units listed (%s if they sell at target)  -  %d in bags  -  %d in the mailbox  -  %d sold, unpaid%s"):format(
      listed, Money(listedValue), bags, mail, pendUnits,
      oldest and ("  -  oldest holding %.1fh"):format((now - oldest) / 3600) or ""))

  -- activity by period
  local periods = { { "TODAY", midnight }, { "7 DAYS", now - 7 * 86400 }, { "ALL TIME", 0 } }
  local agg, byGood = {}, {}
  for i = 1, 3 do
    agg[i] = { buys = 0, buyUnits = 0, spent = 0, posts = 0, deposits = 0, sales = 0, saleUnits = 0, income = 0,
      profit = 0, expired = 0, cancel = 0, vend = 0, vendProfit = 0 }
  end
  for _, e in ipairs(me.ledger) do
    local t, kind, name, qty, gold, p = e[1], e[2], e[3], e[4] or 0, e[5] or 0, e[6] or 0
    for i = 1, 3 do
      if t >= periods[i][2] then
        local a = agg[i]
        if kind == "buy" or kind == "buy (found in the mail)" or kind == "buy (npc)" then a.buys, a.buyUnits, a.spent = a.buys + 1, a.buyUnits + qty, a.spent - gold
        elseif kind == "post" or kind == "deposit" then a.posts, a.deposits = a.posts + 1, a.deposits - gold
        elseif kind == "sale" or kind == "sale to vendor" or kind:find("^sale %(booked") then a.sales, a.saleUnits, a.income, a.profit = a.sales + 1, a.saleUnits + qty, a.income + gold, a.profit + p
        elseif kind == "expired" then a.expired = a.expired + 1
        elseif kind == "cancelled an auction" then a.cancel = a.cancel + 1
        elseif kind == "vendor sale" then a.vend, a.vendProfit = a.vend + 1, a.vendProfit + p end
      end
    end
    if e[6] and (kind == "sale" or kind == "sale to vendor" or kind:find("^sale %(booked") or kind == "post" or kind == "deposit") then byGood[name] = (byGood[name] or 0) + e[6] end
  end
  for i = 1, 3 do
    local a = agg[i]
    add(("|cffffd100%s|r  bought %d lots (%d units) for %s  -  sold %d lots (%d units) for %s"):format(
        periods[i][1], a.buys, a.buyUnits, Money(a.spent), a.sales, a.saleUnits, Money(a.income)),
      ("%d posts, %s in deposits  -  %d expired (%d%% of posts)  -  sale profit %s  -  vendor profit %s"):format(
        a.posts, Money(a.deposits), a.expired, a.posts > 0 and math.floor(a.expired / a.posts * 100 + 0.5) or 0,
        signed(a.profit), signed(a.vendProfit)))
  end

  -- finished flips
  local n, won, lost, profit, cost, hours = 0, 0, 0, 0, 0, {}
  for _, c in ipairs(me.closed) do
    if not c.dropped then
      n, profit, cost = n + 1, profit + (c.profit or 0), cost + (c.cost or 0)
      if (c.profit or 0) > 0 then won = won + 1 else lost = lost + 1 end
      local from, to = c.firstPost or c.opened, c.soldAt or c.at
      if from and to and to >= from then hours[#hours + 1] = (to - from) / 3600 end
    end
  end
  local typical = Median(hours)
  local all = agg[3]
  add(("|cffffd100FLIPS FINISHED|r  %d: %d made money, %d didn't (%d%%)  -  %s in all"):format(
      n, won, lost, n > 0 and math.floor(won / n * 100 + 0.5) or 0, signed(profit)),
    ("%s per flip on average  -  return on cost %s  -  post to sale typically %s  -  %d of %d units bought have sold"):format(
      n > 0 and signed(profit / n) or "-", cost > 0 and ("%.1f%%"):format(profit / cost * 100) or "-",
      typical and ("%.1fh"):format(typical) or "-", all.saleUnits, all.buyUnits))

  -- by kind of step
  local _, _, _, flips = ns.Score()
  for _, k in ipairs({ "range", "session", "wall", "yolo", "npc", "manual", "leftover" }) do
    local fl = flips[k]
    if fl and fl.n > 0 then
      add(("|cffffd100%s|r  %d finished  -  %s  -  %d expired over %d posts"):format(k:upper(), fl.n, signed(fl.profit), fl.expired, fl.posts),
        fl.median and ("post to sale typically %.1fh"):format(fl.median) or "")
    end
  end

  -- goods that made and lost the most (sales profit less deposits)
  local list = {}
  for name, v in pairs(byGood) do list[#list + 1] = { name, v } end
  table.sort(list, function(a, b) return a[2] > b[2] end)
  local function names(from, to, step)
    local t = {}
    for i = from, to, step do
      if list[i] then t[#t + 1] = ("%s %s"):format(list[i][1], signed(list[i][2])) end
    end
    return #t > 0 and table.concat(t, "   ") or "-"
  end
  if #list > 0 then
    add("|cffffd100BEST GOODS|r  " .. names(1, math.min(3, #list), 1),
      "worst:  " .. names(#list, math.max(1, #list - 2), -1))
  end

  -- vendor goods the addon has learned
  if V then
    local goods, vendors, seen = 0, 0, {}
    for _, v in pairs(V) do
      goods = goods + 1
      if v.npc and not seen[v.npc] then seen[v.npc], vendors = true, vendors + 1 end
    end
    local seeded = 0
    for _, v in pairs(V) do if v.seed then seeded = seeded + 1 end end
      add(("|cffffd100NPC GOODS|r  %d goods known from %d vendors"):format(goods, vendors),
        ("%d from the vendor list (price less your %d%%), %d seen at the vendor yourself"):format(seeded, S.npcDiscount, goods - seeded))
  end

  -- the track record of every good you have posted
  for _, e in ipairs(ns.Records()) do
    local r = e.r
    local extra = e.extraPct and e.extraPct > 0 and ("  -  +%.0f%% margin"):format(e.extraPct) or ""
    local cool = e.coolHours and ("  -  |cffff9933cooldown %.1fh|r"):format(e.coolHours) or ""
    add(("|cffffd100%d|r  %s  |cff999999[%s %d%%]|r"):format(e.score, e.name, (e.tier or "cruise"):upper(), math.floor((e.sizeMult or 1) * 100 + 0.5)),
      ("%d listed in %d posts, %d sold (%d%%)  -  ~%d per %dh  -  %s  -  %s (lost dep %s)  -  %d exp%s%s"):format(
        r.posted, (r.rawPosts or r.posts) + 0.5, r.sold, r.posted > 0 and math.floor(r.sold / r.posted * 100 + 0.5) or 0,
        e.perWindow, S.sellHours, e.hours and ("%.1fh to sell"):format(e.hours) or "speed ?",
        signed((r.profit or 0) - (r.depLost or 0)), Money(r.depLost or 0), (r.rawExp or r.expired) + 0.5, extra, cool))
  end

  -- the scanner, this session
  local d = stats.diag
  if d then
    add(("|cffffd100SCANNER|r  %d full scans, %d cut short  -  last one %d goods%s"):format(
        d.fullPass or 0, d.partialPass or 0, d.lastGoods or 0,
        (d.fullPass or 0) > 0 and d.scanSecs and ("  -  %.0fs per scan"):format(d.scanSecs / d.fullPass) or ""),
      ("checks: %d sent, %d answered, %d retried, %d gave up  -  held by the game's rate limit %d%% of the time"):format(
        d.searchSent or 0, d.searchOk or 0, d.searchRetry or 0, d.searchTimeout or 0,
        (d.ticks or 0) > 0 and math.floor((d.rateTicks or 0) / d.ticks * 100 + 0.5) or 0))
  end
  return out
end

function ns.Waiting() return #searchQ end

-- Checks answered per second over the last 30 seconds, and how long since the last answer.
-- Green: flowing. Grey: nothing to check. Red: checks are waiting but none has been answered
-- for 15 seconds or more (stalled).
function ns.CPS()
  if not ahOpen then return "" end
  local t, list = GetTime(), stats.answered or {}
  while list[1] and t - list[1] > 30 do table.remove(list, 1) end
  local last = list[#list] or stats.lastAnswer
  if list[#list] then stats.lastAnswer = list[#list] end
  local since = last and (t - last) or nil
  local text = ("%.2f checks/s"):format(#list / 30)
  if since then text = ("%s  -  last %ds ago"):format(text, since) end
  local waiting = #searchQ > 0
  -- checks wait on purpose while a scan runs (up to 40s); only past that, or with no scan
  -- running, is a silence a stall
  local scanning = pass.running and stats.scanStart and t - stats.scanStart < 40
  if scanning and waiting then return "|cff999999" .. text .. "  (scanning)|r" end
  if waiting and not stats.paused and (not since or since >= 15) then return "|cffff6060" .. text .. "  STALLED|r" end
  if #list > 0 then return "|cff33ff99" .. text .. "|r" end
  return "|cff999999" .. text .. "|r"
end

function ns.SnapWealth()
  if not (me and GetMoney) then return end
  if me.pendingById then
    for id in pairs(me.pendingById) do
      if not me.pos[id] or ns.EffPending(id, me.pos[id]) <= 0 then
        me.pendingById[id] = nil
        if owned[id] then owned[id].pending, owned[id].pendingGold = 0, 0 end
      end
    end
  end
  local now = time()
  local cash = GetMoney() or 0
  local _, pend = ns.Pending()
  local stock = math.floor(StockHeld() + 0.5)
  me.cash, me.pendingGold, me.cashAt = cash, pend or 0, now
  me.wealth = me.wealth or {}
  local w = me.wealth
  local last = w[#w]
  if not last or now - (last[1] or 0) >= 1800 then
    w[#w + 1] = { now, cash, stock, pend or 0 }
    while #w > 720 do table.remove(w, 1) end
  else
    last[2], last[3], last[4] = cash, stock, pend or 0
  end
end

function ns.SettingsChanged()
  if ns.faction then pcall(SeedVendors, ns.faction) end
  ns.bestCache = nil
  wipe(bands)
  wipe(dists)
  -- (positions priced from a plan of their own - wall, NPC run, leftover - keep their price:
  -- resetting them to paid + markup posted NPC goods far under what their run planned)
  for _, p in pairs(me.pos) do
    if not (p.yolo or p.wall or p.kind == "npc" or p.kind == "leftover") then p.target = Target(p.cost / p.units) end
  end
  Evaluate()
  Refresh()
end

function ns.Ban(query)
  if not me or not query or query == "" then return end
  me.bans = me.bans or {}
  local id = tonumber(query)
  if id then
    local name = ItemName(id) or (V and V[id] and V[id].name) or ("item " .. id)
    me.bans[id] = name
    if name and not name:find("^item ") then me.bans[name:lower()] = name end
    Print(("|cffff6060Banned|r [%d] %s from future buys. Use /qf unban %d to allow it again."):format(id, name, id))
  else
    local key = query:lower()
    local matchName = query
    for pid, p in pairs(me.pos) do
      if p.name and p.name:lower() == key then me.bans[pid], matchName = p.name, p.name end
    end
    for rname in pairs(me.rec or {}) do
      if rname:lower() == key then matchName = rname end
    end
    me.bans[key] = matchName
    Print(("|cffff6060Banned|r %s from future buys. Use /qf unban %s to allow it again."):format(matchName, matchName))
  end
  Evaluate()
  Refresh()
end

function ns.Unban(query)
  if not (me and me.bans) or not query or query == "" then return end
  local id, key, removed = tonumber(query), query:lower(), nil
  if id and me.bans[id] then
    local name = tostring(me.bans[id])
    me.bans[id], me.bans[name:lower()], removed = nil, nil, name
  end
  for k, v in pairs(me.bans) do
    local s = tostring(v):lower()
    if k == key or s == key or s:find(key, 1, true) then
      me.bans[k], removed = nil, tostring(v)
    end
  end
  if removed then
    Print(("|cff33ff99Unbanned|r %s: eligible for buys again."):format(removed))
    Evaluate()
    Refresh()
  else
    Print(("Nothing banned matches \"%s\". See /qf bans."):format(query))
  end
end

function ns.Bans()
  local out, seen = {}, {}
  if not (me and me.bans) then return out end
  for k, v in pairs(me.bans) do
    local label = tostring(v)
    if not seen[label:lower()] then
      seen[label:lower()] = true
      out[#out + 1] = type(k) == "number" and ("[%d] %s"):format(k, label) or label
    end
  end
  table.sort(out)
  return out
end

---------------------------------------------------------------- events
local function OnEvent(event, ...)
  if event == "ADDON_LOADED" then
    if ... ~= ADDON then return end
    QuickFlipDB = QuickFlipDB or {}
    db = QuickFlipDB
    db.errors = db.errors or {}
    -- counters for this session's scan loop, saved so a stall can be diagnosed from the file
    db.diag = { since = time(), ticks = 0, rateTicks = 0, searchSent = 0, searchOk = 0, searchSecs = 0,
      emptyAnswers = 0, browseSent = 0, fullPass = 0, partialPass = 0 }
    stats.diag = db.diag
    db.settings = db.settings or {}
    db.hist = db.hist or {}
    db.chars = db.chars or {}
    S = db.settings
    for k, v in pairs(DEFAULTS) do if S[k] == nil then S[k] = v end end
    -- these two aren't in the Settings tab, so a value saved by the very first version
    -- (8 readings over 6 hours) would stick forever and keep every light grey
    S.minBuckets, S.minSpanHours = DEFAULTS.minBuckets, DEFAULTS.minSpanHours
    S.yolo = 0                                    -- the YOLO buy type is retired
    -- once: the old floor of 1,000 units listed becomes the new default (a value you chose stays)
    if (S.rev or 0) < 2 then
      if S.minListed == 1000 then S.minListed = DEFAULTS.minListed end
      S.rev = 2
    end
    -- the two-way Playing / Leaving switch became three modes
    if S.away ~= nil or S.durAway ~= nil then
      S.mode = S.away == 1 and 3 or 1
      S.away, S.durAway, S.dur = nil, nil, nil
    end
    if S.mode ~= 1 and S.mode ~= 2 and S.mode ~= 3 then S.mode = 1 end
    ns.db, ns.S = db, S
  elseif event == "PLAYER_LOGIN" then
    local faction = (UnitFactionGroup and UnitFactionGroup("player")) or "Neutral"
    db.hist[faction] = db.hist[faction] or {}
    H = db.hist[faction]
    db.vendors = db.vendors or {}
    db.vendors[faction] = db.vendors[faction] or {}
    V = db.vendors[faction]
    -- (vendors recorded before every seller of a good was kept: the one on record goes in)
    db.sellers = db.sellers or {}
    db.sellers[faction] = db.sellers[faction] or {}
    for id, v in pairs(V) do
      if type(v) == "table" and not v.seed and v.npcId and v.p then
        local by = db.sellers[faction][id] or {}
        db.sellers[faction][id] = by
        if not by[v.npcId] then
          by[v.npcId] = { p = v.p, stack = v.stack or 1, limited = v.limited, npc = v.npc, zone = v.zone, perBuy = v.perBuy,
            map = v.map, x = v.x, y = v.y, at = v.at, shared = v.shared }
        end
      end
    end
    Guard("shipped market data", ns.ImportSeed, faction)
    local okSeed, seeded = pcall(SeedVendors, faction)
    stats.seeded = okSeed and seeded or 0
    local who = ((UnitName and UnitName("player")) or "?") .. "-" .. ((GetRealmName and GetRealmName()) or "")
    Guard("shipped character save", ns.ImportUser, who)
    ns.Users = nil                                -- (other characters' saves are of no use here)
    db.chars[who] = db.chars[who] or {}
    me = db.chars[who]
    me.pos, me.closed, me.ledger, me.seen = me.pos or {}, me.closed or {}, me.ledger or {}, me.seen or {}
    me.signals = me.signals or {}
    me.vendor = me.vendor or {}
    me.bans = me.bans or {}
    me.pendingById = me.pendingById or {}
    me.npcArm = me.npcArm or {}
    npcArm = me.npcArm
    C_Timer.After(3, function() Guard("vendor run", RouteChanged, true) end)
    if not me.rec then
      -- built once from what the ledger already holds (post lengths weren't logged: 8h assumed)
      me.rec = {}
      local lastPost = {}
      for _, e in ipairs(me.ledger) do
        local t, kind, name, qty, profit = e[1], e[2], e[3], e[4] or 0, e[6] or 0
        if kind == "post" or kind == "deposit" then
          local r = Rec(name)
          r.posted = r.posted + qty
          if t - (lastPost[name] or 0) > 600 then r.posts, r.hours = r.posts + 1, r.hours + 8 end
          lastPost[name] = t
        elseif kind == "sale" or kind == "sale (booked by hand)" or kind == "sale (booked from listing)" then
          local r = Rec(name)
          local gold = e[5] or 0
          r.sold, r.profit, r.cost = r.sold + qty, r.profit + profit, r.cost + math.max(0, gold - profit)
          if e[8] and lastPost[name] and e[8] >= lastPost[name] then r.sales, r.secs = r.sales + 1, r.secs + (e[8] - lastPost[name]) end
        elseif kind == "expired" then
          local r = Rec(name)
          r.expired = r.expired + 1
        end
      end
      for _, r in pairs(me.rec) do r.t = time() end
    end
    -- One-time upgrade: backfill exact rawPosts, rawSold, dryPosts, postVal and lost deposits
    -- from existing ledger, closed flips and open positions without losing any saved history.
    if (me.recRev or 0) < 2 then
      local lastP = {}
      for _, r in pairs(me.rec) do
        r.rawPosts, r.rawSold, r.dryPosts = 0, 0, 0
        r.rawExp = math.floor((r.expired or 0) + 0.5)
        r.depLost, r.postVal = r.depLost or 0, r.postVal or 0
      end
      for _, e in ipairs(me.ledger) do
        local t, kind, name, qty, gold, prof, unitP = e[1] or 0, e[2] or "", e[3], e[4] or 0, e[5] or 0, e[6], e[7] or 0
        local r = name and me.rec[name]
        if r then
          if kind == "post" or kind == "deposit" then
            r.postVal = (r.postVal or 0) + qty * unitP
            r.lastDep = math.max(0, -gold)
            if t - (lastP[name] or 0) > 600 then
              r.rawPosts = (r.rawPosts or 0) + 1
              r.dryPosts = (r.dryPosts or 0) + 1
              lastP[name] = t
            end
          elseif kind == "sale" or kind == "sale to vendor" or kind:find("^sale %(booked") then
            r.rawSold = (r.rawSold or 0) + qty
            if (prof or 0) > 0 then r.dryPosts = 0 end
          end
        end
      end
      for _, c in ipairs(me.closed) do
        local r = c.name and me.rec[c.name]
        if r and (c.deposits or 0) > 0 then r.depLost = (r.depLost or 0) + c.deposits end
      end
      for _, pos in pairs(me.pos) do
        local r = pos.name and me.rec[pos.name]
        if r and (pos.expired or 0) > 0 and (pos.posts or 0) > 0 then
          r.depLost = (r.depLost or 0) + pos.expired * (pos.depPaid / pos.posts)
        end
      end
      for _, r in pairs(me.rec) do
        r.rawPosts = math.max(r.rawPosts or 0, math.ceil((r.posts or 0) - 0.05))
        r.rawSold = math.max(r.rawSold or 0, math.floor((r.sold or 0) + 0.5))
        if r.rawExp > 0 and (r.depLost or 0) == 0 and (r.lastDep or 0) > 0 then
          r.depLost = r.rawExp * r.lastDep
        end
      end
      me.recRev = 2
    end
    if not me.boughtNames then
      me.boughtNames = {}
      for _, e in ipairs(me.ledger) do
        if e[2] == "buy" and (e[4] or 0) > 0 then me.boughtNames[e[3]] = -(e[5] or 0) / e[4] end
      end
    end
    -- A good the addon told you to buy counts too, even with no purchase on record (some were
    -- missed: 247 Bouche-noire huileux sat in the bags with nothing in the ledger). Its cost
    -- is then estimated from the signal: the repost price less the markup.
    for _, sg in ipairs(me.signals) do
      if sg.name and sg.target and (sg.kind == "buy" or sg.kind == "wall" or sg.kind == "yolo")
        and not me.boughtNames[sg.name] then
        me.boughtNames[sg.name] = math.floor(sg.target / (1 + S.markup / 100))
      end
    end
    -- purchases recorded as they happen, waiting for their "auction won" mail (see ReadMail)
    if not me.buyCredit then me.buyCredit, me.creditSince = {}, time() end
    -- drop the "cancelled an auction" lines an earlier version logged: the game fired that
    -- event 89 times in an evening with nothing cancelled, so they meant nothing
    for i = #me.ledger, 1, -1 do
      if me.ledger[i][2] == "cancelled an auction" then table.remove(me.ledger, i) end
    end
    me.vstats = me.vstats or { n = 0, profit = 0, sold = 0, made = 0, since = time() }
    PruneHistory()
    ns.SnapWealth()
    C_Timer.NewTicker(5, function()
      Guard("automatic booking", AutoBook)
      Guard("wealth snapshot", ns.SnapWealth)
    end)
    ns.faction = faction
    pcall(ImportCJ, faction)
    Evaluate()                                    -- show the saved goods straight away
  elseif not me then
    return
  elseif event == "AUCTION_HOUSE_SHOW" then
    ahOpen, gen = true, gen + 1
    stats.openedAt = time()
    out, pass.running, pass.needMore, pass.nextAt = nil, false, false, GetTime() + 1
    wantOwned = true
    local g = gen
    C_Timer.After(0.5, function() Tick(g) end)
    Evaluate()                                    -- pick up where it left off, before the first scan
    if S.autoShow and ns.Show then ns.Show() end
    Refresh()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ahOpen = false
    if posting and not posting.sent then posting = nil end
    if StaticPopup_Hide then StaticPopup_Hide("QUICKFLIP_POST") end
    want, opening = nil, nil
    wipe(searchQ)                                 -- (live listings are kept: they carry their own age)
    wipe(lead)
    pcall(ImportCJ, ns.faction)                   -- a Crafter's Journal scan from this visit, if any
    Evaluate()
    Refresh()
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
    OnBrowse(AH.GetBrowseResults and AH.GetBrowseResults())
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    OnBrowse(...)
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    OnCommodityResults(...)
  elseif event == "COMMODITY_PRICE_UPDATED" then
    local _, total = ...
    if quote and not quote.confirmed then
      quote.total = total
      -- the game's price for this purchase is above what the step planned: warn before you confirm
      local w = want
      if w and w.id == quote.id and w.cost and total and not quote.warned
        and (quote.qty ~= w.qty or total > w.cost * 1.02) then
        quote.warned = true
        Print(("|cffff6060Careful: the mission was %d for %s, the game is asking %s for %d. Cancel unless you mean it.|r"):format(
          w.qty, Money(w.cost), Money(total), quote.qty or 0))
        if PlaySound then PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end
      end
    end
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" or event == "COMMODITY_PURCHASE_FAILED" then
    quote = nil
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    OnPurchaseSucceeded()
  elseif event == "PLAYER_LOGOUT" then
    if me then
      me.savedAt = time()                         -- (see ns.ImportUser)
      ns.SnapWealth()
    end
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    if out and out.kind == "owned" then out = nil end
    ReadOwned()
    ns.SnapWealth()
    Refresh()
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    ns.bagCache = nil
    OnAuctionCreated()
  elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
    if posting and posting.sent and GetTime() - posting.at < 8 then
      -- keep the details for diagnosis (readable from the saved file after a /reload)
      local p = posting
      db.errors[#db.errors + 1] = { where = "post refused", n = 1, t = time(), last = time(),
        msg = ("%s: asked %d at %d, bags %d, game error code %s"):format(p.name, p.qty, p.price, BagCount(p.id), tostring((...))) }
      PostFailed(p, "the auction house refused it")
    end
  elseif event == "AUCTION_CANCELED" then
    wantOwned = true                              -- (not logged: this event also fires when nothing was cancelled)
  elseif event == "MAIL_INBOX_UPDATE" then
    ScanMail()
  elseif event == "MERCHANT_SHOW" then
    ns.bagCache = nil
    MerchantOpened()
  elseif event == "MERCHANT_CLOSED" then
    ns.bagCache = nil
    MerchantClosed()
  elseif event == "MERCHANT_UPDATE" then
    MerchantUpdated()
  elseif event == "BAG_UPDATE" then
    ns.bagCache = nil
  elseif event == "BAG_UPDATE_DELAYED" then
    ns.bagCache = nil
    if merchantSnap then UpdateNpcButton() end
    Refresh()
  end
end
f:SetScript("OnEvent", function(_, event, ...) Guard(event, OnEvent, event, ...) end)
for _, e in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_LOGOUT", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
  "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "COMMODITY_SEARCH_RESULTS_UPDATED",
  "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
  "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_CANCELED",
  "MAIL_INBOX_UPDATE", "BAG_UPDATE", "BAG_UPDATE_DELAYED", "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE" }) do
  pcall(f.RegisterEvent, f, e)
end
