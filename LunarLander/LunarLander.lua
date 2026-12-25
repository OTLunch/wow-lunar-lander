-- =============================================================
--  LUNAR LANDER for World of Warcraft
--  A copy of the Lunchtime Games Lunar Lander, made as an add-on.
--
--  Type /lander (or /lunarlander) to open or close the window.
--  SPACE starts a flight. Left/Right (or A/D) turn the rocket,
--  Up (or W) fires the engine. Land gently on a green pad:
--  slower than 5 feet per second, down AND sideways.
--
--  Buttons pick a Full, Medium or Quick flight. "Auto" picks for you: on a
--  flight path the game gets easier when there isn't much time left (see
--  LEVELS and "Trip timer" below). WoW gives no times for zeppelins and
--  boats, so pick a flight yourself there.
--
--  The rocket is drawn as glowing lines, like the 1979 arcade game.
--  Your flights are counted in LunarLanderDB (WoW saves it for you
--  when you log out or type /reload).
-- =============================================================

local ADDON = ...

-- ---------------------------------------------------------------
-- Settings (the same numbers as the web version)
-- ---------------------------------------------------------------
local W, H = 640, 420              -- size of the play area, in pixels
local GROUND_PX = 20               -- the ground line sits this far above the bottom
local START_ALTITUDE = 5000        -- feet
local START_GAP = 50               -- pixels between the top and the rocket's nose at the start
local LANDER_HEIGHT = 40           -- pixels (the rocket is always drawn the same size)
local SAFE_LANDING_SPEED = 5       -- ft/s; faster than this, sideways OR down, is a crash
local MIN_START_SPEED, MAX_START_SPEED = 50, 328   -- ft/s
local MOUNTAIN_MAX = 1400          -- ft; tallest possible peak
local LEG_SPREAD = 10              -- feet from the rocket's middle to each foot
local GRAVITY = 5.31               -- ft/s per second (real Moon gravity)
local THRUST = 16                  -- ft/s per second, about 3 times gravity
local TURN_SPEED = 30              -- degrees per second while holding a turn key
local ZOOM_LEVELS = { 2500, 800, 250, 80 }   -- feet the screen shows as you get lower
local ZOOM_SWITCH = 0.6
local PADS = { { at = 0.20, width = 300 }, { at = 0.56, width = 200 }, { at = 0.85, width = 250 } }
-- Easier flights for short trips. "under" = used when fewer than this many seconds are left.
local LEVELS = {
    normal = { key = "normal", name = "full flight",  altitude = 5000, minSpeed = MIN_START_SPEED, maxSpeed = MAX_START_SPEED, angle = 75, padWidth = 1 },
    medium = { key = "medium", name = "medium flight", altitude = 2500, minSpeed = 25, maxSpeed = 165, angle = 60, padWidth = 1.5, under = 180 },
    quick  = { key = "quick",  name = "quick flight", altitude = 1000, minSpeed = 15, maxSpeed = 50,  angle = 45, padWidth = 2, under = 90, nearPad = true },
}
local COLUMN = 4                   -- the mountains are drawn as columns this many pixels wide

-- Fully zoomed out, the rocket's feet at the starting height sit just below the top
local fullScale = (H - GROUND_PX - START_GAP - LANDER_HEIGHT) / START_ALTITUDE   -- pixels per foot
local worldWidth = W / fullScale   -- feet; the world wraps around side to side

-- ---------------------------------------------------------------
-- Game state
-- ---------------------------------------------------------------
local game = {
    level = LEVELS.normal,
    running = false, landed = false, crashed = false,
    time = 0,                      -- seconds since this flight started
    x = worldWidth / 2, altitude = START_ALTITUDE, rotation = 0,   -- rotation: 0 = straight up, + = clockwise
    vx = 0, vy = 0,                                                  -- ft/s; vx + = right, vy + = falling
    scale = fullScale,
    keys = { left = false, right = false, thrust = false },
}
local pads = {}                    -- { x = left edge in feet, width }
local terrain = { spacing = 1, heights = { [0] = 0 }, segments = 0 }

local function wrapX(x) return x % worldWidth end   -- (Lua's % always gives 0 up to worldWidth)

local function onPad(x)
    x = wrapX(x)
    for _, p in ipairs(pads) do
        if x >= p.x and x <= p.x + p.width then return true end
    end
    return false
end

-- Height of the ground (feet) at a spot across the world
local function groundAt(x)
    x = wrapX(x)
    if onPad(x) then return 0 end
    local pos = math.min(math.max(x / terrain.spacing, 0), terrain.segments)
    local i = math.min(math.floor(pos), terrain.segments - 1)
    local t = pos - i
    return terrain.heights[i] * (1 - t) + terrain.heights[i + 1] * t
end

local function groundUnderLander()
    return math.max(groundAt(game.x - LEG_SPREAD), groundAt(game.x), groundAt(game.x + LEG_SPREAD))
end

-- New random mountains: "midpoint displacement" (keep adding smaller
-- random bumps halfway between points), flattened at the landing pads
local function makeTerrain()
    local segments = 64
    local h = {}
    for i = 0, segments do h[i] = 0 end
    h[0] = math.random()
    h[segments] = h[0]             -- both ends match, so the world joins up where it wraps
    local bump, step = 1, segments
    while step > 1 do
        for i = 0, segments - 1, step do
            local mid = i + step / 2
            h[mid] = (h[i] + h[i + step]) / 2 + (math.random() - 0.5) * bump
        end
        bump = bump * 0.55
        step = step / 2
    end
    local low, high = h[0], h[0]
    for i = 0, segments do low = math.min(low, h[i]); high = math.max(high, h[i]) end
    -- (lower mountains on the easier levels, so you never start inside one)
    local peak = MOUNTAIN_MAX * (game.level.altitude / START_ALTITUDE) * (0.6 + math.random() * 0.4)
    local spacing = worldWidth / segments
    for i = 0, segments do
        h[i] = ((h[i] - low) / ((high - low) > 0 and (high - low) or 1)) * peak
    end
    pads = {}
    for _, p in ipairs(PADS) do
        local width = p.width * game.level.padWidth
        local pad = { x = p.at * worldWidth - width / 2, width = width }
        table.insert(pads, pad)
        for i = 0, segments do
            local x = i * spacing
            if x >= pad.x - spacing and x <= pad.x + pad.width + spacing then h[i] = 0 end
        end
    end
    terrain = { spacing = spacing, heights = h, segments = segments }
end
makeTerrain()   -- so there is always ground, even before the first flight

-- ---------------------------------------------------------------
-- Saved numbers (WoW keeps LunarLanderDB between sessions)
-- ---------------------------------------------------------------
local db
local function loadSaved()
    LunarLanderDB = LunarLanderDB or {}
    db = LunarLanderDB
    db.flights = db.flights or 0
    db.landings = db.landings or 0
    db.crashes = db.crashes or 0
    -- Best score and fastest safe landing (seconds) for each kind of flight.
    -- Version 1.1 kept one best score for full flights and one for medium and quick
    -- flights together; the shared one goes to quick.
    if not db.best then
        local function old(score) return score and score > 0 and score or nil end
        db.best = { normal = { score = old(db.bestScore) }, medium = {}, quick = { score = old(db.bestShort) } }
        db.bestScore, db.bestShort = nil, nil
    end
    db.flightTimes = db.flightTimes or {}    -- seconds each flight path took, as "From>To"
end

-- ---------------------------------------------------------------
-- Trip timer: how long until this flight path lands?
-- WoW doesn't say, so we use, in this order:
--   1. the time we measured when you last flew this route
--   2. the time the OneForAll add-on measured, if you have it
--   3. a guess from the distance on the flight map
-- ---------------------------------------------------------------
local SECONDS_PER_MAP = 1065       -- typical seconds to fly the whole width of the flight map
local trip                         -- the flight path you're on: { key, start, total, guess, legs, flying, cutShort }
local chosen                       -- the level picked with a button (nil = Auto)

local function mapDistance(a, b)
    local ax, ay = TaxiNodePosition(a)
    local bx, by = TaxiNodePosition(b)
    if not (ax and ay and bx and by) then return 0 end
    return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

-- Called when you pick a destination on the flight map
local function tripPicked(node)
    trip = nil
    if not db then return end
    local here
    for i = 1, NumTaxiNodes() do
        if TaxiNodeGetType(i) == "CURRENT" then here = i end
    end
    local from, to = here and TaxiNodeName(here), TaxiNodeName(node)
    if not (from and to) then return end

    -- how far along the way each stop is
    local legs, distance = {}, 0
    for r = 1, (GetNumRoutes and TaxiGetNodeSlot) and GetNumRoutes(node) or 0 do
        local a, b = TaxiGetNodeSlot(node, r, true), TaxiGetNodeSlot(node, r, false)
        if a and b then
            distance = distance + mapDistance(a, b)
            table.insert(legs, distance)
        end
    end
    if distance == 0 then distance = mapDistance(here, node); legs = { distance } end

    local key = from .. ">" .. to
    local others = type(OneForAllDB) == "table" and type(OneForAllDB.flightTimes) == "table" and OneForAllDB.flightTimes
    local total, guess = db.flightTimes[key] or (others and others[key]), false
    if type(total) ~= "number" and distance > 0 then
        total, guess = distance * SECONDS_PER_MAP, true
        if IsPlayerSpell and IsPlayerSpell(1225490) then total = total / 1.2 end   -- Frequent Flier: 20% faster
    end
    trip = { key = key, start = GetTime(), total = total, guess = guess, legs = legs, distance = distance }
end

-- "Request Stop" was pressed: the flight now ends at the next stop
local function tripCutShort()
    if not trip or trip.cutShort then return end
    trip.cutShort = true                     -- so this isn't saved as the time for the whole route
    if not trip.total or trip.distance == 0 then return end
    local gone = GetTime() - trip.start
    for _, leg in ipairs(trip.legs) do
        local at = leg / trip.distance * trip.total
        if at > gone then trip.total, trip.guess = at, true; return end
    end
end

-- Runs about twice a second: notices take-off and landing
local arrivedAt
local function checkTrip()
    if not trip then return end
    local gone = GetTime() - trip.start
    if UnitOnTaxi("player") then
        trip.flying = true
    elseif trip.flying then
        -- Landed. Remember the time, unless the flight clearly ended early.
        local early = trip.cutShort or gone < 10 or (trip.total and gone < trip.total * 0.6)
        if not early then db.flightTimes[trip.key] = math.floor(gone + 0.5) end
        trip = nil
        arrivedAt = GetTime()
    elseif gone > 10 then
        trip = nil                           -- never took off (not enough money, perhaps)
    end
end

local function timeLeft()
    if trip and trip.flying and trip.total then
        return math.max(0, trip.total - (GetTime() - trip.start))
    end
end

local function pickLevel()
    if chosen then return chosen end
    local left = timeLeft()
    if left and left < LEVELS.quick.under then return LEVELS.quick end
    if left and left < LEVELS.medium.under then return LEVELS.medium end
    return LEVELS.normal
end

if hooksecurefunc and TakeTaxiNode then hooksecurefunc("TakeTaxiNode", tripPicked) end
if hooksecurefunc and TaxiRequestEarlyLanding then hooksecurefunc("TaxiRequestEarlyLanding", tripCutShort) end

-- ---------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------
local frame = CreateFrame("Frame", "LunarLanderFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
frame:SetSize(W + 20, H + 70)
frame:SetPoint("CENTER")
frame:SetFrameStrata("DIALOG")
frame:SetMovable(true)
frame:EnableMouse(true)
frame:SetClampedToScreen(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", frame.StartMoving)
frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
if frame.SetBackdrop then
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    frame:SetBackdropColor(0, 0, 0, 0.92)
end
frame:Hide()
table.insert(UISpecialFrames, "LunarLanderFrame")   -- Escape closes it too

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 14, -10)
title:SetText("Lunar Lander  |cff888888(drag to move)|r")

local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", -2, -2)

-- Buttons to choose the kind of flight. Full, Medium and Quick also start one
-- straight away, unless you're already flying (then it's for the next flight).
local startFlight                  -- made further down
local levelButtons = {}
local function showChosen()
    for _, b in ipairs(levelButtons) do
        if b.level == chosen then
            b:SetText("|cff00ff00" .. b.label .. "|r")
            b:LockHighlight()
        else
            b:SetText(b.label)
            b:UnlockHighlight()
        end
    end
end
for i, info in ipairs({ { "Auto" }, { "Full flight", LEVELS.normal }, { "Medium flight", LEVELS.medium }, { "Quick flight", LEVELS.quick } }) do
    local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    b.label, b.level = info[1], info[2]
    b:SetSize(120, 22)
    b:SetPoint("TOPLEFT", 12 + (i - 1) * 126, -32)
    b:SetScript("OnClick", function()
        chosen = b.level
        showChosen()
        if chosen and not game.running then startFlight() end
    end)
    levelButtons[i] = b
end
showChosen()

-- The countdown, and which flight SPACE will start
local tripText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
tripText:SetPoint("TOPRIGHT", -40, -11)
local function showTrip()
    local text = ""
    local left = timeLeft()
    if left then
        if left < 1 then
            text = "Landing any moment"
        else
            local s = math.floor(left)
            text = string.format("Landing in %s%d:%02d", trip.guess and "about " or "", math.floor(s / 60), s % 60)
        end
    elseif arrivedAt and GetTime() - arrivedAt < 30 then
        text = "|cff00ff00You've arrived!|r"
    end
    local level = game.running and game.level or pickLevel()
    text = text .. (text ~= "" and "  -  " or "") .. "|cffffd100" .. level.name .. "|r"
    tripText:SetText(text)
end

-- The play area. Everything is drawn on "world", which is clipped to the play area.
local canvas = CreateFrame("Frame", nil, frame)
canvas:SetSize(W, H)
canvas:SetPoint("BOTTOMLEFT", 10, 10)
canvas:SetClipsChildren(true)
local world = CreateFrame("Frame", nil, canvas)
world:SetAllPoints(canvas)

local sky = world:CreateTexture(nil, "BACKGROUND")
sky:SetAllPoints(world)
sky:SetColorTexture(0.04, 0.04, 0.10, 1)

-- Stars
local stars = {}
local function makeStars()
    for i = 1, 90 do
        local s = stars[i] or world:CreateTexture(nil, "BACKGROUND", nil, 1)
        stars[i] = s
        local big = math.random() < 0.08
        s:SetSize(big and 2 or 1, big and 2 or 1)
        s:ClearAllPoints()
        s:SetPoint("BOTTOMLEFT", world, "BOTTOMLEFT", math.random() * W, GROUND_PX + 10 + math.random() * (H - GROUND_PX - 10))
        local tint = math.random()
        if tint < 0.08 then s:SetColorTexture(0.67, 0.8, 1, 1)
        elseif tint < 0.15 then s:SetColorTexture(1, 0.91, 0.69, 1)
        else s:SetColorTexture(1, 1, 1, 1) end
        s:SetAlpha(big and 1 or (0.3 + math.random() * 0.6))
        s:Show()
    end
end

-- Mountain columns and the flat strip under them
local columns = {}
for i = 1, math.floor(W / COLUMN) + 1 do
    local c = world:CreateTexture(nil, "BORDER")
    c:SetColorTexture(0.17, 0.18, 0.21, 1)
    columns[i] = c
end
local strip = world:CreateTexture(nil, "BORDER", nil, 1)
strip:SetColorTexture(0.17, 0.18, 0.21, 1)
strip:SetPoint("BOTTOMLEFT", world, "BOTTOMLEFT", 0, 0)
strip:SetSize(W, GROUND_PX)

-- Landing pads (each drawn 3 times: one world to the left and right too, for the wrap-around)
local padTextures = {}
for i = 1, #PADS * 3 do
    local t = world:CreateTexture(nil, "ARTWORK")
    t:SetColorTexture(0, 1, 0, 0.75)
    padTextures[i] = t
end

-- Lines, reused every frame
local lines, lineCount = {}, 0
local function line(x1, y1, x2, y2, r, g, b, a, thick)
    lineCount = lineCount + 1
    local l = lines[lineCount]
    if not l then
        l = world:CreateLine(nil, "OVERLAY")
        lines[lineCount] = l
    end
    l:SetThickness(thick or 1.5)
    l:SetColorTexture(r, g, b, a or 1)
    l:SetStartPoint("BOTTOMLEFT", world, x1, y1)
    l:SetEndPoint("BOTTOMLEFT", world, x2, y2)
    l:Show()
end

-- Words on the screen
local hud = world:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
hud:SetPoint("TOPLEFT", 8, -6)
hud:SetJustifyH("LEFT")
local zoomText = world:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
zoomText:SetPoint("TOPRIGHT", -8, -6)

local box = CreateFrame("Frame", nil, canvas, BackdropTemplateMixin and "BackdropTemplate" or nil)
box:SetSize(460, 214)
box:SetPoint("CENTER", canvas, "CENTER", 0, 40)
box:SetFrameLevel(world:GetFrameLevel() + 5)
if box.SetBackdrop then
    box:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    box:SetBackdropColor(0, 0, 0, 0.8)
end
local boxTitle = box:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
boxTitle:SetPoint("TOP", 0, -14)
local boxLines = {}
for i = 1, 4 do
    local f = box:CreateFontString(nil, "OVERLAY", i == 1 and "GameFontHighlightLarge" or "GameFontHighlight")
    f:SetPoint("TOP", boxTitle, "BOTTOM", 0, -8 - (i - 1) * 20)
    f:SetWidth(440)
    f:SetWordWrap(false)           -- never spill onto the line below
    boxLines[i] = f
end

-- Your best score and time for each kind of flight, side by side
local RECORD_GAP = 8               -- pixels between the flight name and its numbers
local recordNames, recordTexts = {}, {}
for i = 1, 3 do
    local name = box:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    name:SetPoint("TOP", box, "TOP", (i - 2) * 145, -140)
    name:SetWidth(140)
    recordNames[i] = name
    local f = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f:SetPoint("TOP", name, "BOTTOM", 0, -RECORD_GAP)
    f:SetWidth(140)
    f:SetSpacing(3)
    recordTexts[i] = f
end
local function showRecords()
    for i, level in ipairs({ LEVELS.normal, LEVELS.medium, LEVELS.quick }) do
        local best = db.best[level.key]
        recordNames[i]:SetText((level.name:gsub("^%l", string.upper)))
        recordTexts[i]:SetText(string.format("Best score  %s\nBest time  %s",
            best.score and tostring(best.score) or "-",
            best.time and string.format("%.1f s", best.time) or "-"))
    end
end

local function showMessage(text, r, g, b, ...)
    boxTitle:SetText(text)
    boxTitle:SetTextColor(r, g, b)
    local extra = { ... }
    for i = 1, 4 do boxLines[i]:SetText(extra[i] or "") end
    showRecords()
    box:Show()
end

local function statsLine()
    return string.format("Flights %d   Safe landings %d   Crashes %d", db.flights, db.landings, db.crashes)
end

local function welcome()
    showMessage("LUNAR LANDER", 0, 1, 0,
        "Press SPACE or pick a flight above",
        "Left / Right (or A / D) turn.   Up (or W) fires the engine.",
        "Land on a green pad slower than 5 ft/s, down and sideways.",
        statsLine())
end

-- ---------------------------------------------------------------
-- Camera: feet to pixels. The camera follows the rocket side to side.
-- ---------------------------------------------------------------
local function targetScale()
    local view
    for _, level in ipairs(ZOOM_LEVELS) do
        if game.altitude < level * ZOOM_SWITCH then view = level end
    end
    if not view then return fullScale end
    return math.max(fullScale, (H - GROUND_PX) / view)
end

local function offsetFeet(x)       -- distance from the rocket, the short way around the world
    return (x - game.x + worldWidth / 2) % worldWidth - worldWidth / 2
end
local function screenX(x) return W / 2 + offsetFeet(x) * game.scale end
local function screenY(altitude) return GROUND_PX + altitude * game.scale end

-- ---------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------

-- The rocket, as lines. Points are in pixels around its middle, y going up
-- (nose at y = 20, feet at y = -20). Each part: colour, then points joined in order.
local ROCKET = {
    { 0.60, 0.64, 0.68, { -5, -6, -13, -20 } },                     -- legs
    { 0.60, 0.64, 0.68, { 5, -6, 13, -20 } },
    { 0.60, 0.64, 0.68, { -16, -20, -10, -20 } },                   -- feet
    { 0.60, 0.64, 0.68, { 10, -20, 16, -20 } },
    { 0.85, 0.23, 0.23, { -7, 0, -13, -11, -7, -9 } },              -- fins
    { 0.85, 0.23, 0.23, { 7, 0, 13, -11, 7, -9 } },
    { 0.36, 0.39, 0.42, { -4, -11, -6, -15, 6, -15, 4, -11 } },     -- engine nozzle
    { 0.95, 0.96, 0.97, { -7, 8, 7, 8, 7, -11, -7, -11, -7, 8 } },  -- body
    { 0.85, 0.23, 0.23, { -7, 8, -4, 16, 0, 20, 4, 16, 7, 8 } },    -- nose cone
    { 0.85, 0.23, 0.23, { -7, -8, 7, -8 } },                        -- stripe
    { 0.31, 0.76, 0.97, { 0, 5, 3, 2, 0, -1, -3, 2, 0, 5 } },       -- window
}

local function drawRocket(cx, cy)
    local rad = math.rad(game.rotation)
    local c, s = math.cos(rad), math.sin(rad)
    -- turn a point clockwise by the rocket's rotation, then move it to the rocket
    local function at(x, y) return cx + x * c + y * s, cy - x * s + y * c end
    local function shape(r, g, b, pts, thick)
        for i = 1, #pts - 3, 2 do
            local x1, y1 = at(pts[i], pts[i + 1])
            local x2, y2 = at(pts[i + 2], pts[i + 3])
            line(x1, y1, x2, y2, r, g, b, 1, thick)
        end
    end
    if game.running and game.keys.thrust then
        local flicker = math.random() * 12
        shape(1, 0.4, 0, { -5, -15, 0, -33 - flicker, 5, -15 }, 2)
        shape(1, 0.84, 0.31, { -2.5, -15, 0, -24 - flicker / 2, 2.5, -15 }, 2)
    end
    for _, part in ipairs(ROCKET) do shape(part[1], part[2], part[3], part[4], 1.6) end
end

local function drawGround()
    -- mountains: one column every few pixels, outlined along the top
    local lastX, lastY
    for i, col in ipairs(columns) do
        local sx = (i - 1) * COLUMN
        local feet = game.x + (sx + COLUMN / 2 - W / 2) / game.scale
        local top = math.min(screenY(groundAt(feet)), H)
        col:ClearAllPoints()
        if top > 0.5 then
            col:SetPoint("BOTTOMLEFT", world, "BOTTOMLEFT", sx, 0)
            col:SetSize(COLUMN, top)
            col:Show()
        else
            col:Hide()
        end
        local x = sx + COLUMN / 2
        if lastX then line(lastX, lastY, x, top, 0.6, 0.64, 0.68, 1, 1.5) end
        lastX, lastY = x, top
    end
    -- landing pads
    local worldPixels = worldWidth * game.scale
    local n = 0
    for _, p in ipairs(pads) do
        local width = math.max(4, p.width * game.scale)
        for _, shift in ipairs({ -worldPixels, 0, worldPixels }) do
            n = n + 1
            local t = padTextures[n]
            local left = screenX(p.x) + shift
            t:ClearAllPoints()
            if left < W and left + width > 0 then
                t:SetPoint("BOTTOMLEFT", world, "BOTTOMLEFT", left, GROUND_PX - 3)
                t:SetSize(width, 6)
                t:Show()
            else
                t:Hide()
            end
        end
    end
end

local function drawHud()
    local alt = math.max(0, game.altitude - groundAt(game.x))
    local vx, vy = game.vx, game.vy
    local side = vx > 0.05 and " right" or (vx < -0.05 and " left" or "")
    local updown = vy > 0.05 and " down" or (vy < -0.05 and " up" or "")
    hud:SetText(string.format("Altitude  %d ft\nSideways  %.1f ft/s%s\nVertical  %.1f ft/s%s\nTime  %.1f s",
        math.floor(alt + 0.5), math.abs(vx), side, math.abs(vy), updown, game.time))
    -- go yellow, then red, when too fast to land
    local fast = math.max(math.abs(vx), vy)
    if fast > SAFE_LANDING_SPEED * 3 then hud:SetTextColor(1, 0.3, 0.3)
    elseif fast > SAFE_LANDING_SPEED then hud:SetTextColor(1, 0.82, 0)
    else hud:SetTextColor(0.4, 1, 0.4) end
    zoomText:SetText(string.format("View: %d ft tall", math.floor((H - GROUND_PX) / game.scale + 0.5)))
end

local function draw()
    lineCount = 0
    drawGround()
    drawRocket(W / 2, screenY(game.altitude) + LANDER_HEIGHT / 2)
    for i = lineCount + 1, #lines do lines[i]:Hide() end
    drawHud()
end

-- ---------------------------------------------------------------
-- Flying
-- ---------------------------------------------------------------
local function landed()
    local down, sideways = game.vy, game.vx
    local speeds = string.format("Sideways %.1f ft/s     Down %.1f ft/s", math.abs(sideways), down)
    local padOK = onPad(game.x) and groundUnderLander() == 0
    local tooFastDown = down > SAFE_LANDING_SPEED
    local tooFastSide = math.abs(sideways) > SAFE_LANDING_SPEED
    game.running = false
    game.altitude = groundUnderLander()
    game.keys.thrust = false
    db.flights = db.flights + 1
    if padOK and not tooFastDown and not tooFastSide then
        game.landed = true
        db.landings = db.landings + 1
        local score = math.floor(1000 + (2 * SAFE_LANDING_SPEED - down - math.abs(sideways)) * 100 + 0.5)
        local heading = "CONGRATULATIONS!"
        -- each kind of flight has its own best score and fastest time
        local record = db.best[game.level.key]
        local time = math.floor(game.time * 10 + 0.5) / 10
        local newScore = not record.score or score > record.score
        local newTime = not record.time or time < record.time
        if newScore then record.score = score end
        if newTime then record.time = time end
        if newScore and newTime then heading = "NEW BEST SCORE AND TIME!"
        elseif newScore then heading = "NEW BEST SCORE!"
        elseif newTime then heading = "NEW BEST TIME!" end
        speeds = speeds .. string.format("     Time %.1f s", time)
        showMessage(heading, 0, 1, 0, "Safe landing!   Score: " .. score, speeds,
            "Press SPACE to fly again", statsLine())
    else
        game.crashed = true
        db.crashes = db.crashes + 1
        local reason
        if not padOK then
            reason = groundAt(game.x) > 0 and "Hit a mountain!" or "Missed the landing pad"
        elseif tooFastDown and tooFastSide then reason = "Too fast down AND sideways!"
        elseif tooFastDown then reason = "Coming down too fast!"
        else reason = "Moving sideways too fast!" end
        showMessage("CRASHED!", 1, 0.2, 0.2, reason, speeds, "Press SPACE to fly again", statsLine())
    end
end

local function update(dt)
    if game.running then
        game.time = game.time + dt
        if game.keys.left then game.rotation = game.rotation - TURN_SPEED * dt end
        if game.keys.right then game.rotation = game.rotation + TURN_SPEED * dt end
        if game.keys.thrust then
            local rad = math.rad(game.rotation)
            game.vx = game.vx + math.sin(rad) * THRUST * dt
            game.vy = game.vy - math.cos(rad) * THRUST * dt
        end
        game.vy = game.vy + GRAVITY * dt          -- no air on the Moon: only gravity and the engine change your speed
        game.x = wrapX(game.x + game.vx * dt)
        game.altitude = game.altitude - game.vy * dt
        if game.altitude <= groundUnderLander() then landed() end
    end
    -- the camera eases toward the right zoom for this height
    game.scale = game.scale + (targetScale() - game.scale) * math.min(1, dt * 3)
end

function startFlight()             -- (declared above, by the buttons)
    local level = pickLevel()
    game.time = 0
    game.level = level
    makeTerrain()
    makeStars()
    game.running, game.landed, game.crashed = true, false, false
    game.x, game.altitude, game.rotation = worldWidth / 2, level.altitude, 0
    if level.nearPad then          -- quick flights start close to a pad
        local pad = pads[math.random(#pads)]
        game.x = wrapX(pad.x + pad.width / 2 + (math.random() * 2 - 1) * 300)
    end
    -- arrive with a random speed, heading somewhere between down-left and down-right
    local speed = level.minSpeed + math.random() * (level.maxSpeed - level.minSpeed)
    local angle = math.rad((math.random() * 2 - 1) * level.angle)
    game.vx, game.vy = math.sin(angle) * speed, math.cos(angle) * speed
    game.scale = targetScale()     -- lower starts begin already zoomed in
    game.keys.left, game.keys.right, game.keys.thrust = false, false, false
    box:Hide()
end

local sinceTrip = 1
frame:SetScript("OnUpdate", function(self, elapsed)
    sinceTrip = sinceTrip + elapsed
    if sinceTrip > 0.25 then sinceTrip = 0; showTrip() end
    update(math.min(elapsed, 0.05))   -- capped, so a slow frame doesn't make the rocket jump
    draw()
end)

-- ---------------------------------------------------------------
-- Keys. While the window is open, the game keys go to the game;
-- every other key still works in WoW as normal.
-- ---------------------------------------------------------------
local KEYS = {
    LEFT = "left", A = "left",
    RIGHT = "right", D = "right",
    UP = "thrust", W = "thrust",
}

frame:EnableKeyboard(true)
frame:SetPropagateKeyboardInput(true)   -- until a game key is pressed, keys go to WoW as usual
frame:SetScript("OnKeyDown", function(self, key)
    local mine = KEYS[key] ~= nil or key == "SPACE" or key == "ESCAPE"
    if not InCombatLockdown() then self:SetPropagateKeyboardInput(not mine) end
    if KEYS[key] then
        game.keys[KEYS[key]] = true
    elseif key == "SPACE" then
        if not game.running then startFlight() end
    elseif key == "ESCAPE" then
        self:Hide()
    end
end)
frame:SetScript("OnKeyUp", function(self, key)
    if KEYS[key] then game.keys[KEYS[key]] = false end
end)

frame:SetScript("OnHide", function()
    game.running = false           -- closing the window ends the flight
    game.keys.left, game.keys.right, game.keys.thrust = false, false, false
end)
frame:SetScript("OnShow", function()
    if not game.landed and not game.crashed then welcome() end
end)

-- The trip timer runs even while the window is closed, so it can time your flights
local watcher = CreateFrame("Frame")
local sinceCheck = 0
watcher:SetScript("OnUpdate", function(self, elapsed)
    sinceCheck = sinceCheck + elapsed
    if sinceCheck > 0.5 then sinceCheck = 0; checkTrip() end
end)

-- ---------------------------------------------------------------
-- Starting up, the /lander command, and getting out of the way in a fight
-- ---------------------------------------------------------------
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_REGEN_DISABLED")
frame:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" and name == ADDON then
        loadSaved()
        makeTerrain()
        makeStars()
        draw()
    elseif event == "PLAYER_REGEN_DISABLED" and self:IsShown() then
        -- a fight started: close the game so your keys are yours again
        pcall(self.SetPropagateKeyboardInput, self, true)
        self:Hide()
        print("|cff00ff00Lunar Lander|r closed because you're in combat. Type /lander to play again later.")
    end
end)

SLASH_LUNARLANDER1 = "/lander"
SLASH_LUNARLANDER2 = "/lunarlander"
SlashCmdList["LUNARLANDER"] = function()
    if frame:IsShown() then frame:Hide() else frame:Show() end
end
