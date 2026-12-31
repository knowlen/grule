-- Grule window: /gr. Left, the character sheet with every slot; right, the active profile, or the
-- picked slot's queue and exceptions. Title bar: profile menu, report a problem, close. Built the
-- first time it is opened; rows and tiles are reused; nothing is refreshed while it is hidden, and
-- several events in one frame make one refresh.
--
-- The sheet is a column of tiles, the model, and the other column, with the weapons under the
-- model and nothing below them. There is no label gutter: the right column's labels are drawn
-- over the model on the layer above it, each on a backing strip the colour of the panel, so the
-- model has the whole space between the columns and is centred in it. The left column is
-- label-free; what its labels would say is in the tile's tooltip.
--
-- The window is 786 x 608 units: the right panel is sized to a queue of six tiles and the "+"
-- after them, and a longer queue wraps to a second row.

local ADDON, ns = ...
ns = ns or {}
local E = ns.E

local W, H, TITLE_H = 786, 608, 44
local LABEL_GAP = 8     -- from the side of a tile to its label
local TILE, TILE_GAP = 44, 8
-- The gap between the two columns, all of it the model's. Wide enough that the weapon row,
-- centred under it, leaves room beside it for the main hand's and the ranged slot's labels in
-- full: 16 + 75 + 8 + (3 tiles and 2 gaps) + 8 + 75 + 16 is 346, and 346 - 2 * (16 + 44) is 226.
local MODEL_W = 226
local EDGE = 16         -- from the side of the sheet to the tiles
local TOP = 64          -- the first slot row, under the name line
local STEP = TILE + TILE_GAP               -- the pitch down a column
local LEFT_W = 2 * (EDGE + TILE) + MODEL_W -- the sheet: a column, the model, a column
-- The rest of the sheet's geometry, in one table: a Lua chunk may hold only 200 locals.
local SH = {}
SH.modelX = EDGE + TILE                        -- the model starts where the left column ends
SH.modelBottom = TOP + 7 * STEP + TILE         -- the bottom of the last slot row
SH.weaponX = SH.modelX + (MODEL_W - 3 * TILE - 2 * TILE_GAP) / 2  -- the row, centred on the model
-- What the centred weapon row leaves beside it. Four units from the sheet's edge rather than
-- the tiles' sixteen: at 75 the labels "auto-swap off" and "exception on" were both cut short.
SH.weaponLabelW = SH.weaponX - LABEL_GAP - 4
SH.labelW = 96          -- how much of the model a label may cover; its strip is cut to its text

-- How close the camera stands to the figure, as a multiple of the distance the game picks by
-- itself. `SetPortraitZoom(0)` leaves the body filling about 58 per cent of the frame's height,
-- and apparent size goes as the reciprocal of the camera's distance. 0.68 puts the whole body
-- inside the frame with about 8 per cent of its height to spare, four at the top and four at the
-- bottom, so neither the hat nor the feet are clipped.
SH.cam = 0.68
-- Four units under the model, not eight: at eight the off hand's second label line ends four
-- units from the sheet's bottom border, which is no padding at all.
SH.weaponY = SH.modelBottom + 4
local FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"

local function hex(h)
	return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 }
end
local COL = {
	bg = hex("14161A"), bar = hex("1C1F26"), line = hex("343947"), line2 = hex("5A6175"), raised = hex("252933"),
	sel = hex("2B3040"), selHi = hex("3A4157"), white = hex("FFFFFF"), text = hex("E8E6E1"), muted = hex("A3A7B3"), dim = hex("8B90A0"), gold = hex("E0B34A"),
	goldDark = hex("5C4A1C"), green = hex("8FD694"), greenBg = hex("1F2A22"), orange = hex("F0A070"), orangeBg = hex("3A2A20"),
	-- The character sheet has a darker background of its own. `empty` sits with it: an empty slot
	-- tile is a small step above whatever is behind it, and against this darker sheet a lighter
	-- value reads as a lit plate rather than an empty slot.
	sheet = hex("0B0C0F"),
	empty = hex("101217"), emptyLine = hex("2A2E38"), black = hex("000000"),
}
local QUALITY = { [0] = hex("9D9D9D"), hex("C2C5CF"), hex("8FD694"), hex("7FB2FF"), hex("C9A0FF"), hex("FF8000"), hex("E6CC80") }

local win, closeWindow
local selected          -- slot id picked on the character sheet, nil: the profile panel
local hintUntil = 0
local drag              -- { kind = "queue" | "exc", index = n }
local queued = false
local lastRefresh = 0
local dropAt            -- GetTime() of the last drop: the click the same mouse-up sends is ignored
local pickerDirty = true
local EMPTY = {}
-- The queue viewport's state, in one table: a Lua chunk may hold only 200 locals.
local QS = { scroll = 0, max = 0, rows = 1, view = 3, toEnd = false }
local wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end return t end
local Q_VIEW = 3        -- rows of tiles shown at once; past that the queue scrolls

----------------------------------------------------------------------------------------------------
-- Small widgets

local function color(tex, c, a) tex:SetColorTexture(c[1], c[2], c[3], a or 1) end

----------------------------------------------------------------------------------------------------
-- Whole pixels
--
-- A frame unit is not a screen pixel. At 1920x1080 with the interface scale at 0.85 one unit is
-- 768 / (1080 * 0.85) of a pixel the other way round: 1.195 pixels. A line a unit thick is then
-- drawn as one lit pixel and a dimmer one beside it, and the dim one moves about as the frame
-- moves, which is what makes the borders look soft and unfinished. Everything that should be a
-- line is therefore sized in whole pixels, and the frames that carry those lines are put on the
-- pixel grid. Both are done again when the interface scale or the resolution changes.

local PX = 1            -- one screen pixel in frame units; 1 while the size is not known
local PX_KNOWN = false  -- false: snap leaves positions alone (tests, before the first look)
local pixelWork = {}    -- what has to be sized again when PX changes
local moving = false    -- the window is under the mouse: leave its corner alone

local function pixel()
	if not GetPhysicalScreenSize then return nil end
	local _, h = GetPhysicalScreenSize()
	local scale = win and win.GetEffectiveScale and win:GetEffectiveScale()
	if type(h) ~= "number" or h <= 0 or type(scale) ~= "number" or scale <= 0 then return nil end
	return 768 / (h * scale)
end

-- The nearest whole pixel, off the cached size: `snap` is called from the drag OnUpdates, so it
-- must not ask the game for the screen size sixty times a second.
local function snap(v)
	if not PX_KNOWN then return v end
	return math.floor(v / PX + 0.5) * PX
end

-- A size in an EVEN number of pixels. Centring halves the difference between a frame and its
-- child, so an odd difference puts the child's edges on half pixels however well each one is
-- snapped on its own: everything that centres something, and everything that is centred, is
-- sized in even pixels instead, and the two parities always match.
local function snapEven(v)
	if not PX_KNOWN then return v end
	local n = math.floor(v / PX + 0.5)
	if n % 2 ~= 0 then n = n + 1 end
	return n * PX
end

-- Something whose size is a count of pixels: laid out now and again whenever PX changes.
local function onPixel(fn)
	pixelWork[#pixelWork + 1] = fn
	fn()
end

-- True when the grid moved and everything was laid out again.
local function repixel()
	local px = pixel()
	local known = px ~= nil
	px = px or 1
	if px == PX and known == PX_KNOWN then return false end
	PX, PX_KNOWN = px, known
	pickerDirty = true  -- its cells are placed in paintPicker, which otherwise skips the work
	for _, fn in ipairs(pixelWork) do fn() end
	return true
end

-- Textures of our own are drawn where we put them: the game's own rounding is for art that must
-- line up with a texel, and on a one-pixel border it moves the line back off the grid. EllesmereUI
-- turns it off the same way. Guarded: not every client has it.
local function crisp(tex)
	if tex.SetSnapToPixelGrid then pcall(tex.SetSnapToPixelGrid, tex, false) end
	if tex.SetTexelSnappingBias then pcall(tex.SetTexelSnappingBias, tex, 0) end
	return tex
end

-- A screen too small for the window at its own size: it is scaled down to fit, by width as well
-- as height. Checked again whenever the interface scale or the resolution changes.
local function fitWindow()
	if not win then return end
	local pw = UIParent.GetWidth and UIParent:GetWidth()
	local ph = UIParent.GetHeight and UIParent:GetHeight()
	local k = 1
	if type(ph) == "number" and ph > 0 then k = math.min(k, ph * 0.9 / H) end
	if type(pw) == "number" and pw > 0 then k = math.min(k, pw * 0.95 / W) end
	k = math.max(0.4, math.min(1, k))
	if math.abs((win:GetScale() or 1) - k) > 0.001 then win:SetScale(k) end
end

-- The window itself on the pixel grid: with its own corner between two pixels every border
-- inside it is too, whatever its offset. Never while it is being dragged: StartMoving owns the
-- anchors until it is let go.
local function alignWindow()
	if not win or moving or not PX_KNOWN then return end
	local parent = win:GetParent() or UIParent
	local l, b = win:GetLeft(), win:GetBottom()
	local pl, pb = parent:GetLeft(), parent:GetBottom()
	if not (l and b and pl and pb) then return end
	local k = (parent:GetEffectiveScale() or 1) / (win:GetEffectiveScale() or 1)
	win:ClearAllPoints()
	win:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", snap(l - pl * k), snap(b - pb * k))
end

----------------------------------------------------------------------------------------------------

-- Light text on a dark panel, with a soft shadow one pixel down and right. The window draws no
-- dark text on a light fill, so no shadow is ever drawn under dark text, and nothing uses OUTLINE:
-- an outline on this size of text is a fake bold that thickens the strokes and blurs the counters.
local function fs(parent, size, c, layer)
	-- a font object first: if SetFont is refused the text still shows
	local f = parent:CreateFontString(nil, layer or "OVERLAY", "GameFontHighlight")
	f:SetFont(FONT, size, "")
	f:SetTextColor(c[1], c[2], c[3])
	f:SetShadowColor(0, 0, 0, 0.55)
	onPixel(function() f:SetShadowOffset(PX, -PX) end)
	f:SetJustifyH("LEFT")
	f:SetWordWrap(false)
	return f
end

-- A texture `n` whole pixels inside its parent's edges: on an icon that is exactly where the
-- frame's own border ends, so the art meets the border with no dark strip of fill between them.
local function inset(tex, n)
	onPixel(function()
		local d = n * PX
		tex:ClearAllPoints()
		tex:SetPoint("TOPLEFT", d, -d)
		tex:SetPoint("BOTTOMRIGHT", -d, d)
	end)
	return tex
end

-- A line `n` pixels thick, pinned along one edge of its parent.
local function hairline(parent, where, n, c)
	local t = crisp(parent:CreateTexture(nil, "BORDER"))
	onPixel(function()
		local d = (n or 1) * PX
		t:ClearAllPoints()
		if where == "top" then t:SetPoint("TOPLEFT"); t:SetPoint("TOPRIGHT"); t:SetHeight(d)
		elseif where == "bottom" then t:SetPoint("BOTTOMLEFT"); t:SetPoint("BOTTOMRIGHT"); t:SetHeight(d)
		elseif where == "left" then t:SetPoint("TOPLEFT"); t:SetPoint("BOTTOMLEFT"); t:SetWidth(d)
		else t:SetPoint("TOPRIGHT"); t:SetPoint("BOTTOMRIGHT"); t:SetWidth(d) end
	end)
	if c then color(t, c) end
	return t
end

-- A filled rectangle with a border `t` screen pixels thick (one by default).
local function box(f, bg, line, t)
	t = t or 1
	f.bg = crisp(f:CreateTexture(nil, "BACKGROUND"))
	f.bg:SetAllPoints()
	if bg then color(f.bg, bg) else f.bg:Hide() end
	f.edges = {}
	for i = 1, 4 do
		local e = crisp(f:CreateTexture(nil, "BORDER"))
		f.edges[i] = e
		if i == 1 then e:SetPoint("TOPLEFT"); e:SetPoint("TOPRIGHT")
		elseif i == 2 then e:SetPoint("BOTTOMLEFT"); e:SetPoint("BOTTOMRIGHT")
		elseif i == 3 then e:SetPoint("TOPLEFT"); e:SetPoint("BOTTOMLEFT")
		else e:SetPoint("TOPRIGHT"); e:SetPoint("BOTTOMRIGHT") end
		if line then color(e, line) else e:Hide() end
	end
	f.lineW = t
	onPixel(function()
		local d = f.lineW * PX
		f.edges[1]:SetHeight(d); f.edges[2]:SetHeight(d)
		f.edges[3]:SetWidth(d); f.edges[4]:SetWidth(d)
	end)
end

-- The border of an existing box, in pixels: the picked slot's is one thicker than the rest.
local function lineWidth(f, n)
	if f.lineW == n then return end
	f.lineW = n
	local d = n * PX
	f.edges[1]:SetHeight(d); f.edges[2]:SetHeight(d)
	f.edges[3]:SetWidth(d); f.edges[4]:SetWidth(d)
end

-- A colour part of the way to white, for the quality border under the mouse. Worked out once.
local brighter = setmetatable({}, { __mode = "k", __index = function(t, c)
	local b = { c[1] + (1 - c[1]) * 0.45, c[2] + (1 - c[2]) * 0.45, c[3] + (1 - c[3]) * 0.45 }
	rawset(t, c, b)
	return b
end })

local function edge(f, c)
	for i = 1, 4 do
		if c then color(f.edges[i], c); f.edges[i]:Show() else f.edges[i]:Hide() end
	end
end

-- Tooltips. One tooltip only: with "always compare" on, this client puts its comparison tooltips
-- next to any item tooltip an addon frame shows, also one set from the equipped slot, so a worn
-- item was compared with itself. While the tooltip belongs to this window the game's own opt-out
-- is set (GameTooltip_SuppressAutomaticCompareItem; the game clears it when the tooltip hides),
-- and whatever still comes up (Shift) is hidden, one frame later when the game asked for it: its
-- tooltip code must not be interrupted halfway.
local tipOwner
local function oursIsUp() return tipOwner ~= nil and GameTooltip:GetOwner() == tipOwner end
local function noAutoCompare()
	if GameTooltip_SuppressAutomaticCompareItem then pcall(GameTooltip_SuppressAutomaticCompareItem, GameTooltip) end
end
local function hideCompare()
	if GameTooltip_HideShoppingTooltips then pcall(GameTooltip_HideShoppingTooltips, GameTooltip) end
	if ShoppingTooltip1 then ShoppingTooltip1:Hide() end
	if ShoppingTooltip2 then ShoppingTooltip2:Hide() end
end
local comparePending = false
local function dropCompare()
	comparePending = false
	if oursIsUp() then hideCompare() end
end
local function compareShown()
	if comparePending or not oursIsUp() then return end
	comparePending = true
	C_Timer.After(0, dropCompare)
end
local function hookCompare()
	if ShoppingTooltip1 and ShoppingTooltip1.HookScript then ShoppingTooltip1:HookScript("OnShow", compareShown) end
	if ShoppingTooltip2 and ShoppingTooltip2.HookScript then ShoppingTooltip2:HookScript("OnShow", compareShown) end
	if hooksecurefunc then
		-- already shown and only moved next to our tooltip: OnShow does not fire for that
		if type(GameTooltip_ShowCompareItem) == "function" then hooksecurefunc("GameTooltip_ShowCompareItem", compareShown) end
		if TooltipComparisonManager and TooltipComparisonManager.AnchorShoppingTooltips then
			hooksecurefunc(TooltipComparisonManager, "AnchorShoppingTooltips", compareShown)
		end
	end
end

-- Where a tooltip opens, so it never covers what it describes:
--   "right" / "left"  beside a character-sheet tile, over the middle of the sheet
--   "above"           over a weapon tile
--   "sheet"           for anything in the right half: over the character sheet, level with it
local function tipOpen(owner, side)
	tipOwner = owner
	pcall(GameTooltip.SetClampedToScreen, GameTooltip, true)  -- our anchors do not flip at the screen edge
	if side == "right" or side == "left" or side == "above" or side == "sheet" then
		GameTooltip:SetOwner(owner, "ANCHOR_NONE")
		GameTooltip:ClearAllPoints()
		if side == "right" then GameTooltip:SetPoint("TOPLEFT", owner, "TOPRIGHT", 8, 0)
		elseif side == "left" then GameTooltip:SetPoint("TOPRIGHT", owner, "TOPLEFT", -8, 0)
		elseif side == "above" then GameTooltip:SetPoint("BOTTOM", owner, "TOP", 0, 8)
		else
			local k = (owner:GetEffectiveScale() or 1) / (GameTooltip:GetEffectiveScale() or 1)
			local gap = ((owner:GetLeft() or 0) - (win.whoSheet:GetRight() or 0)) * k
			GameTooltip:SetPoint("TOPRIGHT", owner, "TOPLEFT", -math.max(0, gap) - 8, 0)
		end
	else
		GameTooltip:SetOwner(owner, side or "ANCHOR_RIGHT")
	end
	noAutoCompare()  -- after SetOwner, which resets it; before the item is set
end
local function tipShow()
	noAutoCompare()
	GameTooltip:Show()
	hideCompare()
end
local function tipLeave()
	tipOwner = nil
	GameTooltip:Hide()
end
-- The frame under the mouse was hidden: the game sends no OnLeave for that.
local function tipDrop()
	if tipOwner == nil then return end
	if GameTooltip:GetOwner() == tipOwner then GameTooltip:Hide() end
	if tipOwner.onHover then tipOwner.onHover(tipOwner, false) end  -- or a button keeps its hover fill
	tipOwner = nil
end

local function tip(f, title, body, side)
	f:SetScript("OnEnter", function(self)
		if self.onHover then self.onHover(self, true) end  -- a tooltip must not cost a button its hover
		tipOpen(self, side)
		local head, b = title, body
		if type(head) == "function" then head = head(self) end
		if type(b) == "function" then b = b(self) end  -- may return nothing: then there is no second line
		GameTooltip:SetText(type(head) == "string" and head or "", 1, 1, 1)
		if type(b) == "string" and b ~= "" then GameTooltip:AddLine(b, 1, 0.82, 0, true) end
		tipShow()
	end)
	f:SetScript("OnLeave", function(self)
		if self.onHover then self.onHover(self, false) end
		tipLeave()
	end)
end

-- Buttons. A primary button wears the look of the selected half of Goes first / Never worn: a
-- dark fill, a one-pixel gold border and gold text. Under the mouse the fill lifts a little; one
-- that cannot be pressed turns its border and text grey and dims. Secondary buttons have a plain
-- grey border and light text. Nothing is a filled plate with dark text: dark letters on a light
-- fill carry the same black shadow as everything else, which makes them look smeared.
-- The grey of a button that cannot be pressed is COL.muted at 0.7, not COL.dim at 0.5: over the
-- fill and the panel behind it that composites to #787C85 on #242835, which is 3.4:1, where the
-- dimmer pair comes out at 2.05:1, below the 3:1 a reader needs for text this size.
local OFF_ALPHA = 0.7
local function paintButton(b)
	if not b.primary then return end
	local on = b.enabled ~= false
	color(b.bg, (on and b.over) and COL.selHi or COL.sel)
	edge(b, on and COL.gold or COL.line2)
	b.label:SetTextColor(unpack(on and COL.gold or COL.muted))
	b:SetAlpha(on and 1 or OFF_ALPHA)
end

local function textButton(parent, label, w, h, primary)
	local b = CreateFrame("Button", nil, parent)
	onPixel(function() b:SetSize(snap(w), snap(h)) end)
	box(b, primary and COL.sel or nil, primary and COL.gold or COL.line2)
	b.label = fs(b, 13, primary and COL.gold or COL.text)
	b.label:SetPoint("CENTER")
	b.label:SetText(label)
	if primary then
		b.primary, b.enabled = true, true
		b.onHover = function(self, over) self.over = over; paintButton(self) end
		b:SetScript("OnEnter", function(self) self.onHover(self, true) end)
		b:SetScript("OnLeave", function(self) self.onHover(self, false) end)
		-- hidden under the mouse, a button is sent no OnLeave and would come back lit
		b:HookScript("OnHide", function(self) self.onHover(self, false) end)
		paintButton(b)
	end
	return b
end

-- Dimming a button that cannot do anything yet. A primary one also loses its gold.
local function enable(b, on)
	b.enabled = on and true or false
	if b.primary then paintButton(b) else b:SetAlpha(on and 1 or 0.45) end
end

-- One of the game's own button pictures, centred on a button.
local ART = {
	close = { "Interface\\Buttons\\UI-Panel-MinimizeButton-Up", 0.1875, 0.78125, 0.21875, 0.78125 },
	down = { "Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up" },
	up = { "Interface\\ChatFrame\\UI-ChatIcon-ScrollUp-Up" },
	bug = { "Interface\\HelpFrame\\HelpIcon-Bug" },
	arrow = { "Interface\\ChatFrame\\ChatFrameExpandArrow" },  -- the game's submenu arrow, pointing right
}
local function pic(parent, which, size, c)
	local a = ART[which]
	local tex = parent:CreateTexture(nil, "ARTWORK")
	tex:SetSize(size, size)
	tex:SetTexture(a[1])
	if a[2] then tex:SetTexCoord(a[2], a[3], a[4], a[5]) end
	if c then tex:SetVertexColor(c[1], c[2], c[3]) end
	return tex
end
local function art(b, which, size)
	local tex = pic(b, which, size)
	tex:SetPoint("CENTER")
	b.art, b.role = tex, which
	return tex
end

-- Item icons. Every item picture the game hands out carries a dark edge of its own
-- inside the 64x64 square; cropping it off is what every addon on this client does (EllesmereUI
-- crops 0.08, so do its bags and the dungeon journal). The art is then laid in exactly as far as
-- the frame's border reaches, counted in whole pixels like the border itself: a border measured
-- in frame units and an inset measured in frame units leave a sliver of the dark fill showing
-- between them once the border is put on the pixel grid.
local ICON_CROP = 0.08
local function iconTex(parent, pixels, layer)
	local t = parent:CreateTexture(nil, layer or "ARTWORK")
	t:SetTexCoord(ICON_CROP, 1 - ICON_CROP, ICON_CROP, 1 - ICON_CROP)
	return inset(t, pixels)
end

-- The game's own item highlight, the one every item button on this client lights up with
-- (Interface\Buttons\ButtonHilight-Square, added over the art). `lit` marks what is picked and
-- stays up; `hot` is the fainter one the game shows by itself while the mouse is over the button.
local HILIGHT = "Interface\\Buttons\\ButtonHilight-Square"
local LIT_ALPHA, HOT_ALPHA = 0.6, 0.28
local function highlight(b, pixels, layer, alpha, sub)
	local t = b:CreateTexture(nil, layer, nil, sub)
	t:SetTexture(HILIGHT)
	t:SetBlendMode("ADD")
	t:SetAlpha(alpha)
	return inset(t, pixels)
end
-- A bar `n` pixels tall along the bottom edge of a tile, inside its border: what marks the item
-- the slot is wearing now, in the queue. A bar rather than a highlight over the art, which at
-- this size is as faint as the one on the character sheet.
local function bottomBar(b, inset, n, c)
	local t = crisp(b:CreateTexture(nil, "OVERLAY"))
	onPixel(function()
		t:ClearAllPoints()
		t:SetPoint("BOTTOMLEFT", inset * PX, inset * PX)
		t:SetPoint("BOTTOMRIGHT", -inset * PX, inset * PX)
		t:SetHeight(n * PX)
	end)
	color(t, c)
	t:Hide()
	return t
end

-- A plain cross in the panel's own grey: two drawn lines.
local function cross(b, size, c)
	local h = size / 2
	for i = 1, 2 do
		local l = crisp(b:CreateLine(nil, "ARTWORK"))
		l:SetColorTexture(c[1], c[2], c[3])
		onPixel(function() l:SetThickness(2 * PX) end)  -- a diagonal cannot be crisp, but it can be two pixels
		l:SetStartPoint("CENTER", b, -h, i == 1 and h or -h)
		l:SetEndPoint("CENTER", b, h, i == 1 and -h or h)
	end
end

-- The mark on a condition the game hides inside dungeons and raids.
-- short: the one word, for the narrow columns of a menu.
local function tag(parent, short)
	local t = CreateFrame("Frame", nil, parent)
	onPixel(function() t:SetHeight(snapEven(16)) end)  -- centred in its row
	box(t, nil, COL.orange)
	t.label = fs(t, 10, COL.orange)
	t.label:SetPoint("CENTER")
	t.label:SetText(short and "OUTDOORS" or "OUTDOORS ONLY")
	-- as wide as the word, with a floor rather than a fixed box: an 84-unit minimum for a 45-unit
	-- word is most of the slack that pushes a three-column menu out of the panel
	onPixel(function() t:SetWidth(snap(math.max(short and 44 or 62, t.label:GetStringWidth() + 10))) end)
	return t
end

-- A plus: two bars, each two pixels thick.
local function plusSign(b, size, c)
	for i = 1, 2 do
		local t = crisp(b:CreateTexture(nil, "ARTWORK"))
		onPixel(function()  -- centred both ways in an even button
			t:SetSize(i == 1 and snapEven(size) or 2 * PX, i == 1 and 2 * PX or snapEven(size))
		end)
		t:SetPoint("CENTER")
		color(t, c)
	end
end

-- A drag handle: two columns of three dots, each dot two pixels square on a four-pixel step.
local function grip(parent, c)
	local g = CreateFrame("Frame", nil, parent)
	onPixel(function() g:SetSize(6 * PX, 10 * PX) end)  -- two columns of three dots, 2 px on a 4 px step
	for i = 0, 5 do
		local d = g:CreateTexture(nil, "ARTWORK")
		onPixel(function()
			d:SetSize(2 * PX, 2 * PX)
			d:ClearAllPoints()
			d:SetPoint("TOPLEFT", (i % 2) * 4 * PX, -math.floor(i / 2) * 4 * PX)
		end)
		color(d, c)
	end
	return g
end

-- An on/off switch: 30 x 18 with a knob.
local function switch(parent)
	local b = CreateFrame("Button", nil, parent)
	onPixel(function() b:SetSize(snap(30), snapEven(18)) end)
	box(b, COL.goldDark, COL.gold)
	b.knob = crisp(b:CreateTexture(nil, "ARTWORK"))
	onPixel(function() b.knob:SetSize(snapEven(12), snapEven(12)) end)  -- centred in b
	return b
end

local function setSwitch(b, on, offColor)
	local c = on and COL.gold or (offColor or COL.muted)
	color(b.bg, on and COL.goldDark or COL.raised)
	edge(b, c)
	color(b.knob, c)
	b.knob:ClearAllPoints()
	b.knob:SetPoint(on and "RIGHT" or "LEFT", on and -3 * PX or 3 * PX, 0)
end

local function check(parent, label, get, set)
	local b = CreateFrame("Button", nil, parent)
	onPixel(function() b:SetSize(snap(300), snapEven(20)) end)
	b.mark = CreateFrame("Frame", nil, b)
	onPixel(function() b.mark:SetSize(snapEven(16), snapEven(16)) end)  -- centred in b: both even
	b.mark:SetPoint("LEFT")
	box(b.mark, COL.bg, COL.line2)
	b.fill = inset(b.mark:CreateTexture(nil, "ARTWORK"), 3)
	color(b.fill, COL.gold)
	b.label = fs(b, 13, COL.text)
	b.label:SetPoint("LEFT", b.mark, "RIGHT", 8, 0)
	b.label:SetText(label)
	b.get = get
	b:SetScript("OnClick", function()
		set(not get())
		ns.refreshWindow()
	end)
	return b
end

----------------------------------------------------------------------------------------------------
-- Items and labels

local CI = C_Item or {}
local InstantInfo = CI.GetItemInfoInstant or GetItemInfoInstant
local ItemInfo = CI.GetItemInfo or GetItemInfo
local QUESTION = 134400

local function iconOf(id)
	if CI.GetItemIconByID then
		local icon = CI.GetItemIconByID(id)
		if icon then return icon end
	end
	if InstantInfo then
		local _, _, _, _, icon = InstantInfo(id)
		if icon then return icon end
	end
	return QUESTION
end

local function qualityOf(id)
	local q
	if CI.GetItemQualityByID then q = CI.GetItemQualityByID(id) end
	if q == nil and ItemInfo then q = select(3, ItemInfo(id)) end
	return QUALITY[q or 1] or QUALITY[1]
end

-- The item's tooltip.
local function itemTip(id)
	if not pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. id) then GameTooltip:SetText("item " .. id, 1, 1, 1) end
end

local function nameOf(id)
	local name = ItemInfo and ItemInfo(id)
	return name or ("item " .. id)
end

local function title(s)
	return (s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

-- What a condition reads as on a chip: the same wording as in the editor (Catalog.lua).
function ns.chipLabel(w)
	return ns.cat.label(w)
end

local function clock(sec)
	sec = math.ceil(sec)
	if sec >= 3600 then return ("%d h"):format(math.floor(sec / 3600 + 0.5)) end
	return ("%d:%02d"):format(math.floor(sec / 60), sec % 60)
end

local function ago(sec)
	if sec < 90 then return "a minute" end
	if sec < 5400 then return math.floor(sec / 60 + 0.5) .. " min" end
	if sec < 129600 then return math.floor(sec / 3600 + 0.5) .. " h" end
	return math.floor(sec / 86400 + 0.5) .. " days"
end

local function hint(text)
	if not win then return end
	win.hint:SetText(text or "")
	hintUntil = GetTime() + 6
end

----------------------------------------------------------------------------------------------------
-- Editing through the engine

local function queueOf(slot)
	local d = E.settings()
	local s = d.profiles[E.viewed()].slots[slot]
	return s and s.queue or EMPTY
end

local function copy(t)
	local out = {}
	for i, v in ipairs(t) do out[i] = v end
	return out
end

-- A slot with no queue shows what it wears as its first tile. That tile is only drawn: nothing is
-- saved until an item is added, and then the worn one is written in front of it. Not when the
-- worn item is there through an exception.
local function standInOf(slot)
	if #queueOf(slot) > 0 then return nil end
	local worn = E.wornId(slot)
	if not worn then return nil end
	for _, e in ipairs(E.exceptionsOf(slot, E.viewed())) do
		if e.item == worn then return nil end
	end
	return worn
end

local function addToQueue(slot, id)
	if not E.fits(id, slot) then
		hint(nameOf(id) .. " does not go in " .. E.SLOT_LABEL[slot] .. ".")
		return false
	end
	local q = copy(queueOf(slot))
	for _, have in ipairs(q) do
		if have == id then hint(nameOf(id) .. " is already in this queue."); return false end
	end
	local first = standInOf(slot)
	if first == id then
		hint(nameOf(id) .. " is what you wear and is already shown. Add a second item to start swapping.")
		return false
	end
	if first then q[1] = first end
	q[#q + 1] = id
	E.setQueue(slot, q)
	pickerDirty = true
	hint(first and ("The item you wear stays first. Drag " .. nameOf(id) .. " in front of it to wear that instead.") or "")
	QS.toEnd = true  -- it went on: bring the end of the queue into view (here, after the three
	return true      -- refusals above, which must not scroll the viewport)
end

local function removeFromQueue(slot, index)
	local q = copy(queueOf(slot))
	if not q[index] then return end
	table.remove(q, index)
	E.setQueue(slot, q)
	pickerDirty = true
end

local function moveInQueue(slot, from, to)
	local q = copy(queueOf(slot))
	if not q[from] or not q[to] or from == to then return end
	table.insert(q, to, table.remove(q, from))
	E.setQueue(slot, q)
end

local function moveException(slot, from, to)
	local list = E.exceptionsOf(slot, E.viewed())
	if not list[from] or not list[to] or from == to then return end
	local ids = {}
	for i, e in ipairs(list) do ids[i] = e.id end
	table.insert(ids, to, table.remove(ids, from))
	E.setExceptionOrder(slot, ids)
end

-- An item on the cursor (dragged from the bags or the character window) goes into the queue.
local function dropCursor()
	if not selected then return false end
	local kind, id = GetCursorInfo()
	if kind ~= "item" or not id then return false end
	ClearCursor()
	dropAt = GetTime()
	addToQueue(selected, id)
	ns.arm()
	ns.refreshWindow()
	return true
end

ns.ui = { standInOf = standInOf, addToQueue = addToQueue, removeFromQueue = removeFromQueue, moveInQueue = moveInQueue,
	moveException = moveException }

----------------------------------------------------------------------------------------------------
-- Character sheet

local LEFT_SLOTS = { 1, 2, 3, 15, 5, 4, 19, 9 }
local RIGHT_SLOTS = { 10, 6, 7, 8, 11, 12, 13, 14 }
local WEAPON_SLOTS = { 16, 17, 18 }
local tiles = {}  -- [slot] = tile
local paintTile      -- set below; a tile's hover hooks call it

local function takeMacro(what)
	tipLeave()
	local ok, why = ns.pickupMacro(what)
	if not ok and why then ns.say(why) end
end

local function tileEnter(self)
	tipOpen(self, self.tipSide)
	local label = E.SLOT_LABEL[self.slot]
	if E.wornId(self.slot) then
		GameTooltip:SetInventoryItem("player", self.slot)
	else
		GameTooltip:SetText(label, 1, 1, 1)
		GameTooltip:AddLine("Nothing equipped", 0.6, 0.6, 0.6)
	end
	if E.SLOT_LABEL[self.slot] then
		local slot = self.slot
		local qn = #queueOf(slot)
		local excs = E.exceptionsOf(slot, E.viewed())
		if qn > 0 or #excs > 0 then
			GameTooltip:AddLine(("%s: %d in its queue, %d exception%s."):format(label, qn, #excs, #excs == 1 and "" or "s"),
				0.6, 0.8, 1, true)
		end
		-- the same states the label beside a tile shows; the left column has no label
		local held = false
		for _, e in ipairs(excs) do
			if e.on ~= false and E.isHeld(e.id) then held = true; break end
		end
		local d = E.settings()
		local why = E.offReason(slot, E.viewed())
		if why then
			-- The engine knows which of the two it is, and they do not behave alike: say so.
			GameTooltip:AddLine(why == "hand"
				and "Auto-swap off: you equipped this by hand. The next profile switch turns it back on."
				or ('Auto-swap off: you turned it off in "' .. E.viewed() .. '". It stays off in that profile.'), 0.94, 0.63, 0.44, true)
		elseif not d.auto then
			GameTooltip:AddLine("Swapping is off for every slot.", 0.94, 0.63, 0.44, true)
		elseif held then
			GameTooltip:AddLine("An exception is on here now.", 0.56, 0.84, 0.58, true)
		end
		GameTooltip:AddLine("Click for its queue and exceptions.", 1, 0.82, 0, true)
		-- Auto-swap is turned on and off by right-clicking the tile, so this is the one place that
		-- says so. The line reads the way the slot is now, both in the left column, which has no
		-- label beside it, and everywhere else.
		if not d.auto then
			GameTooltip:AddLine("Right-click: nothing, while swapping is off for every slot.", 0.6, 0.6, 0.6, true)
		else
			GameTooltip:AddLine(why and ('Right-click: turn auto-swap on in "' .. E.viewed() .. '".')
				or ('Right-click: turn auto-swap off in "' .. E.viewed() .. '".'), 1, 0.82, 0, true)
		end
	else
		GameTooltip:AddLine("Grule does not manage this slot.", 0.6, 0.6, 0.6, true)
	end
	tipShow()
end

-- Turn a slot's auto-swap on or off, saying why when it cannot be. Reached by right-clicking the
-- slot's tile, and by nothing else in the window.
function ns.ui.toggleSlotAuto(slot)
	local d = E.settings()
	if not E.SLOT_LABEL[slot] then return false end
	-- An empty slot toggles like any other and stays off when a queue is added to it later. A
	-- blocker still saves the setting and only says why it has no effect right now, so the setting
	-- is in place when the blocker goes.
	local blocked
	if not d.auto then
		blocked = 'Automatic swapping is off for every slot, so this has no effect until "Swap automatically out of combat" is on.'
	end
	do
		local off = not E.offReason(slot, E.viewed())
		E.setManual(slot, off, E.viewed())
		ns.arm()
		hint(("%s: auto-swap %s in \"%s\". Right-click again to turn it %s.%s"):format(
			E.SLOT_LABEL[slot], off and "off" or "on", E.viewed(), off and "on" or "off",
			blocked and (" " .. blocked) or ""))
		ns.refreshWindow()
		return true
	end
end

local function makeTile(parent, labels, slot)
	local b = CreateFrame("Button", nil, parent)
	b.slot = slot
	onPixel(function() b:SetSize(snap(44), snap(44)) end)
	box(b, COL.bar, COL.line, 2)
	b.icon = iconTex(b, 2)
	b.glyph = fs(b, 9, COL.line2)
	b.glyph:SetPoint("CENTER")
	b.glyph:SetWidth(40)  -- "Main hand" takes two lines inside the tile
	b.glyph:SetWordWrap(true)
	b.glyph:SetJustifyH("CENTER")
	-- The picked slot: its quality border turns gold and grows by a pixel, and its labels turn
	-- white. Under the mouse the quality border brightens instead, which needs no frame of its own:
	-- a highlight over the art is too faint to find at a glance, and a gold ring would be a second
	-- border around one icon.
	-- A strip the colour of the panel behind each label: with no gutter, a right-column label is
	-- drawn over the model, and plain text on a figure is unreadable. The strip is as wide as the
	-- text that is actually there, and goes away with it.
	b.countBg = crisp(labels:CreateTexture(nil, "BACKGROUND"))
	b.subBg = crisp(labels:CreateTexture(nil, "BACKGROUND"))
	color(b.countBg, COL.sheet, 0.8); color(b.subBg, COL.sheet, 0.8)  -- the sheet's colour: what is behind them
	b.countBg:Hide(); b.subBg:Hide()
	b.count = fs(labels, 11, COL.gold)
	b.sub = fs(labels, 11, COL.muted)
	b.strips = { { b.countBg, b.count }, { b.subBg, b.sub } }  -- built once, not on every paint
	onPixel(function()
		for _, pair in ipairs(b.strips) do
			-- a FontString is as tall as the font makes it, which is not a whole number of pixels:
			-- the strip takes a snapped height of its own and is centred on the text
			pair[1]:ClearAllPoints()
			pair[1]:SetPoint("LEFT", pair[2], "LEFT", -3 * PX, 0)
			pair[1]:SetPoint("RIGHT", pair[2], "RIGHT", 3 * PX, 0)
			pair[1]:SetHeight(snapEven(16))
		end
	end)
	if not E.SLOT_LABEL[slot] then b:SetAlpha(0.35) end  -- shirt, tabard: shown, not managed
	b:SetScript("OnEnter", tileEnter)
	b:SetScript("OnLeave", tipLeave)
	-- after the SetScripts, never before: SetScript throws away whatever was hooked onto it
	if E.SLOT_LABEL[slot] then
		b:HookScript("OnEnter", function(self) self.over = true; paintTile(self) end)
		b:HookScript("OnLeave", function(self) self.over = nil; paintTile(self) end)
	end
	if E.SLOT_LABEL[slot] then
		b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		b:SetScript("OnClick", function(self, button)
			-- Right-click turns this slot's auto-swap on or off, wherever the window is and whatever
			-- is selected: it does not pick the slot. With something on the cursor it does nothing,
			-- so a right-click meant to put an item down is not read as a toggle.
			if button == "RightButton" then
				if GetCursorInfo and GetCursorInfo() then return end
				ns.ui.toggleSlotAuto(self.slot)
				return
			end
			if ns.editor.dirty() then
				-- a stray click must not throw away an exception that is being written
				ns.editor.say("Save or cancel this exception first.")
				ns.refreshWindow()
				return
			end
			selected = selected ~= self.slot and self.slot or nil
			-- a second click on the slot already open goes back to the profile page, so the record is
			-- that page, not a second copy of the slot's
			ns.nav.push(selected and { kind = "slot", slot = selected } or { kind = "profile" })
			if win.picker then win.picker:Hide() end
			win.menu:Hide()
			hint("")
			ns.refreshWindow()
		end)
		-- taken onto an action bar like a spell from the spellbook
		b:RegisterForDrag("LeftButton")
		b:SetScript("OnDragStart", function(self) takeMacro(self.slot) end)
	end
	tiles[slot] = b
	return b
end

-- "2 queued" over "2 exceptions"; a single line sits level with the middle of the tile.
local function placeLabels(b, two)
	local a = b.anchors
	local c, s = two and a.top or a.one, two and a.bottom or a.one
	local function put(f, p2)
		local x = p2[3] >= 0 and snap(p2[3]) or -snap(-p2[3])
		local y = p2[4] >= 0 and snap(p2[4]) or -snap(-p2[4])
		f:ClearAllPoints(); f:SetPoint(p2[1], b, p2[2], x, y)
	end
	put(b.count, c); put(b.sub, s)
end

function paintTile(b)
	local slot = b.slot
	local id = E.wornId(slot)
	local managed = E.SLOT_LABEL[slot] ~= nil
	local picked = managed and selected == slot
	local border
	if id then
		b.icon:SetTexture(iconOf(id))
		b.icon:Show()
		b.glyph:SetText("")
		color(b.bg, COL.bar)
		border = qualityOf(id)
	else
		b.icon:Hide()
		b.glyph:SetText(E.SLOT_LABEL[slot] or "")
		b.glyph:SetTextColor(unpack(picked and COL.white or COL.line2))  -- the slot's name, on a picked empty tile
		color(b.bg, picked and COL.sel or COL.empty)
		border = COL.emptyLine  -- an empty slot has no quality to colour: picked, it goes gold too
	end
	-- picked beats hovered: a gold border has nothing brighter to go to
	if picked then border = COL.gold elseif b.over then border = brighter[border] end
	lineWidth(b, picked and 3 or 2)
	edge(b, border)
	if not managed then
		b.count:SetText(""); b.sub:SetText("")
		if b.countBg then b.countBg:Hide(); b.subBg:Hide() end
		return
	end
	local d = E.settings()
	local qn = #queueOf(slot)
	local excs = E.exceptionsOf(slot, E.viewed())
	local held = false
	for _, e in ipairs(excs) do
		if e.on ~= false and E.isHeld(e.id) then held = true; break end
	end
	-- A slot that is not swapping is greyed: the icon desaturated and dimmed, so it reads as off at a
	-- glance and not only from the small line under it. The border and the "auto-swap off" line are
	-- left alone. Picked and hovered still read, because both live on the border, which is not
	-- dimmed with the icon, and a picked empty tile takes its colour from the background.
	local off = (E.offReason(slot, E.viewed()) or not d.auto) and true or false
	if b.icon.SetDesaturated then b.icon:SetDesaturated(off) end
	b.icon:SetAlpha(off and 0.45 or 1)
	local sub, c = "", COL.muted
	if E.offReason(slot, E.viewed()) then sub, c = "auto-swap off", COL.orange
	elseif held then sub, c = "exception on", COL.green
	elseif #excs > 0 then sub = #excs .. (#excs > 1 and " exceptions" or " exception") end
	local count = qn > 1 and (qn .. " queued") or ""
	if b.quiet then
		-- the left column has the model beside it: its tooltip carries all of this instead
		b.count:SetText(""); b.sub:SetText("")
		if b.countBg then b.countBg:Hide(); b.subBg:Hide() end
		return
	end
	b.count:SetText(count)
	b.sub:SetText(sub)
	-- The strip is cut to the text, so the text has to be measured; only when it changed, though.
	-- This runs for every labelled tile on every repaint, and a repaint can run ten times a
	-- second. A weapon label is not over the model and needs no strip at all.
	if b.lastCount ~= count or b.lastSub ~= sub then
		b.lastCount, b.lastSub = count, sub
		for i, pair in ipairs(b.strips) do
			local text = (i == 1) and count or sub
			if text == "" then
				pair[1]:Hide()
			else
				pair[2]:SetWidth(math.min(b.labelW or SH.labelW, pair[2]:GetStringWidth()))
				pair[1]:SetShown(b.overModel == true)
			end
		end
	end
	-- the count turns white on the picked slot; the state keeps its own colour, which is the
	-- whole point of it (orange for auto-swap off, green for an exception on)
	b.sub:SetTextColor(c[1], c[2], c[3])
	b.count:SetTextColor(unpack(picked and COL.white or COL.gold))
	local two = count ~= "" and sub ~= ""
	if b.two ~= two then b.two = two; placeLabels(b, two) end
end

-- The character model. `CreateFrame("PlayerModel")` with `SetUnit("player")` is what the addons
-- on this client use for a character doll (EllesmereUI's skin for the character sheet, its
-- unit-frame portraits, OneForAll's gear planner with DressUpModel), so it is known to work
-- here; it is still built inside a pcall, and the sheet lays out the same without it.
--
-- It stands between the two label gutters, so a queue or exception label never draws over it, and
-- it takes no mouse of its own: a drag that starts on it must still reach the tile under it.
-- Nothing is rendered while the window is away: OnHide clears the model, OnShow binds it again.
-- SetUnit reloads the whole model, so a change while the window is closed only marks it stale.
-- Facing, pose, place and camera are all put back after every load.
--
-- SetUnit copies the player as they stand in the world: their heading and whatever animation they
-- are playing. Without the calls below the figure can come up three-quarters turned, hunched
-- forward and low in the frame, because the player was mid-animation when the model was bound.
-- SetAnimation(0) is the stand pose, SetFacing(0) turns the figure to the front, and
-- SetPosition(0, 0, 0) undoes any drift the animation had already applied. None of it can be done
-- before the model has loaded: SetUnit returns at once and the model arrives a few frames later,
-- so this runs from OnModelLoaded, and once more a frame later in case that never comes.
local function poseModel(m)
	if not m then return end
	-- The stand animation, left to play. SetAnimation(0) is called on every load so the figure never
	-- inherits a run or a cast pose from the world, but it is not frozen: it moves like the game's
	-- own character sheet. The pause calls do work on this client, so a model that is paused has to
	-- be let go of explicitly rather than assumed to be running.
	if m.SetAnimation then pcall(m.SetAnimation, m, 0)
	elseif m.SetSequence then pcall(m.SetSequence, m, 0) end
	if m.SetPaused then pcall(m.SetPaused, m, false) end
	if m.SetAnimationSpeedMultiplier then pcall(m.SetAnimationSpeedMultiplier, m, 1) end
	if m.SetCamera then pcall(m.SetCamera, m, 0) end   -- the body camera, as EllesmereUI does
	-- the distance first: on some builds it is taken when the camera is set up, and a later call
	-- is ignored, which would leave the figure exactly the size it was before
	if m.SetCamDistanceScale then pcall(m.SetCamDistanceScale, m, SH.cam) end
	pcall(m.RefreshCamera, m)
	pcall(m.SetPortraitZoom, m, 0)                     -- 0 is the whole body, 1 a head and shoulders
	if m.SetCamDistanceScale then pcall(m.SetCamDistanceScale, m, SH.cam) end
	pcall(m.SetPosition, m, 0, 0, 0)
	pcall(m.SetFacing, m, 0)
end
ns.ui.poseModel = poseModel

local function buildModel(sheet, left, width, top, bottom)
	local ok, m = pcall(CreateFrame, "PlayerModel", nil, sheet)
	if not ok or type(m) ~= "table" then return end
	onPixel(function()
		m:ClearAllPoints()
		m:SetPoint("TOPLEFT", snap(left), -snap(top))
		m:SetSize(snap(width), snap(bottom - top))
	end)
	-- The 3D model wins over a sibling's art at the same level (EllesmereUI's skin says so), so it
	-- asks for the sheet's own level, below everything else. It is also built before the tiles and
	-- the label layer, so that even if this call is refused they are the later siblings and still
	-- draw over it: the order does not rest on the call going through.
	if m.SetFrameLevel then pcall(m.SetFrameLevel, m, (sheet:GetFrameLevel() or 1)) end
	if m.EnableMouse then pcall(m.EnableMouse, m, false) end
	-- nothing is drawn for a window that is not there; ClearModel on hide does the rest
	if m.SetKeepModelOnHide then pcall(m.SetKeepModelOnHide, m, false) end
	-- the camera is only right once the model is in: SetUnit loads it a few frames later
	if m.SetScript then
		m:SetScript("OnModelLoaded", function(self)
			poseModel(self)
			win.modelStale = false  -- not before: a bind during a loading screen never finishes
		end)
	end
	win.model = m
	win.modelStale = true
end

-- Bound again only when something changed while the window was away: SetUnit drops what is drawn
-- and the model pops back in a few frames later, which would flicker on every open.
local function showModel()
	local m = win and win.model
	if not m or not win.modelStale then return end
	-- the flag is cleared by OnModelLoaded, not here: SetUnit can be accepted during a loading
	-- screen and never finish, and then nothing would ever bind it again
	if not pcall(m.SetUnit, m, "player") then return end
	-- The pose cannot be set yet: the model is not there. OnModelLoaded does it; this second go a
	-- frame later is for a client that does not send that script, and costs one call when it does.
	if C_Timer and C_Timer.After then C_Timer.After(0, function() poseModel(win and win.model) end) end
end

local function hideModel()
	local m = win and win.model
	if not m then return end
	win.modelStale = true
	pcall(m.ClearModel, m)  -- nothing is rendered while the window is hidden
end

-- The player looks different: new gear, a form, a login. Only marked while the window is away.
-- Not PLAYER_EQUIPMENT_CHANGED: this addon swaps gear, and SetUnit reloads the whole model, so
-- every swap would blank the character for a few frames. UNIT_MODEL_CHANGED covers a look that
-- really changed, and the window binds again when it is shown anyway.
local MODEL_EVENTS = { UNIT_MODEL_CHANGED = true, UPDATE_SHAPESHIFT_FORM = true, PLAYER_ENTERING_WORLD = true }
local function modelChanged(event, unit)
	if not (win and win.model) then return end
	if event == "UNIT_MODEL_CHANGED" and unit and unit ~= "player" then return end
	win.modelStale = true
	if win:IsShown() then showModel() end
end

local function buildSheet()
	local sheet = CreateFrame("Frame", nil, win)
	onPixel(function()
		sheet:ClearAllPoints()
		sheet:SetPoint("TOPLEFT", 0, -snap(TITLE_H))
		sheet:SetSize(snap(LEFT_W), snap(H - TITLE_H))
	end)
	sheet.bg = crisp(sheet:CreateTexture(nil, "BACKGROUND"))
	sheet.bg:SetAllPoints()
	color(sheet.bg, COL.sheet)
	hairline(sheet, "right", 1, COL.line)
	-- the labels live above the model, whatever the model's own level turns out to be
	local labels = CreateFrame("Frame", nil, sheet)
	labels:SetAllPoints(sheet)
	labels:SetFrameLevel((sheet:GetFrameLevel() or 1) + 6)
	win.labels = labels
	win.sheet = sheet
	-- before the tiles on purpose: see buildModel
	buildModel(sheet, SH.modelX, MODEL_W, TOP, SH.modelBottom)

	-- who: name, level and class, centred over the model.
	win.who = fs(labels, 16, COL.gold)
	win.whoSub = fs(labels, 13, COL.text)
	win.whoSheet = sheet

	-- Every tile sits on a whole pixel: the sheet starts on one, so a snapped offset from its
	-- corner lands on one too, and the quality borders are all drawn alike. The right column has
	-- the gutter; the left column's labels are drawn over the model's empty left margin, on the
	-- layer above it.
	for i, slot in ipairs(LEFT_SLOTS) do
		local b = makeTile(sheet, labels, slot)
		onPixel(function()
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", snap(EDGE), -snap(TOP + (i - 1) * STEP))
		end)
		b.tipSide = "right"
		b.quiet = true  -- no room beside it that is not the model: the tooltip says it instead
		b.anchors = { one = { "LEFT", "RIGHT", LABEL_GAP, 0 }, top = { "TOPLEFT", "TOPRIGHT", LABEL_GAP, -7 }, bottom = { "BOTTOMLEFT", "BOTTOMRIGHT", LABEL_GAP, 7 } }
		b.count:SetWidth(SH.labelW); b.sub:SetWidth(SH.labelW)
	end
	for i, slot in ipairs(RIGHT_SLOTS) do
		local b = makeTile(sheet, labels, slot)
		onPixel(function()
			b:ClearAllPoints()
			b:SetPoint("TOPRIGHT", -snap(EDGE), -snap(TOP + (i - 1) * STEP))
		end)
		b.tipSide = "left"
		b.anchors = { one = { "RIGHT", "LEFT", -8, 0 }, top = { "TOPRIGHT", "TOPLEFT", -8, -7 }, bottom = { "BOTTOMRIGHT", "BOTTOMLEFT", -8, 7 } }
		b.labelW, b.overModel = SH.labelW, true  -- the right column's are the ones over the model
		b.count:SetWidth(SH.labelW); b.sub:SetWidth(SH.labelW)
		b.count:SetJustifyH("RIGHT"); b.sub:SetJustifyH("RIGHT")
	end
	-- The weapons (main hand, off hand, ranged) are a row with the same gap between them as the one
	-- between the slots above, straight under the model and centred on it. Their labels go where
	-- there is room: the main hand's to its left, the ranged one's to its right, the off hand's
	-- below.
	local x0 = SH.weaponX
	local WEAPON_ANCHORS = {
		{ one = { "RIGHT", "LEFT", -8, 0 }, top = { "BOTTOMRIGHT", "LEFT", -8, 1 }, bottom = { "TOPRIGHT", "LEFT", -8, -1 }, just = "RIGHT" },
		{ one = { "TOP", "BOTTOM", 0, -8 }, top = { "TOP", "BOTTOM", 0, -8 }, bottom = { "TOP", "BOTTOM", 0, -22 }, just = "CENTER" },
		{ one = { "LEFT", "RIGHT", 8, 0 }, top = { "BOTTOMLEFT", "RIGHT", 8, 1 }, bottom = { "TOPLEFT", "RIGHT", 8, -1 }, just = "LEFT" },
	}
	-- the label offsets are snapped, so they are placed again when the pixel changes size
	onPixel(function() for _, b in pairs(tiles) do if b.anchors then placeLabels(b, b.two) end end end)
	for i, slot in ipairs(WEAPON_SLOTS) do
		local b = makeTile(sheet, labels, slot)
		onPixel(function()
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", snap(x0 + (i - 1) * STEP), -snap(SH.weaponY))
		end)
		b.tipSide = "above"
		local a = WEAPON_ANCHORS[i]
		b.anchors = a
		-- the off hand's is centred under it; the other two have the room the centred row leaves
		-- beside them, which the sheet's width is chosen to make enough for the whole of a label
		local w = (i == 2) and 100 or SH.weaponLabelW
		b.labelW = w
		b.count:SetWidth(w); b.sub:SetWidth(w)
		b.count:SetJustifyH(a.just); b.sub:SetJustifyH(a.just)
	end
end

local function anchorLabels()
	for _, b in pairs(tiles) do
		b.two = false
		placeLabels(b, false)
	end
end

local function paintWho()
	-- read from the game every time, never remembered: a level or a form can change under us
	local name = UnitName and UnitName("player") or ""
	local level = UnitLevel and UnitLevel("player")
	local class = UnitClass and UnitClass("player")
	win.who:SetText(name or "")
	win.whoSub:SetText(("Level %s %s"):format(tostring(level or "?"), tostring(class or "")))
	-- the pair is centred over the model, not over the sheet: the gutter is on one side only
	local width = win.who:GetStringWidth() + 8 + win.whoSub:GetStringWidth()
	local mid = SH.modelX + MODEL_W / 2
	win.who:ClearAllPoints()
	win.who:SetPoint("TOPLEFT", win.whoSheet, "TOPLEFT", snap(math.max(8, mid - width / 2)), -snap(22))
	win.whoSub:ClearAllPoints()
	win.whoSub:SetPoint("LEFT", win.who, "RIGHT", snap(8), 0)
end

local function paintSheet()
	for _, b in pairs(tiles) do paintTile(b) end
end

----------------------------------------------------------------------------------------------------
-- Title bar: profile menu, report a problem, close

-- Closing on purpose (the button, /gr). Escape hides the window through UISpecialFrames without
-- asking: with a slot picked that only closes the slot (see OnHide).
local closing = false
closeWindow = function()
	closing = true
	pcall(win.Hide, win)
	closing = false
end

local function buildMenu()
	local m = CreateFrame("Frame", nil, win)
	m:SetFrameLevel(win:GetFrameLevel() + 30)
	m:EnableMouse(true)
	box(m, COL.bar, COL.line2)
	m.rows = {}
	m:Hide()
	win.menu = m
end

local MENU_ROW = 30  -- snapped where it is used: the rows stack, so the step has to land whole
-- Only New profile is on the main list. Copy, Paste, Rename and Delete sit on a right-click menu
-- on a profile's own name, where they act on the profile the player pointed at rather than on
-- whichever one the window happens to be showing.
local ACTIONS = { "new" }
local paintMenu  -- set below; a menu row repaints the menu after changing what it shows
local function menuRow(m, i)
	local r = m.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, m)
	onPixel(function() r:SetHeight(snap(MENU_ROW)) end)
	r.bg = crisp(r:CreateTexture(nil, "BACKGROUND"))
	r.bg:SetAllPoints()
	r.label = fs(r, 13, COL.text)
	r.label:SetPoint("LEFT", 10, 0)
	r.mark = fs(r, 11, COL.green)
	-- the tag sits between the name and the "applied" mark
	r.tag = fs(r, 11, COL.dim)
	-- db.order is the silent tiebreak between two profiles whose triggers match on the same
	-- judgement. The menu offers no control over it: the list is not a ranking the player arranges.
	r.mark:SetPoint("RIGHT", -10, 0)
	r.tag:SetPoint("RIGHT", r.mark, "LEFT", -8, 0)
	r.label:SetPoint("RIGHT", r.tag, "LEFT", -8, 0)
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r:SetScript("OnClick", function(self, btn)
		-- a right-click on a profile's own name opens the menu that owns the profile actions
		if btn == "RightButton" then
			-- A right-click leaves the dropdown open and opens the small menu beside the row it belongs to,
			-- rather than replacing the list with it.
			if self.name and not ns.editor.dirty() then
				ns.ui.openProfileMenu(self, self.name)
			end
			return
		end
		if ns.editor.dirty() then
			m:Hide()
			ns.editor.say("Save or cancel this exception first.")
		elseif self.action == "profauto" then
			-- Turning it on judges the contexts again, so the profile in use may change and the line
			-- below says what that meant. Turning it off switches nothing by itself.
			E.setProfileAuto(not E.profileAuto())
			paintMenu()
			ns.refreshWindow()
			return
		elseif self.action == "dress" then
			m:Hide()
			ns.ui.dressFromWorn()
		elseif self.action then
			m:Hide()
			win.report:Hide()
			ns.prompt.open(self.action)
		else
			m:Hide()
			E.setProfile(self.name)
			ns.arm()
		end
		ns.refreshWindow()
	end)
	r:SetScript("OnEnter", function(self) color(self.bg, COL.sel) end)
	r:SetScript("OnLeave", function(self) color(self.bg, self.on and COL.sel or COL.bar) end)
	m.rows[i] = r
	return r
end

function paintMenu()
	local m = win.menu
	if not m:IsShown() then return end
	local d = E.settings()
	local width = 220
	local y = 4
	local i = 0
	local function row(label, c)
		i = i + 1
		local r = menuRow(m, i)
		r.name, r.action, r.on, r.setID, r.setName = nil, nil, false, nil, nil

		r.tag:SetText("")
		r.label:SetWidth(0)
		r.label:SetText(label)
		r.label:SetTextColor(c[1], c[2], c[3])
		r.mark:SetText("")
		r.mark:SetTextColor(unpack(COL.green))   -- a row that colours it says so itself
		r.mark:ClearAllPoints()
		r.mark:SetPoint("RIGHT", -10, 0)
		color(r.bg, COL.bar)
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", snap(4), -snap(y))
		r:SetPoint("TOPRIGHT", -snap(4), -snap(y))
		r:SetHeight(snap(MENU_ROW))
		r:Show()
		y = y + MENU_ROW
		width = math.min(320, math.max(width, r.label:GetStringWidth() + 88))  -- snapped once, at SetSize
		return r
	end
	-- The highlighted row is the one the window is showing, because that is what every entry below
	-- this list acts on; the profile actually in use is the one marked "applied". They are usually
	-- the same row, and when they are not the distinction is the point. The list is in db.order.
	local shownName = E.viewed()
	for _, name in ipairs(d.order) do
		local r = row(name, (name == shownName or name == d.active) and COL.text or COL.muted)
		r.name, r.on = name, name == shownName
		r.mark:SetText(name == d.active and "applied" or "")
		-- A profile with no trigger is reached by hand and no other way, which is worth saying on its
		-- row.
		local g = E.linesOf(d.profiles[name])
		r.tag:SetText((#g == 0 or (#g == 1 and #g[1] == 0)) and "no trigger" or "")
		color(r.bg, r.on and COL.sel or COL.bar)
		-- a profile row carries more than a name: "no trigger" and "applied"
		width = math.min(360, math.max(width, r.label:GetStringWidth() + 88
			+ ((r.tag:GetText() or "") ~= "" and 64 or 0)))
	end
	if not m.div then
		m.div = crisp(m:CreateTexture(nil, "BORDER"))
		onPixel(function() m.div:SetHeight(PX) end)
		color(m.div, COL.line)
	end
	m.div:ClearAllPoints()
	m.div:SetPoint("TOPLEFT", snap(4), -snap(y + 4))
	m.div:SetPoint("TOPRIGHT", -snap(4), -snap(y + 4))
	y = y + 9
	-- Whether the profile triggers fire at all, directly under the list they switch between, and shown
	-- from every profile: with it off, only the button and `/gr use` switch.
	local autoRow = row("Switch profiles on triggers", COL.text)
	autoRow.action = "profauto"
	local autoOn = E.profileAuto()
	autoRow.mark:SetText(autoOn and "on" or "off")
	autoRow.mark:SetTextColor(unpack(autoOn and COL.green or COL.orange))
	for _, action in ipairs(ACTIONS) do
		local r = row("New profile", COL.muted)
		r.action = action
		r:SetAlpha(1)
	end
	for k = i + 1, #m.rows do m.rows[k]:Hide() end
	m:SetSize(snap(width), snap(y + 4))
end

local function buildReport()
	local p = CreateFrame("Frame", nil, win)
	p:SetFrameLevel(win:GetFrameLevel() + 30)
	onPixel(function()  -- ends one padding under the buttons; taller only while it has a line to show
		p:SetSize(snap(340), snap(134))
		p:ClearAllPoints(); p:SetPoint("TOPRIGHT", win, "TOPRIGHT", -snap(52), -snap(48))
	end)
	p:EnableMouse(true)
	box(p, COL.bar, COL.line2)
	p.title = fs(p, 15, COL.text)
	p.title:SetPoint("TOPLEFT", 14, -14)
	p.title:SetText("Report a problem")
	p.field = CreateFrame("Frame", nil, p)
	onPixel(function()
		p.field:ClearAllPoints()
		p.field:SetPoint("TOPLEFT", snap(14), -snap(42))
		p.field:SetPoint("TOPRIGHT", -snap(14), -snap(42))
		p.field:SetHeight(snap(36))
	end)
	box(p.field, COL.bg, COL.line2)
	p.input = CreateFrame("EditBox", nil, p.field)
	p.input:SetPoint("TOPLEFT", 10, 0)
	p.input:SetPoint("BOTTOMRIGHT", -10, 0)
	p.input:SetFont(FONT, 13, "")  -- no OUTLINE: the one rule for text in this window
	p.input:SetTextColor(COL.text[1], COL.text[2], COL.text[3])
	p.input:SetShadowColor(0, 0, 0, 0.55)
	onPixel(function() p.input:SetShadowOffset(PX, -PX) end)
	p.input:SetAutoFocus(false)
	p.input:SetMaxLetters(300)
	p.ghost = fs(p.field, 13, COL.dim)
	p.ghost:SetPoint("LEFT", 10, 0)
	p.ghost:SetText("What went wrong?")
	p.input:SetScript("OnTextChanged", function(self) p.ghost:SetShown(self:GetText() == "") end)
	-- Enter only finishes typing: saving is the button, so a report is not filed before the
	-- problem was reproduced.
	p.input:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	p.input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

	p.record = textButton(p, "Record", 96, 32)
	onPixel(function() p.record:ClearAllPoints(); p.record:SetPoint("TOPLEFT", snap(14), -snap(88)) end)
	p.record:SetScript("OnClick", function()
		p.input:ClearFocus()  -- or the movement keys keep going into the note
		local _, running, full = ns.recState()
		if running then ns.recStop() elseif not full then ns.recStart() end
		ns.refreshWindow()
	end)
	tip(p.record, "Record, then reproduce the problem",
		"Saves what the addon sees while you do: where you are, your target, mounted or not, each swap it makes, and any errors. Stops by itself after 5 minutes. You can close this window while it runs.", "ANCHOR_BOTTOMLEFT")
	p.save = textButton(p, "Save", 72, 32, true)
	onPixel(function() p.save:ClearAllPoints(); p.save:SetPoint("TOPRIGHT", -snap(14), -snap(88)) end)
	p.save:SetScript("OnClick", function()
		local ok, why = ns.report(p.input:GetText())
		p.said, p.saidUntil = why, GetTime() + 8
		if ok then
			p.input:SetText("")
			p.input:ClearFocus()
		else
			p.input:SetFocus()
		end
		ns.refreshWindow()
	end)
	tip(p.save, "Save a problem report",
		"Saves your note with what the addon sees right now (place, target, what is worn, queues, exceptions) and the recording if you made one. Reload, then send the file: " .. ns.reportWhere(), "ANCHOR_BOTTOMRIGHT")
	p.status = fs(p, 11, COL.muted)
	onPixel(function()
		p.status:ClearAllPoints()
		p.status:SetPoint("TOPLEFT", snap(14), -snap(128))
		p.status:SetPoint("TOPRIGHT", -snap(14), -snap(128))
	end)
	p.status:SetWordWrap(true)
	p.status:SetJustifyV("TOP")
	-- A saved report only reaches the settings file at /reload or logout, so the status line carries
	-- the same arrow and Reload button as the EllesmereUI line: the same call, the same refusal in
	-- combat. Shown only while something saved this session is still unwritten.
	p.relArrow = pic(p, "arrow", 12, COL.muted)
	p.rel = textButton(p, "Reload", 60, 20)
	p.rel.role = "report-reload"
	onPixel(function()
		p.relArrow:ClearAllPoints()
		p.relArrow:SetPoint("LEFT", p.status, "LEFT", 0, -snap(18))
		p.rel:ClearAllPoints()
		p.rel:SetPoint("LEFT", p.relArrow, "RIGHT", snap(6), 0)
	end)
	p.rel:SetScript("OnClick", function() ns.ui.doReload() end)
	tip(p.rel, "Reload", "Reload to write it to disk.", "sheet")
	p.relArrow:Hide(); p.rel:Hide()
	p:Hide()
	win.report = p
end

local function paintReport()
	local p = win.report
	local lines, running, full = ns.recState()
	color(win.reportBtn.bg, (p:IsShown() or running) and COL.sel or COL.bar)
	edge(win.reportBtn, running and COL.orange or p:IsShown() and COL.line2 or COL.line)
	if running then win.reportBtn.art:SetVertexColor(COL.orange[1], COL.orange[2], COL.orange[3]) else win.reportBtn.art:SetVertexColor(1, 1, 1) end
	if not p:IsShown() then return end
	p.record.label:SetText(running and "Stop" or full and "Full" or lines and "Resume" or "Record")
	p.record:SetAlpha((full and not running) and 0.45 or 1)
	if p.said and GetTime() >= (p.saidUntil or 0) then p.said = nil end
	edge(p.record, running and COL.orange or COL.line2)
	local text
	if p.said then text = p.said
	elseif running then text = "Recording: " .. lines .. " lines. Reproduce the problem, then Save."
	elseif full then text = "The recording is full (" .. lines .. " lines). Save attaches it to your report."
	elseif lines then text = "Recording kept: " .. lines .. " lines. Save attaches it."
	else
		local n = ns.reportCount()
		-- names the file to send; where it is lives in the Save tooltip
		text = n > 0 and (n .. (n == 1 and " report saved: " or " reports saved: ") .. ns.reportFile()) or ""
	end
	p.status:SetText(text)
	-- only while a saved report has not reached the file yet
	local unwritten = (not running) and not lines and ns.reportsPending()
	p.relArrow:SetShown(unwritten and true or false)
	p.rel:SetShown(unwritten and true or false)
	p:SetHeight(snap(text == "" and 134 or (unwritten and 196 or 168)))
end

local function buildTitle()
	local bar = CreateFrame("Frame", nil, win)
	bar:SetPoint("TOPLEFT"); bar:SetPoint("TOPRIGHT")
	onPixel(function() bar:SetHeight(snap(TITLE_H)) end)
	bar.bg = crisp(bar:CreateTexture(nil, "BACKGROUND"))
	bar.bg:SetAllPoints()
	color(bar.bg, COL.bar)
	hairline(bar, "bottom", 1, COL.line)
	local name = fs(bar, 16, COL.gold)
	-- The title bar, left to right: mascot, title, version.
	-- The mascot: twelve 64 px frames, four across, on one 256 px sheet (the game loads no GIF).
	-- 64 and not 128 because the game keeps no smaller copies of an addon texture, and 128 drawn
	-- at about 34 screen pixels skips three pixels in four and looks jagged. Stepped by hand:
	-- that works on every client, and only while the window is shown.
	local mascot = CreateFrame("Frame", nil, bar)
	onPixel(function()
		mascot:SetSize(snap(36), snap(36))
		mascot:ClearAllPoints(); mascot:SetPoint("LEFT", snap(12), 0)
	end)
	mascot.art = mascot:CreateTexture(nil, "ARTWORK")
	mascot.art:SetAllPoints()
	mascot.art:SetTexture("Interface\\AddOns\\" .. tostring(ADDON or "Grule") .. "\\Media\\grule-sheet")
	local FRAMES, EVERY = 12, 0.12
	local function show(i)
		local c, r = i % 4, math.floor(i / 4)
		mascot.i = i
		mascot.art:SetTexCoord(c / 4, (c + 1) / 4, r / 4, (r + 1) / 4)
	end
	local function step(self, dt)
		self.t = self.t + (dt or 0)
		if self.t < EVERY then return end
		self.t = self.t - EVERY
		if self.t > EVERY then self.t = 0 end   -- a long frame is not caught up on
		show((self.i + 1) % FRAMES)
	end
	mascot.t = 0
	show(0)
	-- Two independent things: it idles on the profile page and is still on a slot or in the editor;
	-- it is in colour on the applied profile and grey on any other.
	function mascot.paint()
		local live = E.viewed() == E.settings().active
		local idle = win.profile ~= nil and win.profile:IsShown() and true or false
		if live ~= mascot.live then
			mascot.live = live
			if mascot.art.SetDesaturated then mascot.art:SetDesaturated(not live) end
			local v = live and 1 or 0.7
			mascot.art:SetVertexColor(v, v, v)
		end
		if idle ~= mascot.idle then
			mascot.idle = idle
			mascot:SetScript("OnUpdate", idle and step or nil)
			if not idle then mascot.t = 0; show(0) end
		end
	end
	win.mascot = mascot
	onPixel(function() name:ClearAllPoints(); name:SetPoint("LEFT", snap(56), 0) end)
	name:SetText("Grule")
	-- One button over both the mascot and the title: clicking either goes to the profile panel. It
	-- is a page like any other, so back returns to where you were; and it still drags the window,
	-- which the title bar under it would otherwise have done.
	local home = CreateFrame("Button", nil, bar)
	home:SetPoint("TOPLEFT", mascot, "TOPLEFT", -snap(2), 0)
	home:SetPoint("BOTTOMRIGHT", name, "BOTTOMRIGHT", snap(2), 0)
	home:SetPoint("BOTTOM", mascot, "BOTTOM")
	home.role = "home"
	home:SetScript("OnClick", function()
		local page = { kind = "profile" }
		ns.nav.check()
		ns.nav.push(page)
		ns.nav.show(page)
	end)
	home:RegisterForDrag("LeftButton")
	home:SetScript("OnDragStart", function() local f = win:GetScript("OnDragStart"); if f then f(win) end end)
	home:SetScript("OnDragStop", function() local f = win:GetScript("OnDragStop"); if f then f(win) end end)
	win.home = home
	-- Nearly see-through while the character is moving, so the window can stay open on the way
	-- somewhere; whole again on stopping, or as soon as the mouse is over it. Looked at ten times
	-- a second, and only while the window is shown (a hidden frame gets no OnUpdate).
	local fade = CreateFrame("Frame", nil, bar)
	fade.t = 0
	fade:SetScript("OnUpdate", function(self, dt)
		self.t = self.t + (dt or 0)
		if self.t < 0.1 then return end
		self.t = 0
		local moving = false
		if GetUnitSpeed then
			local ok, speed = pcall(GetUnitSpeed, "player")
			moving = ok and type(speed) == "number" and speed > 0
		end
		-- With a veil the window itself is not drawn at all while faded and the veil stands in for it: at
		-- a tenth opacity every border and tile outline is still a hard line over the game. Addons have
		-- no blur, so a shape with blurred edges is the nearest thing. Without a frame that can ignore
		-- its parent's alpha there is no veil, and a tenth opacity is used instead.
		local faded = moving and not win:IsMouseOver()
		local a = faded and (self.veil and 0 or 0.1) or 1
		local changed = a ~= self.a
		if changed then
			self.a = a; win:SetAlpha(a)
			if self.veil then self.veil:SetShown(faded) end
			self.n = 10   -- the stand-in is drawn on this very look
		end
		if faded and self.veil then
			if self.n then self.n = nil; self.veil.paint() end
			self.veil.step()   -- one mascot frame a look: twelve frames in 1.2 s, as in the title bar
		end
		-- A 3D model does not take its parent's alpha, so it has to be dealt with on its own: it is
		-- hidden while faded. A model cannot be blurred, and a sharp figure at any opacity is the one
		-- hard-edged thing left in a stand-in that has no other.
		local m = win.model
		if m and changed then
			m:SetShown(not faded)
			if not faded and m.SetModelAlpha then pcall(m.SetModelAlpha, m, 1) end
		end
	end)
	-- The blurred stand-in. An overlay cannot blur what is under it -- a blend reads one pixel, a blur
	-- reads its neighbours -- and addons have no shader. Everything in this window is ours, though,
	-- so the stand-in is drawn already blurred: one rounded rectangle under a Gaussian, the size of
	-- the window, with the mascot centred on it.
	if fade.SetIgnoreParentAlpha then
		local veil = CreateFrame("Frame", nil, win)
		local okIgnore = pcall(veil.SetIgnoreParentAlpha, veil, true)
		if okIgnore then
			-- wider than the window: the texture's own soft edge takes up its outer tenth
			veil:SetPoint("TOPLEFT", win, "TOPLEFT", -90, 70)
			veil:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", 90, -70)
			-- Media/soft.tga is a rounded rectangle under a Gaussian, drawn in nine pieces so the soft
			-- edge keeps one width whatever the rectangle's size: stretching the single picture makes a
			-- short edge several times thicker on the long side.
			local MEDIA = "Interface\\AddOns\\" .. tostring(ADDON or "Grule") .. "\\Media\\"
			veil.shapes = 0
			-- `c`: the corner piece's size on screen. The shape's edge is two thirds of the way in.
			function veil.soft(target, c, sub, col, a)
				local out, cut = c * 2 / 3, { 0, 0.375, 0.625, 1 }
				local xs = { { "LEFT", -out }, { "LEFT", c - out }, { "RIGHT", out - c }, { "RIGHT", out } }
				local ys = { { "TOP", out }, { "TOP", out - c }, { "BOTTOM", c - out }, { "BOTTOM", -out } }
				for row = 1, 3 do
					for colN = 1, 3 do
						local t = veil:CreateTexture(nil, "BACKGROUND", nil, sub)
						t:SetTexture(MEDIA .. "soft")
						t:SetTexCoord(cut[colN], cut[colN + 1], cut[row], cut[row + 1])
						t:SetVertexColor(col[1], col[2], col[3], a)
						t:SetPoint("TOPLEFT", target, ys[row][1] .. xs[colN][1], xs[colN][2], ys[row][2])
						t:SetPoint("BOTTOMRIGHT", target, ys[row + 1][1] .. xs[colN + 1][1], xs[colN + 1][2], ys[row + 1][2])
						veil.shapes = veil.shapes + 1
					end
				end
			end
			-- The character is not drawn while faded: the mascot stands where it did, grey and idling, from
			-- the same 64 px sheet as the title bar's, drawn large so the enlargement is its blur. The
			-- figure itself cannot stand in for it. This client makes a model transparent by drawing only
			-- some of its pixels, so shifted copies interleave into a stippled grid rather than blending
			-- into a blur, and there is no 2D picture of the whole character to copy instead (addons get a
			-- head portrait and nothing else).
			veil.mascot = veil:CreateTexture(nil, "ARTWORK")
			veil.mascot:SetTexture(MEDIA .. "grule-sheet")
			if veil.mascot.SetDesaturated then veil.mascot:SetDesaturated(true) end
			veil.mascot:SetVertexColor(0.8, 0.8, 0.8, 0.45)
			veil.mascotAt = 0
			function veil.step()
				local i = veil.mascotAt
				local c, r = i % 4, math.floor(i / 4)
				veil.mascot:SetTexCoord(c / 4, (c + 1) / 4, r / 4, (r + 1) / 4)
				veil.mascotAt = (i + 1) % 12
			end
			-- One shape only: a blurred rectangle the size of the window, with the mascot centred on it.
			function veil.paint()
				if veil.shapes == 0 then
					veil.soft(win, 90, 0, COL.bg, 0.5)
					veil.mascot:SetSize(170, 170)
					veil.mascot:SetPoint("CENTER", win, "CENTER", 0, 0)
				end
			end
			veil:Hide()
			fade.veil = veil
			win.veil = veil
		else
			veil:Hide()
		end
	end
	win.fade = fade
	-- which build this is, small and quiet beside the name
	local ver = fs(bar, 11, COL.dim)
	onPixel(function()
		ver:ClearAllPoints()
		ver:SetPoint("LEFT", name, "RIGHT", snap(8), -snap(1))
	end)
	ver:SetText(ns.version and ("v" .. ns.version) or "")
	win.verText = ver

	-- Browser-style navigation: back, and forward dimmed when there is nothing to retrace. Both sit
	-- in the same place on every page rather than on the pages themselves.
	win.navBack = CreateFrame("Button", nil, bar)
	onPixel(function()
		win.navBack:SetSize(snap(28), snap(28))
		-- the sheet's top left corner, on the character's name line
		win.navBack:ClearAllPoints(); win.navBack:SetPoint("TOPLEFT", win, "TOPLEFT", snap(16), -snap(TITLE_H + 16))
	end)
	box(win.navBack, nil, COL.line)
	win.navBack.art = pic(win.navBack, "arrow", 20, COL.gold)
	win.navBack.art:SetPoint("CENTER")
	win.navBack.art:SetTexCoord(1, 0, 0, 1)   -- the submenu arrow, flipped to point left
	-- `/gr` calls this "close-slot": it is the same action from the player's side, leave this page.
	win.navBack.role = "close-slot"
	win.navBack:SetScript("OnClick", function() ns.nav.step(-1) end)
	-- A disabled button answers no mouse scripts unless it is told to, and a dimmed arrow with no
	-- explanation is the thing the player will ask about first.
	pcall(win.navBack.SetMotionScriptsWhileDisabled, win.navBack, true)
	win.navFwd = CreateFrame("Button", nil, bar)
	onPixel(function()
		win.navFwd:SetSize(snap(28), snap(28))
		win.navFwd:ClearAllPoints(); win.navFwd:SetPoint("LEFT", win.navBack, "RIGHT", snap(6), 0)
	end)
	box(win.navFwd, nil, COL.line)
	win.navFwd.art = pic(win.navFwd, "arrow", 20, COL.gold)
	win.navFwd.art:SetPoint("CENTER")
	win.navFwd.role = "nav-forward"
	win.navFwd:SetScript("OnClick", function() ns.nav.step(1) end)
	pcall(win.navFwd.SetMotionScriptsWhileDisabled, win.navFwd, true)

	local close = CreateFrame("Button", nil, bar)
	onPixel(function()
		close:SetSize(snap(28), snap(28))
		close:ClearAllPoints(); close:SetPoint("RIGHT", -snap(16), 0)
	end)
	box(close, nil, COL.line)
	art(close, "close", 20)
	close:SetScript("OnClick", function() closeWindow() end)
	tip(close, "Close", nil, "ANCHOR_BOTTOMLEFT")

	local rep = CreateFrame("Button", nil, bar)
	onPixel(function()
		rep:SetSize(snap(28), snap(28))
		rep:ClearAllPoints(); rep:SetPoint("RIGHT", close, "LEFT", -snap(12), 0)
	end)
	box(rep, COL.bar, COL.line)
	art(rep, "bug", 18)
	rep:SetScript("OnClick", function()
		win.report:SetShown(not win.report:IsShown())
		win.menu:Hide()
		ns.refreshWindow()
	end)
	tip(rep, "Report a problem", "Write what went wrong; it is saved with what the addon sees right now. You can also record while you reproduce it.", "ANCHOR_BOTTOMLEFT")
	win.reportBtn = rep

	local prof = CreateFrame("Button", nil, bar)
	onPixel(function()
		prof:SetHeight(snap(28))
		prof:ClearAllPoints(); prof:SetPoint("RIGHT", rep, "LEFT", -snap(12), 0)
	end)
	box(prof, COL.raised, COL.line)
	prof.key = fs(prof, 13, COL.muted)
	prof.key:SetPoint("LEFT", 10, 0)
	prof.key:SetText("Profile")
	prof.value = fs(prof, 13, COL.text)
	prof.value:SetPoint("LEFT", prof.key, "RIGHT", 8, 0)
	prof.arrow = art(prof, "down", 22)
	prof.arrow:ClearAllPoints()
	prof.arrow:SetPoint("RIGHT", -3, 0)
	prof:SetScript("OnClick", function()
		win.menu:SetShown(not win.menu:IsShown())
		win.report:Hide()
		ns.refreshWindow()
	end)
	tip(prof, "Profile", "The profile shown here. Which one is IN USE is decided by the While clauses; picking one here only shows it. Right-click a profile in the list to copy, paste, rename or delete it.", "ANCHOR_BOTTOMLEFT")
	win.profBtn = prof
end

----------------------------------------------------------------------------------------------------
-- Right side: the profile panel

local function sectionLabel(parent, text, c)
	local f = fs(parent, 11, c or COL.muted)
	f:SetText(text:upper())
	return f
end

-- A heading explains itself on hover. A font string takes no mouse, so an invisible frame the size
-- of the text sits over it and carries the tooltip. Written out at both call sites rather than as
-- a helper: this file is at Lua's ceiling of 200 locals per chunk.

local function buildProfile(parent)
	local p = CreateFrame("Frame", nil, parent)
	p:SetAllPoints()
	p.name = fs(p, 18, COL.text)
	p.name:SetPoint("TOPLEFT")
	p.name:SetPoint("RIGHT")
	-- Which profile the window is showing, and which one the character is actually wearing when the
	-- two are not the same: picking a profile by hand moves the view and nothing else.
	p.since = fs(p, 13, COL.muted)
	p.since:SetPoint("TOPLEFT", 0, -26)
	p.since:SetPoint("RIGHT")
	p.since:SetHeight(34)
	p.since:SetWordWrap(true)
	p.since:SetJustifyV("TOP")
	p.label = sectionLabel(p, "Switch to this profile when")
	p.label:SetPoint("TOPLEFT", 0, -70)
	-- two words each, with the whole sentence on hover
	p.quiet = check(p, "Swap messages",
		function() return not E.settings().quiet end,
		function(v) E.settings().quiet = (not v) or nil end)
	tip(p.quiet, "Swap messages",
		"Prints a chat line for each swap, saying what went on and why. Turn it off for a quiet log; failures and refusals are still said.",
		"sheet")
	p.auto = check(p, "Auto swap",
		function() return E.settings().auto end,
		function(v) E.settings().auto = v; if v then E.markAll() end; ns.arm() end)
	tip(p.auto, "Auto swap",
		"Dresses every slot from its queue and exceptions, out of combat only. A right-click on a slot on the character sheet turns that one slot off in this profile.",
		"sheet")
	-- Anchored to the label's right edge rather than to the checkbox's own frame, which is only the
	-- box: from the box it lands a long way right of the label and reads as a control pinned to
	-- the far corner.
	p.quiet:SetPoint("BOTTOMLEFT")
	onPixel(function()
		p.auto:ClearAllPoints()
		p.auto:SetPoint("LEFT", p.quiet.label, "RIGHT", snap(18), 0)
		p.auto:SetPoint("BOTTOM", p.quiet, "BOTTOM", 0, 0)
	end)
	-- Apply, at the bottom of the profile's own section and above the two settings that belong to no
	-- profile at all. One frame for both states, so the spot never jumps: "Apply" while the profile
	-- shown is not the applied one, and a quiet, disabled "Applied" when it is.
	-- "Link to": the profile tied to a talent group and to an EllesmereUI profile, both ways.
	p.linkLabel = sectionLabel(p, "Link to")
	for _, which in ipairs({ "ui", "spec" }) do
		local row = CreateFrame("Button", nil, p)
		onPixel(function() row:SetHeight(snap(24)) end)
		box(row, COL.bar, COL.line)
		row.key = fs(row, 12, COL.muted)
		row.key:SetPoint("LEFT", 8, 0)
		row.key:SetText(which == "spec" and "Talents" or "EllesmereUI profile")
		row.value = fs(row, 12, COL.text)
		row.value:SetPoint("RIGHT", -8, 0)
		row.key:SetPoint("RIGHT", row.value, "LEFT", -8, 0)
		row.kind = which
		row.role = "link-" .. which
		row:SetScript("OnClick", function(self)
			if self.enabled == false then return end
			ns.ui.openLinkMenu(self, self.kind)
		end)
		row:SetScript("OnEnter", function(self) color(self.bg, COL.sel) end)
		row:SetScript("OnLeave", function(self) color(self.bg, COL.bar) end)
		p["link_" .. which] = row
	end
	p.linkNote = fs(p, 11, COL.orange)
	p.linkNote:SetWordWrap(true)
	p.linkNote:SetJustifyH("LEFT")
	-- The Apply button is built here, with the rest of the profile page, and the trigger box anchors
	-- it on its own button row: it is the box that knows where Edit ends. One frame serves every
	-- state, sized for the longest label so nothing jumps when the wording changes. It is Edit's
	-- width and says only "Apply" or "Applied"; what happens in combat is in the tooltip and the
	-- note, not in a label three times the width of the button beside it.
	p.use = textButton(p, "Apply", 72, 28, true)
	p.use.label:SetText("Applied")
	p.use.wide = math.max(72, (p.use.label:GetStringWidth() or 0) + 20)
	p.use.label:SetText("Apply")
	-- "Link to" hangs down from the trigger box, with one section gap, so the empty band falls to the
	-- bottom of the page where it reads as margin rather than as a hole. The box grows with its
	-- clause and pushes this down with it; Editor.lua's MAX_CLAUSE_H keeps the whole stack clear
	-- of the checkboxes.
	onPixel(function()
		local tf = ns.triggers and ns.triggers.frame
		p.linkLabel:ClearAllPoints()
		if tf then p.linkLabel:SetPoint("TOPLEFT", tf, "BOTTOMLEFT", 0, -snap(14))
		else p.linkLabel:SetPoint("TOPLEFT", 0, -snap(240)) end
		p.link_spec:ClearAllPoints()
		p.link_spec:SetPoint("TOPLEFT", p.linkLabel, "BOTTOMLEFT", 0, -snap(6))
		p.link_spec:SetPoint("RIGHT")
		p.link_ui:ClearAllPoints()
		p.link_ui:SetPoint("TOPLEFT", p.link_spec, "BOTTOMLEFT", 0, -snap(4))
		p.link_ui:SetPoint("RIGHT")
	end)
	-- One "Import" button with a cascading menu. The sources are a registry, so another one can be
	-- added without touching the menu: each entry is { label, children (optional, built when the
	-- menu opens), run (given the profile name) }. See the README for how to add one.
	ns.importSources = {
		{
			label = "Equipment Manager",
			-- nil when the client cannot list sets, or has none: the entry is left out rather than
			-- shown and refusing
			children = function()
				local sets = E.equipmentSets and E.equipmentSets()
				if type(sets) ~= "table" or #sets == 0 then return nil end
				local out = {}
				for i, st in ipairs(sets) do
					out[i] = { label = st.name, setID = st.id or st.setID,
						run = function() return ns.ui.importSet(st.id or st.setID, st.name) end }
				end
				return out
			end,
		},
		{
			label = "Current gear",
			run = function() return ns.ui.importWorn() end,
		},
	}
	p.importBtn = textButton(p, "Import", 72, 24)
	p.importBtn.role = "import"
	p.importBtn:SetScript("OnClick", function(self)
		if ns.cascade and ns.cascade.isOpen() then ns.cascade.close(); ns.refreshWindow(); return end
		local tree = {}
		for _, src in ipairs(ns.importSources) do
			local kids = src.children and src.children() or nil
			if src.children and not kids then
				-- nothing to offer from this source: leave it out
			else
				tree[#tree + 1] = { label = src.label, children = kids, run = src.run }
			end
		end
		if #tree == 0 then hint("Nothing to import from."); return end
		-- two columns at most: the source, then its sets
		-- No profile is passed: E.dressFrom writes the viewed profile, and a parameter beside it that
		-- looked like it chose one could only ever disagree with it.
		ns.cascade.open(self, tree, function(node)
			if node.run then node.run() end
		end, { 150, 160 }, self, false)
	end)
	tip(p.importBtn, "Import",
		"Fills this profile's queues from somewhere else: one of the game's saved equipment sets, or what you are wearing now. Each item goes first in its slot's queue.",
		"sheet")
	p.reloadText = fs(p, 11, COL.orange)
	p.reloadText:SetText(E.RELOAD_NOTE)
	p.reloadArrow = pic(p, "arrow", 12, COL.orange)
	p.reload = textButton(p, "Reload", 60, 20)
	p.reload.role = "eui-reload"
	onPixel(function()
		p.importBtn:ClearAllPoints()
		p.importBtn:SetPoint("TOPLEFT", p.link_ui, "BOTTOMLEFT", 0, -snap(8))
		-- Anchored here, after the Import button exists: the game refuses SetPoint(point, nil,
		-- relativePoint, ...), so anchoring the note to p.importBtn from the earlier layout pass,
		-- which runs at once, stops the build and leaves the window half-made.
		p.linkNote:ClearAllPoints()
		p.linkNote:SetPoint("TOPLEFT", p.importBtn, "BOTTOMLEFT", 0, -snap(8))
		p.linkNote:SetPoint("RIGHT")
		p.reloadText:ClearAllPoints()
		p.reloadText:SetPoint("TOPLEFT", p.linkNote, "BOTTOMLEFT", 0, -snap(6))
		p.reloadArrow:ClearAllPoints()
		p.reloadArrow:SetPoint("LEFT", p.reloadText, "RIGHT", snap(6), 0)
		p.reload:ClearAllPoints()
		p.reload:SetPoint("LEFT", p.reloadArrow, "RIGHT", snap(6), 0)
	end)
	-- One reload call for every button that offers one. EllesmereUI calls the plain global, so this
	-- client has it.
	ns.ui.doReload = function()
		if InCombatLockdown and InCombatLockdown() then
			hint("Not in combat.")
			return false
		end
		if type(ReloadUI) == "function" then ReloadUI()
		elseif C_UI and C_UI.Reload then C_UI.Reload()
		else hint("No way to reload from an addon here. Type /reload."); return false end
		return true
	end
	p.reload:SetScript("OnClick", function() ns.ui.doReload() end)
	tip(p.reload, "Reload",
		"Reloads the interface. EllesmereUI asks for this after some profile switches; it is EllesmereUI's own prompt, not Grule's.",
		"sheet")
	p.reloadText:Hide(); p.reloadArrow:Hide(); p.reload:Hide()
	p.use.role = "profile-apply"
	ns.ui.applyButton = function() return win.profile and win.profile.use end
	p.use:SetScript("OnClick", function(self)
		if self.enabled == false then return end
		-- In combat the switch is made now and the gear follows at the end of it: the pass defers
		-- every equip while busy, which is the same path a trigger firing in combat takes.
		if E.useProfile(E.viewed()) then
			ns.arm()
			ns.refreshWindow()
		end
	end)
	win.profile = p
end

local function paintProfile()
	local p = win.profile
	local d = E.settings()
	p.name:SetText(E.viewed())
	local name, act = E.viewed(), d.active
	if name ~= act then
		local why
		local ap = d.profiles[act]
		local holds, line = E.profileHolds(act)
		if ap and line then
			local groups = E.linesOf(ap)
			if groups[line] and #groups[line] > 0 then why = ns.cat.sentence({ groups[line] }) end
		end
		local text = E.profileAuto()
			-- the page is this profile; only the other one needs naming
			and ("%s is applied"):format(act)
			or ("%s is applied, triggers off"):format(act)
		-- Two lines is all the panel has here, so a longer sentence is ellipsised rather than cut: the
		-- whole clause is on the profile's own page anyway.
		local room = p.GetWidth and p:GetWidth()
		if type(room) ~= "number" or room < 40 then room = 400 end
		if ns.ui and ns.ui.fitLines then ns.ui.fitLines(p.since, text, room, 2) else p.since:SetText(text) end
		p.since:SetTextColor(COL.orange[1], COL.orange[2], COL.orange[3])
	else
		local sw = d.switched
		if not E.profileAuto() then
			p.since:SetText("Applied. Profile triggers are off, so nothing will switch away from it.")
			p.since:SetTextColor(COL.orange[1], COL.orange[2], COL.orange[3])
		else
			p.since:SetText(sw and sw.at and sw.at > 0 and time and ("Applied " .. ago(time() - sw.at) .. " ago") or "Applied.")
			p.since:SetTextColor(COL.muted[1], COL.muted[2], COL.muted[3])
		end
	end
	-- A hint is cleared by whichever page is painted, this one included: a line like "Default is now
	-- in use" is worse than nothing once it is no longer true.
	if GetTime() > hintUntil and not win.hintIsNote then win.hint:SetText("") end
	ns.triggers.paint()
	p.auto.fill:SetShown(p.auto.get() and true or false)
	p.quiet.fill:SetShown(p.quiet.get() and true or false)
	-- The links of the profile being shown. A link is kept even when what it points at is not there
	-- right now: the control greys out and says why, rather than the setting being dropped.
	local viewed = E.viewed()
	local linkSpec, linkUI = E.linkOf(viewed)
	local dual = E.dualSpec()
	local rs = p.link_spec
	rs.value:SetText(linkSpec and (ns.cat and ns.cat.specName and ns.cat.specName(linkSpec)
		or (E.SPEC_LABEL[linkSpec] or ("group " .. linkSpec))) or "None")
	rs.value:SetTextColor(unpack((linkSpec and dual) and COL.text or COL.dim))
	local ru = p.link_ui
	local uiOn = E.uiAddon() ~= nil
	-- Read once per repaint at most, and cached while the window shows the same profile: this is a
	-- pcall into another addon plus a fresh table, and the panel repaints ten times a second.
	local uiKey = (uiOn and "on" or "off") .. "|" .. viewed
	if p.uiNamesKey ~= uiKey then
		p.uiNamesKey, p.uiNames = uiKey, uiOn and E.uiProfiles() or nil
	end
	local uiGone = false
	if linkUI and p.uiNames then
		uiGone = true
		for _, nm in ipairs(p.uiNames) do if nm == linkUI then uiGone = false end end
	end
	ru.value:SetText(linkUI and (linkUI .. (uiGone and " (missing)" or "")) or "None")
	ru.value:SetTextColor(unpack((linkUI and uiOn and not uiGone) and COL.text or COL.dim))
	-- Both rows stay live even when what they point at is away: a player with no dual spec, or with
	-- EllesmereUI off, would otherwise click a dim row that did nothing and said nothing, and the
	-- menu rows that explain exactly that would be unreachable. The row is dimmed to show the link
	-- is not in force; the menu still opens and says why.
	rs.enabled, ru.enabled = true, true
	rs:SetAlpha(dual and 1 or 0.6)
	ru:SetAlpha(uiOn and 1 or 0.6)
	-- What the links cannot do is worded in one place, the engine: built here from both the live
	-- state and the engine's own wording it said everything twice, in an order that changed between
	-- repaints, and about whichever profile had last had trouble rather than this one.
	-- The reload note is its own line with an arrow and a button; every other link line stays text.
	local lines, wantReload = {}, false
	for _, L in ipairs(E.linkStatus(viewed)) do
		if L == E.RELOAD_NOTE then wantReload = true else lines[#lines + 1] = L end
	end
	p.linkNote:SetText(table.concat(lines, " "))
	p.reloadText:SetShown(wantReload)
	p.reloadArrow:SetShown(wantReload)
	p.reload:SetShown(wantReload)

	-- Apply / Applied: never hidden, so the control does not jump about as the view moves.
	local applied = E.viewed() == d.active
	local inFight = InCombatLockdown and InCombatLockdown()
	p.use.enabled = not applied
	-- Two labels, both inside Edit's width. What combat changes is said on hover and in the note line
	-- under the buttons, where there is room for a sentence.
	p.use.label:SetText(applied and "Applied" or "Apply")
	tip(p.use, applied and "Applied" or "Apply",
		applied and ((inFight and E.pending and E.pending())
			and "This profile is in use; the gear goes on at the end of combat."
			or "This profile is in use.")
		or (inFight and "Switches now; the gear goes on at the end of combat."
			or "Wear this profile now."), "sheet")
	paintButton(p.use)
end

----------------------------------------------------------------------------------------------------
-- Right side: the slot panel

-- The design width. The panel's real width is this snapped at both ends, up to a pixel narrower,
-- so anything that has to fill it edge to edge asks the frame.
local PANEL_W = W - LEFT_W - 40
local function panelWidth()
	local w = win and win.slot and win.slot.GetWidth and win.slot:GetWidth()
	return (type(w) == "number" and w > 1) and w or PANEL_W
end
local queueTiles, arrows, excRows = {}, {}, {}
local blockedBy = {}  -- [item] = the always-ready item ahead of it in the live queue
local itemsOf, groupsOf  -- set with the row layout below; a row's tooltip calls them

local function queueEnter(self)
	if drag then return end  -- tiles sliding under the mouse say nothing
	tipOpen(self, "sheet")
	itemTip(self.id)
	if self.onPair then
		-- the caption says "worn", which is true; this says where, because the slot number is the one
		-- thing a crossed pair does cost (slot macros and action-bar slot buttons go by position)
		GameTooltip:AddLine(("Worn, in %s. Both pieces are on and the two slots take either, so they are left as they are."):format(
			E.SLOT_LABEL[self.onPair] or "the other slot"), 0.56, 0.84, 0.58, true)
	end
	if self.blockedBy then
		GameTooltip:AddLine(("Never reached: %s ahead of it is always ready."):format(nameOf(self.blockedBy)), 0.94, 0.63, 0.44, true)
	end
	GameTooltip:AddLine(self.standIn and "What you wear now. This slot has no queue yet: add another item and this one is saved in front of it."
		or "Drag to another place in the queue to reorder. Right-click to remove.", 1, 0.82, 0, true)
	tipShow()
end

local function over(list)
	for i, f in ipairs(list) do
		if f:IsShown() and f:IsMouseOver() then return i end
	end
end

-- Reordering by drag. The held tile or row follows the mouse and the others slide aside to show
-- where it would land; letting go outside the queue or the list puts everything back.
local Q_STEP = 56     -- a tile and the arrow after it
local Q_ROW = 6       -- tiles in a row; a longer queue wraps
local Q_ROWSTEP = 72  -- a tile and the caption under it, two lines of it
local Q_PAD = 8       -- the first tile in from the viewport's edge, so its caption is not clipped
local Q_CAPW = 52     -- the caption: four units narrower than the pitch, so two never touch

-- Scroll the queue viewport, and put the thumb where it belongs. Nothing is drawn while a queue
-- fits in its three rows: there is nothing to scroll and no bar to show.
local function setQScroll(v)
	local p = win and win.slot
	if not p or not p.qscroll then return end
	QS.scroll = math.max(0, math.min(QS.max, v or 0))
	p.qscroll:SetVerticalScroll(snap(QS.scroll))
	if QS.max > 0 then
		local view = QS.view * Q_ROWSTEP
		local th = math.max(20, view * view / (QS.rows * Q_ROWSTEP))
		p.qthumb:SetHeight(snap(th))
		p.qthumb:ClearAllPoints()
		p.qthumb:SetPoint("TOPRIGHT", p.queueArea, "TOPRIGHT", -2 * PX, -snap(24 + (view - th) * QS.scroll / QS.max))
		p.qthumb:Show()
	else
		p.qthumb:Hide()
	end
end
ns.ui.setQScroll = function(v) setQScroll(v) end
ns.ui.queueScroll = function() return QS.scroll, QS.max, QS.rows end

-- The mouse in a frame's own coordinates: x from its left edge, y down from its top.
local function cursorIn(f)
	local l, t = f:GetLeft(), f:GetTop()
	if not l or not t then return nil end
	local s = f:GetEffectiveScale()
	local x, y = GetCursorPosition()
	return x / s - l, t - y / s
end

-- Where tile j is drawn while tile `from` is held over place `to`.
local function shifted(j, from, to)
	if j > from and j <= to then return j - 1 end
	if j < from and j >= to then return j + 1 end
	return j
end

-- The place a tile held with its top left corner at (x, y) would take, among n. The queue wraps
-- after Q_ROW tiles, so the row the corner is nearest counts as much as the column.
local function queuePlace(x, y, n)
	local col = math.max(0, math.min(Q_ROW - 1, math.floor((x or 0) / Q_STEP + 0.5)))
	local rows = math.floor((n - 1) / Q_ROW)
	local row = math.max(0, math.min(rows, math.floor((y or 0) / Q_ROWSTEP + 0.5)))
	return math.max(1, math.min(n, row * Q_ROW + col + 1))
end

-- Where tile i sits in the queue area.
local function queueAt(i)
	local col, row = (i - 1) % Q_ROW, math.floor((i - 1) / Q_ROW)
	return Q_PAD + col * Q_STEP, row * Q_ROWSTEP
end
ns.ui.queueAt = queueAt

-- How many of the other rows end up above a row held with its top edge at `top`: those whose
-- middle it has passed, in the list as it is with the held row taken out. (Its top, not its
-- middle: a row left where it was then stays where it was, whatever the heights.)
-- heights: every row's height in list order; from: the held one.
local function rowsAbove(heights, from, top)
	local k, y = 0, 0
	for j = 1, #heights do
		if j ~= from then
			if y + heights[j] / 2 < top then k = k + 1 end
			y = y + heights[j]
		end
	end
	return k
end

ns.ui.queuePlace, ns.ui.shifted, ns.ui.rowsAbove = queuePlace, shifted, rowsAbove

local function ease(now, want, elapsed)
	local v = now + (want - now) * math.min(1, (elapsed or 0) * 16)
	if math.abs(want - v) < 0.5 then return want end
	return v
end

-- A moving tile or row is put on whole screen pixels (`snap`, at the top of the file). Between them
-- the game draws a one-pixel border as none, one or two pixels from frame to frame, and the borders
-- of chips and icons flicker.
ns.ui.snap = snap

local function queueDrag(self, elapsed)
	if not drag or drag.kind ~= "queue" or drag.held ~= self then self:SetScript("OnUpdate", nil); return end
	local x, y = cursorIn(win.slot.qrows)
	if not x then return end
	-- held near the top or the bottom of the viewport: it scrolls, so any row can be reached
	if QS.max > 0 then
		local sc = win.slot.qscroll
		local top, bottom = sc:GetTop(), sc:GetBottom()
		if top and bottom then
			local _, cy = GetCursorPosition()
			cy = cy / sc:GetEffectiveScale()
			if cy > top - 20 then setQScroll(QS.scroll - 240 * (elapsed or 0))
			elseif cy < bottom + 20 then setQScroll(QS.scroll + 240 * (elapsed or 0)) end
		end
	end
	local n, from = 0, drag.index
	for _, t in ipairs(queueTiles) do if t:IsShown() then n = n + 1 end end
	local fx, fy = queueAt(from)
	if not drag.grab then drag.grabX, drag.grabY, drag.grab = x - fx, y - fy, true end
	local rows = math.floor((n - 1) / Q_ROW)
	local hx = math.max(0, math.min((Q_ROW - 1) * Q_STEP, x - drag.grabX))
	local hy = math.max(0, math.min(rows * Q_ROWSTEP, y - drag.grabY))
	-- well above or below the rows: letting go there changes nothing
	local to = (y > -40 and y < (rows + 1) * Q_ROWSTEP + 40) and queuePlace(hx, hy, n) or from
	drag.to = to
	-- The last row is not always full. Held past its end the tile would sit cells away from the
	-- place it would really take, with nothing else moving to say so, so it is pulled back onto
	-- the column it will land on.
	local tx, ty = queueAt(to)
	if hx > tx + Q_STEP / 2 and math.floor(hy / Q_ROWSTEP + 0.5) == math.floor(ty / Q_ROWSTEP + 0.5) then hx = tx end
	self:ClearAllPoints()
	self:SetPoint("TOPLEFT", snap(hx), -snap(hy))
	for j = 1, n do
		local b = queueTiles[j]
		if b ~= self then
			local wx, wy = queueAt(shifted(j, from, to))
			local nx, ny = queueAt(j)
			b.x = ease(b.x or nx, wx, elapsed)
			b.y = ease(b.y or ny, wy, elapsed)
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", snap(b.x), -snap(b.y))
		end
	end
end

-- A held tile or row goes over everything else in its list, on a solid plate. Frames draw in the order
-- of their levels and a neighbour's chips are frames a level above their own row, so the held one is
-- lifted clear of those, children and all (set by hand: not every client moves them with the parent).
local HELD_LIFT = 6
local function setLevel(f, level)
	local kids = f.GetChildren and { f:GetChildren() } or {}
	local off = {}
	for i, k in ipairs(kids) do off[i] = k:GetFrameLevel() - f:GetFrameLevel() end
	f:SetFrameLevel(level)
	for i, k in ipairs(kids) do setLevel(k, level + off[i]) end
end
local function hold(f, c)
	local parent = f.list
	f.level0 = f.level0 or f:GetFrameLevel()
	local plate = parent.plate
	if not plate then
		plate = CreateFrame("Frame", nil, parent)
		plate.bg = crisp(plate:CreateTexture(nil, "BACKGROUND"))
		plate.bg:SetAllPoints()
		-- a dimmed list (auto-swap off) or row (exception off) must not let the rows under it show through
		if plate.SetIgnoreParentAlpha then plate:SetIgnoreParentAlpha(true) end
		parent.plate = plate
	end
	color(plate.bg, c)
	plate:ClearAllPoints()
	plate:SetAllPoints(f)
	plate:SetFrameLevel(f.level0 + HELD_LIFT - 1)
	plate:Show()
	plate.of = f
	setLevel(f, f.level0 + HELD_LIFT)
end
local function letGo(f)
	if not f.level0 then return end
	setLevel(f, f.level0)
	f.level0 = nil
	local plate = f.list.plate
	if plate and plate.of == f then plate.of = nil; plate:Hide() end
end

ns.ui.setLevel, ns.ui.hold, ns.ui.letGo = setLevel, hold, letGo

local function makeQueueTile(parent, i)
	local b = CreateFrame("Button", nil, parent)
	b.index = i
	b.list = parent
	onPixel(function() b:SetSize(snap(40), snap(40)) end)
	box(b, COL.bar, COL.line, 2)
	b.icon = iconTex(b, 2)
	b.wornBar = bottomBar(b, 2, 2, COL.green)  -- the item the slot wears now
	highlight(b, 2, "HIGHLIGHT", HOT_ALPHA)
	-- On the tile, not the row, so it dims with what it belongs to. Two lines and 52 units wide:
	-- "never reached" is 62 units on one line, which is cut to "never re..." and runs into the
	-- caption beside it, and a 56-unit box centred on a 40-unit tile overhangs both neighbours.
	b.cap = fs(b, 11, COL.muted)
	b.cap:SetWordWrap(true)
	b.cap:SetPoint("TOP", b, "BOTTOM", 0, -3)
	b.cap:SetJustifyH("CENTER")
	b.cap:SetWidth(Q_CAPW)
	b.cap:SetHeight(26)  -- two lines of font 11
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:RegisterForDrag("LeftButton")
	b:SetScript("OnEnter", queueEnter)
	b:SetScript("OnLeave", tipLeave)
	b:SetScript("OnClick", function(self, button)
		if dropAt == GetTime() then return end  -- a drop fires OnReceiveDrag and then this click
		if button ~= "RightButton" and dropCursor() then return end
		if button == "RightButton" and self.standIn then
			hint(nameOf(self.id) .. " is what you wear now. It is not in the queue yet, so there is nothing to remove.")
			ns.refreshWindow()
		elseif button == "RightButton" then
			removeFromQueue(selected, self.index)
			ns.arm()
			ns.refreshWindow()
		end
	end)
	b:SetScript("OnReceiveDrag", dropCursor)
	b:SetScript("OnDragStart", function(self)
		drag = nil
		if self.standIn then return end
		drag = { kind = "queue", index = self.index, slot = selected, profile = E.viewed(), held = self }
		tipLeave()
		hold(self, COL.bg)
		self:SetScript("OnUpdate", queueDrag)
	end)
	b:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
		letGo(self)
		-- a trigger may have switched the profile while the mouse was down: then nothing moves
		local from = not self.standIn and drag and drag.kind == "queue" and drag.slot == selected and drag.profile == E.viewed() and drag.index
		-- where it was shown to land; if no frame was drawn since it was taken, the tile under the mouse
		local to = drag and drag.to
		if to == nil then to = over(queueTiles) end
		drag = nil
		if from and to then
			moveInQueue(selected, from, to)
			ns.arm()
		end
		ns.refreshWindow()
	end)
	-- no OnDragStop reaches a tile that was hidden while it was held
	b:SetScript("OnHide", function(self)
		self:SetScript("OnUpdate", nil)
		letGo(self)
		if drag and drag.held == self then drag = nil end
	end)
	return b
end

-- The exceptions list scrolls when it is taller than the room under the queue.
-- The queue starts at `top`; how tall it is depends on how many rows of tiles it has, and the
-- hint line and the exceptions below it move with that. A slot with nothing to say in the hint
-- line gives that band back to the list. Add exception sits below the list, centred on it:
-- addH and addGap are the room it takes out of the list.
-- `top` depends on whether there is a subtitle to sit under: `topSub` leaves room for the state
-- line, `topBare` is one section gap under the title alone.
local QL = { top = 72, topSub = 72, topBare = 46, h = 86, hintH = 38, addH = 32, addGap = 8,
	helpH = 22, addPad = 16 }
onPixel(function() QL.dirty = true end)  -- the offsets are snapped: laid out again on a new grid
QL.excTop = QL.top + QL.h + QL.hintH                      -- where the Exceptions heading sits
QL.room = (H - TITLE_H - 36) - QL.excTop - 40 - 2 - (QL.addH + QL.addGap)  -- less the button below it

-- Lays the queue, the hint line and the exceptions out for `rows` rows of tiles and a hint or
-- not. Returns true when anything moved, so the caller can leave it alone when nothing did.
-- The exceptions list never gets less than this, however tall the queue grows: at three rows
-- and a hint line it still has room for two rules and its scroll bar.
local EXC_MIN = 120
-- `helpBelow`: the queue's help line needs a band of its own under the tiles, because it would not
-- fit beside the "+".
-- `sub`: the slot page has a state line under its title, so the queue sits lower.
local function slotLayout(rows, hint, helpBelow, sub)
	-- a queue so tall that the list would be squeezed out shows fewer rows and scrolls instead
	-- The help band is not taken out of here: a line of help must not cost the queue one of its
	-- three rows. It comes out of the exceptions list instead, which already scrolls, the same
	-- place Add exception's room comes from.
	local spare = (H - TITLE_H - 36) - 42 - EXC_MIN - QL.top - (hint and QL.hintH or 0) - 24
		- (QL.addH + QL.addGap)
	rows = math.max(1, math.min(rows, math.floor(spare / Q_ROWSTEP)))
	QL.top = sub and QL.topSub or QL.topBare
	local qh = 24 + rows * Q_ROWSTEP
	local helpH = helpBelow and QL.helpH or 0
	local top = QL.top + qh + helpH + (hint and QL.hintH or 0)
	if QL.excTop == top and QL.h == qh and QL.helpOwn == helpH and QL.ownTop == QL.top
		and not QL.dirty then return false end
	QL.dirty = nil
	QL.h, QL.excTop, QL.helpOwn, QL.ownTop = qh, top, helpH, QL.top
	QL.room = (H - TITLE_H - 36) - QL.excTop - 40 - 2 - (QL.addH + QL.addGap)
	local p = win.slot
	-- the queue starts under the title, or under the subtitle when there is one
	p.queueArea:ClearAllPoints()
	p.queueArea:SetPoint("TOPLEFT", 0, -snap(QL.top))
	p.queueArea:SetPoint("TOPRIGHT", 0, -snap(QL.top))
	p.queueArea:SetHeight(snap(qh))
	win.hint:ClearAllPoints()
	win.hint:SetPoint("TOPLEFT", 0, -snap(QL.top + qh + helpH))
	p.excArea:ClearAllPoints()
	p.excArea:SetPoint("TOPLEFT", 0, -snap(QL.excTop))
	p.excArea:SetPoint("BOTTOMRIGHT", 0, 0)
	return true
end
local excScroll, excMax, excTotal = 0, 0, 0
local function setScroll(v)
	local p = win.slot
	excScroll = math.max(0, math.min(excMax, v))
	p.scroll:SetVerticalScroll(snap(excScroll))
	if excMax > 0 then
		local th = math.max(24, QL.room * QL.room / excTotal)
		p.thumb:SetHeight(snap(th))
		p.thumb:ClearAllPoints()
		p.thumb:SetPoint("TOP", 0, -snap((QL.room - th) * excScroll / excMax))
	else
		p.thumb:SetScript("OnUpdate", nil)
	end
end

-- A row held near the top or bottom edge of the list scrolls it, so it can be taken anywhere.
local function dragScroll(self, elapsed)
	-- no OnDragStop reaches a row that was hidden while it was held
	if not drag or drag.kind ~= "exc" then self:SetScript("OnUpdate", nil); return end
	if excMax > 0 then
		local sc = win.slot.scroll
		local top, bottom = sc:GetTop(), sc:GetBottom()
		if top and bottom then
			local _, y = GetCursorPosition()
			y = y / sc:GetEffectiveScale()
			if y > top - 24 then setScroll(excScroll - 300 * elapsed)
			elseif y < bottom + 24 then setScroll(excScroll + 300 * elapsed) end
		end
	end
	-- the held row follows the mouse; the others close up and open a gap where it would land
	local p = win.slot
	local _, y = cursorIn(p.rows)
	if not y or drag.held ~= self then return end
	local from, hs = drag.index, drag.heights
	for j = 1, #hs do hs[j] = excRows[j] and excRows[j].h or hs[j] end  -- a repaint may have laid them out again
	local h = hs[from]
	if not drag.grab then drag.grab = y - (self.y or 0) end
	local hy = math.max(0, math.min(math.max(0, excTotal - h), y - drag.grab))
	-- a little outside the box still counts: the ends of a list are reached by overshooting
	local k = p.scroll:IsMouseOver(12, -40, -40, 40) and rowsAbove(hs, from, hy) or from - 1
	drag.to = k + 1
	self:ClearAllPoints()
	local sy = snap(hy)
	self:SetPoint("TOPLEFT", 0, -sy)
	self:SetPoint("TOPRIGHT", 0, -sy)
	local m, yy = 0, 0
	for j = 1, #hs do
		local r = excRows[j]
		if j ~= from and r then
			r.y = ease(r.y or yy, yy + (m >= k and h or 0), elapsed)
			r:ClearAllPoints()
			sy = snap(r.y)
			r:SetPoint("TOPLEFT", 0, -sy)
			r:SetPoint("TOPRIGHT", 0, -sy)
			m, yy = m + 1, yy + hs[j]
		end
	end
end

-- The little menu a right-click on an exception row opens, at the cursor: Edit, Copy, Delete.
-- Same look as the profile menu. Delete asks twice, as the editor's Delete does.
local RM = {}   -- the row menu's state; a chunk may hold only 200 locals
function RM.build()
	local m = CreateFrame("Frame", nil, win)
	m:SetFrameLevel((win:GetFrameLevel() or 1) + 32)
	m:EnableMouse(true)
	box(m, COL.bar, COL.line2)
	m.rows = {}
	m:Hide()
	m:SetScript("OnHide", function() m.sure = nil end)
	win.rowMenu = m
	return m
end

function RM.row(m, i)
	local r = m.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, m)
	onPixel(function() r:SetHeight(snap(MENU_ROW)) end)
	r.bg = crisp(r:CreateTexture(nil, "BACKGROUND"))
	r.bg:SetAllPoints()
	r.label = fs(r, 13, COL.text)
	r.label:SetPoint("LEFT", snap(10), 0)
	r:SetScript("OnEnter", function(self) color(self.bg, COL.sel) end)
	r:SetScript("OnLeave", function(self) color(self.bg, COL.bar) end)
	m.rows[i] = r
	return r
end

-- A duplicate of `e`, with everything it has, directly below it. No editor: the row is simply
-- there, ready to be changed by a left-click.
function RM.duplicate(e)
	-- every While line, and every item a Never worn rule names
	local id = E.addException(selected, groupsOf(e), e.action, itemsOf(e))
	if not id then return end
	if e.on == false then E.setExceptionOn(id, false) end
	local list, from, to = E.exceptionsOf(selected, E.viewed()), nil, nil
	for i, x in ipairs(list) do
		if x.id == id then from = i end
		if x.id == e.id then to = i end
	end
	if from and to and from ~= to + 1 then moveException(selected, from, to < from and to + 1 or to) end
	ns.arm()
end

-- The conditions of one exception, kept for the session so the same situation can be set up on
-- another slot without typing it again. In memory only: a reload forgets it. The clipboard
-- holds every While line, as a list of lines.
function RM.copyContext(e)
	local lines = {}
	for _, when in ipairs(groupsOf(e)) do
		local l = {}
		for j, w in ipairs(when) do l[j] = { id = w.id, neg = w.neg } end
		if #l > 0 then lines[#lines + 1] = l end  -- an empty line is nothing to paste
	end
	-- A rule with no conditions at all ("always") has no context to take. Said rather than done:
	-- overwriting the clipboard with nothing would silently throw away a context the player had
	-- copied and take "Paste context" out of every row menu.
	if #lines == 0 then
		hint("That rule has no conditions to copy.")
		return
	end
	RM.clip = lines
	hint("Context copied: " .. ns.ui.sentenceOf({ groups = lines }))
end

function RM.paint()
	local m = win.rowMenu
	if not m or not m:IsShown() then return end
	local e = RM.exc
	-- the same widget serves the profile actions. A profile menu needs no slot selected, so it is
	-- answered before the exception menu's own requirement.
	if RM.linkKind then
		RM.paintLink(m, RM.linkKind)
		return
	end
	if RM.prof then
		if not E.settings().profiles[RM.prof] then m:Hide(); RM.prof = nil; return end
		RM.paintProfile(m, RM.prof)
		return
	end
	if not selected or (not e and not RM.area) then m:Hide(); return end
	if m.sure and GetTime() > m.sure then m.sure = nil end
	local items = {}
	if e then
		items[#items + 1] = { "Edit", COL.text, function() m:Hide(); ns.editor.open(selected, e) end }
		items[#items + 1] = { "Copy", COL.text, function() m:Hide(); RM.duplicate(e); ns.refreshWindow() end }
		items[#items + 1] = { "Copy context", COL.text, function() m:Hide(); RM.copyContext(e); ns.refreshWindow() end }
	end
	-- only when there is something to paste: an entry that cannot be used is left out, not greyed
	if RM.clip and #RM.clip > 0 then
		items[#items + 1] = { "Paste context", COL.text, function()
			m:Hide(); ns.editor.pasteContext(selected, RM.clip)
		end }
	end
	if e then
		items[#items + 1] = { m.sure and "Press again to delete" or "Delete", COL.orange, function()
			if not m.sure then m.sure = GetTime() + 4; ns.refreshWindow(); return end
			m:Hide()
			E.removeException(e.id)
			ns.arm()
			ns.refreshWindow()
		end }
	end
	if #items == 0 then m:Hide(); return end
	local width, y = 120, snap(4)
	for i, it in ipairs(items) do
		local r = RM.row(m, i)
		r.label:SetWidth(0)
		r.label:SetText(it[1])
		r.label:SetTextColor(unpack(it[2]))
		color(r.bg, COL.bar)
		r:SetScript("OnClick", it[3])
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", snap(4), -y)
		r:SetPoint("TOPRIGHT", -snap(4), -y)
		r:Show()
		width = math.max(width, r.label:GetStringWidth() + snap(28))
		y = y + snap(MENU_ROW)
	end
	for k = #items + 1, #m.rows do m.rows[k]:Hide() end
	m:SetSize(snap(width), y + snap(4))
end

-- The profile actions, on the profile the player right-clicked -- not on the one being shown.
function RM.paintProfile(m, name)
	if m.sure and GetTime() > m.sure then m.sure = nil end
	local clip = E.profileClip()
	local items = {}
	items[#items + 1] = { "Copy", COL.text, function()
		m:Hide(); RM.prof = nil
		if E.copyProfileToClip(name) then
			hint(('Copied %s. Right-click a profile and Paste, or make a New profile first.'):format(name))
		end
		ns.refreshWindow()
	end }
	-- only with something on the clipboard, and never onto the profile it came from
	if clip and clip.from ~= name then
		items[#items + 1] = { ("Paste %s"):format(clip.from), COL.text, function()
			m:Hide(); RM.prof = nil
			win.menu:Hide()
			ns.ui.askPaste(name, clip.from)
		end }
	end
	items[#items + 1] = { "Rename", COL.muted, function()
		m:Hide(); RM.prof = nil
		win.menu:Hide()
		win.report:Hide()
		ns.prompt.open("rename", name)
	end }
	items[#items + 1] = { "Delete", COL.orange, function()
		m:Hide(); RM.prof = nil
		win.menu:Hide()
		win.report:Hide()
		ns.prompt.open("delete", name)
	end }
	local width, y = 120, snap(4)
	for i, it in ipairs(items) do
		local r = RM.row(m, i)
		r.label:SetWidth(0)
		r.label:SetText(it[1])
		r.label:SetTextColor(unpack(it[2]))
		color(r.bg, COL.bar)
		r:SetScript("OnClick", it[3])
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", snap(4), -y)
		r:SetPoint("TOPRIGHT", -snap(4), -y)
		r:Show()
		width = math.max(width, r.label:GetStringWidth() + snap(28))
		y = y + snap(MENU_ROW)
	end
	for k = #items + 1, #m.rows do m.rows[k]:Hide() end
	m:SetSize(snap(width), y + snap(4))
end

-- Opened at the cursor, kept inside the window.
function RM.open(row, e, area)
	local m = win.rowMenu or RM.build()
	if area and not (RM.clip and #RM.clip > 0) then return end  -- nothing to offer: no menu at all
	RM.exc, RM.area, RM.prof, RM.linkKind, m.sure = e, area, nil, nil, nil
	m:Show()
	RM.paint()
	RM.place(row, m)
end

-- At the cursor, kept inside the window; anchored to the row when the cursor cannot be read.
function RM.place(row, m)
	local s = win:GetEffectiveScale() or 1
	local x, y = GetCursorPosition()
	local l, t = win:GetLeft(), win:GetTop()
	if l and t and x and y then
		x, y = x / s - l, t - y / s
		x = math.max(0, math.min(x, (win:GetWidth() or W) - (m:GetWidth() or 120)))
		y = math.max(0, math.min(y, (win:GetHeight() or H) - (m:GetHeight() or 90)))
		m:ClearAllPoints()
		m:SetPoint("TOPLEFT", win, "TOPLEFT", snap(x), -snap(y))
	else
		m:ClearAllPoints()
		m:SetPoint("TOPLEFT", row, "TOPLEFT", snap(20), -snap(10))
	end
end
-- Browser-style page history. The right panel has four pages: the profile page (the top level), a
-- slot, the exception editor, and a profile's trigger editor. Going anywhere records it and
-- clears whatever was ahead; back and forward retrace.
ns.nav = { stack = { { kind = "profile" } }, pos = 1 }

-- Two records are the same page when they would show the same thing, which is how a second click on
-- the slot already open avoids recording a duplicate.
function ns.nav.same(a, b)
	if not a or not b or a.kind ~= b.kind then return false end
	if a.kind == "edit" then return false end   -- a change is never "the same page" as anything
	if a.kind == "slot" then return a.slot == b.slot end
	if a.kind == "exc" then return a.slot == b.slot and a.id == b.id end
	if a.kind == "trigger" then return a.profile == b.profile end
	return true
end

-- Whether a record can still be shown. An exception or a profile may have been deleted since, and
-- an editor opened on a new rule has nothing to return to at all: it was saved (and is a
-- different, numbered rule now) or cancelled. Retracing skips these rather than failing on them.
function ns.nav.alive(page)
	if not page then return false end
	if page.kind == "edit" then return true end   -- a change can always be undone or redone
	if page.kind == "exc" then
		return page.id ~= nil and E.exceptionById(page.id) ~= nil
	elseif page.kind == "trigger" then
		return E.settings().profiles[page.profile] ~= nil
	elseif page.kind == "slot" then
		return E.SLOT_LABEL[page.slot] ~= nil
	end
	return true
end

-- Undo and redo. The history is one line of two kinds of entry: a page that was shown, and a
-- change that was made (`kind = "edit"`, with the rules as they were before and after and the
-- page it was made on). Back over a change undoes it, forward over it redoes it; between
-- changes the arrows move through pages as usual. A new change or a new page clears what was
-- ahead, which is what every editor's redo does.
--
-- A change is not recorded where it is made -- there are dozens of those places -- but noticed:
-- the rules (profiles, exceptions, profile order) are read at every repaint and compared with
-- the last reading. Everything one click did is therefore one entry. Only rules count: which
-- profile is applied, the switches at the foot of the profile page and what the character wears
-- are not edits.
function ns.nav.copy(t)
	if type(t) ~= "table" then return t end
	local c = {}
	for k, v in pairs(t) do c[k] = ns.nav.copy(v) end
	return c
end
function ns.nav.keyOrder(a, b)
	local ta, tb = type(a), type(b)
	if ta ~= tb then return ta < tb end
	return a < b
end
-- The same rules always read as the same string, whatever order the tables happen to be walked in.
-- "last" is a stamp the engine writes on a trigger when it fires: not a rule.
function ns.nav.read(t, out)
	local keys = {}
	for k in pairs(t) do if k ~= "last" then keys[#keys + 1] = k end end
	table.sort(keys, ns.nav.keyOrder)
	for i = 1, #keys do
		local k = keys[i]
		local v = t[k]
		out[#out + 1] = tostring(k)
		if type(v) == "table" then
			out[#out + 1] = "{"; ns.nav.read(v, out); out[#out + 1] = "}"
		else
			out[#out + 1] = "=" .. type(v):sub(1, 1) .. tostring(v) .. ";"
		end
	end
end
function ns.nav.sig(d)
	local out = {}
	ns.nav.read(d.profiles or {}, out); out[#out + 1] = "|"
	ns.nav.read(d.exceptions or {}, out); out[#out + 1] = "|"
	ns.nav.read(d.order or {}, out)
	return table.concat(out)
end
function ns.nav.pageOf(entry)
	if not entry then return nil end
	if entry.kind == "edit" then return entry.page end
	return entry
end
-- The page to show for a record: itself, or the nearest page above it that still exists.
function ns.nav.livePage(page)
	while page and not ns.nav.alive(page) do page = ns.nav.parentOf(page) end
	return page or { kind = "profile" }
end

-- Reads the rules; when they are not what they were at the last reading, that is a change, and it
-- goes on the history (unless it is our own undo, or the window is closed: `/gr` commands typed with
-- the window shut are not something its arrows should reach back into).
function ns.nav.check()
	local d = E.settings()
	if not d then return end
	local sig = ns.nav.sig(d)
	local before = ns.nav.last
	if before and before.sig == sig then return end
	local snap = { sig = sig, profiles = ns.nav.copy(d.profiles), exceptions = ns.nav.copy(d.exceptions),
		order = ns.nav.copy(d.order), active = d.active, viewed = d.viewed }
	ns.nav.last = snap
	if not before or ns.nav.restoring or not ns.windowShown then return end
	local N = ns.nav
	local page = ns.nav.pageOf(N.stack[N.pos]) or { kind = "profile" }
	for i = #N.stack, N.pos + 1, -1 do N.stack[i] = nil end
	N.stack[#N.stack + 1] = { kind = "edit", before = before, after = snap, page = page }
	-- bounded: the oldest entries go, and a change left at the very front can no longer be undone
	while #N.stack > 200 or (N.stack[1] and N.stack[1].kind == "edit") do table.remove(N.stack, 1) end
	if not N.stack[1] then N.stack[1] = { kind = "profile" } end
	N.pos = #N.stack
end

-- Puts the rules back to a reading. The profile applied and the one looked at are kept when they
-- still exist (a trigger may have switched since); the engine then reads the rules again, exactly as
-- it does after any edit, and dresses the character by them.
function ns.nav.restore(snap)
	local d = E.settings()
	ns.nav.restoring = true
	d.profiles, d.exceptions, d.order = ns.nav.copy(snap.profiles), ns.nav.copy(snap.exceptions), ns.nav.copy(snap.order)
	if not d.profiles[d.active] then d.active = snap.active end
	if not d.profiles[d.viewed] then d.viewed = snap.viewed end
	ns.ui.dropSaid()
	E.compile()
	if E.markAll then E.markAll() end
	ns.nav.last = snap
	ns.nav.restoring = nil
end

function ns.nav.push(page)
	if ns.nav.busy then return end
	if ns.nav.same(ns.nav.pageOf(ns.nav.stack[ns.nav.pos]), page) then return end
	for i = #ns.nav.stack, ns.nav.pos + 1, -1 do ns.nav.stack[i] = nil end
	ns.nav.stack[#ns.nav.stack + 1] = page
	ns.nav.pos = #ns.nav.stack
end

-- Opening the window starts a fresh history at whatever page it opens on: the profile page, or the
-- slot page when a slot was still picked when it was closed. When it reopens on a slot, the
-- profile page is seeded under it, so back always leads home. A one-entry history would dim back
-- on a page that is not the top level, and the profile page is this window's hub, not merely its
-- first page.
function ns.nav.reset()
	ns.nav.last = nil   -- the rules as they stand are the starting point: nothing before now is undone
	if selected then
		ns.nav.stack = { { kind = "profile" }, { kind = "slot", slot = selected } }
		ns.nav.pos = 2
	else
		ns.nav.stack = { { kind = "profile" } }
		ns.nav.pos = 1
	end
	ns.nav.check()
end

function ns.nav.canBack() return ns.nav.peek(-1) ~= nil end
function ns.nav.canForward() return ns.nav.peek(1) ~= nil end

-- Shows a recorded page without recording it again.
function ns.nav.show(page)
	ns.nav.busy = true
	-- Leaving an editor this way discards, exactly as the arrow it replaces did; forward to a saved
	-- rule opens it fresh from what was saved.
	if ns.edit then ns.editor.close() end
	if page.kind == "slot" then
		selected = page.slot
	elseif page.kind == "exc" then
		selected = page.slot
		ns.editor.open(page.slot, E.exceptionById(page.id))
	elseif page.kind == "trigger" then
		ns.editor.openProfile(page.profile)
	else
		selected = nil
		hint("")
	end
	win.picker:Hide()
	ns.nav.busy = nil
	ns.refreshWindow()
end

-- The page above the one showing, which is not the same as the page before it: a right-click on
-- blank space goes up a level rather than back one step.
function ns.nav.parentOf(page)
	if not page then return nil end
	if page.kind == "slot" then return { kind = "profile" }
	elseif page.kind == "exc" then return { kind = "slot", slot = page.slot }
	elseif page.kind == "trigger" then return { kind = "profile" } end
	return nil                       -- the profile page is the top; there is nothing above it
end

-- Up one level. It is a navigation like any other, so it records the parent and clears what was
-- ahead -- the back button then returns to the page left behind, which is the point of going up
-- rather than back. The one exception is when the parent is already the entry before this one:
-- then it steps back onto it instead of recording a second copy, so repeated ups and backs
-- cannot build a ladder of duplicates.
function ns.nav.up()
	local entry = ns.nav.stack[ns.nav.pos]
	local here = ns.nav.pageOf(entry)
	local parent = ns.nav.parentOf(here)
	if not parent then return false end
	local prev = ns.nav.stack[ns.nav.pos - 1]
	-- never from a change: stepping back off one would undo it, and going up undoes nothing
	if entry.kind ~= "edit" and prev and ns.nav.same(prev, parent) then return ns.nav.step(-1) end
	ns.nav.push(parent)
	ns.nav.show(parent)
	return true
end

-- One press: walks the history until something the player can see has changed -- a change undone or
-- redone, or a different page -- and stops there. A record that no longer leads anywhere (a
-- deleted rule's editor) is walked past; a change is never skipped, they are undone in order.
function ns.nav.step(dir)
	ns.nav.check()   -- whatever was just done is on the history before anything is walked
	local N = ns.nav
	local from = ns.nav.livePage(ns.nav.pageOf(N.stack[N.pos]))
	local i, acted = N.pos, false
	while N.stack[i + dir] do
		local to = N.stack[i + dir]
		if dir < 0 and N.stack[i].kind == "edit" then
			ns.nav.restore(N.stack[i].before); acted = true
		elseif dir > 0 and to.kind == "edit" then
			ns.nav.restore(to.after); acted = true
		end
		i = i + dir
		if acted then break end
		if to.kind == "edit" then
			if not N.same(ns.nav.livePage(to.page), from) then acted = true; break end
		elseif N.alive(to) and not N.same(to, from) then
			acted = true; break
		end
	end
	if not acted then return false end
	N.pos = i
	N.show(ns.nav.livePage(ns.nav.pageOf(N.stack[i])))
	return true
end

-- Whether a press would do anything, and whether the first thing it does is undo or redo a change.
function ns.nav.peek(dir)
	local N = ns.nav
	local from = ns.nav.livePage(ns.nav.pageOf(N.stack[N.pos]))
	local i = N.pos
	while N.stack[i + dir] do
		local to = N.stack[i + dir]
		if dir < 0 and N.stack[i].kind == "edit" then return "edit" end
		if dir > 0 and to.kind == "edit" then return "edit" end
		i = i + dir
		if to.kind == "edit" then
			if not N.same(ns.nav.livePage(to.page), from) then return "page" end
		elseif N.alive(to) and not N.same(to, from) then
			return "page"
		end
	end
	return nil
end

-- Both arrows repainted with the window: dimmed when there is nowhere to go, and still answering the
-- mouse so the tooltip can say why.
function ns.nav.paint()
	if not win.navBack then return end
	local b, f = ns.nav.canBack(), ns.nav.canForward()
	enable(win.navBack, b)
	enable(win.navFwd, f)
	-- SetVertexColor, not color(): color() is SetColorTexture, which replaces the picture with a flat
	-- fill. A texture holds one thing, a colour or an image, and setting either drops the other, so
	-- color() here would leave both arrows as solid grey squares.
	local bc = b and COL.gold or COL.dim
	local fc = f and COL.gold or COL.dim
	win.navBack.art:SetVertexColor(bc[1], bc[2], bc[3])
	win.navFwd.art:SetVertexColor(fc[1], fc[2], fc[3])
	-- Back is literal history; right-click and Escape go up a level, which is a different thing and is
	-- worded differently.
	local pb, pf = ns.nav.peek(-1), ns.nav.peek(1)
	tip(win.navBack, pb == "edit" and "Undo" or "Back", (pb == "edit" and "Undoes your last change. "
		or (b and "Back to the page before this one. "
		or "Nothing to undo or go back to. "))
		.. "Right-click empty space, or Escape, to go up a level instead.", "ANCHOR_BOTTOMLEFT")
	tip(win.navFwd, pf == "edit" and "Redo" or "Forward", (pf == "edit" and "Redoes the change you undid. "
		or (f and "Forward to the page you came back from. "
		or "Nothing to redo or retrace. "))
		.. "Right-click empty space to go up a level.", "ANCHOR_BOTTOMLEFT")
end

ns.ui.openRowMenu = function(row, e, area) RM.open(row, e, area) end
-- One menu at a time: opening a link picker closes the profile dropdown and whatever else is up.
ns.ui.openLinkMenu = function(row, kind)
	local m = win.rowMenu or RM.build()
	win.menu:Hide()
	win.report:Hide()
	win.picker:Hide()
	RM.exc, RM.area, RM.prof, RM.linkKind, m.sure = nil, nil, nil, kind, nil
	m:Show()
	RM.paint()
	RM.under(row, m)
end

ns.ui.askPaste = function(name) ns.prompt.open("paste", name) end
ns.ui.openProfileMenu = function(row, name)
	local m = win.rowMenu or RM.build()
	RM.exc, RM.area, RM.prof, RM.linkKind, m.sure = nil, nil, name, nil, nil
	m:Show()
	RM.paint()
	RM.beside(row, m)
end

-- The Link to pickers get their own small menu, opened under the row that was clicked, so it
-- appears by the bar the player clicked rather than in the panel's top right corner, over the
-- page title and the trigger box.
function RM.paintLink(m, kind)
	local spec, ui = E.linkOf(E.viewed())
	local items = {}
	local function add(label, value, on, col)
		items[#items + 1] = { label, col or COL.text, function()
			m:Hide(); RM.linkKind = nil
			local v = value
			if v == false then v = nil end
			E.setLink(E.viewed(), kind, v)
			-- written on the profile that is applied: honour it now rather than at the next switch
			if v ~= nil and E.viewed() == E.settings().active then
				if kind == "spec" then E.wantSpec(v) else E.wantUI(v) end
			end
			ns.arm()
			ns.refreshWindow()
		end, on }
	end
	add("None", false, (kind == "spec" and not spec) or (kind == "ui" and not ui), COL.muted)
	if kind == "spec" then
		for g = 1, 2 do add(ns.cat.specName(g), g, spec == g) end
		if not E.dualSpec() then
			items[#items + 1] = { "Dual specialization is not learned", COL.dim, nil, false }
		end
	else
		local names = E.uiProfiles()
		if not names then
			items[#items + 1] = { "EllesmereUI is not loaded", COL.dim, nil, false }
		else
			local gone = ui ~= nil
			for _, nm in ipairs(names) do
				if nm == ui then gone = false end
				add(nm, nm, ui == nm)
			end
			-- a link to a profile EllesmereUI no longer has is still listed, so it can be cleared
			if gone then add(ui .. " (missing)", ui, true, COL.orange) end
		end
	end
	local width, y = 120, snap(4)
	for i, it in ipairs(items) do
		local r = RM.row(m, i)
		r.label:SetWidth(0)
		r.label:SetText(it[1])
		r.label:SetTextColor(unpack(it[2]))
		color(r.bg, it[4] and COL.sel or COL.bar)
		r:SetScript("OnClick", it[3] or function() end)
		r:SetAlpha(it[3] and 1 or 0.6)
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", snap(4), -y)
		r:SetPoint("TOPRIGHT", -snap(4), -y)
		r:Show()
		width = math.max(width, r.label:GetStringWidth() + snap(28))
		y = y + snap(MENU_ROW)
	end
	for k = #items + 1, #m.rows do m.rows[k]:Hide() end
	-- A long EllesmereUI list is capped and the menu stays inside the window; the rows past the cap
	-- are not reachable, so the cap is set where the window's own height runs out.
	local cap = (win:GetHeight() or H) - snap(80)
	m:SetSize(snap(width), math.min(y + snap(4), snap(cap)))
end

-- Under the row that was clicked, right edges aligned -- that is where the value the player just
-- read sits -- and flipped above it when the menu would leave the window's bottom.
function RM.under(row, m)
	local mh = m:GetHeight() or 90
	local rb = row:GetBottom()
	local wb = win:GetBottom()
	m:ClearAllPoints()
	if rb and wb and (rb - mh) < wb then
		m:SetPoint("BOTTOMRIGHT", row, "TOPRIGHT", 0, snap(2))
	else
		m:SetPoint("TOPRIGHT", row, "BOTTOMRIGHT", 0, -snap(2))
	end
end

-- Beside the row it belongs to, as a submenu of the profile dropdown rather than a replacement for
-- it: to the right normally, flipped to the left when that would leave the window.
function RM.beside(row, m)
	local mw = m:GetWidth() or 120
	local ww = win:GetWidth() or W
	local rl = row:GetLeft()
	local wl = win:GetLeft()
	m:ClearAllPoints()
	-- how far the row's own right edge sits from the window's left, when the game will say
	local x
	if rl and wl then x = (rl - wl) + (row:GetWidth() or 0) end
	if x and x + mw > ww then
		m:SetPoint("TOPRIGHT", row, "TOPLEFT", 0, snap(4))
	else
		m:SetPoint("TOPLEFT", row, "TOPRIGHT", 0, snap(4))
	end
end
ns.ui.contextClip = function() return RM.clip end
ns.ui.clearContext = function() RM.clip = nil end

-- Record an outfit into the profile in use. Said in the hint line rather than asked about first: a
-- second press is harmless, because every item it would write is already at the front of its
-- queue, so there is nothing to undo. The worn item goes to index 1 rather than the end, which
-- does reorder a queue built by hand, so the hint says how many slots moved and the press is
-- never silent.
--
-- Fields on ns.ui, not file locals: this chunk is at Lua's limit of 200 of them.
function ns.ui.dressInto(map, what)
	local changed, same, blocked = E.dressFrom(map)
	if changed == 0 then
		-- with nothing to take from (a new character wearing nothing) "already right" would be a wrong
		-- answer to the only Import a set-less character is offered
		hint(((same or 0) == 0 and "%s: nothing to import." or "%s: already right."):format(what))
	else
		-- A worn item with no use effect is always ready, so at the front it wins every time and the
		-- rest of the queue is never reached. The queue captions say so slot by slot; this says how
		-- many slots it happened in, because the press is what caused it.
		local note = ""
		if (blocked or 0) > 0 then
			note = (", %d with a passive item first"):format(blocked)
		end
		hint(("%s: %d slot%s updated%s"):format(what, changed, changed == 1 and "" or "s", note))
	end
	ns.arm()
	ns.refreshWindow()
end

-- Both imports ask first, because each one rewrites every queue in the profile. The prompt is the
-- addon's own yes/no, worded short.
function ns.ui.importSet(setID, setName)
	ns.prompt.openImport(setName or "that set", function()
		local map = E.setItems(setID)
		if not map then hint("The game would not say what is in it."); ns.refreshWindow(); return end
		ns.ui.dressInto(map, setName or "That set")
	end)
end

function ns.ui.importWorn()
	ns.prompt.openImport("current gear", function()
		ns.ui.dressInto(E.wornMap(), "This profile")
	end)
end

function ns.ui.dressFromWorn()
	ns.ui.dressInto(E.wornMap(), "This profile")
end

local function makeExcRow(parent, i)
	local r = CreateFrame("Button", nil, parent)
	r.index = i
	r.list = parent
	r.bg = crisp(r:CreateTexture(nil, "BACKGROUND"))
	r.bg:SetAllPoints()
	r.top = hairline(r, "top", 1, COL.line)
	r.grip = grip(r, COL.line2)
	onPixel(function() r.grip:ClearAllPoints(); r.grip:SetPoint("LEFT", snap(10), 0) end)
	-- The row is built around the item. Left, its icon (a rule with several items shows them in a row
	-- with arrows between); then its name, and under it the conditions as one plain sentence. There
	-- is no "first" tag: going first is what an exception does, so saying so on every row says
	-- nothing. "never" is the exception, and says so in orange with a line through the icon.
	r.icons = {}   -- [n] = { frame, tex, strike }
	r.arrows = {}  -- [n] = the small arrow after icon n
	r.never = fs(r, 12, COL.orange)
	r.never:SetText("never")
	r.item = fs(r, 14, COL.text)
	r.more = fs(r, 12, COL.dim)
	r.cond = fs(r, 12, COL.muted)
	r.cond:SetWordWrap(true)
	r.cond:SetJustifyV("TOP")
	r.state = fs(r, 12, COL.green)
	r.state:SetJustifyH("RIGHT")
	r.switch = switch(r)
	onPixel(function()
		-- top-aligned with the name: centred, they stand beside the sentence and take a hundred units
		-- off every line of it
		r.switch:ClearAllPoints(); r.switch:SetPoint("TOPRIGHT", -snap(12), -snap(10))  -- ROW_PAD
		r.state:ClearAllPoints(); r.state:SetPoint("RIGHT", r.switch, "LEFT", -snap(10), 0)
	end)
	r.switch:SetScript("OnClick", function()
		local e = r.exc
		if not e then return end
		E.setExceptionOn(e.id, e.on == false)
		ns.arm()
		ns.refreshWindow()
	end)
	tip(r.switch, "Turn this exception on or off", function()
		return nil
	end, "sheet")
	r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	r:SetScript("OnClick", function(self, button)
		if button == "RightButton" then
			-- the little menu, at the cursor; the left click still opens the editor
			if self.exc and selected then self.hover:Hide(); RM.open(self, self.exc) end
			return
		end
		if self.exc and selected then
			self.hover:Hide()
			ns.editor.open(selected, self.exc)
		end
	end)
	r:RegisterForDrag("LeftButton")  -- left only: a right-click opens the menu, it does not drag
	r:SetScript("OnDragStart", function(self)
		local heights = {}
		for j, row in ipairs(excRows) do
			if not row:IsShown() then break end
			heights[j] = row.h or 66
		end
		drag = { kind = "exc", index = self.index, slot = selected, profile = E.viewed(), held = self, heights = heights }
		tipLeave()
		hold(self, COL.bar)
		self.hover:Show()  -- the held row stands out
		self:SetScript("OnUpdate", dragScroll)
	end)
	r:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
		letGo(self)
		self.hover:SetShown(self:IsMouseOver())
		local from = drag and drag.kind == "exc" and drag.slot == selected and drag.profile == E.viewed() and drag.index
		-- where it was shown to land; if no frame was drawn since it was taken, the row under the mouse
		local to = drag and drag.to
		if to == nil then to = win.slot.scroll:IsMouseOver() and over(excRows) end  -- rows scrolled out of sight do not count
		drag = nil
		if from and to then
			moveException(selected, from, to)
			ns.arm()
		end
		ns.refreshWindow()
	end)
	-- the whole row is a button: it lights up under the mouse and says so
	r.hover = crisp(r:CreateTexture(nil, "BACKGROUND", nil, 1))
	r.hover:SetAllPoints()
	r.hover:SetColorTexture(1, 1, 1, 0.06)
	r.hover:Hide()
	r:SetScript("OnHide", function(self)
		self.hover:Hide()
		letGo(self)
		if drag and drag.kind == "exc" and drag.held == self then drag = nil; self:SetScript("OnUpdate", nil) end
	end)  -- no OnLeave for a row hidden under the mouse
	r:SetScript("OnEnter", function(self)
		if drag then return end  -- rows sliding under the mouse say nothing
		self.hover:Show()
		tipOpen(self, "sheet")
		GameTooltip:SetText("Click to edit", 1, 1, 1)
		if self.exc then
			local items = itemsOf(self.exc)
			for _, id in ipairs(items) do GameTooltip:AddLine(nameOf(id), 0.8, 0.8, 0.8) end
			-- the row cuts the sentence to three lines; the tooltip always has all of it
			if self.full then GameTooltip:AddLine(self.full, 0.64, 0.65, 0.70, true) end
		end
		GameTooltip:AddLine("Drag to reorder: when several exceptions hold, the one higher in the list goes first (the order is kept per profile).", 1, 0.82, 0, true)
		tipShow()
	end)
	r:SetScript("OnLeave", function(self)
		if drag and drag.held == self then return end
		self.hover:Hide(); tipLeave()
	end)
	return r
end

-- An exception row, laid out around its item.
--
-- A rule can name several items and several groups of conditions. The engine compiles one of each
-- today; the row and the sentence are written for a list of both, so an or-rule or a chain needs
-- no change here. `itemsOf` and `groupsOf` are what turns today's data into those lists.
local ICON = 32        -- the item icon on the left of a row
local ICON_GAP = 16    -- and the small arrow between two of them, which does not fit in 10
local ROW_PAD = 10
local CHAIN_MAX = 4    -- icons shown; a longer chain says "+n" after the name

-- Both return the rule's own table when it has one, and otherwise a list of one, made once and
-- kept: a fresh table per row per repaint would be two of them ten times a second. dropSaid
-- clears them with the sentences, on every compile.
local oneOf = { item = {}, group = {} }  -- one more local would pass the 200 a chunk may hold
function itemsOf(e)
	if type(e.items) == "table" and #e.items > 0 then return e.items end
	local key = e.id or e
	local t = oneOf.item[key]
	if not t or t[1] ~= e.item then t = { e.item }; oneOf.item[key] = t end
	return t
end
function groupsOf(e)
	if type(e.groups) == "table" and #e.groups > 0 then return e.groups end
	local key = e.id or e
	local t = oneOf.group[key]
	if not t or t[1] ~= (e.when or EMPTY) then t = { e.when or EMPTY }; oneOf.group[key] = t end
	return t
end
ns.ui.itemsOf, ns.ui.groupsOf = itemsOf, groupsOf

-- The conditions as one sentence, and that sentence cut to fit the row's three lines.
--
-- Both are cached. The sentence only changes when the engine compiles; the cut only changes with
-- the sentence, the room it has or the size of a pixel. Without the cache every repaint would
-- build the sentence again and then measure a dozen candidate cuts, ten times a second while a
-- cooldown counts down.
local saidCache = {}   -- [exception id] = the sentence
local fitCache = {}    -- [sentence .. "|" .. room .. "|" .. PX] = { text, lines }
local function dropSaid()
	wipe(saidCache)
	wipe(fitCache)
	wipe(oneOf.item)
	wipe(oneOf.group)
end
ns.ui.dropSaid = dropSaid

local function sentenceOf(e)
	local key = e.id
	if key == nil then return ns.cat.sentence(groupsOf(e)) end  -- a rule with no id: never cached
	local s = saidCache[key]
	if not s then s = ns.cat.sentence(groupsOf(e)); saidCache[key] = s end
	return s
end
ns.ui.sentenceOf = sentenceOf

-- The largest cut of `s` that is at most `k` bytes long and does not split a character.
local function safeCut(s, k)
	if k >= #s then return s end
	if k < 1 then return "" end
	while k > 0 do
		local b = s:byte(k + 1)
		if not b or b < 0x80 or b >= 0xC0 then break end  -- the next byte starts a character
		k = k - 1
	end
	return (s:sub(1, k):gsub("%s+$", ""))
end
ns.ui.safeCut = safeCut

-- How many lines the font string takes as it stands. The game counts them for us; a client that
-- will not answer falls back to the width the text would need on one line.
local function linesOf(f, room)
	if f.GetNumLines then
		local n = f:GetNumLines()
		if type(n) == "number" and n > 0 then return n end
	end
	f:SetWidth(0)
	local w = f:GetStringWidth()
	f:SetWidth(room)
	if type(w) ~= "number" or w <= 0 then return 1 end
	return math.max(1, math.ceil(w / room))
end

-- `text` cut until it really fits `maxLines` lines of `room`, measured rather than guessed, and
-- ending in an ellipsis when anything was taken off. Bounded: at most a dozen tries.
local function fitLines(f, text, room, maxLines)
	local key = text .. "\1" .. room .. "\1" .. PX
	local hit = fitCache[key]
	if hit then
		f:SetWidth(room); f:SetText(hit[1])
		return hit[1], hit[2]
	end
	f:SetWidth(room)
	f:SetText(text)
	local n = linesOf(f, room)
	if n <= maxLines then
		fitCache[key] = { text, n }
		return text, n
	end
	local lo, hi, best = 1, #text, "..."
	for _ = 1, 12 do
		if lo > hi then break end
		local mid = math.floor((lo + hi) / 2)
		local try = safeCut(text, mid) .. "..."
		f:SetText(try)
		if linesOf(f, room) <= maxLines then best = try; lo = mid + 1 else hi = mid - 1 end
	end
	f:SetText(best)
	fitCache[key] = { best, math.min(linesOf(f, room), maxLines) }
	return best, fitCache[key][2]
end
ns.ui.fitLines = fitLines

-- One item icon of a row, made when the row first shows that many.
local function rowIcon(r, n)
	local f = r.icons[n]
	if f then return f end
	f = CreateFrame("Frame", nil, r)
	onPixel(function() f:SetSize(snapEven(ICON), snapEven(ICON)) end)  -- even: the strike is centred
	box(f, COL.bg, COL.line, 2)
	f.tex = iconTex(f, 2)
	-- a never rule strikes its item through
	f.strike = crisp(f:CreateTexture(nil, "OVERLAY"))
	onPixel(function()
		f.strike:ClearAllPoints()
		f.strike:SetPoint("LEFT", 2 * PX, 0)
		f.strike:SetPoint("RIGHT", -2 * PX, 0)
		f.strike:SetHeight(2 * PX)
	end)
	color(f.strike, COL.orange)
	r.icons[n] = f
	if n > 1 then
		local a = pic(r, "arrow", 12, COL.line2)
		onPixel(function() a:SetSize(snapEven(10), snapEven(10)) end)
		r.arrows[n] = a
	end
	return f
end

-- The "on now" look, in one place: an exception row and a profile's trigger box both show it, and
-- they have to show it alike. `bg` takes the dark green fill, `state` says "On now" in green --
-- no full stop, it is a label and not a sentence. Both call this; neither owns a copy of the
-- colours.
function ns.ui.paintOnNow(bg, state, on)
	if bg then color(bg, on and COL.greenBg or COL.bar) end
	if state then
		state:SetText(on and "On now" or "")
		state:SetTextColor(unpack(on and COL.green or COL.dim))
		state:SetShown(on and true or false)
	end
end

local function layoutRow(r, e, width)
	local items = itemsOf(e)
	local never = e.action == "never"
	-- How many of a chain's icons the row can afford. The text on line one comes first: the item's
	-- name and the "+n" after it. On a wide panel that leaves room for all four icons; on a narrow
	-- one the icons give way, never the words.
	local stateW = r.state:GetStringWidth() or 0
	local right = snap(12) + snapEven(30) + snap(10) + (stateW > 0 and snap(stateW) + snap(10) or 0)
	local step = snapEven(ICON) + snapEven(ICON_GAP)
	local textNeed = snap(12) + snap(60) + snap(26)
	local iconRoom = width - right - snap(28) - textNeed
	local shown = math.max(1, math.min(#items, CHAIN_MAX, math.floor(iconRoom / step)))
	-- left: the icons, with an arrow between each pair. Both the size and the step are even
	-- numbers of pixels, so an icon and the arrow beside it never land on a half one.
	local x = snap(28)
	for n = 1, shown do
		local f = rowIcon(r, n)
		f:ClearAllPoints()
		f:SetPoint("TOPLEFT", x + (n - 1) * step, -snap(ROW_PAD))
		f.tex:SetTexture(iconOf(items[n]))
		edge(f, qualityOf(items[n]))
		f.strike:SetShown(never)
		f:Show()
		if n > 1 then
			local a = r.arrows[n]
			a:ClearAllPoints()
			a:SetPoint("RIGHT", f, "LEFT", -PX, 0)
			a:Show()
		end
	end
	for n = shown + 1, #r.icons do r.icons[n]:Hide(); if r.arrows[n] then r.arrows[n]:Hide() end end
	local textX = x + shown * step - ((shown > 0) and snapEven(ICON_GAP) or 0) + snap(12)
	-- The room line one has. The sentence runs the whole row underneath and does not depend on this,
	-- so the state's width is only kept back when there is state text: reserving it unconditionally
	-- leaves 42 units of empty row and cuts the item's name for nothing.
	local room = math.max(60, width - textX - right)

	-- line 1: never, the item's name, and how many more
	local y = snap(ROW_PAD)
	-- "+n" is reserved before the name is measured: a long name would otherwise take
	-- the room and leave a chain showing two of four icons with nothing saying there were more.
	local moreW = (#items > shown and not (never and #items > 1)) and snap(26) or 0
	local nx, left = textX, room - moreW
	r.never:SetShown(never)
	if never then
		r.never:ClearAllPoints(); r.never:SetPoint("TOPLEFT", nx, -y)
		local w = math.min(r.never:GetStringWidth(), left)
		nx, left = nx + w + snap(6), left - w - snap(6)
	end
	r.item:SetWidth(0)
	-- A never rule may name several items. Two read as "A or B"; more than two name the first and
	-- count the rest, with the whole list in the row's tooltip. The icons already show up to four,
	-- and the "+n" after the name is dropped when the name itself says how many there are.
	local manyNever = never and #items > 1
	if manyNever and #items == 2 then
		r.item:SetText(nameOf(items[1]) .. " or " .. nameOf(items[2]))
	elseif manyNever then
		r.item:SetText(("%s and %d more"):format(nameOf(items[1]), #items - 1))
	else
		r.item:SetText(nameOf(items[1]))
	end
	local iw = math.max(0, math.min(r.item:GetStringWidth(), left))
	-- SetWidth(0) means "no limit", not "nothing": with no room left the name has to be hidden,
	-- or it would be drawn in full across the state text and the switch
	r.item:SetShown(iw > 0)
	if iw > 0 then r.item:SetWidth(iw) end
	r.item:ClearAllPoints(); r.item:SetPoint("TOPLEFT", nx, -y)
	nx, left = nx + iw + snap(8), left - iw - snap(8)
	-- "+2" takes what is left of the line, and goes away when there is none
	if #items > shown and not manyNever then
		left = left + moreW   -- its own space, kept back above
		r.more:SetWidth(0)
		r.more:SetText("+" .. (#items - shown))  -- what is not on the row, not what is not first
		local w = r.more:GetStringWidth()
		if w <= left then
			r.more:SetWidth(w)
			r.more:ClearAllPoints(); r.more:SetPoint("TOPLEFT", nx, -snap(ROW_PAD + 2))
			r.more:Show()
			nx, left = nx + w + snap(8), left - w - snap(8)
		else
			r.more:Hide()
		end
	else
		r.more:Hide()
	end

	-- The conditions as one grey sentence, under the icons and across the whole row: the state and
	-- the switch are on the line above, so nothing is beside it. Three lines at most, because at
	-- this panel width two lines hold less than two did on a wider one, and a rule that reads in
	-- full must keep reading in full.
	y = math.max(y + snap(20), snap(ROW_PAD) + snapEven(ICON) + snap(4))
	local wide = math.max(80, width - snap(28) - snap(12))
	local full = sentenceOf(e)
	r.full = full
	local _, lines = fitLines(r.cond, full, wide, 3)
	r.cond:SetHeight(snap(lines * 15))
	r.cond:ClearAllPoints(); r.cond:SetPoint("TOPLEFT", snap(28), -y)
	y = y + snap(lines * 15)

	return snapEven(math.max(snap(ROW_PAD) * 2 + snapEven(ICON), y + snap(ROW_PAD)))
end
ns.ui.rowFor = layoutRow

-- One picker for the window. The queue's "+" opens it to add to the queue; the exception editor's
-- item box opens it to fill the box. It hangs off the right panel rather than the slot page,
-- because the editor takes that page's place and a child of a hidden frame is hidden too.
local function buildPicker(parent)
	local p = CreateFrame("Frame", nil, parent)
	p:SetFrameLevel((parent:GetFrameLevel() or 1) + 20)
	p:EnableMouse(true)
	box(p, COL.bar, COL.line2)
	p.title = fs(p, 12, COL.muted)
	p.title:SetPoint("TOPLEFT", 10, -8)
	p.title:SetPoint("TOPRIGHT", -10, -8)  -- bounded by the picker itself, whatever width it takes
	p.title:SetWordWrap(true)
	p.title:SetJustifyV("TOP")
	p.cells = {}
	p:Hide()
	win.picker = p
end

local function paintPicker()
	local p = win.picker
	if not p:IsShown() or not selected then p:Hide(); return end
	if not pickerDirty then return end  -- its contents only change with the bags, the worn items or the queue
	pickerDirty = false
	local perRow = math.max(1, math.floor((panelWidth() - 14) / 42))
	local inQueue = {}
	if not p.onPick then  -- adding to the queue: what is in it already is not offered again
		for _, id in ipairs(queueOf(selected)) do inQueue[id] = true end
		local first = standInOf(selected)
		if first then inQueue[first] = true end
	end
	local n = 0
	for _, id in ipairs(E.itemsFor(selected)) do
		if not inQueue[id] then
			n = n + 1
			local c = p.cells[n]
			if not c then
				c = CreateFrame("Button", nil, p)
				onPixel(function() c:SetSize(snap(36), snap(36)) end)
				box(c, COL.bg, COL.line, 2)
				c.icon = iconTex(c, 2)
				highlight(c, 2, "HIGHLIGHT", HOT_ALPHA)
				c:SetScript("OnClick", function(self)
					local act = win.picker.onPick
					if act then act(self.id) else addToQueue(selected, self.id); ns.arm() end
					ns.refreshWindow()
				end)
				c:SetScript("OnEnter", function(self)
					tipOpen(self, "sheet")
					itemTip(self.id)
					GameTooltip:AddLine(win.picker.hintLine or "Click to add it to the end of the queue.", 1, 0.82, 0, true)
					tipShow()
				end)
				c:SetScript("OnLeave", tipLeave)
				p.cells[n] = c
			end
			c.id = id
			c.icon:SetTexture(iconOf(id))
			edge(c, qualityOf(id))
			c:SetPoint("TOPLEFT", snap(10 + ((n - 1) % perRow) * 42), -snap(34 + math.floor((n - 1) / perRow) * 42))
			c:Show()
		end
	end
	for i = n + 1, #p.cells do p.cells[i]:Hide() end
	p.title:SetText(n > 0 and ((p.titleText or "Worn or in your bags, for %s:"):format(E.SLOT_LABEL[selected]))
		or ("Nothing for " .. E.SLOT_LABEL[selected] .. " is worn or in your bags. You can also drag an item here."))
	-- as many cells a row as the panel holds, never wider than the panel: a fixed ten-a-row box hangs
	-- 34 units past it at this width, and 14 past the window itself
	p:SetSize(snap(10 + perRow * 42 + 4), snap(n > 0 and (34 + math.ceil(n / perRow) * 42 + 4) or 52))
end

-- Open the picker, listing what fits the slot that is picked. `onPick(id)` is what a cell does;
-- with none, a cell adds to the queue and the items already queued are left out of the list.
-- `atTop` puts it at the anchor's own top left instead of under it.
function ns.ui.picker() return win and win.picker end
function ns.ui.openPicker(opener, anchor, atTop, onPick, title, hintLine)
	local p = win.picker
	p.opener, p.onPick, p.titleText, p.hintLine = opener, onPick, title, hintLine
	pickerDirty = true
	p:ClearAllPoints()
	if atTop then p:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
	else p:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -snap(4)) end
	p:Show()
	win.menu:Hide()
	ns.refreshWindow()
end

local function buildSlot(parent)
	local p = CreateFrame("Frame", nil, parent)
	p:SetAllPoints()
	-- This header carries no icon of the worn item: the selector box and the queue already show what
	-- is worn, and the subtitle says it in words. The slot's macro is dragged from the sheet tile.
	p.name = fs(p, 18, COL.text)
	onPixel(function() p.name:ClearAllPoints(); p.name:SetPoint("TOPLEFT", 0, 0) end)
	p.line = fs(p, 13, COL.muted)
	onPixel(function() p.line:ClearAllPoints(); p.line:SetPoint("TOPLEFT", 0, -snap(30)) end)  -- under the name
	onPixel(function() p.line:SetWidth(panelWidth()) end)
	p.line:SetHeight(34)  -- two lines
	p.line:SetWordWrap(true)
	p.line:SetJustifyV("TOP")

	-- queue
	p.queueArea = CreateFrame("Button", nil, p)  -- catches an item dropped anywhere on the queue row
	onPixel(function()
		p.queueArea:ClearAllPoints()
		p.queueArea:SetPoint("TOPLEFT", 0, -snap(QL.top))
		p.queueArea:SetPoint("TOPRIGHT", 0, -snap(QL.top))
	end)
	p.queueArea:SetScript("OnReceiveDrag", dropCursor)
	p.queueArea:SetScript("OnClick", function() if dropAt ~= GetTime() then dropCursor() end end)
	-- This Button spans the whole queue band, a quarter of the page, and a Button takes every mouse
	-- button whether or not it answers it. Without this the bare space beside the tiles would
	-- swallow right-clicks instead of going up a level: the clicks it does not use are passed on.
	ns.ui.passClicks(p.queueArea)
	-- The tiles sit in a viewport three rows tall; a longer queue scrolls inside it.
	p.qscroll = CreateFrame("ScrollFrame", nil, p.queueArea)
	onPixel(function()
		p.qscroll:ClearAllPoints()
		p.qscroll:SetPoint("TOPLEFT", 0, -snap(24))
		p.qscroll:SetPoint("TOPRIGHT", -snap(10), -snap(24))
	end)
	p.qrows = CreateFrame("Frame", nil, p.qscroll)
	p.qrows:SetSize(snap(Q_ROW * Q_STEP), snap(Q_ROWSTEP))
	p.qscroll:SetScrollChild(p.qrows)
	p.qscroll:EnableMouseWheel(true)
	p.qscroll:SetScript("OnMouseWheel", function(_, delta) setQScroll(QS.scroll - delta * Q_ROWSTEP) end)
	p.qthumb = crisp(p.queueArea:CreateTexture(nil, "OVERLAY"))
	onPixel(function() p.qthumb:SetWidth(snap(4)) end)
	color(p.qthumb, COL.line2)
	p.qthumb:Hide()
	p.queueLabel = sectionLabel(p.queueArea, "Queue")
	p.queueTip = CreateFrame("Frame", nil, p.queueArea)
	p.queueTip:EnableMouse(true)
	p.queueTip:SetPoint("TOPLEFT", p.queueLabel, "TOPLEFT", -2, 3)
	p.queueTip:SetPoint("BOTTOMRIGHT", p.queueLabel, "BOTTOMRIGHT", 2, -3)
	p.queueTip.role = "queue-heading"
	tip(p.queueTip, "Queue",
		"Wears the first item in this list that is ready. When an on-use item goes on cooldown, the next one goes on, in this order.",
		"sheet")
	p.queueLabel:SetPoint("TOPLEFT")
	-- This line sits on the tiles, not in the heading row; where exactly is worked out each paint, so
	-- it carries no anchor of its own here.
	p.queueHelp = fs(p.queueArea, 12, COL.dim)
	p.queueHelp:SetText("Out of combat, wears the first one that's off cooldown.")
	p.plus = CreateFrame("Button", nil, p.qrows)
	onPixel(function() p.plus:SetSize(snapEven(40), snapEven(40)) end)
	box(p.plus, nil, COL.line2)
	plusSign(p.plus, 14, COL.muted)
	p.plus.role = "plus"
	p.plus:SetScript("OnReceiveDrag", dropCursor)
	p.plus:SetScript("OnClick", function()
		if dropAt == GetTime() or dropCursor() then return end
		if win.picker:IsShown() and win.picker.opener == p.plus then
			win.picker:Hide(); ns.refreshWindow()
		else
			ns.ui.openPicker(p.plus, p.excArea, true, nil,
				"Worn or in your bags, for %s:", "Click to add it to the end of the queue.")
		end
	end)
	tip(p.plus, "Add an item to the queue", "Click to pick from what you wear and carry, or drag an item here from your bags.", "sheet")

	-- exceptions
	p.excArea = CreateFrame("Frame", nil, p)
	-- what just went wrong, or why the slot is not swapping: right under the queue it is about
	win.hint = fs(p, 12, COL.orange)
	-- the hint and the list below it are placed in paintSlot: both move with the queue's rows
	onPixel(function() win.hint:SetWidth(panelWidth()) end)
	win.hint:SetHeight(30)  -- two lines: it never runs into the exceptions
	win.hint:SetWordWrap(true)
	win.hint:SetJustifyV("TOP")
	onPixel(function()
		p.excArea:ClearAllPoints()
		p.excArea:SetPoint("TOPLEFT", 0, -snap(QL.excTop))
		p.excArea:SetPoint("BOTTOMRIGHT", 0, 0)
	end)
	-- This frame reaches from the Exceptions heading to the bottom of the panel, so it takes no mouse:
	-- enabled, it would swallow every right-click in the large bare region under the list, which is
	-- the space a player aims at to go up a level.
	-- Paste context belongs to the list box, whose empty interior is where a pasted rule would land.
	-- Everything else on this page is bare, and bare space goes up a level.
	p.excArea.role = "exc-area"
	p.excLabel = sectionLabel(p.excArea, "Exceptions")
	p.excTip = CreateFrame("Frame", nil, p.excArea)
	p.excTip:EnableMouse(true)
	p.excTip:SetPoint("TOPLEFT", p.excLabel, "TOPLEFT", -2, 3)
	p.excTip:SetPoint("BOTTOMRIGHT", p.excLabel, "BOTTOMRIGHT", 2, -3)
	p.excTip.role = "exceptions-heading"
	tip(p.excTip, "Exceptions",
		"Override the queue in particular situations. The first exception whose conditions hold wins; Never worn keeps an item off.",
		"sheet")
	p.excLabel:SetPoint("TOPLEFT", 0, -9)
	p.list = CreateFrame("Frame", nil, p.excArea)
	onPixel(function()
		p.list:ClearAllPoints()
		p.list:SetPoint("TOPLEFT", 0, -snap(40))
		p.list:SetPoint("TOPRIGHT", 0, -snap(40))
	end)
	box(p.list, COL.bar, COL.line)
	-- the viewport, and only the viewport, offers Paste context
	p.list:EnableMouse(true)
	p.list.role = "exc-list"
	p.list:SetScript("OnMouseUp", function(self, button)
		if button == "RightButton" then RM.open(self, nil, true) end
	end)
	-- the "+" alone is the empty state: this line is left in place and set to nothing
	p.none = fs(p.list, 12, COL.dim)
	p.none:SetPoint("TOP", 0, -snap(10))
	p.none:SetText("")
	-- the rows scroll inside the box: mouse wheel, the bar on the right, or a click above / below it
	p.scroll = CreateFrame("ScrollFrame", nil, p.list)
	onPixel(function()  -- just inside the list's one-pixel border
		p.scroll:ClearAllPoints()
		p.scroll:SetPoint("TOPLEFT", PX, -PX)
		p.scroll:SetPoint("BOTTOMRIGHT", -PX, PX)
	end)
	p.rows = CreateFrame("Frame", nil, p.scroll)
	p.rows:SetSize(panelWidth() - 2 * PX, 1)
	p.scroll:SetScrollChild(p.rows)
	-- A "+" tile inside the list, like the queue's. It is a child of the scroll content, so it scrolls
	-- with the rows and is always directly under the last one.
	--
	-- Built here, after p.rows exists: created while `p.rows` is still nil it gets no parent at all
	-- -- not in the window's strata, not clipped or shown with the scroll, invisible in game -- and
	-- anchoring it to p.rows afterwards does not parent it.
	p.add = CreateFrame("Button", nil, p.rows)
	onPixel(function() p.add:SetSize(snapEven(32), snapEven(32)) end)
	box(p.add, nil, COL.line2)
	plusSign(p.add, 12, COL.muted)
	p.add.role = "add-exception"
	p.add:SetScript("OnClick", function()
		win.picker:Hide()
		ns.editor.open(selected)
	end)
	tip(p.add, "Add an exception", "A situation in which one item goes first, or is never worn, whatever the queue says.", "sheet")
	p.scroll:EnableMouseWheel(true)
	p.scroll:SetScript("OnMouseWheel", function(_, delta) setScroll(excScroll - delta * 48) end)
	p.track = CreateFrame("Button", nil, p.list)
	onPixel(function()
		p.track:ClearAllPoints()
		p.track:SetPoint("TOPRIGHT", -2 * PX, -PX)
		p.track:SetPoint("BOTTOMRIGHT", -2 * PX, PX)
		p.track:SetWidth(snap(8))
	end)
	p.track:SetFrameLevel(p.scroll:GetFrameLevel() + 5)
	p.track.bg = crisp(p.track:CreateTexture(nil, "BACKGROUND"))
	p.track.bg:SetAllPoints()
	color(p.track.bg, COL.bg)
	p.thumb = CreateFrame("Button", nil, p.track)
	onPixel(function() p.thumb:SetWidth(snap(8)) end)
	p.thumb.bg = crisp(p.thumb:CreateTexture(nil, "ARTWORK"))
	p.thumb.bg:SetAllPoints()
	color(p.thumb.bg, COL.line2)
	local function cursorY(f)
		local _, y = GetCursorPosition()
		return y / f:GetEffectiveScale()
	end
	p.track:SetScript("OnClick", function(self)
		local top = p.thumb:GetTop()
		setScroll(excScroll + ((top and cursorY(self) > top) and -1 or 1) * QL.room * 0.8)
	end)
	p.thumb:SetScript("OnMouseDown", function(self)
		local y0, s0 = cursorY(self), excScroll
		self:SetScript("OnUpdate", function()
			-- the button may be let go away from the bar, where OnMouseUp does not reach it
			if not IsMouseButtonDown("LeftButton") then self:SetScript("OnUpdate", nil); return end
			local free = QL.room - self:GetHeight()
			if free > 0 then setScroll(s0 + (y0 - cursorY(self)) * excMax / free) end
		end)
	end)
	p.thumb:SetScript("OnMouseUp", function(self) self:SetScript("OnUpdate", nil) end)
	tip(p.track, "Scroll the exceptions", "Mouse wheel, drag the bar, or click above or below it.", "sheet")
	win.slot = p
end

local function paintSlot()
	local p = win.slot
	local slot = selected
	-- a different slot starts at the top of both lists, and before either is laid out, so the queue
	-- does not open on the last row of the slot before it
	if p.scrollSlot ~= slot then
		p.scrollSlot, excScroll = slot, 0
		QS.scroll, QS.toEnd = 0, false
	end
	local d = E.settings()
	local worn = E.wornId(slot)
	local manual = E.offReason(slot, E.viewed()) and true or false
	local excs = E.exceptionsOf(slot, E.viewed())
	local held = false
	for _, e in ipairs(excs) do
		if e.on ~= false and E.isHeld(e.id) then held = true; break end
	end

	p.name:SetText(E.SLOT_LABEL[slot])
	-- This line exists for a state, not to narrate the page. What is worn is already marked in the
	-- queue, so it is not said here; with nothing to report the line is empty and the band collapses.
	local line, lineCol = "", COL.muted
	if not d.auto then line, lineCol = "Auto swap is off", COL.orange
	elseif manual then
		line = (E.offReason(slot, E.viewed()) == "hand") and "Equipped by hand" or "Auto-swap off"
		lineCol = COL.orange
	elseif E.viewed() ~= d.active then line = ("%s is applied"):format(d.active) end
	p.line:SetText(line)
	p.line:SetTextColor(lineCol[1], lineCol[2], lineCol[3])
	local off = manual or not d.auto
	local q = queueOf(slot)
	-- nothing to swap: no queue beyond what is worn, no exceptions
	p.idle = not manual and #excs == 0 and (#q == 0 or (#q == 1 and q[1] == worn))
	p.queueArea:SetAlpha(off and 0.45 or 1)
	-- "Add exception" stays at full strength: what is set up while the slot is not swapping is still saved
	p.excLabel:SetAlpha(off and 0.45 or 1)
	p.list:SetAlpha(off and 0.45 or 1)
	if GetTime() > hintUntil then
		if E.viewed() ~= d.active then
			-- the subtitle carries "<profile> is applied"; nothing more is needed here
			win.hint:SetText("")
		else
			-- the subtitle above says a slot is not swapping; nothing more is needed here
			win.hint:SetText("")
		end
		win.hintIsNote = true
	else
		win.hintIsNote = false
	end

	-- queue: the first tile that is worn and ready is "worn"; others show their wait
	-- The other slot of this pair when the two wear each other's pieces and the engine counts that
	-- as dressed, so a tile for a piece on that slot reads worn rather than "not here".
	local pairOn = E.pairDressed and E.pairDressed(slot) or nil
	local standIn = standInOf(slot)
	local needTick = false
	local shown = standIn and 1 or #q
	-- the rows the tiles need, counting the "+" after them, and whether a hint line will show:
	-- a slot with nothing to say there gives that band back to the exceptions
	local willHint = (win.hint:GetText() or "") ~= ""
	-- The rows the tiles and the "+" after them need, at most Q_VIEW of them on screen. A row
	-- that is exactly full keeps the "+" at its end: there is room for a seventh cell in the
	-- panel, and a row of its own for it would undo what the collapsing hint band just saved.
	local plusInRow = shown > 0 and shown % Q_ROW == 0
	local needRows = math.max(1, plusInRow and (shown / Q_ROW) or math.ceil((shown + 1) / Q_ROW))
	-- The help line trails the tiles, not the heading. It goes beside the "+" only while the queue is
	-- one row and there is sensible room there; otherwise it takes a band of its own under the
	-- viewport, which slotLayout has to know about before it lays anything out -- so where the "+"
	-- lands is worked out here rather than with the tiles.
	local plusX = plusInRow and (Q_PAD + Q_ROW * Q_STEP) or (select(1, queueAt(shown + 1)))
	if shown == 0 then plusX = 0 end
	QL.helpRoom = panelWidth() - (plusX + 40) - 12
	-- A sensible wrap is two lines at most; narrower than this and it goes below instead.
	QL.helpBeside = (needRows <= 1) and QL.helpRoom >= 150
	slotLayout(math.min(Q_VIEW, needRows), willHint, not QL.helpBeside, line ~= "")
	-- How the queue works is on the Queue heading's tooltip, not printed beside the tiles: only the
	-- empty state says anything, in one word. With the worn item standing in, the lone tile and
	-- the "+" beside it already say there is no queue.
	p.queueHelp:SetText((#q >= 1 or standIn) and "" or "empty")
	-- An item with no use effect has no cooldown to wait for, so it is always ready and nothing
	-- behind it in the queue is ever reached. Worked out from the list the slot would wear right
	-- now (E.liveQueue, exceptions already applied), not from the saved queue: a never-worn
	-- exception that takes the passive item out brings the tiles behind it back.
	wipe(blockedBy)
	local live, usable, pinned = EMPTY, EMPTY, 0
	-- Only for the profile in use: E.liveQueue reads the applied profile's plan, and these tiles are
	-- the viewed profile's queue. Matching one list's answers onto the other by item id would dim
	-- tiles for a reason that is not on screen, and leave real blockers unmarked whenever the
	-- applied plan has no entry for this slot at all.
	if E.liveQueue and E.viewed() == E.settings().active then live, usable, pinned = E.liveQueue(slot) end
	local blocker
	for i, id in ipairs(live) do
		-- an exception's own item is in front of the queue only while the exception holds: the queue
		-- behind it is overridden for now, not unreachable, and stays at full strength
		if i <= (pinned or 0) then
		elseif blocker then blockedBy[id] = blocker
		-- only an item the engine could really wear stops the queue: one that is not in the bags,
		-- or that the paired slot has claimed, is passed over there too
		elseif usable[id] and E.alwaysReady and E.alwaysReady(id) then blocker = id end
	end
	for i = 1, shown do
		local id = standIn or q[i]
		local b = queueTiles[i]
		if not b then
			b = makeQueueTile(p.qrows, i)
			queueTiles[i] = b
			arrows[i] = pic(p.qrows, "arrow", 14, COL.line2)
		end
		b.id = id
		b.standIn = standIn ~= nil
		local tx, ty = queueAt(i)
		if i > 1 and (i - 1) % Q_ROW ~= 0 then
			arrows[i]:ClearAllPoints()
			arrows[i]:SetPoint("TOPLEFT", snap(tx - 15), -snap(ty + 13))
			arrows[i]:Show()
		elseif i > 1 then
			-- the first tile of a wrapped row: its arrow goes at the END of the row above, where
			-- there is room, so the queue reads on round the corner instead of as two groups
			arrows[i]:ClearAllPoints()
			arrows[i]:SetPoint("TOPLEFT", snap(Q_ROW * Q_STEP - 15), -snap(ty - Q_ROWSTEP + 13))
			arrows[i]:Show()
		else
			arrows[i]:Hide()
		end
		if not (drag and drag.kind == "queue") then
			b.x, b.y = tx, ty
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", snap(tx), -snap(ty))
		end
		b.icon:SetTexture(iconOf(id))
		local qc = qualityOf(id)
		edge(b, qc)
		-- A piece this slot wants may be on the other slot of its pair, with that slot wearing this one:
		-- for rings and trinkets the engine counts that pair as dressed, so the tile says worn rather
		-- than "not here", which would make a satisfied slot look broken. `pairOn` is the other slot,
		-- or nil.
		local onPair = pairOn and id == E.wornId(pairOn)
		b.wornBar:SetShown(id == worn or onPair)  -- the one on now, under the art and over the "worn" caption
		local wait = E.waitOf(id, slot)
		local cap, cc = "", COL.muted
		-- an item that is not here at all already says so; "never reached" is for one that is
		b.blockedBy = wait and blockedBy[id] or nil
		b.onPair = onPair and pairOn or nil   -- the tooltip says which slot it is actually on
		if b.blockedBy then cap, cc = "never reached", COL.orange
		elseif id == worn or onPair then cap, cc = "worn", COL.green
		elseif not wait then cap = "not here"
		elseif wait > 0 then cap = clock(wait); needTick = true end
		b.cap:SetText(cap)
		b.cap:SetTextColor(cc[1], cc[2], cc[3])
		-- A tile is only dimmed when it can never be reached. Dimming it whenever it is not the item
		-- worn and not ready this second turns the whole queue pale the moment an exception puts
		-- something else on; the wait and "not here" say that in words already, and the whole queue
		-- area still dims when the slot is not swapping.
		b:SetAlpha(b.blockedBy and 0.3 or 1)
		b:Show(); b.cap:Show()
	end
	for i = shown + 1, #queueTiles do queueTiles[i]:Hide(); queueTiles[i].cap:Hide(); arrows[i]:Hide() end
	local px2, py2 = queueAt(shown + 1)
	if plusInRow then px2, py2 = Q_PAD + Q_ROW * Q_STEP, (shown / Q_ROW - 1) * Q_ROWSTEP end
	p.plus:ClearAllPoints()
	p.plus:SetPoint("TOPLEFT", snap(shown > 0 and px2 or 0), -snap(shown > 0 and py2 or 0))
	-- and the help line where this paint decided it goes. Anchored to the queue area, never to the
	-- "+" itself: the "+" lives in the scrolling child, and a line anchored there scrolls with it.
	p.queueHelp:ClearAllPoints()
	p.queueHelp:SetWordWrap(true)
	p.queueHelp:SetJustifyH("LEFT")
	if QL.helpBeside then
		-- level with the middle of the tile row, clear of the captions under it
		p.queueHelp:SetPoint("TOPLEFT", p.qscroll, "TOPLEFT", snap(plusX + 40 + 12), -snap(12))
		p.queueHelp:SetWidth(snap(math.max(60, QL.helpRoom)))
	else
		-- its own band under the viewport, above the orange notice, which slotLayout made room for
		p.queueHelp:SetPoint("TOPLEFT", p.queueArea, "TOPLEFT", 0, -snap(QL.h))
		p.queueHelp:SetWidth(snap(math.max(60, panelWidth())))
	end
	-- the viewport and its scroll: the child is as tall as every row, the window shows three
	QS.rows = needRows
	QS.view = (QL.h - 24) / Q_ROWSTEP   -- the rows slotLayout settled on, which may be fewer
	p.qrows:SetSize(snap(Q_ROW * Q_STEP), snap(QS.rows * Q_ROWSTEP))
	p.qscroll:SetHeight(snap(math.min(QS.view, QS.rows) * Q_ROWSTEP))
	QS.max = math.max(0, (QS.rows - QS.view) * Q_ROWSTEP)
	if QS.toEnd then QS.toEnd = false; QS.scroll = QS.max end
	setQScroll(QS.scroll)
	p.plus:Show()  -- a queue takes as many as you like
	win.needTick = needTick

	-- exceptions: all of them, in a list that scrolls when it is taller than its room
	local width, y = panelWidth() - 2 * PX, 0
	for pass = 1, 2 do
		y = 0
		for i, e in ipairs(excs) do
			local r = excRows[i]
			if not r then r = makeExcRow(p.rows, i); excRows[i] = r end
			r.exc = e
			local on = e.on ~= false
			local now = on and not off and E.isHeld(e.id)
			ns.ui.paintOnNow(r.bg, r.state, now)
			-- a rule switched off says so where "On now" would be, which is the row's own extra
			if not now then
				r.state:SetText(on and "" or "off")
				r.state:SetTextColor(unpack(COL.dim))
				r.state:SetShown(not on)
			end
			setSwitch(r.switch, on)
			r.top:SetShown(i > 1)
			local h = layoutRow(r, e, width)
			r.h = h
			if not (drag and drag.kind == "exc") then
				r.y = y
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", 0, -snap(y))
				r:SetPoint("TOPRIGHT", 0, -snap(y))
			end
			r:SetHeight(snap(h))
			r:SetAlpha(on and 1 or 0.6)
			r:Show()
			y = y + h
		end
		if y <= QL.room or pass == 2 then break end
		width = width - 12  -- the scroll bar takes this much: lay the rows out again
	end
	for i = #excs + 1, #excRows do excRows[i]:Hide() end
	p.none:SetShown(#excs == 0)
	-- The "+" goes inside the scroll content, centred, directly under the last row, so it scrolls with
	-- them and the scroll range has to include it and its air.
	--
	-- With no exceptions the box holds nothing but the tile, so the air above and below it is equal:
	-- QL.addPad is that air, the content is pad, tile, pad, and the box takes the scroll's one-pixel
	-- inset on each side, so the tile's centre and the box's centre are the same point in both axes.
	-- Horizontally it is already centred: "TOP" on p.rows, which spans the scroll's whole width.
	local emptyBox = #excs == 0
	local topGap = emptyBox and QL.addPad or QL.addGap
	p.add:ClearAllPoints()
	p.add:SetPoint("TOP", p.rows, "TOP", 0, -snap(y + topGap))
	p.add:Show()
	local contentH = emptyBox and (QL.addPad + 32 + QL.addPad)
		or (y + QL.addGap + 32 + snap(8))
	p.rows:SetSize(width, math.max(contentH, 1))
	excTotal, excMax = contentH, math.max(0, contentH - QL.room)
	p.track:SetShown(excMax > 0)
	setScroll(excScroll)
	p.list:SetHeight(snap(math.min(contentH, QL.room) + 2))
end

----------------------------------------------------------------------------------------------------
-- The window

local function build()
	win = CreateFrame("Frame", "GruleFrame", UIParent)
	win:SetSize(W, H)
	win:SetPoint("CENTER")
	win:SetFrameStrata("DIALOG")
	-- a click on the window brings it back over whatever was raised above it since
	if win.SetToplevel then pcall(win.SetToplevel, win, true) end
	win:SetMovable(true)
	win:SetClampedToScreen(true)
	win:EnableMouse(true)
	-- The side buttons, as in a browser. A frame only reports the buttons it is told to watch, and
	-- OnMouseDown gives the button that was pressed; no keybinding is touched, so nothing the
	-- player has bound elsewhere changes.
	pcall(win.RegisterForClicks, win, "AnyUp")
	win:SetScript("OnMouseDown", function(_, button)
		if button == "Button4" then ns.nav.step(-1)
		elseif button == "Button5" then ns.nav.step(1) end
	end)
	-- A right-click on bare background in the right panel goes up a level. It does not depend on
	-- asking the game which frame the press landed on: the catcher built below is the background,
	-- at the lowest frame level of the right panel, and anything mouse-enabled above it keeps its
	-- own clicks. Plain text and textures do not block, because they are regions, not frames.
	--
	-- The handler here is a fallback for a client without click propagation: the pages are not
	-- mouse-enabled, so the window itself still receives a right-click on their background. Only
	-- ever used when the catcher could not be built, so the two can never both answer the same
	-- press.
	win:SetScript("OnMouseUp", function(self, button)
		if button ~= "RightButton" or win.blank then return end
		local r = win.rightArea
		local rl = r and r:GetLeft()
		local sc = self:GetEffectiveScale() or 1
		local x = GetCursorPosition and select(1, GetCursorPosition())
		if rl and x and (x / sc) < rl then return end   -- the character sheet keeps its own right-click
		if win.upFromBlank then win.upFromBlank() end
	end)
	-- EllesmereUI avoids calling SetPropagateMouseClicks in combat and retries on a later paint, which
	-- says the client restricts it there. So does this: a frame that wants propagation is remembered
	-- and given it the moment combat ends, and never raises. Until it lands, that frame carries its
	-- own right-click handler instead, so the bare space it covers still goes up a level rather than
	-- being dead until a reload. The handler is taken off when propagation is applied, or the two
	-- would both answer the same click.
	ns.ui.passClicks = function(f)
		if not f or not f.SetPropagateMouseClicks then return false end
		if f._passClicks then return true end
		if InCombatLockdown and InCombatLockdown() then
			ns.ui.passPending = ns.ui.passPending or {}
			local have = false
			for _, w in ipairs(ns.ui.passPending) do if w == f then have = true end end
			if not have then ns.ui.passPending[#ns.ui.passPending + 1] = f end
			-- Stand in for it until then, but only on a frame that has no mouse-up handler of its own: the
			-- catcher has one, and overwriting it and then removing the stand-in would leave deaf the
			-- frame whose whole job is answering that click.
			if not f._passStandIn and not f:GetScript("OnMouseUp") then
				f._passStandIn = true
				f:SetScript("OnMouseUp", function(_, button)
					if button == "RightButton" and win.upFromBlank then win.upFromBlank() end
				end)
			end
			return false
		end
		local ok = pcall(f.SetPropagateMouseClicks, f, true)
		if not ok then return false end
		if f.SetPropagateMouseMotion then pcall(f.SetPropagateMouseMotion, f, true) end
		f._passClicks = true
		if f._passStandIn then f._passStandIn = nil; f:SetScript("OnMouseUp", nil) end
		return true
	end

	-- every frame still waiting, the moment the fight is over
	ns.ui.passNow = function()
		local list = ns.ui.passPending
		if not list then return 0 end
		local done, left = 0, {}
		for _, f in ipairs(list) do
			if ns.ui.passClicks(f) then done = done + 1 else left[#left + 1] = f end
		end
		ns.ui.passPending = (#left > 0) and left or nil
		return done
	end

	win.upFromBlank = function()
		if GetCursorInfo and GetCursorInfo() then return false end   -- an item on the cursor: not ours
		-- Anything hanging open is closed first rather than navigated past: GLOBAL_MOUSE_DOWN already
		-- does that, so this only has to stay out of the way.
		if (win.menu and win.menu:IsShown()) or (win.picker and win.picker:IsShown())
			or (win.rowMenu and win.rowMenu:IsShown())
			or (ns.prompt and ns.prompt.frame and ns.prompt.frame:IsShown()) then return false end
		return ns.nav.up()
	end
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", function(self) moving = true; self:StartMoving() end)
	win:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		moving = false
		alignWindow()  -- dropped between two pixels, every border inside it is too
	end)
	fitWindow()
	repixel()  -- the scale is settled: from here a pixel is a pixel
	onPixel(function() win:SetSize(snap(W), snap(H)) end)  -- a whole number of pixels, so both edges land on one
	box(win, COL.bg, COL.line)
	win:Hide()
	tinsert(UISpecialFrames, "GruleFrame")
	win:SetScript("OnHide", function()
		ns.windowShown = false
		if win.ticker then win.ticker:Cancel(); win.ticker = nil end
		win.report.input:ClearFocus()  -- an edit box keeps the keyboard otherwise
		local hadPopup = win.menu:IsShown() or win.picker:IsShown() or (win.rowMenu and win.rowMenu:IsShown())
		win.menu:Hide(); win.picker:Hide()
		if win.rowMenu then win.rowMenu:Hide() end
		win.slot.thumb:SetScript("OnUpdate", nil)
		hideModel()
		-- hidden mid-drag: StopMovingOrSizing never comes, and the flag would stay up for ever
		if moving then moving = false; pcall(win.StopMovingOrSizing, win) end
		drag = nil
		tipDrop()
		if win.clickOff then pcall(win.UnregisterEvent, win, "GLOBAL_MOUSE_DOWN") end
		-- Escape hides the window without asking. In order it closes: what hangs open (a menu, the
		-- picker, a prompt, the typed matches), then the exception editor, then the picked slot; only
		-- then the window. Everything but the last brings the window straight back.
		local back = false
		if not closing and UIParent:IsShown() then
			if hadPopup or ns.phase4Escape() then back = true
			-- Escape goes up a level through ns.nav.up(), the same path the right-click uses, rather than
			-- by clearing state directly: the history then follows, so the two cannot disagree and back
			-- still works afterwards.
			elseif ns.edit or selected then
				if ns.nav.up() then back = true end
			end
		end
		ns.phase4Hide(closing)
		if back then ns.showWindow() end
	end)
	-- A click anywhere else closes the profile menu and the item picker, and still does what it
	-- was aimed at: the game reports every mouse press, the click itself is left alone.
	win.clickOff = pcall(win.RegisterEvent, win, "GLOBAL_MOUSE_DOWN")
	-- a pixel is a different size after either of these: the borders are sized again
	pcall(win.RegisterEvent, win, "UI_SCALE_CHANGED")
	pcall(win.RegisterEvent, win, "DISPLAY_SIZE_CHANGED")
	-- the character model: bound again when the player looks different (only marked while away)
	for event in pairs(MODEL_EVENTS) do pcall(win.RegisterEvent, win, event) end
	win:SetScript("OnEvent", function(_, event, unit)
		if event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
			fitWindow(); repixel(); alignWindow(); ns.refreshWindow(); return
		end
		if MODEL_EVENTS[event] then modelChanged(event, unit); return end
		local m, pk = win.menu, win.picker
		-- `did` is declared before anything assigns it: a line higher it would be read as a global, which
		-- the local below then shadows with false, and closing the row menu by clicking away would
		-- repaint nothing.
		local did = false
		if win.rowMenu and win.rowMenu:IsShown() and not win.rowMenu:IsMouseOver() then win.rowMenu:Hide(); did = true end
		if m:IsShown() and not m:IsMouseOver() and not win.profBtn:IsMouseOver() then m:Hide(); did = true end
		if pk:IsShown() and not pk:IsMouseOver() and not (pk.opener and pk.opener:IsMouseOver()) then pk:Hide(); did = true end
		if ns.phase4Press() then did = true end
		if did then ns.refreshWindow() end
	end)
	hookCompare()
	-- Only if the client has no such event: a catcher below the title bar that closes them (that
	-- click then does nothing else); an item dropped on it still goes into the queue.
	win.catch = CreateFrame("Button", nil, win)
	win.catch:SetPoint("TOPLEFT", 0, -TITLE_H)
	win.catch:SetPoint("BOTTOMRIGHT")
	win.catch:SetFrameLevel(win:GetFrameLevel() + 15)
	win.catch:RegisterForClicks("AnyUp")
	local function away()
		if dropAt ~= GetTime() then dropCursor() end
		win.menu:Hide(); win.picker:Hide()
		ns.refreshWindow()
	end
	win.catch:SetScript("OnClick", away)
	win.catch:SetScript("OnReceiveDrag", away)
	win.catch:Hide()

	buildTitle()
	buildSheet()
	-- the arrows sit on the sheet, on its label layer, which is above the model
	if win.navBack and win.labels then
		win.navBack:SetParent(win.labels); win.navFwd:SetParent(win.labels)
	end
	anchorLabels()
	local right = CreateFrame("Frame", nil, win)
	onPixel(function()
		right:ClearAllPoints()
		right:SetPoint("TOPLEFT", snap(LEFT_W + 20), -snap(TITLE_H + 18))
		right:SetPoint("BOTTOMRIGHT", -snap(20), snap(18))
	end)
	win.rightArea = right
	-- The background catcher. A frame, not a Button: a Button captures every mouse button whether or
	-- not it answers it, which would stop the window being dragged by its background. A frame with
	-- SetPropagateMouseClicks passes what it does not use straight up to the window -- the API exists
	-- on this client (EllesmereUI's bags call it, guarded), and it is guarded here too: without it
	-- the catcher is not created at all and the window-level handler below stands in, so dragging
	-- can never be broken by this.
	if right.SetPropagateMouseClicks then
		local blank = CreateFrame("Frame", nil, right)
		blank:SetAllPoints()
		blank:SetFrameLevel(right:GetFrameLevel() or 1)   -- the floor of this area
		blank:EnableMouse(true)
		-- Its own handler first: passClicks stands in for a frame that has none, and the catcher must
		-- never be given a stand-in that is later taken away -- answering this click is its whole job.
		blank:SetScript("OnMouseUp", function(_, button)
			if button == "RightButton" and win.upFromBlank then win.upFromBlank() end
		end)
		-- it wants propagation too, so a left press still drags the window; a bare call here would fail
		-- the whole all-or-nothing build if the client raised in combat
		ns.ui.passClicks(blank)
		win.blank = blank
	end
	buildProfile(right)
	buildSlot(right)
	buildPicker(right)  -- after both pages: it serves whichever is up
	RM.build()
	buildMenu()
	buildReport()
	onPixel(function()
		win.menu:ClearAllPoints()
		win.menu:SetPoint("TOPRIGHT", win.profBtn, "BOTTOMRIGHT", 0, -snap(4))
	end)
	ns.kit.right = right
	ns.buildPhase4(win, right, win.profile, win.profBtn)
	-- Everything OnHide stops starts again here: also after the whole interface was hidden and
	-- shown (Alt-Z, a cinematic), which hides and shows the window without asking.
	win:SetScript("OnShow", function()
		ns.windowShown = true
		-- Over everything else in its layer, children and all. Other frames share the layer, and a frame
		-- whose level falls between the window's background and its rows is drawn through the window.
		if win.Raise then pcall(win.Raise, win) end
		pickerDirty = true
		ns.cat.invalidate()  -- places and settings may have changed while it was closed
		if win.clickOff then pcall(win.RegisterEvent, win, "GLOBAL_MOUSE_DOWN") end
		repixel()
		alignWindow()
		showModel()
		ns.refreshWindow()
	end)
end

function ns.refreshWindow()
	if ns.windowShown and not ns.nav.busy then ns.nav.check() end   -- a change since the last repaint goes on the history
	if not win or not win:IsShown() then return end
	-- and on the next paint after the fight, in case the event was missed
	if ns.ui.passPending and not (InCombatLockdown and InCombatLockdown()) then ns.ui.passNow() end
	ns.nav.paint()
	-- UIParent:SetScale() fires no event (EllesmereUI changes it from its options), so the grid is
	-- checked here too; repixel does nothing at all while the pixel is the size it already was.
	if repixel() then
		alignWindow()
		win.profBtn.nameKey = nil   -- the name's width is in pixels: measure it again
	end
	paintWho()  -- a level-up with the window open has to reach the name line
	lastRefresh = GetTime()
	local d = E.settings()
	local value = win.profBtn.value
	-- Measured only when the name changes (or the pixel does, cleared above): SetText plus
	-- GetStringWidth on every refresh is ten string measurements a second for a name that almost
	-- never changes.
	if win.profBtn.nameKey ~= E.viewed() then
		win.profBtn.nameKey = E.viewed()
		value:SetWidth(0)
		value:SetText(E.viewed())
		local vw = value:GetStringWidth()
		if vw > 220 then vw = 220; value:SetWidth(vw) end
		win.profBtn:SetWidth(snap(10 + win.profBtn.key:GetStringWidth() + 8 + vw + 6 + 22 + 3))
	end
	paintSheet()
	win.needTick = false
	local ed = ns.edit
	-- An open editor belongs to one profile and one slot. An exception editor is dropped when either
	-- moves: its rule lives in the viewed profile's list for that slot, so neither is still the
	-- thing being edited. A profile's While clause is pinned to the profile it opened
	-- (ed.profileName), and Save writes there, so it has no slot and survives a change of view --
	-- which matters because the applied profile is re-judged every second, and walking into a zone
	-- would otherwise throw away the lines the player is typing, with nothing said.
	if ed and not ed.profileName and (ed.profile ~= E.viewed() or ed.slot ~= selected) then
		ns.editor.abandon(); ed = nil
	end
	ns.editor.needTick = false
	ns.editor.paint()
	if ed then
		win.profile:Hide(); win.slot:Hide()
		-- the editor has a picker of its own, so only one that belongs to the slot page goes
		if win.picker.opener ~= ns.editor.pickButton() then win.picker:Hide() end
	elseif selected then
		win.profile:Hide(); win.slot:Show()
		paintSlot()
	else
		win.slot:Hide(); win.profile:Show()
		paintProfile()
	end
	if win.mascot then win.mascot.paint() end   -- after the page is chosen: it reads which one
	paintPicker()
	paintMenu()
	RM.paint()
	paintReport()
	win.catch:SetShown(not win.clickOff and (win.menu:IsShown() or win.picker:IsShown()))
	if tipOwner and not tipOwner:IsVisible() then tipDrop() end
	-- a once-a-second repaint only while something on screen counts down or is about to expire
	local _, recording = ns.recState()
	-- a passing hint has to be cleared when its six seconds are up, and that is the only reason a
	-- picked slot alone ever needs the one-second repaint
	local hintPending = (not ed) and win.hintIsNote == false and GetTime() < hintUntil
	local want = win.needTick or ns.editor.needTick or (not selected and ns.triggers.needTick) or recording or hintPending
		or (win.report:IsShown() and win.report.said ~= nil)
	if want and not win.ticker then
		win.ticker = C_Timer.NewTicker(1, function() ns.refreshWindow() end)
	elseif not want and win.ticker then
		win.ticker:Cancel()
		win.ticker = nil
	end
end

ns.kit = { COL = COL, FONT = FONT, fs = fs, box = box, edge = edge, color = color, tip = tip, textButton = textButton,
	check = check, cross = cross, pic = pic, tag = tag, nameOf = nameOf, iconOf = iconOf, qualityOf = qualityOf,
	-- PANEL_H: how tall the right panel is, the figure the editor measures its While area against.
	-- Taken from here for the same reason as PANEL_W: one copy of the number, in the file that owns it.
	modelCam = SH.cam, PANEL_W = PANEL_W, PANEL_H = H - TITLE_H - 36, PANEL_LEFT = LEFT_W + 20, enable = enable, iconTex = iconTex, inset = inset, hairline = hairline, snap = snap, snapEven = snapEven,
	crisp = crisp, onPixel = onPixel, CROP = ICON_CROP,
	px = function() return PX end, shadow = function(f) f:SetShadowColor(0, 0, 0, 0.55); onPixel(function() f:SetShadowOffset(PX, -PX) end) end }

-- Several events in one frame make one refresh, and never more than ten a second.
local function later()
	queued = false
	ns.refreshWindow()
end
-- Events that change nothing the window shows unless the engine says so (it then asks for a
-- repaint itself, through E.onChange or E.onCompile).
local QUIET = { UNIT_HEALTH = true, PLAYER_TALENT_UPDATE = true, PLAYER_SPECIALIZATION_CHANGED = true,
	ACTIVE_TALENT_GROUP_CHANGED = true, GROUP_ROSTER_UPDATE = true, PLAYER_TARGET_CHANGED = true,
	ZONE_CHANGED = true, ZONE_CHANGED_INDOORS = true, ZONE_CHANGED_NEW_AREA = true, PLAYER_MOUNT_DISPLAY_CHANGED = true }
function ns.queueRefresh(event)
	if not win or not win:IsShown() or QUIET[event] then return end
	-- no event: the engine asked (a queue or exception changed, perhaps from chat, or the place)
	if not event then ns.cat.invalidate() end
	if not event or event == "BAG_UPDATE_DELAYED" or event == "PLAYER_EQUIPMENT_CHANGED" then pickerDirty = true end
	if queued then return end
	-- item cooldowns tick in bursts and nothing swaps in combat: once a second is enough there
	local gap = (event == "BAG_UPDATE_COOLDOWN" or InCombatLockdown()) and 1 or 0.1
	local since = GetTime() - lastRefresh
	queued = true
	C_Timer.After(since < gap and (gap - since) or 0, later)
end

-- The engine re-read something and it changed (target died, mounted, new place): repaint.
local wasCompile = E.onCompile
E.onCompile = function()
	if wasCompile then wasCompile() end
	ns.ui.dropSaid()  -- the conditions of a rule may have changed: the sentences are built again
end

local previous = E.onChange
E.onChange = function(var)
	if previous then previous(var) end
	if ns.windowShown then ns.queueRefresh() end
end

function ns.showWindow()
	-- A fresh history each time it opens, starting at the page it opens on: the profile page, or the
	-- slot page when a slot was still picked when it was closed.
	ns.nav.reset()
	win:Show()
end

-- Building is all or nothing. If `win` were left pointing at a frame that threw partway through,
-- every later `/gr` would find a window that looked built: no profile button, nothing painted,
-- dead clicks, for the rest of the session. The frame is built into a local and only becomes
-- `win` once build() has returned; a failure hides and discards the partial frame, records the
-- error where the player can send it, and the next `/gr` tries again.
function ns.buildWindow()
	if win then return true end
	local made, err = nil, nil
	local ok = pcall(function()
		build()
		made = win
	end)
	if not ok or not made then
		-- whatever build() managed to assign is not a usable window
		err = debug and debug.traceback and debug.traceback("window build failed", 2) or "window build failed"
		if win then pcall(win.Hide, win) end
		win = nil
		ns.buildError = err
		if ns.note then ns.note("build: " .. tostring(err):gsub("\n", " | ")) end
		ns.say("the window could not be built. /gr bug <what you were doing> saves the details; /gr tries again.")
		return false
	end
	ns.buildError = nil
	return true
end

function ns.toggleWindow()
	if not ns.buildWindow() then return end
	if win:IsShown() then closeWindow() else ns.showWindow() end
end
