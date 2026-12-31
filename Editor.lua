-- The exception editor, the profile page's clause box, and the small prompts of the profile menu
-- (New, Copy, Rename, Delete, Paste, Import). Built with the window and painted only while shown.
-- The shared pieces -- a list of typed matches and a cascading menu -- exist once each and are lent
-- to whichever control is in use.

local ADDON, ns = ...
ns = ns or {}
local E, C = ns.E, ns.cat
local K  -- the window's widget kit (ns.kit), set when the window is built
local COL

-- The width of the right panel, taken from the window: the editor takes the place of the slot
-- panel, so it has to be the same number. Window.lua is loaded before this file and sets ns.kit
-- while it loads, so there is no second copy of the figure here.
local PANEL_W = ns.kit and ns.kit.PANEL_W
local PANEL_H = ns.kit and ns.kit.PANEL_H
local GOLD_CODE = "|cffE0B34A"

local function esc(s) return (s:gsub("|", "||")) end

----------------------------------------------------------------------------------------------------
-- Typed matches: a list under an input. Tab or Enter takes the marked row.

local M = { rows = {}, n = 0, at = 1 }

local function matchRow(i)
	local r = M.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, M.frame)
	K.onPixel(function()
		local px = K.px()
		r:SetHeight(K.snapEven(32))  -- centres its key box and its tag
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", px, -px - K.snap((i - 1) * 32))
		r:SetPoint("TOPRIGHT", -px, -px - K.snap((i - 1) * 32))
	end)
	r.bg = K.crisp(r:CreateTexture(nil, "BACKGROUND"))
	r.bg:SetAllPoints()
	r.line = K.hairline(r, "top", 1, COL.line)
	r.icon = r:CreateTexture(nil, "ARTWORK")
	K.onPixel(function() r.icon:SetSize(K.snap(22), K.snap(22)) end)
	r.icon:SetPoint("LEFT", 8, 0)
	r.icon:SetTexCoord(K.CROP, 1 - K.CROP, K.CROP, 1 - K.CROP)
	r.label = K.fs(r, 13, COL.text)
	r.path = K.fs(r, 12, COL.muted)
	r.key = CreateFrame("Frame", nil, r)
	K.onPixel(function() r.key:SetSize(K.snap(30), K.snapEven(18)) end)
	r.key:SetPoint("RIGHT", -10, 0)
	K.box(r.key, nil, COL.line2)
	r.key.label = K.fs(r.key, 11, COL.muted)
	r.key.label:SetPoint("CENTER")
	r.key.label:SetText("Tab")
	r.tag = K.tag(r)
	r.tag:SetPoint("RIGHT", r.key, "LEFT", -8, 0)
	r:SetScript("OnEnter", function(self) M.at = self.index; M.paint() end)
	r:SetScript("OnClick", function(self) M.at = self.index; M.take() end)
	M.rows[i] = r
	return r
end

function M.paint()
	for i = 1, M.n do
		local r = M.rows[i]
		K.color(r.bg, i == M.at and COL.sel or COL.bar)
		r.key:SetShown(i == M.at)
	end
end

-- entries: { label, from, to, path, tagged, icon }. onTake(entry).
function M.show(anchor, entries, onTake)
	local f = M.frame
	M.onTake, M.entries, M.n = onTake, entries, #entries
	M.at = 1
	if M.n == 0 then f:Hide(); return end
	local h = M.n * 32 + 2
	local listW = anchor:GetWidth()
	if not listW or listW < 60 then listW = PANEL_W end  -- not laid out yet
	f:ClearAllPoints()
	local bottom, floor = anchor:GetBottom(), K.right:GetBottom()
	local top, ceiling = anchor:GetTop(), K.right:GetTop()
	-- GetBottom is in the frame's own units (as for the tooltip placement), and both share the window's scale
	local below = (bottom and floor) and (bottom - floor) or nil
	local above = (top and ceiling) and (ceiling - top) or nil
	if below and below < h + 4 and (not above or above >= h + 4) then
		-- no room under the field: the list goes above it
		f:SetPoint("BOTTOMLEFT", anchor, "TOPLEFT", 0, 4)
		f:SetPoint("BOTTOMRIGHT", anchor, "TOPRIGHT", 0, 4)
	elseif below and above and below < h + 4 then
		-- Room on neither side: pinned to the panel's top edge rather than hung off the anchor, which
		-- would otherwise put the list outside the window when the While area is tall.
		f:SetPoint("TOPLEFT", K.right, "TOPLEFT", 0, 0)
		f:SetPoint("TOPRIGHT", K.right, "TOPRIGHT", 0, 0)
	else
		f:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -4)
		f:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -4)
	end
	f:SetHeight(h)
	for i, e in ipairs(entries) do
		local r = matchRow(i)
		r.index = i
		local label = e.label
		if e.from and e.from > 0 then
			label = esc(label:sub(1, e.from - 1)) .. GOLD_CODE .. esc(label:sub(e.from, e.to)) .. "|r" .. esc(label:sub(e.to + 1))
		else
			label = esc(label)
		end
		r.label:SetWidth(0)
		r.label:SetText(label)
		r.label:ClearAllPoints()
		if e.icon then
			r.icon:SetTexture(e.icon); r.icon:Show()
			r.label:SetPoint("LEFT", 38, 0)
		else
			r.icon:Hide()
			r.label:SetPoint("LEFT", 10, 0)
		end
		-- from the right: the Tab hint (48), the tag when there is one (92), the path, then the label
		local left = e.icon and 38 or 10
		local right = 48 + (e.tagged and 92 or 0)
		local path = e.path or ""
		local room = listW - left - right - 10
		-- the label first: the path takes what is left, and goes when that is too little to read
		local lw = r.label:GetStringWidth()
		if lw > room then lw = room; r.label:SetWidth(room) end
		if room - lw - 10 < math.min(#path * 7, 110) then path = "" end
		r.path:SetText(path)
		r.path:ClearAllPoints()
		r.path:SetPoint("LEFT", r.label, "RIGHT", 10, 0)
		r.path:SetPoint("RIGHT", r, "RIGHT", -right, 0)
		r.tag:SetShown(e.tagged and true or false)
		r.line:SetShown(i > 1)
		r:Show()
	end
	for i = M.n + 1, #M.rows do M.rows[i]:Hide() end
	M.paint()
	f:Show()
end

function M.hide()
	if M.frame then M.frame:Hide() end
	M.n, M.at = 0, 1
end

function M.move(d)
	if M.n == 0 then return end
	M.at = (M.at - 1 + d) % M.n + 1
	M.paint()
end

-- Takes the marked row; false when there is none.
function M.take()
	local e = M.n > 0 and M.frame:IsShown() and M.entries[M.at]
	if not e then return false end
	local f = M.onTake
	M.hide()
	f(e)
	return true
end

----------------------------------------------------------------------------------------------------
-- Cascading menu: up to three columns side by side, each level beside the row that opened it.

local Cas = { cols = {}, path = {} }
local ROW = 26

local function casCol(i)
	local c = Cas.cols[i]
	if c then return c end
	c = CreateFrame("Frame", nil, Cas.frame)
	c:EnableMouse(true)
	K.box(c, COL.bar, COL.line2)
	c.rows = {}
	Cas.cols[i] = c
	return c
end

-- Where row i of a column sits. `c.rowOff` is the space the operator row above them takes, so this
-- is applied both on a pixel change and on every paint: the offset can change without the grid
-- changing.
local function casRowPlace(c, r, i)
	local off = c.rowOff or 0
	r:SetHeight(K.snap(ROW))
	r:ClearAllPoints()
	r:SetPoint("TOPLEFT", K.snap(4), -K.snap(4 + off + (i - 1) * ROW))
	r:SetPoint("TOPRIGHT", -K.snap(4), -K.snap(4 + off + (i - 1) * ROW))
end

local function casRow(c, i)
	local r = c.rows[i]
	if r then return r end
	r = CreateFrame("Button", nil, c)
	K.onPixel(function() casRowPlace(c, r, i) end)  -- the cascade on the pixel grid, like the rest of the window
	r.bg = r:CreateTexture(nil, "BACKGROUND")
	r.bg:SetAllPoints()
	r.label = K.fs(r, 13, COL.text)
	r.label:SetPoint("LEFT", 8, 0)
	r.chev = K.pic(r, "arrow", 14, COL.muted)
	r.chev:SetPoint("RIGHT", -2, 0)
	r.tag = K.tag(r, true)
	r.tag:SetPoint("RIGHT", -6, 0)
	r:SetScript("OnEnter", function(self)
		if not self.on then K.color(self.bg, COL.raised) end
		-- a label the column had to cut is shown in full here
		if self.cut then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.cut, 1, 1, 1)
			GameTooltip:Show()
		end
	end)
	r:SetScript("OnLeave", function(self)
		if not self.on then K.color(self.bg, COL.bar) end
		if self.cut then GameTooltip:Hide() end
	end)
	r:SetScript("OnClick", function(self)
		local node = self.node
		if node.children then
			for k = self.level + 1, #Cas.path do Cas.path[k] = nil end
			Cas.path[self.level] = self.index
			Cas.paint()
		else
			local f, neg = Cas.onPick, Cas.neg
			Cas.close()
			f(node, neg)     -- what the operator row was set to when the value was picked
		end
	end)
	c.rows[i] = r
	return r
end

-- The operator row at the top of the first expansion: "is | is not", or "are | are not" where the
-- subject is plural. It sets what the next pick will be, from this column or any deeper one, so a
-- condition can be chosen negated instead of placed and then turned round by its chip. A toggle row
-- rather than an extra "is > / is not >" level, because a fourth column would run the cascade back
-- over the character sheet. The halves wear the Goes first / Never worn look -- dark fill,
-- one-pixel gold border, gold text on the chosen one -- to match the same control elsewhere.
local function casOp(c)
	local o = c.op
	if o then return o end
	o = CreateFrame("Frame", nil, c)
	K.onPixel(function()
		o:SetHeight(K.snapEven(20))
		o:ClearAllPoints()
		o:SetPoint("TOPLEFT", K.snap(8), -K.snap(6))
	end)
	o.line = K.hairline(o, "bottom", 1, COL.line)
	o.halves = {}
	for i = 1, 2 do
		local b = CreateFrame("Button", nil, o)
		K.onPixel(function() b:SetHeight(K.snapEven(20)) end)
		K.box(b, COL.bar, COL.gold)
		b.label = K.fs(b, 12, COL.muted)
		b.label:SetPoint("CENTER")
		b.wantNeg = (i == 2)
		b.role = i == 1 and "cas-is" or "cas-is-not"
		b:SetScript("OnClick", function(self)
			Cas.neg = self.wantNeg and true or false
			Cas.paint()   -- the menu stays open: the choice is for whatever is picked next
		end)
		-- The tooltip is opened here rather than through K.tip, which would SetScript over the hover
		-- fill set just above it.
		b:SetScript("OnEnter", function(self)
			if not self.on then K.color(self.bg, COL.raised) end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.wantNeg and "Pick the opposite" or "Pick as it reads", 1, 1, 1)
			GameTooltip:AddLine(self.wantNeg
				and "The next condition you pick, from this column or any under it, goes in negated."
				or "The next condition you pick goes in as it reads.", 0.64, 0.65, 0.70, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function(self)
			if not self.on then K.color(self.bg, COL.bar) end
			GameTooltip:Hide()
		end)
		o.halves[i] = b
	end
	c.op = o
	return o
end

-- Lays the two halves out, each to its own words, and paints which one is chosen.
local function casOpPaint(c, var)
	local o = casOp(c)
	local is, isNot = C.operators(var)
	local x = 0
	for i, b in ipairs(o.halves) do
		b.label:SetText(i == 1 and is or isNot)
		b.label:SetWidth(0)
		local w = K.snap(b.label:GetStringWidth() + 18)
		b:SetWidth(w)
		b:ClearAllPoints()
		b:SetPoint("TOPLEFT", K.snap(x), 0)
		local on = (Cas.neg and true or false) == (b.wantNeg and true or false)
		b.on = on
		K.color(b.bg, on and COL.sel or COL.bar)
		K.edge(b, on and COL.gold or nil)
		b.label:SetTextColor(unpack(on and COL.gold or COL.muted))
		b:Show()
		x = x + w + 4
	end
	o:SetWidth(K.snap(x))
	o:Show()
	return x
end

-- How far down a column may run before it has to move up to stay inside the window. Worked out
-- again on every paint: the trigger add row changes height while its menu is open.
local function casRoom(anchor)
	local bottom, floor = anchor and anchor:GetBottom(), K.right:GetBottom()
	return (bottom and floor) and math.max(120, bottom - floor - 4) or 400
end

-- How wide a column has to be for its longest row, tag or arrow included, so no label is cut
-- short by its tag. The per-level figures passed in are floors, not widths: a column asks for what
-- its rows actually need, so a run does not claim more width than it draws. A column that still
-- wants more than CAS_MAX is cut there and the row's tooltip carries the whole label.
local CAS_MAX = 210
local function casWidth(c, list, level)
	local w = Cas.widths[level] or 120
	for i, node in ipairs(list) do
		local r = casRow(c, i)
		r.label:SetWidth(0)
		r.label:SetText(node.menu or node.label)
		local extra = (node.tagged and not node.noMenuTag) and ((r.tag:GetWidth() or 44) + 8) or 0
		if node.children then extra = extra + 16 end
		-- the 26 matches what the row takes off for its own padding below, or a label is cut
		local need = math.ceil(r.label:GetStringWidth() * 1.02) + extra + 26
		if need > w then w = need end
	end
	return math.min(w, CAS_MAX)
end

-- Puts the run at the panel's left edge, level with the bottom of its anchor, and works out the
-- room below it and how far it may rise.
--
-- At the panel's left edge rather than off the anchor itself: the anchor is the While box for one
-- control but the trigger row's event button for another, and that sits about 80 units in, so
-- widths measured against PANEL_W from a frame that does not start where the panel does can put a
-- column off the window. One point only: two points both defining the top edge over-constrain the
-- rect and the width SetSize asks for is quietly overridden.
--
-- Done on every paint, not only when the run opens. The anchor is a While line inside the scroll
-- child, so it moves when the lines scroll or reflow, and `Cas.room` is recomputed per paint; if
-- the frame's own offset stayed where it was put at open the two would disagree, and room measured
-- for a tall column against a stale frame position draws it off the bottom of the window.
local function casPlace()
	local f = Cas.frame
	local anchor = Cas.anchor
	if not f or not anchor then return end
	Cas.room = casRoom(anchor)
	local drop = (anchor:GetBottom() and K.right:GetTop()) and (anchor:GetBottom() - K.right:GetTop() - 4) or -4
	-- How far below the panel's top edge the run begins: how far a column too tall for the room
	-- below it may rise before it would leave the panel.
	Cas.above = math.max(0, -drop)
	f:ClearAllPoints()
	f:SetPoint("TOPLEFT", K.right, "TOPLEFT", 0, drop >= 0 and K.snap(drop) or -K.snap(-drop))
end

-- Up to three columns side by side, inside the panel.
--
-- Three of them do not fit: the panel is 400 units and the editor's columns want 104 + 176 + 150.
-- Flipping the last one to the left of its parent draws it over the first column at x = 0 and takes
-- its clicks, leaving the first level unclickable, so instead the run is laid out left to right and
-- slides left over the character sheet when it is too wide for the panel, which it may do because
-- it is a popup. Only a run too wide for the panel and the sheet together drops its earliest
-- columns.
function Cas.paint()
	casPlace()  -- the anchor may have moved since the run opened: place it again, then measure
	local room = Cas.room or 400
	-- what each level holds, how wide it wants to be, and which of its rows is picked
	local lists, widths, picks, last = {}, {}, {}, 0
	local list = Cas.tree
	-- The subject the operator row speaks for: the category's own, or a deeper branch's when it
	-- names one ("Recent targets" is plural where Target is not).
	local opVar
	for level = 1, 3 do
		if not list then break end
		lists[level], picks[level] = list, Cas.path[level]
		widths[level] = casWidth(casCol(level), list, level)
		local picked = picks[level] and list[picks[level]]
		if picked and picked.var then opVar = picked.var end
		last = level
		list = picked and picked.children
	end
	-- A run too wide for the panel slides left over the character sheet. It is a popup, not panel
	-- content, so it may cover the sheet; what it may not do is leave the window.
	local total = 0
	for level = 1, last do total = total + widths[level] end
	local leftRoom = math.max(0, (K.PANEL_LEFT or 0) - 8)
	-- A run wider than the panel and the sheet together cannot be shown whole; the last columns
	-- are the ones being chosen from, so the earliest are dropped until the rest fits.
	local first = 1
	while first < last and total > PANEL_W + leftRoom do
		total = total - widths[first]
		first = first + 1
	end
	local startX = -math.max(0, math.min(total - PANEL_W, leftRoom))

	local x, top = startX, 0
	for level = 1, 3 do
		local c = casCol(level)
		-- The operator row goes at the top of the first expansion only: what it sets applies to this
		-- column and every deeper one, so one row serves the whole run. It is not offered where a
		-- negation means nothing -- the trigger's event menu, which opens the same columns for "when
		-- you enter ..." and does not take a "not". Worked out before the column is placed or hidden,
		-- because the next level opens beside a row this offset has moved.
		local opShown = Cas.negatable and level == 2
		c.rowOff = opShown and ROW or 0
		-- Set for every level on every paint, the hidden and dropped columns included: a child keeps
		-- its own shown flag when its parent is hidden, so a row left shown under a closed column
		-- would be read as live later.
		if not (opShown and lists[level] and level >= first) and c.op then c.op:Hide() end
		if not lists[level] or level < first then
			c:Hide()
			if lists[level] then top = top + c.rowOff + ((picks[level] or 1) - 1) * ROW end
		else
			local w = widths[level]
			local h = #lists[level] * ROW + 8 + (c.rowOff or 0)
			-- A long column moves up to stay inside the panel, and may move up past the run's own top
			-- edge (a negative offset), as far as the panel's top: the Target column is 11 rows, 294
			-- units, and with three or more While lines there is less room than that below the box.
			if top + h > room then top = math.max(-(Cas.above or 0), room - h) end
			c:SetFrameLevel((Cas.frame:GetFrameLevel() or 1) + level)  -- later columns over earlier
			c:ClearAllPoints()
			c:SetPoint("TOPLEFT", x >= 0 and K.snap(x) or -K.snap(-x), top <= 0 and K.snap(-top) or -K.snap(top))
			c:SetSize(K.snap(w), K.snap(h))
			if opShown then casOpPaint(c, opVar) end
			local picked = picks[level]
			for i, node in ipairs(lists[level]) do
				local r = casRow(c, i)
				casRowPlace(c, r, i)   -- the operator row may have moved them since the last paint
				r.node, r.level, r.index = node, level, i
				r.on = picked == i
				K.color(r.bg, r.on and COL.sel or COL.bar)
				-- a group's row carries the tag for its rows; the tag sits left of the arrow there
				local tagged = node.tagged and not node.noMenuTag
				r.tag:ClearAllPoints()
				r.tag:SetPoint("RIGHT", node.children and -20 or -6, 0)
				local room = math.max(20, w - 8 - 16 - (tagged and (r.tag:GetWidth() or 44) + 8 or 0) - (node.children and 16 or 0))
				r.label:SetWidth(0)
				r.cut = (r.label:GetStringWidth() > room) and (node.menu or node.label) or nil
				r.label:SetWidth(room)
				r.chev:SetShown(node.children ~= nil)
				r.tag:SetShown(tagged and true or false)
				r:Show()
			end
			for i = #lists[level] + 1, #c.rows do c.rows[i]:Hide() end
			c:Show()
			x = x + w
			top = top + c.rowOff + ((picked or 1) - 1) * ROW
		end
	end
end

-- tree: nodes { label, children } or leaves; onPick(leaf). room: the height there is below anchor.
-- negatable: the run offers an "is | is not" row in its first expansion. Off for a menu whose rows
-- are not conditions at all.
function Cas.open(anchor, tree, onPick, widths, opener, negatable)
	local f = Cas.frame
	Cas.tree, Cas.onPick, Cas.widths, Cas.opener = tree, onPick, widths, opener
	Cas.negatable = negatable and true or false
	Cas.neg = false   -- back to "is" every time the menu opens, however it was left last time
	for k in pairs(Cas.path) do Cas.path[k] = nil end
	Cas.anchor = anchor
	casPlace()
	f:SetSize(K.snap(PANEL_W), K.snap(10))
	f:Show()
	Cas.paint()
end

function Cas.close()
	if Cas.frame then Cas.frame:Hide() end
	Cas.opener = nil
end

function Cas.isOpen() return Cas.frame and Cas.frame:IsShown() end

-- For the window's click-away: the mouse is on one of the columns.
function Cas.over()
	for _, c in ipairs(Cas.cols) do
		if c:IsShown() and c:IsMouseOver() then return true end
	end
	return false
end

----------------------------------------------------------------------------------------------------
-- A one-line text input with a placeholder, typed matches under it.
--   opts.ghost      placeholder
--   opts.search     function(text) -> entries
--   opts.onTake     function(entry)
--   opts.onEmpty    function(box)   clicked with nothing typed (opens the menus)
--   opts.anchor     the frame the matches hang under (default: the input); a function is called
--                   on each use, for a control whose anchor moves

local function input(parent, opts)
	local b = CreateFrame("EditBox", nil, parent)
	b:SetFont(K.FONT, 13, "")
	b:SetTextColor(COL.text[1], COL.text[2], COL.text[3])
	K.shadow(b)
	b:SetAutoFocus(false)
	b:SetMaxLetters(60)
	K.onPixel(function() b:SetHeight(K.snap(26)) end)
	b.ghost = K.fs(b, 13, COL.dim)
	b.ghost:SetPoint("LEFT", 0, 0)
	b.ghost:SetPoint("RIGHT", 0, 0)
	b.ghost:SetText(opts.ghost or "")
	b.opts = opts
	if b.SetAltArrowKeyMode then pcall(b.SetAltArrowKeyMode, b, false) end  -- or Up / Down move the character
	-- an edit box keeps the keyboard when it is hidden, and no click elsewhere takes it away
	b:SetScript("OnHide", function(self) self:ClearFocus() end)
	local function refresh(self)
		local text = self:GetText()
		self.ghost:SetShown(text == "")
		if self.quiet then return end
		if text == "" then
			M.hide()
		else
			Cas.close()
			-- a function: the editor's While field hangs its matches under the line it fills, which
			-- changes as the focus moves
			local anchor = opts.anchor
			if type(anchor) == "function" then anchor = anchor() end
			M.show(anchor or self, opts.search(text), function(e)
				self.quiet = true; self:SetText(""); self.quiet = false
				self.ghost:Show()
				opts.onTake(e)
			end)
		end
	end
	b:SetScript("OnTextChanged", refresh)
	-- the keyboard arriving opens nothing by itself: only a click into an empty input does (onEmpty)
	b:SetScript("OnEditFocusGained", refresh)
	b:SetScript("OnMouseDown", function(self, button)
		if button and button ~= "LeftButton" then return end
		if self:GetText() == "" and opts.onEmpty then opts.onEmpty(self) end
	end)
	b:SetScript("OnTabPressed", function() M.take() end)
	b:SetScript("OnEnterPressed", function(self)
		if not M.take() and opts.onEnter then opts.onEnter(self) end
	end)
	b:SetScript("OnArrowPressed", function(_, key)
		if key == "UP" then M.move(-1) elseif key == "DOWN" then M.move(1) end
	end)
	b:SetScript("OnEscapePressed", function(self)
		-- first Escape closes what hangs under the input, the next one leaves the input
		if M.frame:IsShown() or Cas.isOpen() then
			M.hide(); Cas.close()
		else
			self:ClearFocus()
			if opts.onLeave then opts.onLeave(self) end
		end
	end)
	return b
end

-- Puts text into an input without opening its matches.
local function setInput(b, text)
	b.quiet = true
	b:SetText(text)
	b.quiet = false
	b.ghost:SetShown(text == "")
	if b.SetCursorPosition then b:SetCursorPosition(#text) end
end

----------------------------------------------------------------------------------------------------
-- Condition chips: "Target [is not] Elite or boss [x]" in the editor, plain pills elsewhere.

local function editChip(parent, pool, i)
	local c = pool[i]
	if c then return c end
	c = CreateFrame("Frame", nil, parent)
	K.onPixel(function() c:SetHeight(K.snapEven(26)) end)  -- centres its x and its negation button
	-- Over the line box it sits on: the chips are siblings of the boxes, not children of one, so the
	-- focus can move from line to line without a chip changing parent.
	c:SetFrameLevel((parent:GetFrameLevel() or 1) + 2)
	K.box(c, COL.raised, COL.line)
	c.group = K.fs(c, 13, COL.text)
	c.group:SetPoint("LEFT", 10, 0)
	c.neg = CreateFrame("Button", nil, c)
	K.onPixel(function() c.neg:SetHeight(K.snapEven(20)) end)
	K.box(c.neg, nil, COL.line2)
	c.neg.label = K.fs(c.neg, 12, COL.muted)
	c.neg.label:SetPoint("CENTER")
	c.neg:SetPoint("LEFT", c.group, "RIGHT", 6, 0)
	c.value = K.fs(c, 13, COL.text)
	c.value:SetPoint("LEFT", c.neg, "RIGHT", 6, 0)
	c.x = CreateFrame("Button", nil, c)
	K.onPixel(function() c.x:SetSize(K.snapEven(18), K.snapEven(18)) end)
	c.x:SetPoint("RIGHT", -K.snap(4), 0)
	K.cross(c.x, 7, COL.muted)
	-- Either of these changes how wide the line's chips are and so where its field ends up: the
	-- focused line is brought back into sight, as it is when a line is added.
	c.neg:SetScript("OnClick", function()
		local w = c.list and c.list[c.index]
		if not w then return end
		w.neg = (not w.neg) or nil
		if ns.edit then ns.editor.clauseEdited() end
		ns.refreshWindow()
	end)
	c.x:SetScript("OnClick", function()
		if not (c.list and c.list[c.index]) then return end
		table.remove(c.list, c.index)
		if ns.edit then ns.editor.clauseEdited() end
		ns.refreshWindow()
	end)
	pool[i] = c
	return c
end

-- What is distinctive about this moment, split into what goes straight into the clause (picked) and
-- what is merely true now (offered); also returns the number of candidates. The candidate set is the
-- catalogue's -- place at the middle level, complement pairs, the target's kind but not its exact
-- level or distance -- and the order and the split are the scorer's: rarest first, and anything
-- holding less than a quarter of the watched time goes in. A condition true most of the time says
-- nothing about this moment.
local function scoreNow(line)
	local have = {}
	for _, w in ipairs(line) do have[w.id] = true end
	local cand = C.likeNow()
	local rows = {}
	for _, w in ipairs(cand) do
		if not have[w.id] then
			local share, from = 0.5, "assumed"
			if ns.learn then
				local okS, sh, fr = pcall(ns.learn.share, w.id)
				if okS and type(sh) == "number" then share, from = sh, fr end
			end
			rows[#rows + 1] = { id = w.id, share = share, from = from }
		end
	end
	table.sort(rows, function(x, y)
		if x.share ~= y.share then return x.share < y.share end
		return x.id < y.id
	end)
	local rare = (ns.learn and ns.learn.RARE_BELOW) or 0.25
	local picked, offered = {}, {}
	for _, r in ipairs(rows) do
		if r.share < rare then picked[#picked + 1] = r else offered[#offered + 1] = r end
	end
	return picked, offered, #cand
end

-- Fills the chip for condition w; returns its width. maxW: the widest it may be.
--
-- A chip that already shows this condition at this width on this pixel grid is left alone. Filling
-- one costs three SetText and three GetStringWidth, each of which forces the font string to be
-- measured, and with lines there can be 64 of them on a paint that runs ten times a second while a
-- cooldown counts down.
local function setEditChip(c, w, maxW)
	local key = (w.neg and "!" or "") .. tostring(w.id) .. "|" .. maxW .. "|" .. K.px()
	if c.key == key then return c.keyW end
	local group, word, value, negated = C.words(w)
	c.group:SetText(group)
	c.neg.label:SetText(word)
	local nc = negated and COL.orange or COL.muted
	c.neg.label:SetTextColor(nc[1], nc[2], nc[3])
	K.edge(c.neg, negated and COL.orange or COL.line2)
	K.color(c.neg.bg, negated and COL.orangeBg or COL.raised)
	c.neg.bg:Show()
	local nw = K.snap(c.neg.label:GetStringWidth() + 12)
	c.neg:SetWidth(nw)
	c.value:SetWidth(0)
	c.value:SetText(value)
	local fixed = 10 + c.group:GetStringWidth() + 6 + nw + 6 + 6 + 18 + 4
	local vw = c.value:GetStringWidth()
	if fixed + vw > maxW then vw = math.max(20, maxW - fixed); c.value:SetWidth(vw) end
	K.edge(c, (E.outdoorsOnly(w.id) and not w.neg) and COL.orange or COL.line)
	c:SetWidth(K.snap(fixed + vw))
	c.key, c.keyW = key, fixed + vw
	return fixed + vw
end

----------------------------------------------------------------------------------------------------
-- The exception editor

local ed  -- { slot, id (nil: new), groups = { when, ... }, when (= groups[1]), line, action, item, said }
local edit = {}
function edit.pickButton() return edit.frame and edit.frame.itemIcon end
ns.editor = edit

local function conditionSearch(text) return C.search(text, 6) end

-- The While clause of the rule being edited: a list of lines. Conditions on a line all have to
-- hold; any one line is enough. `ed.when` is line 1, as it is on a saved rule, so everything that
-- only ever knew about one line keeps working.
--
-- Something outside the editor may replace `ed.when` wholesale. When it does, the table it put
-- there is the newer line 1; to set every line at once, call edit.setLines.
local function lines()
	if type(ed.groups) ~= "table" or #ed.groups == 0 then ed.groups = { type(ed.when) == "table" and ed.when or {} } end
	if ed.groups[1] ~= ed.when then
		if type(ed.when) == "table" then ed.groups[1] = ed.when else ed.when = ed.groups[1] end
	end
	if type(ed.line) ~= "number" or ed.line < 1 or ed.line > #ed.groups then ed.line = #ed.groups end
	return ed.groups
end

-- The line the search field, the menus and "Like right now" add to.
local function focusedLine()
	local g = lines()
	return g[ed.line]
end

function edit.setLines(list)
	if not ed then return end
	ed.groups = E.asGroups(list)
	ed.when = ed.groups[1]
	ed.line = math.min(ed.line or 1, #ed.groups)
end

local MAX_WHEN = 8
local MAX_ITEMS = 8   -- items one Never worn rule may name; the chips wrap, but not for ever
local function addCondition(list, id, neg)
	for _, w in ipairs(list) do
		if w.id == id then
			if (w.neg or false) ~= (neg or false) then return false, "The opposite of that is already there: click its middle word to switch it." end
			return false, "That condition is already there."
		end
	end
	if #list >= MAX_WHEN then return false, "That is the most conditions one line can have (" .. MAX_WHEN .. "). Add another line with + or." end
	list[#list + 1] = { id = id, neg = neg or nil }
	return true
end

-- A suggestion: the same words as a chip, dimmed, with no operator and no x, because there is
-- nothing to negate or remove until it is in the clause and a suggestion that looked like a chip
-- would read as something already added. One click puts it in.
local function sugChip(parent, pool, i)
	local c = pool[i]
	if c then return c end
	c = CreateFrame("Button", nil, parent)
	K.onPixel(function() c:SetHeight(K.snapEven(22)) end)
	c:SetFrameLevel((parent:GetFrameLevel() or 1) + 2)
	K.box(c, COL.bg, COL.line)
	c.group = K.fs(c, 12, COL.dim)
	c.group:SetPoint("LEFT", 8, 0)
	c.value = K.fs(c, 12, COL.dim)
	c.value:SetPoint("LEFT", c.group, "RIGHT", 5, 0)
	c:SetScript("OnEnter", function()
		K.edge(c, COL.gold)
		K.color(c.bg, COL.raised)
		c.group:SetTextColor(COL.text[1], COL.text[2], COL.text[3])
		c.value:SetTextColor(COL.text[1], COL.text[2], COL.text[3])
	end)
	c:SetScript("OnLeave", function()
		K.edge(c, COL.line)
		K.color(c.bg, COL.bg)
		c.group:SetTextColor(COL.dim[1], COL.dim[2], COL.dim[3])
		c.value:SetTextColor(COL.dim[1], COL.dim[2], COL.dim[3])
	end)
	c:SetScript("OnClick", function()
		if not c.cid or not ns.edit then return end
		addCondition(focusedLine(), c.cid, false)
		-- Which of the offered list was taken: a suggestion ignored is as informative as one taken,
		-- and only the pair says whether a source is any good.
		if ns.learn and ns.learn.onSuggestionTaken then pcall(ns.learn.onSuggestionTaken, c.cid) end
		ns.editor.clauseEdited()
		ns.refreshWindow()
	end)
	pool[i] = c
	return c
end

local function setSugChip(c, id, maxW)
	local group, value = C.parts(id)
	c.cid = id
	c.group:SetText(group)
	c.value:SetWidth(0)
	c.value:SetText(value)
	local fixed = 8 + c.group:GetStringWidth() + 5 + 8
	local vw = c.value:GetStringWidth()
	if fixed + vw > maxW then vw = math.max(20, maxW - fixed); c.value:SetWidth(vw) end
	c:SetWidth(K.snap(fixed + vw))
	return fixed + vw
end


-- What the editor holds, as one string: to tell whether anything was changed since it was opened.
local function signature()
	-- a profile's draft has no action, item or scope: only its clause tells whether it was changed
	local parts = { tostring(ed.action), tostring(ed.item) }
	for _, when in ipairs(lines()) do
		for _, w in ipairs(when) do parts[#parts + 1] = (w.neg and "!" or "") .. w.id end
		parts[#parts + 1] = "|"
	end
	return table.concat(parts, " ")
end

-- The "never fires" line, worked out again only when the conditions changed.
local function neverFires(holder, when, place)
	local key = (E.active.dungeon and "D" or E.active.raid and "R" or "") .. (place or "") .. "|"
	for _, w in ipairs(when) do key = key .. (w.neg and "!" or "") .. w.id .. " " end
	if holder.neverKey ~= key then holder.neverKey, holder.never = key, C.neverFires(when, place) end
	return holder.never
end

-- Has the clause changed since the last look? Compared entry by entry against what was stored last
-- time, in a table that is reused, so a paint that changed nothing allocates nothing. A string key
-- would build one piece per condition per paint -- 32 of them for four full lines, ten times a
-- second -- only to decide that nothing had moved.
local function clauseChanged(holder, groups)
	local seen = holder.neverSeen
	if not seen then seen = {}; holder.neverSeen, holder.neverN = seen, -1 end
	local n, changed = 0, false
	for gi = 1, #groups do
		local when = groups[gi]
		for i = 1, #when do
			local w = when[i]
			n = n + 2
			local neg = w.neg and true or false
			if seen[n - 1] ~= w.id or seen[n] ~= neg then seen[n - 1], seen[n] = w.id, neg; changed = true end
		end
		n = n + 2
		if seen[n - 1] ~= false then seen[n - 1], seen[n] = false, false; changed = true end  -- the line ends here
	end
	if holder.neverN ~= n then holder.neverN = n; changed = true end
	-- the instance the player is standing in is part of the answer
	local place = E.active.dungeon and "D" or E.active.raid and "R" or ""
	if holder.neverPlace ~= place then holder.neverPlace = place; changed = true end
	return changed
end

-- The same for a rule with several While lines: each line that can never fire is named, and the
-- second return value says which. A rule with one line keeps the plain wording it always had.
local function neverLines(holder, groups)
	if not clauseChanged(holder, groups) then return holder.never, holder.neverBad end
	local bad, msgs, one, over = {}, {}, nil, 0
	for i, when in ipairs(groups) do
		local msg, bare = C.neverFires(when)
		if msg then
			bad[i] = true
			one = one or msg
			-- Every line is marked, but at most three are named: the box holds five rows of text and
			-- four named lines run past that, clipping the tail away with no way to see it.
			if #msgs < 3 then msgs[#msgs + 1] = ("Line %d never fires: %s."):format(i, bare)
			else over = over + 1 end
		end
	end
	local text
	if #msgs == 0 then text = nil
	elseif #groups == 1 then text = one
	else
		text = table.concat(msgs, " ")
			.. (over > 0 and (" %d more line%s never fire%s either."):format(over, over == 1 and "" or "s", over == 1 and "s" or "") or "")
			.. " You can still save."
	end
	holder.never, holder.neverBad = text, bad
	return text, bad
end

-- What stops a save, or nil.
local function problem()
	-- A profile with no conditions is a default -- the one that holds when nothing else does -- so an
	-- empty clause is a perfectly good answer there, and there is no item to pick either.
	if ed.profileName then return nil end
	local any = false
	for _, when in ipairs(lines()) do if #when > 0 then any = true; break end end
	if not any then return "Add at least one condition under While." end
	if not ed.item then return "Pick the item: type its name, or drag it here from your bags." end
	if not E.fits(ed.item, ed.slot) then return K.nameOf(ed.item) .. " does not go in " .. E.SLOT_LABEL[ed.slot] .. "." end
	return nil
end

-- Items for the slot whose name has the typed text: names that start with it, then names with a
-- word that starts with it, then the rest; within each, what is worn or queued first, then by name.
local function byItemRank(x, y)
	if x.rank ~= y.rank then return x.rank < y.rank end
	if x.mine ~= y.mine then return x.mine end
	return x.label < y.label
end
local function itemEntries(text)
	local out, seen = {}, {}
	-- A profile's draft has no slot and no item field of its own, but the field is still there behind
	-- it and its OnTextChanged can still fire: nothing to offer then.
	if not ed or not ed.slot then return out end
	text = text:lower()
	local d = E.settings()
	local s = d.profiles[E.viewed()].slots[ed.slot]
	local mine = {}
	local worn = E.wornId(ed.slot)
	if worn then mine[worn] = true end
	if s then for _, id in ipairs(s.queue) do mine[id] = true end end
	local function offer(id)
		if seen[id] or not E.fits(id, ed.slot) then return end
		seen[id] = true
		local name = K.nameOf(id)
		local rank, a, b = C.match(name:lower(), text)
		if rank then
			out[#out + 1] = { item = id, label = name, from = a, to = b, path = "", rank = rank, mine = mine[id] == true }
		end
	end
	if text ~= "" then
		for _, id in ipairs(E.itemsFor(ed.slot)) do offer(id) end
		if s then for _, id in ipairs(s.queue) do offer(id) end end
		for _, e in ipairs(E.exceptionsOf(ed.slot, E.viewed())) do offer(e.item) end
		table.sort(out, byItemRank)
	end
	local typed = tonumber(text) or tonumber(text:match("item:(%d+)"))
	if typed and E.fits(typed, ed.slot) then
		for i = #out, 1, -1 do if out[i].item == typed then table.remove(out, i) end end
		table.insert(out, 1, { item = typed, label = K.nameOf(typed), icon = K.iconOf(typed), path = "item " .. typed })
	end
	for i = #out, 7, -1 do out[i] = nil end
	for _, x in ipairs(out) do x.icon = x.icon or K.iconOf(x.item) end  -- only for the rows that show
	return out
end

edit.itemPool = {}
function edit.itemChip(i)
	local c = edit.itemPool[i]
	if c then return c end
	local p = edit.frame
	c = CreateFrame("Frame", nil, p)
	K.onPixel(function() c:SetHeight(K.snap(24)) end)
	K.box(c, COL.raised, COL.line)
	c.label = K.fs(c, 12, COL.text)
	c.label:SetPoint("LEFT", 8, 0)
	-- the "or" that joins this chip to the one before it, outside the chip's own box so the chips
	-- read as a chain and not as a list; never shown on the first
	c.orText = K.fs(c, 12, COL.dim)
	c.orText:SetPoint("RIGHT", c, "LEFT", -K.snap(5), 0)
	c.orText:SetText("or")
	c.x = K.textButton(c, "x", 18, 18)
	c.x:SetPoint("RIGHT", -3, 0)
	c.x.role = "edit-item-x"
	c.label:SetPoint("RIGHT", c.x, "LEFT", -4, 0)
	c.x:SetScript("OnClick", function(self)
		local me = self:GetParent()
		if not (ed and ed.items and me.index) then return end
		table.remove(ed.items, me.index)
		if #ed.items == 0 then ed.items = nil end
		ed.item = ed.items and ed.items[1] or nil
		setInput(edit.frame.item, ed.item and K.nameOf(ed.item) or "")
		ed.said = nil
		ns.refreshWindow()
	end)
	edit.itemPool[i] = c
	return c
end

-- Every item the rule being edited names: the list under Never worn, or the one item otherwise.
function edit.items()
	if not ed then return nil end
	if ed.action == "never" and ed.items and #ed.items > 0 then return ed.items end
	return ed.item and { ed.item } or nil
end

local function setItem(id)
	local p = edit.frame
	-- Never worn takes several items, Goes first takes one: a Never worn rule is usually about a group
	-- of items at once, such as every trinket of a kind that must not be slotted in some context.
	if ed.action == "never" and id then
		ed.items = ed.items or (ed.item and { ed.item }) or {}
		local have = false
		for _, iid in ipairs(ed.items) do if iid == id then have = true end end
		if not have then
			if #ed.items >= MAX_ITEMS then
				ed.said = ("That is the most items one Never worn rule can name (%d)."):format(MAX_ITEMS)
				M.hide()
				return
			end
			ed.items[#ed.items + 1] = id
		end
		ed.item = ed.items[1]
		setInput(p.item, "")        -- the field empties, ready for the next one
		M.hide()
		return
	end
	ed.item = id
	ed.items = nil
	setInput(p.item, id and K.nameOf(id) or "")
	M.hide()
	edit.suggestForItem()
end

-- The public way in: the item picker, a drag, and the checks all arrive here rather than each
-- reaching for the local.
function edit.pickItem(id) if ed then setItem(id) end end

-- When an item is picked and the focused line is still empty, the dimmed row shows what the history
-- and the item's own text say about it. Nothing is added: it is offered, one click each, exactly as
-- the row from "Like right now" is.
--
-- Only while the line is empty. Once the player has written a condition they have said what the rule
-- is about, and a row of guesses under it is then in the way rather than useful.
-- `quiet` is for the one caller that is about to repaint anyway (edit.open): a second full repaint
-- on opening is wasted work for a picture nobody has seen yet.
function edit.suggestForItem(quiet)
	if not ed or not ns.learn or ed.profileName then return end
	local line = focusedLine()
	-- A row already showing has to be taken down when the clause is no longer empty, not merely left
	-- unrebuilt: returning early leaves the previous item's suggestions on screen under a clause that
	-- has moved on.
	local function drop()
		if ed.sugFrom == "item" then
			ed.sugLine, ed.sugList, ed.sugFrom = nil, nil, nil
			if not quiet then ns.refreshWindow() end
		end
	end
	if not line or #line > 0 then drop(); return end
	local item = ed.item
	if type(item) ~= "number" then drop(); return end
	local sug = {}
	local okFor, count = pcall(ns.learn.forItem, ed.slot, item, ed.action, ed.id, sug)
	if not okFor or (count or 0) == 0 then
		drop()   -- nothing known about it: no row at all, rather than an empty one
		return
	end
	ed.sugLine, ed.sugList, ed.sugFrom = ed.line, sug, "item"
	if ns.learn.onPress then
		pcall(ns.learn.onPress, ed.slot, nil, sug, item)
	end
	if not quiet then ns.refreshWindow() end
end

----------------------------------------------------------------------------------------------------
-- The While area: one box a line, an "or" between them, a control that adds another

-- Geometry and scroll state in one table rather than a handful of new top-level locals: this file is
-- near the limit on locals in one chunk, as Window.lua is.
local WH = {
	scroll = 0, max = 0, total = 0,
	top = {}, h = {},      -- where each line box sits inside the scroll child, and how tall it is
	ROW = 32,              -- a row of chips inside a line box
	PAD = 7,               -- above and below the chips
	OR = 16,               -- the "or" between two lines
	ADD = 26, ADD_GAP = 8, -- the "+ or" control and the gap above it
	-- The gutter the line's remove control sits in, reserved on every chip row so the control is
	-- clear of the chip flow. A narrower gutter or a smaller inset puts it within about 12 px of a
	-- chip's own x -- the same glyph in the same colour, one removing a condition and the other the
	-- whole line -- and over the scroll bar's thumb.
	X = 28, X_INSET = 10,
}

-- How tall the scrolling part of the While area may grow. Everything under it is at a fixed place,
-- so the figure is simply what is left: the "+ or" control, the two halves and the item box below,
-- the bottom row with Save and Cancel, and the warning when there is one. The lines are what scroll,
-- never the editor: Save and Cancel must stay where they are.
local function whileRoom(warnH)
	local below = WH.ADD_GAP + WH.ADD + 14 + 42 + 8 + 44  -- + or, gap, Goes first / Never worn, gap, the item
	-- and the item chips under it, with the "+ or" control after them: chipRows counts the row that
	-- control sits on, so a rule naming one item still reserves a row and the control is never clipped
	-- out of the panel
	below = below + (edit.chipRows or 0) * 28
	local bottom = warnH and (74 + warnH) or 66           -- the warning sits above the bottom row
	-- A profile's clause has no halves and no item: paint hides both, so the 94 units they would take
	-- are not reserved either, or the lines would start to scroll at five where six fit, under a blank
	-- band, and its bottom row is shorter as well. The "+ or" control is there in both.
	if ed and ed.profileName then
		below = WH.ADD_GAP + WH.ADD
		bottom = warnH and (74 + warnH) or 44             -- Save and Cancel, and nothing above them
	end
	return math.max(80, (PANEL_H or 528) - 74 - below - 12 - bottom)
end

local function setWhileScroll(v)
	local p = edit.frame
	WH.scroll = math.max(0, math.min(WH.max or 0, v or 0))
	p.whileScroll:SetVerticalScroll(K.snap(WH.scroll))
	if (WH.max or 0) > 0 then
		local px = K.px()
		local h = p.whileScroll:GetHeight() or 0
		local th = math.max(20, h * h / math.max(WH.total, 1))
		p.whileThumb:SetHeight(K.snap(th))
		p.whileThumb:ClearAllPoints()
		p.whileThumb:SetPoint("TOPRIGHT", p.box, "TOPRIGHT", -2 * px, -px - K.snap((h - th) * WH.scroll / WH.max))
	end
	p.whileThumb:SetShown((WH.max or 0) > 0)
end

-- One line's box. Lazily made, kept: a rule with four lines builds four and no more.
local function lineBox(i)
	local p = edit.frame
	local b = p.lines[i]
	if b then return b end
	b = CreateFrame("Button", nil, p.whileRows)
	K.box(b, COL.bg, COL.line2)
	b:SetFrameLevel((p.whileRows:GetFrameLevel() or 1) + 1)
	b.index = i
	b.hint = K.fs(b, 12, COL.dim)
	b.hint:SetPoint("LEFT", K.snap(10), 0)
	b.hint:SetText("click to fill")
	b.x = CreateFrame("Button", nil, b)
	K.onPixel(function() b.x:SetSize(K.snapEven(18), K.snapEven(18)) end)
	-- centred in the line's own gutter, not in the chip flow, and clear of the scroll bar
	K.onPixel(function() b.x:ClearAllPoints(); b.x:SetPoint("RIGHT", -K.snap(WH.X_INSET), 0) end)
	K.cross(b.x, 7, COL.muted)
	b.x.role = "edit-drop-line"
	b.x.owner = b
	b.x:SetScript("OnClick", function(self) edit.removeLine(self.owner.index) end)
	K.tip(b.x, "Remove this line", "The rule keeps its other lines.", "sheet")
	b:SetScript("OnClick", function(self) edit.focusLine(self.index) end)
	p.lines[i] = b
	return b
end

-- The "or" that sits above line i, kept at index i - 1 so the pool is dense from 1. Indexed by the
-- line it belongs to, index 1 would never be used, and `#` over a table with a hole at 1 is
-- undefined: the "hide what is left over" loop would then not run, leaving a stale "or" drawn over a
-- rule that had gone back to one line.
local function orLabel(i)
	local p = edit.frame
	local o = p.ors[i - 1]
	if o then return o end
	o = K.fs(p.whileRows, 12, COL.gold)
	o:SetText("or")
	p.ors[i - 1] = o
	return o
end

-- A condition was added to or taken off the focused line, so its chips reflowed and its field has
-- moved: bring it back into sight. Without this the field can drop off the bottom edge of a scrolled
-- area and the player goes on typing into a control they cannot see -- from five lines up, and
-- "Like right now" adds up to three conditions at once.
function edit.clauseEdited()
	WH.toFocused = true
end

function edit.focusLine(i)
	if not ed then return end
	local g = lines()
	if i < 1 or i > #g then return end
	local p = edit.frame
	local was = ed.line
	ed.line = i
	if not p.input:HasFocus() then p.input:SetFocus() end
	-- a click on the line that already had the keyboard behaves as a click in the box always has
	if was == i and p.input:GetText() == "" then edit.toggleMenus() else M.hide(); Cas.close() end
	WH.toFocused = true
	ns.refreshWindow()
end

-- "+ or": another line, focused so the next condition goes in it. An empty last line is focused
-- rather than followed by a second empty one -- there is nothing to fill the first one with yet.
function edit.addLine()
	if not ed then return end
	local g = lines()
	if #g[#g] > 0 then
		g[#g + 1] = {}
		ed.said = nil
	else
		-- nothing to add a line after yet: say so rather than read as a dead button
		ed.said = "Fill this line first, then + or adds another."
	end
	ed.line = #g
	M.hide(); Cas.close()
	WH.toFocused = true
	edit.frame.input:SetFocus()
	ns.refreshWindow()
end

function edit.removeLine(i)
	if not ed then return end
	local g = lines()
	if #g <= 1 or not g[i] then return end
	table.remove(g, i)
	ed.when = g[1]
	-- A line taken out above the focused one shifts it up: without this the gold border and the field
	-- jump off the line being written to, onto the one below it.
	if i < ed.line then ed.line = ed.line - 1 end
	if ed.line > #g then ed.line = #g end
	ed.said = nil
	M.hide(); Cas.close()
	WH.toFocused = true
	ns.refreshWindow()
end

function edit.build(parent)
	K, COL = ns.kit, ns.kit.COL
	local p = CreateFrame("Frame", nil, parent)
	p:SetAllPoints()
	p:Hide()
	edit.frame = p

	-- This page's back and forward arrows live in the window's title bar, so the header starts at the
	-- page's own left edge.
	p.title = K.fs(p, 18, COL.text)
	p.title:SetPoint("TOPLEFT", 0, -K.snap(5))
	p.titleSub = K.fs(p, 18, COL.muted)
	p.titleSub:SetPoint("LEFT", p.title, "RIGHT", 6, 0)
	p.titleSub:SetText("exception")
	-- In the bottom row with Save and Cancel, set apart after a gap: at the top right it would sit
	-- where the other page's close button is, which is a bad place for a delete.
	p.del = K.textButton(p, "Delete", 72, 36)
	p.del.label:SetTextColor(COL.orange[1], COL.orange[2], COL.orange[3])
	K.edge(p.del, COL.line)
	p.del.role = "edit-delete"
	p.del:SetScript("OnClick", function()
		if not ed or not ed.id then return end
		if not p.sure then
			-- a second press within a few seconds deletes: no popup for a single row
			p.sure = GetTime() + 4
			ed.said = "Press Delete again to remove this exception."
			ns.refreshWindow()
			return
		end
		E.removeException(ed.id)
		ns.arm()
		edit.close()
	end)
	K.tip(p.del, "Delete this exception", "Asks once more before it goes.", "sheet")

	-- While
	p.whileLabel = K.fs(p, 11, COL.gold)
	p.whileLabel:SetPoint("TOPLEFT", 0, -50)
	p.whileLabel:SetText("WHILE")
	p.now = K.textButton(p, "Like right now", 116, 26)
	p.now:SetPoint("TOPRIGHT", 0, -42)
	p.now.role = "edit-now"
	-- The press is what asks the question, and the answer comes in two parts: what is distinctive
	-- enough to go straight in, and what is merely true now, offered as dimmed chips under the line.
	p.now:SetScript("OnClick", function()
		if not ed then return end
		local line = focusedLine()
		local picked, offered, seen = scoreNow(line)
		local added, full = 0, nil
		for _, r in ipairs(picked) do
			local okAdd, why = addCondition(line, r.id)
			if okAdd then
				added = added + 1
			else
				-- The line is full, or it refused for some other reason. Either way the condition is
				-- offered rather than dropped: the player asked what is unusual about this moment and
				-- the answer should not be silently shorter than it was.
				offered[#offered + 1] = r
				if why and why:find("most conditions", 1, true) then full = why end
			end
		end
		table.sort(offered, function(x, y)
			if x.share ~= y.share then return x.share < y.share end
			return x.id < y.id
		end)
		-- The row belongs to this press and this line. Pressing again refreshes it; moving the focus
		-- or closing the editor takes it away.
		-- A press replaces whatever the row was showing, including an item's suggestions: the player
		-- has just asked a different question and the answer to the old one is in the way.
		ed.sugLine, ed.sugList, ed.sugFrom = ed.line, offered, "now"
		if ns.learn then pcall(ns.learn.onPress, ed.slot, picked, offered) end
		-- The pressed line may be anywhere in the clause, and its row has just made it taller: bring
		-- the whole of it into view rather than leaving the answer below the fold.
		WH.toFocused = true
		-- Nothing is said when there is a row to look at: the dimmed chips are the answer, and a
		-- sentence under them would only repeat what they already show.
		ed.said = (seen == 0 and "Nothing to read right now.")
			or full
			or ((added == 0 and #offered == 0) and "This line already has all of that.")
			or nil
		if added > 0 then edit.clauseEdited() end
		M.hide(); Cas.close()
		ns.refreshWindow()
	end)
	K.tip(p.now, "Like right now", "Adds what's unusual about this moment.", "sheet")

	-- The While area holds the lines; the lines carry the border, the area carries none. A click in
	-- the area itself (the gaps between the lines) goes to the focused line's input, as a click
	-- anywhere in the single box always did.
	p.box = CreateFrame("Button", nil, p)
	K.onPixel(function()
		p.box:ClearAllPoints()
		p.box:SetPoint("TOPLEFT", 0, -K.snap(74))
		p.box:SetPoint("TOPRIGHT", 0, -K.snap(74))
		p.box:SetHeight(K.snap(40))
	end)
	K.box(p.box, nil, nil)
	p.whileScroll = CreateFrame("ScrollFrame", nil, p.box)
	p.whileScroll:SetAllPoints()
	p.whileRows = CreateFrame("Frame", nil, p.whileScroll)
	p.whileRows:SetSize(K.snap(PANEL_W), 1)
	p.whileScroll:SetScrollChild(p.whileRows)
	p.whileScroll:EnableMouseWheel(true)
	p.whileScroll:SetScript("OnMouseWheel", function(_, delta) setWhileScroll((WH.scroll or 0) - delta * WH.ROW) end)
	-- A frame above the lines, not a texture of the area under them. The line boxes fill the whole
	-- viewport width with an opaque background and sit a frame level higher, and frame level beats
	-- draw layer, so as a texture of p.box the thumb would show only in the 16-unit gaps between the
	-- lines. The queue solves the same thing by insetting its viewport; here the lines want the full
	-- width, so the thumb rides over them instead.
	p.whileThumb = CreateFrame("Frame", nil, p)
	p.whileThumb:SetFrameLevel((p.whileRows:GetFrameLevel() or 1) + 8)
	local thumbTex = K.crisp(p.whileThumb:CreateTexture(nil, "OVERLAY"))
	thumbTex:SetAllPoints()
	K.color(thumbTex, COL.line2)
	K.onPixel(function() p.whileThumb:SetWidth(K.snap(4)) end)
	p.whileThumb:Hide()
	-- One pool of chips for every line, in reading order: the chips of line 2 carry on where line 1
	-- stopped. They hang off the line boxes but are children of the scroll child, so no chip has to
	-- change parent when the focus moves.
	p.chips = {}
	p.sugs = {}
	p.lines = {}
	p.ors = {}
	p.input = input(p.whileRows, {
		ghost = "add another, or type to search",
		search = conditionSearch,
		anchor = function() return edit.whileAnchor() end,
		onTake = function(e)
			if not ed then return end
			local _, why = addCondition(focusedLine(), e.id, e.neg)
			ed.said = why
			edit.clauseEdited()
			M.hide(); Cas.close()
			ns.refreshWindow()
			p.input:SetFocus()
		end,
		onEmpty = function() edit.toggleMenus() end,
	})
	p.input:SetFrameLevel((p.whileRows:GetFrameLevel() or 1) + 4)
	-- Under the While area, not inside it: the control that adds a line must not scroll away with the
	-- lines. Inside the scroll child it is already out of sight at four lines, with nothing but a
	-- nearly full scroll bar to say so, and every press pushes it under the fold again.
	p.addOr = K.textButton(p, "+ or", 54, WH.ADD)
	p.addOr.label:SetTextColor(COL.gold[1], COL.gold[2], COL.gold[3])
	p.addOr.role = "edit-add-line"
	p.addOr:SetScript("OnClick", function() edit.addLine() end)
	-- The same control for items. A Never worn rule may name several -- the field appends -- but with
	-- the field emptying after each pick and no chip until the second item, nothing on screen said so.
	p.addItem = K.textButton(p, "+ or", 54, WH.ADD)
	p.addItem.label:SetTextColor(COL.gold[1], COL.gold[2], COL.gold[3])
	p.addItem.role = "edit-add-item"
	p.addItem:SetScript("OnClick", function()
		if not ed then return end
		if #(edit.items() or {}) >= MAX_ITEMS then
			ed.said = ("That is the most items one Never worn rule can name (%d)."):format(MAX_ITEMS)
			ns.refreshWindow()
			return
		end
		-- the field is where the next one goes, so put the cursor in it and offer the bags
		if p.item:GetText() ~= "" then setInput(p.item, "") end
		p.item:SetFocus()
		ns.ui.openPicker(p.addItem, p.itemBox, false, function(id)
			setItem(id); ns.refreshWindow()
		end)
	end)
	K.tip(p.addItem, "Another item",
		"The rule covers ANY of the items it names. Four trinkets you never want worn in a dungeon are one rule, not four.")
	K.tip(p.addOr, "Another While line",
		"The rule holds while ANY of its lines holds; the conditions on one line all have to hold at once. Four dungeons, one line each, is one rule.", "sheet")
	p.box:SetScript("OnClick", function()
		if not p.input:HasFocus() then p.input:SetFocus() end
		if p.input:GetText() == "" then edit.toggleMenus() end
	end)
	-- The While area is a full-width Button, and a Button captures every mouse button whether or not
	-- it answers it, so the right-clicks it does not use are passed on and the bare space of the
	-- editor page goes up a level like the rest. Through the shared helper, which only calls it out of
	-- combat and retries when the fight ends; until then this frame answers the right-click itself.
	if ns.ui and ns.ui.passClicks then ns.ui.passClicks(p.box) end

	-- what happens: goes first / never worn
	p.seg = CreateFrame("Frame", nil, p)
	K.onPixel(function() p.seg:SetHeight(K.snap(42)) end)
	K.box(p.seg, COL.bar, COL.line)
	p.segs = {}
	for i, action in ipairs({ "first", "never" }) do
		local b = CreateFrame("Button", nil, p.seg)
		b.action = action
		K.onPixel(function()
			local px = K.px()
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", i == 1 and 2 * px or K.snap(PANEL_W / 2) + px, -2 * px)
			b:SetSize(K.snap(PANEL_W / 2) - 3 * px, K.snap(42) - 4 * px)
		end)
		K.box(b, COL.bar, COL.gold)  -- the gold border shows on the selected half only
		b.label = K.fs(b, 13, COL.text)
		b.label:SetPoint("CENTER")
		b.label:SetText(action == "first" and "Goes first" or "Never worn")
		b:SetScript("OnClick", function(self)
			if not ed then return end
			if self.action == "first" and ed.items and #ed.items > 1 then
				local dropped = #ed.items - 1
				ed.said = ("Goes first names one item: kept %s and dropped %d other%s."):format(
					K.nameOf(ed.items[1]), dropped, dropped == 1 and "" or "s")
				ed.items = nil
				setInput(edit.frame.item, ed.item and K.nameOf(ed.item) or "")
			end
			ed.action = self.action
			ns.refreshWindow()
		end)
		K.tip(b, action == "first" and "Goes first" or "Never worn",
			action == "first" and "While the conditions hold, this item is worn ahead of the queue (when it is ready)."
			or "While the conditions hold, this item is skipped, wherever it stands in the queue.", "sheet")
		p.segs[i] = b
	end

	-- the item
	p.itemBox = CreateFrame("Button", nil, p)
	K.onPixel(function() p.itemBox:SetHeight(K.snapEven(44)) end)  -- centres its icon
	K.box(p.itemBox, COL.bg, COL.line2)
	-- The icon square is a button: it opens the picker the queue's "+" opens, filtered to what fits
	-- this slot, so an item can be chosen without remembering its name.
	p.itemIcon = CreateFrame("Button", nil, p.itemBox)
	K.onPixel(function() p.itemIcon:SetSize(K.snapEven(28), K.snapEven(28)) end)
	K.onPixel(function() p.itemIcon:ClearAllPoints(); p.itemIcon:SetPoint("LEFT", K.snap(10), 0) end)
	K.box(p.itemIcon, COL.raised, COL.line)
	p.itemIcon.tex = K.iconTex(p.itemIcon, 1)
	p.itemIcon.role = "edit-pick"
	p.itemIcon:SetScript("OnClick", function(self)
		if not ed then return end
		local pick = ns.ui.picker()
		if pick and pick:IsShown() and pick.opener == self then pick:Hide(); ns.refreshWindow(); return end
		ns.ui.openPicker(self, p.itemBox, false, function(id)
			setItem(id)
			ns.ui.picker():Hide()
		end, "Worn or in your bags, for %s:", "Click to put it in this exception.")
	end)
	K.tip(p.itemIcon, "Pick an item", "Opens what you wear and carry that fits this slot. You can also type its name or drag it from your bags.", "sheet")
	p.itemHelp = K.fs(p.itemBox, 12, COL.dim)
	p.itemHelp:SetPoint("RIGHT", -10, 0)
	p.itemHelp:SetText("or pick, or drag from bags")
	p.item = input(p.itemBox, {
		ghost = "item name",
		search = itemEntries,
		anchor = p.itemBox,
		onTake = function(e) setItem(e.item); ns.refreshWindow() end,
	})
	p.item:SetPoint("LEFT", p.itemIcon, "RIGHT", 10, 0)
	p.item:SetPoint("RIGHT", -10, 0)  -- the whole width: "or drag from bags" only shows while it is empty
	-- typing over a picked name lets go of the item until one is picked again
	p.item:HookScript("OnTextChanged", function(self)
		if self.quiet or not ed then return end
		local text = self:GetText()
		if ed.item and text ~= K.nameOf(ed.item) then ed.item = nil end
		if (text == "") ~= (p.itemHelp:IsShown() and true or false) or not ed.item then ns.queueRefresh("edit") end
	end)
	local function drop()
		local kind, id = GetCursorInfo()
		if not ed or kind ~= "item" or not id then return false end
		ClearCursor()
		edit.dropAt = GetTime()
		if E.fits(id, ed.slot) then
			setItem(id); ed.said = nil
		else
			ed.said = K.nameOf(id) .. " does not go in " .. E.SLOT_LABEL[ed.slot] .. "."
		end
		ns.refreshWindow()
		return true
	end
	edit.drop = drop
	p.itemBox:SetScript("OnReceiveDrag", drop)
	p.itemBox:SetScript("OnClick", function()
		if edit.dropAt == GetTime() then return end  -- the click the same mouse-up sends after a drop
		if not drop() then p.item:SetFocus() end
	end)
	p.item:SetScript("OnReceiveDrag", drop)
	-- the input covers the box: a click with an item in hand is a drop there too
	p.item:SetScript("OnMouseDown", function() if GetCursorInfo() == "item" then drop() end end)

	-- bottom: save, cancel and delete; the warning sits above them
	p.save = K.textButton(p, "Save", 76, 36, true)
	p.save:SetPoint("BOTTOMLEFT", 0, 0)
	p.save.role = "edit-save"
	p.save:SetScript("OnClick", function() edit.save() end)
	-- dimmed until it can save; the tooltip (and a press) says what is missing
	K.tip(p.save, "Save", function() return ed and problem() or nil end, "sheet")
	p.cancel = K.textButton(p, "Cancel", 84, 36)
	K.onPixel(function() p.cancel:ClearAllPoints(); p.cancel:SetPoint("LEFT", p.save, "RIGHT", K.snap(8), 0) end)
	p.cancel.label:SetTextColor(COL.muted[1], COL.muted[2], COL.muted[3])
	K.edge(p.cancel, COL.line)
	p.cancel.role = "edit-cancel"
	p.cancel:SetScript("OnClick", function() edit.close() end)
	-- Every exception belongs to one profile; a rule wanted everywhere is copied to it.
	K.onPixel(function()
		p.del:ClearAllPoints(); p.del:SetPoint("LEFT", p.cancel, "RIGHT", K.snap(24), 0)
	end)
	p.warn = CreateFrame("Frame", nil, p)
	K.onPixel(function()
		p.warn:ClearAllPoints()
		p.warn:SetPoint("BOTTOMLEFT", 0, K.snap(74))
		p.warn:SetPoint("BOTTOMRIGHT", 0, K.snap(74))
		p.warn:SetHeight(K.snap(44))
	end)
	K.box(p.warn, COL.bg, COL.orange)
	p.warn.text = K.fs(p.warn, 12, COL.orange)
	K.onPixel(function()
		p.warn.text:ClearAllPoints()
		p.warn.text:SetPoint("TOPLEFT", K.snap(10), -K.snap(7))
		p.warn.text:SetPoint("BOTTOMRIGHT", -K.snap(10), K.snap(7))
	end)
	p.warn.text:SetWordWrap(true)
	p.warn.text:SetJustifyV("MIDDLE")
end

-- The cascading menus under the While box.
-- The Target column grows to about 224 with its tagged group rows: 109 + 224 + 150 stays inside the
-- panel. These are floors, not widths: casWidth grows a column to what is in it.
local EDIT_WIDTHS, EVENT_WIDTHS = { 96, 130, 110 }, { 140, 150 }
local function menuPicked(node, neg)
	if not ed then return end
	local p = edit.frame
	if node.ask then
		p.input:SetFocus()
		-- a value that has to be typed carries the operator into the field, where "not " means the
		-- same thing it does to the typed search
		setInput(p.input, (neg and "not " or "") .. node.ask)
		ed.said = node.ask == "level " and "Type the level, for example: level 50"
			-- both bounds are strict, and the hint says so where it matters: a player setting "over
			-- level 50" to catch a level 50 would otherwise never see it fire.
			or node.ask == "over level " and "Type the level, for example: over level 50. Higher than 50, so not 50 itself"
			or node.ask == "under level " and "Type the level, for example: under level 20. Lower than 20, so not 20 itself"
			or node.ask == "named " and "Type the name, for example: named rotgrip"
			or node.ask == "reach " and "Type one of your spells, for example: reach smite. It holds while a live enemy target is in range of it."
			or "Type the name of the zone, dungeon or part of a zone, for example: place stratholme"
	else
		local _, why = addCondition(focusedLine(), node.id, neg)
		ed.said = why
		edit.clauseEdited()
		M.hide(); Cas.close()  -- a chip was added: nothing stays open over the rest of the editor
	end
	ns.refreshWindow()
end
-- The frame the menus and the typed matches hang under: the focused line, so they open beside the
-- line they fill instead of below the whole While area, which with several lines would push them off
-- the window. The opener stays the area itself, which is what the toggle and the click-away
-- recognise.
function edit.whileAnchor()
	local p = edit.frame
	if not ed then return p.box end
	local b = p.lines[ed.line or 1]
	return (b and b:IsShown()) and b or p.box
end

function edit.openMenus()
	M.hide()
	Cas.open(edit.whileAnchor(), C.tree(), menuPicked, EDIT_WIDTHS, edit.frame.box, true)
end

-- A click into the While box: opens them, or closes them when they are open.
function edit.toggleMenus()
	if Cas.isOpen() and Cas.opener == edit.frame.box then Cas.close() else edit.openMenus() end
end

-- Paste context: a new exception on the slot being viewed, with the While box already holding the
-- copied conditions and nothing else -- no item, no Goes first / Never, no scope. It never touches
-- an existing row. Anything that cannot go in is named rather than dropped quietly. Every line of
-- the copied clause comes over: line 1 fills the new rule's empty line and the rest are added after
-- it. `clip` may also be one plain list of conditions, which is what callers outside the window pass.
function edit.pasteContext(slot, clip)
	edit.open(slot)
	-- The paint abandons an editor whose slot is not the page being shown, so opening one from
	-- somewhere else -- chat, a macro, another page -- can leave nothing open at all.
	if not ed then return end
	local g = lines()
	local gone, full, twice = {}, {}, {}
	for li, when in ipairs(E.asGroups(clip)) do
		local line = g[li]
		if not line then line = {}; g[li] = line end
		for _, w in ipairs(when) do
			-- The wording comes after the guard: `C.label` reaches `id:match`, so an entry with no id
			-- at all throws from inside the catalogue before the check meant to catch it can run.
			if not E.varOf(w.id) then
				gone[#gone + 1] = type(w.id) == "string" and w.id or "(one with no name)"
			else
				local label = ns.cat.label(w) or w.id
				-- the two refusals read very differently to the player: "the line is full" when it is
				-- not would send them hunting for a cap that is not the reason
				local ok, why = addCondition(line, w.id, w.neg)
				if not ok then
					if why and why:find("most conditions", 1, true) then full[#full + 1] = label
					else twice[#twice + 1] = label end
				end
			end
		end
	end
	-- A line whose every condition was left out goes, the first one included, or a paste that put
	-- nothing in line 1 but filled line 2 would leave an empty box above the result.
	for i = #g, 1, -1 do
		if #g[i] == 0 then table.remove(g, i) end
	end
	if #g == 0 then g[1] = {} end  -- a rule always has a line, even an empty one
	ed.when, ed.line = g[1], #g
	edit.clauseEdited()
	local said = {}
	if #gone > 0 then said[#said + 1] = "left out, no longer a condition here: " .. table.concat(gone, ", ") end
	if #twice > 0 then said[#said + 1] = "left out, already on that line: " .. table.concat(twice, ", ") end
	if #full > 0 then said[#said + 1] = ("left out, a line takes at most %d conditions: %s"):format(MAX_WHEN, table.concat(full, ", ")) end
	if #said > 0 then ed.said = "Pasted the context; " .. table.concat(said, "; ") .. "." end
	ns.refreshWindow()
end

-- Every page the right panel shows is recorded, so the title bar's arrows can retrace it.
function edit.open(slot, e)
	if ns.nav then ns.nav.push({ kind = "exc", slot = slot, id = e and e.id or nil }) end
	if e then
		local groups = {}
		for i, when in ipairs(E.linesOf(e)) do
			local l = {}
			for j, w in ipairs(when) do l[j] = { id = w.id, neg = w.neg } end
			groups[i] = l
		end
		if #groups == 0 then groups[1] = {} end
		ed = { slot = slot, id = e.id, groups = groups, when = groups[1], line = 1,
			action = e.action, item = e.item, }
		-- every item a Never worn rule names, copied so editing is not editing the saved rule
		local saved = E.itemsOf(e)
		if e.action == "never" and #saved > 1 then
			ed.items = {}
			for k, iid in ipairs(saved) do ed.items[k] = iid end
		end
	else
		local first = {}
		ed = { slot = slot, groups = { first }, when = first, line = 1, action = "first" }
	end
	WH.scroll, WH.toFocused = 0, false
	ed.profile = E.viewed()
	ed.opened = signature()
	ns.edit = ed
	local p = edit.frame
	p.sure = nil
	setInput(p.input, "")
	setInput(p.item, ed.item and K.nameOf(ed.item) or "")
	M.hide(); Cas.close()
	-- Opening on a rule that already names an item, with an empty line, asks the same question as
	-- picking one does.
	edit.suggestForItem(true)
	ns.refreshWindow()
end

-- The same page, editing a profile's While clause instead of an exception's. A profile's
-- clause needs exactly what an exception's needs -- lines, "+ or", the focused line, the menus,
-- "Like right now" -- and all of it already works on `ed`, so the page is reused rather than a
-- second While area built inside the profile panel: the panel is 400 units wide and already carries
-- the name, the viewing line, two checkboxes and Swap now, which is why the editor is a page at all.
-- Everything an exception needs and a profile does not -- the item, Goes first / Never worn, the
-- scope tick, Delete -- is hidden.
function edit.openProfile(name)
	if ns.nav then ns.nav.push({ kind = "trigger", profile = name }) end
	local p = E.settings().profiles[name]
	if not p then return end
	local groups = {}
	for i, when in ipairs(E.linesOf(p)) do
		local l = {}
		for j, w in ipairs(when) do l[j] = { id = w.id, neg = w.neg } end
		groups[i] = l
	end
	if #groups == 0 then groups[1] = {} end
	ed = { profileName = name, groups = groups, when = groups[1], line = 1 }
	WH.scroll, WH.toFocused = 0, false
	ed.profile = E.viewed()
	ed.opened = signature()
	ns.edit = ed
	local f = edit.frame
	f.sure = nil
	setInput(f.input, "")
	setInput(f.item, "")
	M.hide(); Cas.close()
	ns.refreshWindow()
end

function edit.close()
	local p = edit.frame
	-- Leaving the editor lands on the page under it: the slot it belonged to, or the profile page for
	-- a profile's trigger clause. Recorded like any other move, so forward comes back here.
	if ed and ns.nav then
		ns.nav.push(ed.profileName and { kind = "profile" }
			or { kind = "slot", slot = ed.slot })
	end
	ed, ns.edit = nil, nil
	if p then
		p.input:ClearFocus(); p.item:ClearFocus()
		p.sure = nil
	end
	M.hide(); Cas.close()
	ns.refreshWindow()
end

-- Something was changed since the editor was opened (a stray click must not throw that away).
function edit.dirty()
	return ed ~= nil and signature() ~= ed.opened
end

function edit.say(text)
	if ed then ed.said = text end
end

-- Dropped without a repaint (the slot or the profile changed under it, or the window closed).
function edit.abandon()
	ed, ns.edit = nil, nil
	local p = edit.frame
	if p then
		p.sure = nil
		p.input:ClearFocus(); p.item:ClearFocus()
		p:Hide()
	end
	M.hide(); Cas.close()
end

function edit.save()
	if not ed then return false end
	local why = problem()
	if why then
		ed.said = why
		ns.refreshWindow()
		return false
	end
	-- Empty lines are ignored, never an error: one may have been opened and left alone. The engine
	-- drops them when it stores the rule.
	local groups = lines()
	if ed.profileName then
		E.setProfileWhile(ed.profileName, groups)
		ns.arm()
		edit.close()
		return true
	end
	-- A saved rule is the nearest thing to a stated answer there is: the same judgement a hand equip
	-- makes, made deliberately. Only a save counts; an editor that was closed is not a decision. In a
	-- pcall because nothing about watching may stop a rule being saved.
	if ns.learn then
		pcall(ns.learn.onChoice, ed.action, ed.slot, ed.item, edit.items())
	end
	if ed.id then
		if not E.updateException(ed.id, groups, ed.action, edit.items() or ed.item) then
			-- deleted meanwhile (from chat): what was entered is kept as a new one
			E.addException(ed.slot, groups, ed.action, edit.items() or ed.item)
		end
	else
		E.addException(ed.slot, groups, ed.action, edit.items() or ed.item)
	end
	ns.arm()
	edit.close()
	return true
end

function edit.paint()
	local p = edit.frame
	if not ed then
		-- The suggestion chips are hidden explicitly, not left to the page hiding over them. They are
		-- pooled and only the layout below ever hides them, so a closed editor would leave the last
		-- page's suggestions marked as shown: invisible, because the page is hidden over them, but
		-- indistinguishable afterwards from a fresh suggestion.
		for i = 1, #p.sugs do p.sugs[i]:Hide() end
		p:Hide()
		return
	end
	p:Show()
	local forProfile = ed.profileName ~= nil
	p.title:SetText(forProfile and ed.profileName or E.SLOT_LABEL[ed.slot])
	p.titleSub:SetText(forProfile and "profile" or "exception")
	p.whileLabel:SetText(forProfile and "SWITCH TO THIS PROFILE WHEN" or "WHILE")
	p.seg:SetShown(not forProfile)
	p.itemBox:SetShown(not forProfile)
	p.del:SetShown(not forProfile and ed.id ~= nil)
	if p.sure and GetTime() > p.sure then
		p.sure = nil
		if ed.said and ed.said:find("Press Delete again", 1, true) then ed.said = nil end
	end
	K.edge(p.del, p.sure and COL.orange or COL.line)

	-- Everything here is laid out against the panel's real width, not the design figure: the panel is
	-- PANEL_W snapped at both ends and can be a pixel narrower, and a line box anchored to a scroll
	-- child that is the design width would have its right border -- the only mark of focused / grey
	-- / orange -- clipped by the viewport. The exception rows are laid out the same way.
	local areaW = p.box:GetWidth()
	if type(areaW) ~= "number" or areaW < 60 then areaW = PANEL_W end

	-- The warning is worked out first: it is anchored to the bottom of the panel and its height is
	-- what decides how much room the lines have before they start scrolling.
	local g = lines()
	local never, badLine = neverLines(ed, g)
	local warn = ed.said and never and (ed.said .. "\n" .. never) or ed.said or never
	local warnH
	if warn then
		-- The text is inset 10 units either side of a box the width of the panel, so the rows are
		-- counted against areaW - 20; against the full panel width the count comes out a fifth short
		-- and clips the tail of a long warning.
		local rows = (ed.said and never) and 2 or 0
		rows = math.max(2, rows + math.ceil(#warn * 6.6 / (areaW - 20)))
		warnH = K.snap(14 + math.min(rows, 5) * 15)
	end

	-- One box a line, with the chips flowing inside it and an "or" between two of them. The focused
	-- line carries the gold border and holds the input; the others are grey, and a line that can
	-- never fire is orange whether it has the focus or not.
	local maxW, y = areaW - 20, 0
	local chipN, sugN, xTake = 0, 0, (#g > 1) and WH.X or 0
	for li, when in ipairs(g) do
		if li > 1 then
			local o = orLabel(li)
			o:ClearAllPoints()
			o:SetPoint("TOPLEFT", p.whileRows, "TOPLEFT", K.snap(12), -K.snap(y + 1))
			o:Show()
			y = y + WH.OR
		end
		local b = lineBox(li)
		b.index = li
		b:ClearAllPoints()
		b:SetPoint("TOPLEFT", p.whileRows, "TOPLEFT", 0, -K.snap(y))
		b:SetPoint("TOPRIGHT", p.whileRows, "TOPRIGHT", 0, -K.snap(y))
		b.x:SetShown(#g > 1)
			local room, x, cy = maxW - xTake, 10, -WH.PAD
		for i, w in ipairs(when) do
			chipN = chipN + 1
			local c = editChip(p.whileRows, p.chips, chipN)
			c.list, c.index = when, i
			local cw = setEditChip(c, w, room)
			if x + cw > 10 + room and x > 10 then x = 10; cy = cy - WH.ROW end
			c:ClearAllPoints()
			c:SetPoint("TOPLEFT", b, "TOPLEFT", K.snap(x), -K.snap(-cy))
			c:Show()
			x = x + cw + 6
		end
		if li == ed.line then
			if x + 220 > 10 + room and x > 10 then x = 10; cy = cy - WH.ROW end  -- the placeholder needs 215
			p.input:ClearAllPoints()
			p.input:SetPoint("TOPLEFT", b, "TOPLEFT", K.snap(x), -K.snap(-cy))
			p.input:SetPoint("TOPRIGHT", b, "TOPRIGHT", -K.snap(10 + xTake), -K.snap(-cy))
		end
		-- The suggestions, dimmed, under the focused line only: conditions that hold right now and are
		-- not in this line already. The ones the scorer would have picked are in the clause, so what is
		-- left here is everything else it saw. No label and no explanation: a dimmed chip that fills in
		-- when clicked is its own instruction. The row belongs to the press, not to the page -- it sits
		-- under the line "Like right now" was pressed on, and only while that line still has the focus.
		if ed.sugLine == li and li == ed.line and ns.learn then
			local have = {}
			for _, w in ipairs(when) do have[w.id] = true end
			local sug = ed.sugList or {}
			local sn = #sug
			if sn > 0 then
				-- Two rows of chips at most, counted as rows rather than as a number of chips: how many
				-- fit depends on how long their words are, and a count that happened to be right for
				-- short ones would spill down the panel for long ones.
				local sx, sr = 10, 0
				cy = cy - WH.ROW
				for i = 1, sn do
					local e = sug[i]
					if not have[e.id] then
						local sc = sugChip(p.whileRows, p.sugs, sugN + 1)
						local sw = setSugChip(sc, e.id, room)
						local wraps = sx + sw > 10 + room and sx > 10
						if wraps and sr + 1 >= 2 then break end
						if wraps then sx = 10; cy = cy - WH.ROW; sr = sr + 1 end
						sugN = sugN + 1
						sc:ClearAllPoints()
						sc:SetPoint("TOPLEFT", b, "TOPLEFT", K.snap(sx), -K.snap(-cy))
						sc:Show()
						sx = sx + sw + 5
					end
				end
				if sugN == 0 then cy = cy + WH.ROW end   -- nothing to show: take the row back
			end
		end
		b.hint:SetShown(#when == 0 and li ~= ed.line)
		K.edge(b, badLine[li] and COL.orange or (li == ed.line and COL.gold or COL.line2))
		local h = K.snap(-cy + 26 + WH.PAD)
		b:SetHeight(h)
		b:Show()
		WH.top[li], WH.h[li] = y, h
		y = y + h
	end
	for i = chipN + 1, #p.chips do p.chips[i]:Hide() end
	for i = sugN + 1, #p.sugs do p.sugs[i]:Hide() end
	for i = #g + 1, #p.lines do p.lines[i]:Hide() end
	for i = #g, #p.ors do p.ors[i]:Hide() end  -- the "or" above line i is at i - 1: #g lines use 1 .. #g - 1

	-- What the area shows of the lines, and the scroll it needs for the rest.
	WH.total = y
	local view = math.min(y, whileRoom(warnH))
	-- Never scroll for a sliver. A few units short leaves the last line's bottom border cut and a
	-- scroll bar for 6 units of nothing; the panel keeps 12 units of slack above the bottom row for
	-- exactly this.
	if y > view and y - view <= 8 then view = y end
	local boxH = K.snap(view)
	p.box:SetHeight(boxH)
	p.whileRows:SetSize(K.snap(areaW), K.snap(math.max(y, 1)))
	WH.max = math.max(0, y - view)
	-- a line just added or just clicked is brought into sight, so the input is never off the edge
	if WH.toFocused then
		WH.toFocused = false
		local top, h = WH.top[ed.line] or 0, WH.h[ed.line] or 0
		if top < WH.scroll then WH.scroll = top
		elseif top + h > WH.scroll + view then WH.scroll = top + h - view end
	end
	setWhileScroll(WH.scroll)

	-- "+ or" sits under the area, outside the scroll, so it is always reachable
	local addY = K.snap(74) + boxH + K.snap(WH.ADD_GAP)
	p.addOr:ClearAllPoints()
	p.addOr:SetPoint("TOPLEFT", K.snap(10), -addY)

	local segY = K.snap(WH.ADD_GAP + WH.ADD + 14) + K.snap(74) + boxH
	p.seg:ClearAllPoints()
	p.seg:SetPoint("TOPLEFT", 0, -segY)
	p.seg:SetPoint("TOPRIGHT", 0, -segY)
	for _, b in ipairs(p.segs) do
		local on = b.action == ed.action
		K.color(b.bg, on and COL.sel or COL.bar)
		K.edge(b, on and COL.gold or nil)
		b.label:SetTextColor(unpack(on and COL.gold or COL.muted))
	end
	p.itemBox:ClearAllPoints()
	p.itemBox:SetPoint("TOPLEFT", p.seg, "BOTTOMLEFT", 0, -K.snap(8))
	p.itemBox:SetPoint("TOPRIGHT", p.seg, "BOTTOMRIGHT", 0, -K.snap(8))
	if ed.item then
		p.itemIcon.tex:SetTexture(K.iconOf(ed.item)); p.itemIcon.tex:Show()
		K.edge(p.itemIcon, K.qualityOf(ed.item))
	else
		p.itemIcon.tex:Hide()
		K.edge(p.itemIcon, COL.line)
	end
	-- In Never worn the field is for the next item, so the hint shows whenever the field is empty, not
	-- only before the first pick: with one item picked the field empties, and with nothing said there
	-- the chain would stay hidden.
	local chaining = (ed.action == "never") and #(edit.items() or {}) >= 1 and not forProfile
	p.itemHelp:SetShown(p.item:GetText() == "" and (chaining or not ed.item))
	p.itemHelp:SetText(chaining and "add another" or "or drag from bags")
	-- The chips for a Never worn rule, wrapping under the box, drawn from one item up, with an "or"
	-- between them and a "+ or" control after the last. With one item the chip is the only thing on
	-- screen that says the rule can hold more.
	local chosen = edit.items()
	local chipRows = 0
	local chipsOn = (ed.action == "never") and chosen and #chosen >= 1 and not forProfile
	if chipsOn then
		-- A width under 80 means the box is not laid out yet, so the design width stands in: at 80 the
		-- chips go one to a row with no room for the "or" or the control.
		local wide = p.itemBox:GetWidth() or 0
		if wide < 80 then wide = (PANEL_W or 400) - 24 end
		local OR_W = K.snap(22)              -- the "or" between two chips, and the gap it needs
		local x, row = 0, 0
		for i, iid in ipairs(chosen) do
			local c = edit.itemChip(i)
			c.index = i
			c.label:SetWidth(0)
			c.label:SetText(K.nameOf(iid))
			local w = K.snap(math.min(wide - 8, c.label:GetStringWidth() + 8 + 18 + 10))
			c:SetWidth(w)
			-- an "or" rides to the left of every chip but the first, so it needs the room
			local gap = (i > 1) and OR_W or 0
			if x > 0 and x + gap + w > wide then row, x, gap = row + 1, 0, 0 end
			c.orText:SetShown(i > 1 and gap > 0)
			c:ClearAllPoints()
			c:SetPoint("TOPLEFT", p.itemBox, "BOTTOMLEFT", K.snap(x + gap), -K.snap(6 + row * 28))
			c:Show()
			x = x + gap + w + K.snap(6)
		end
		-- and the control after the last chip, wrapping to its own row when it would not fit
		local aw = K.snap(54)
		if x > 0 and x + aw > wide then row, x = row + 1, 0 end
		p.addItem:ClearAllPoints()
		p.addItem:SetPoint("TOPLEFT", p.itemBox, "BOTTOMLEFT", K.snap(x), -K.snap(4 + row * 28))
		chipRows = row + 1
		for i = #chosen + 1, #edit.itemPool do edit.itemPool[i]:Hide() end
	else
		for i = 1, #edit.itemPool do edit.itemPool[i]:Hide() end
	end
	-- Goes first names one item, so no chain and no control there
	p.addItem:SetShown(chipsOn and true or false)
	edit.chipRows = chipRows

	K.enable(p.save, not problem())
	-- a passing note and the standing warning both show (both worked out at the top of the paint)
	p.warn:SetShown(warn ~= nil)
	if warn then
		p.warn.text:SetText(warn)
		p.warn:SetHeight(warnH)
	end
	edit.needTick = p.sure ~= nil
end

----------------------------------------------------------------------------------------------------
-- The profile page's clause: "SWITCH TO THIS PROFILE WHEN ..."
--
-- A profile is chosen by a While clause judged continuously, the same shape and the same editor as
-- an exception's, so the page shows the clause as the sentence the rest of the window uses for one
-- and opens the editor page to change it. Save and Cancel live in the editor: a clause is edited line
-- by line and a half-written one must not be what the character is wearing.

local trig = { rows = {}, chips = {}, draft = { when = {} }, keyBuf = {} }
-- The clause box grows with its sentence, and "Link to" sits under it, so the box's growth pushes
-- that section down. The ceiling leaves room for the box's own top (92), that section with its two
-- rows and note (100), the reload line and button (30) and the one checkbox row at the bottom (28),
-- with air: the whole stack fits at the ceiling, which is what stops the box reaching any of them.
-- Apply sits at the page's bottom right, inside the space the checkboxes already claim, so it costs
-- the box nothing.
local MAX_CLAUSE_H = 528 - 92 - 100 - 30 - 28 - 16
local MAX_NOTE_LINES = 16
ns.triggers = trig
trig.maxH = MAX_CLAUSE_H     -- what the box may grow to
trig.needTick = false

function trig.build(parent)
	K, COL = ns.kit, ns.kit.COL
	local f = CreateFrame("Frame", nil, parent)
	K.onPixel(function()
		f:ClearAllPoints()
		f:SetPoint("TOPLEFT", 0, -K.snap(92))
		f:SetPoint("TOPRIGHT", 0, -K.snap(92))
	end)
	K.box(f, COL.bar, COL.line)
	trig.frame = f
	f.text = K.fs(f, 13, COL.text)
	K.onPixel(function()
		f.text:ClearAllPoints()
		f.text:SetPoint("TOPLEFT", K.snap(10), -K.snap(10))
		-- short of the "On now" label at the top right, so the sentence never runs under it
		f.text:SetPoint("TOPRIGHT", -K.snap(10 + 56), -K.snap(10))
	end)
	f.text:SetWordWrap(true)
	f.text:SetJustifyH("LEFT")
	f.text:SetJustifyV("TOP")
	f.edit = K.textButton(f, "Edit", 72, 28)
	f.edit.role = "profile-while-edit"
	K.onPixel(function()
		f.edit:ClearAllPoints()
		-- The pair of buttons is centred at the box's own bottom, so Edit sits half the pair's width
		-- left of centre.
		local use = ns.ui and ns.ui.applyButton and ns.ui.applyButton()
		local pairW = 72 + 8 + ((use and use.wide) or 72)
		f.edit:SetPoint("BOTTOM", f, "BOTTOM", -K.snap(pairW / 2 - 36), K.snap(10))
	end)
	-- Apply sits on this row, immediately right of Edit. The button belongs to the profile page (it is
	-- that page's action), but only this box knows where its button row is, so the box anchors it.
	-- Re-anchored on every pixel change, like everything else here.
	K.onPixel(function()
		local use = ns.ui and ns.ui.applyButton and ns.ui.applyButton()
		if not use then return end
		use:SetSize(K.snap(use.wide or 128), K.snap(28))
		use:ClearAllPoints()
		use:SetPoint("BOTTOMLEFT", f.edit, "BOTTOMRIGHT", K.snap(8), 0)
	end)
	f.edit:SetScript("OnClick", function()
		if ns.editor.dirty() then ns.editor.say("Save or cancel this first."); ns.refreshWindow(); return end
		ns.editor.openProfile(E.viewed())
	end)
	K.tip(f.edit, "Switch to this profile when",
		"Opens the same editor an exception's While uses: lines, + or, and the condition menus. The profile is switched in the moment one of these lines becomes true, and nothing switches away from it when they stop.",
		"sheet")
	-- The whole box takes the exception row's "on now" look, through the same paint the row uses
	-- (ns.ui.paintOnNow), colouring the box's own f.bg rather than a second texture over it.
	f.state = K.fs(f, 12, COL.green)
	f.state:SetJustifyH("RIGHT")
	K.onPixel(function()
		f.state:ClearAllPoints()
		f.state:SetPoint("TOPRIGHT", -K.snap(10), -K.snap(10))
	end)
	f.state:SetText("On now")
	f.note = K.fs(f, 12, COL.muted)
	K.onPixel(function()
		f.note:ClearAllPoints()
		-- its own line above the buttons and under the sentence: the buttons sit at the box's bottom
		f.note:SetPoint("TOPLEFT", f.text, "BOTTOMLEFT", 0, -K.snap(6))
		f.note:SetPoint("RIGHT", -K.snap(10), 0)
	end)
	f.note:SetWordWrap(true)
	f.note:SetJustifyH("LEFT")
end

function trig.paint()
	local f = trig.frame
	if not f then return end
	local d = E.settings()
	local name = E.viewed()
	local p = d.profiles[name]
	if not p then f:Hide(); return end
	f:Show()
	local groups = E.linesOf(p)
	local empty = #groups == 0 or (#groups == 1 and #groups[1] == 0)
	-- The sentence is rebuilt only when the clause or the profile changes: C.sentence allocates and
	-- looks every label up, and a repaint runs ten times a second, followed by SetText and
	-- GetStringHeight. The tile labels are cached the same way.
	local buf, bn = trig.keyBuf, 0
	for _, g in ipairs(groups) do
		for _, w in ipairs(g) do
			bn = bn + 1
			buf[bn] = (w.neg and "!" or "") .. tostring(w.id)
		end
		bn = bn + 1
		buf[bn] = ";"
	end
	for i = #buf, bn + 1, -1 do buf[i] = nil end
	local key = name .. "|" .. table.concat(buf, ",")
	if f.textKey ~= key then
		f.textKey = key
		-- "always" is what C.sentence says for a clause with nothing in it, which is true but says
		-- nothing about what that means for a profile, so the default case is worded here.
		local text
		if empty then
			text = "No trigger: this profile is used when you pick it, and at no other time."
		else
			-- C.sentence leaves "while" off when the first phrase starts with "with", so nothing is
			-- pasted in front of it: "Used while " would give "Used while with no target."
			local sent = C.sentence(groups)
			local body = sent:match("^while (.+)$")
			-- just the condition: what a trigger does is on the box's own tooltip
			local cond = body or sent
			text = (cond:gsub("^%l", string.upper))
		end
		-- The box grows with the sentence, so it is clamped: past about nineteen lines it would draw
		-- over the two checkboxes below. Ellipsised to what fits; the clause itself is always readable
		-- as lines in the editor.
		local room = f.text.GetWidth and f.text:GetWidth()
		if type(room) ~= "number" or room < 40 then room = 360 end
		if ns.ui and ns.ui.fitLines then ns.ui.fitLines(f.text, text, room, MAX_NOTE_LINES) else f.text:SetText(text) end
		f.textH = f.text:GetStringHeight() or 34
	end
	local holds = E.profileHolds and E.profileHolds(name)
	-- "On now" means the same thing the exception row's does: this is the one in force. It marks the
	-- profile being applied, not one whose clause holds -- profiles switch on a rising edge, so one can
	-- be in use long after its conditions stopped holding and is still the profile in force.
	-- the whole box lit, and "On now" at its top right: one paint, shared with the exception rows
	if ns.ui and ns.ui.paintOnNow then ns.ui.paintOnNow(f.bg, f.state, name == d.active) end
	if name == d.active then
		-- the button row says "Applied" and the top right says "On now": the note has nothing to add
		f.note:SetText("")
	elseif empty then
		f.note:SetText("")
	elseif holds then
		-- Its conditions are true and it is still not in use: a trigger fires when they become true,
		-- which here was before the player moved away from this profile.
		f.note:SetText("Already true; switches on the next change")
		f.note:SetTextColor(COL.muted[1], COL.muted[2], COL.muted[3])
	else
		f.note:SetText("")
	end
	-- 20 of air, the sentence, the button row, and the note's own line under it: the box grows for
	-- whichever wording is in the note, and never past the ceiling.
	local noteH = ((f.note:GetText() or "") ~= "") and ((f.note:GetStringHeight() or 14) + 6) or 0
	f:SetHeight(math.min(MAX_CLAUSE_H, math.max(90, K.snap(20 + (f.textH or 34) + 48 + noteH))))
end


----------------------------------------------------------------------------------------------------
-- The profile menu's prompts: a name (New, Copy, Rename), a confirmation (Delete), a note.

local prompt = {}
ns.prompt = prompt

function prompt.build(win, anchor)
	K, COL = ns.kit, ns.kit.COL
	local p = CreateFrame("Frame", nil, win)
	p:SetFrameLevel(win:GetFrameLevel() + 40)
	K.onPixel(function()
		p:SetSize(K.snap(320), K.snap(150))
		p:ClearAllPoints(); p:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", 0, -K.snap(4))
	end)
	p:EnableMouse(true)
	K.box(p, COL.bar, COL.line2)
	p.title = K.fs(p, 15, COL.text)
	K.onPixel(function()
		p.title:ClearAllPoints()
		p.title:SetPoint("TOPLEFT", K.snap(14), -K.snap(14))
		p.title:SetPoint("RIGHT", -K.snap(14), 0)
	end)
	p.field = CreateFrame("Frame", nil, p)
	K.onPixel(function()
		p.field:ClearAllPoints()
		p.field:SetPoint("TOPLEFT", K.snap(14), -K.snap(42))
		p.field:SetPoint("TOPRIGHT", -K.snap(14), -K.snap(42))
		p.field:SetHeight(K.snap(34))
	end)
	K.box(p.field, COL.bg, COL.line2)
	p.input = CreateFrame("EditBox", nil, p.field)
	K.onPixel(function()
		p.input:ClearAllPoints()
		p.input:SetPoint("TOPLEFT", K.snap(10), 0)
		p.input:SetPoint("BOTTOMRIGHT", -K.snap(10), 0)
	end)
	p.input:SetFont(K.FONT, 13, "")
	p.input:SetTextColor(COL.text[1], COL.text[2], COL.text[3])
	K.shadow(p.input)
	p.input:SetAutoFocus(false)
	p.input:SetMaxLetters(24)
	p.input:SetScript("OnEnterPressed", function() prompt.ok() end)
	p.input:SetScript("OnEscapePressed", function() prompt.close() end)
	p.text = K.fs(p, 12, COL.muted)
	K.onPixel(function()
		p.text:ClearAllPoints()
		p.text:SetPoint("TOPLEFT", K.snap(14), -K.snap(42))
		p.text:SetPoint("TOPRIGHT", -K.snap(14), -K.snap(42))
		p.text:SetHeight(K.snap(58))
	end)
	p.text:SetWordWrap(true)
	p.text:SetJustifyV("TOP")
	p.said = K.fs(p, 12, COL.orange)
	K.onPixel(function()
		p.said:ClearAllPoints()
		p.said:SetPoint("TOPLEFT", K.snap(14), -K.snap(82))
		p.said:SetPoint("TOPRIGHT", -K.snap(14), -K.snap(82))
		p.said:SetHeight(K.snap(30))
	end)
	p.said:SetWordWrap(true)
	p.said:SetJustifyV("TOP")
	p.okBtn = K.textButton(p, "OK", 84, 32, true)
	K.onPixel(function() p.okBtn:ClearAllPoints(); p.okBtn:SetPoint("BOTTOMLEFT", K.snap(14), K.snap(14)) end)
	p.okBtn.role = "prompt-ok"
	p.okBtn:SetScript("OnClick", function() prompt.ok() end)
	p.no = K.textButton(p, "Cancel", 84, 32)
	K.onPixel(function() p.no:ClearAllPoints(); p.no:SetPoint("LEFT", p.okBtn, "RIGHT", K.snap(8), 0) end)
	p.no.role = "prompt-cancel"
	p.no:SetScript("OnClick", function() prompt.close() end)
	p:Hide()
	p:SetScript("OnHide", function() p.input:ClearFocus() end)
	prompt.frame = p
end

-- kind: "new" | "copy" | "rename" | "delete"
-- `which`: the profile to act on. A right-click names one, and Rename, Delete and Paste act on that
-- one rather than on the profile being shown.
function prompt.open(kind, which)
	local p = prompt.frame
	local d = E.settings()
	local name = which or E.viewed()
	prompt.kind, prompt.name = kind, name
	p.said:SetText("")
	local asksName = kind ~= "delete" and kind ~= "paste"
	if kind == "delete" and #d.order < 2 then
		prompt.kind = "note"
		p.title:SetText("Delete profile")
		p.text:SetText(('"%s" is the only profile, so it cannot be deleted. Make another one first.'):format(name))
		p.okBtn:Hide()
		p.no.label:SetText("Close")
		p.no:ClearAllPoints()
		p.no:SetPoint("BOTTOMLEFT", 14, 14)
	else
		p.okBtn:Show()
		p.no.label:SetText("Cancel")
		p.no:ClearAllPoints()
		p.no:SetPoint("LEFT", p.okBtn, "RIGHT", 8, 0)
		if kind == "paste" then
			-- Destructive and not undoable, so it is asked about rather than said afterwards.
			local clip = E.profileClip()
			p.title:SetText(('Replace "%s"?'):format(name))
			p.text:SetText(("Replace %s's queues and exceptions with %s's? Its own name, its While clause and its links stay as they are. Exceptions shared by all profiles are not touched."):format(
				name, clip and clip.from or "the copied profile"))
			p.okBtn.label:SetText("Replace")
		elseif kind == "delete" then
			p.title:SetText(('Delete "%s"?'):format(name))
			p.text:SetText("Its queues, its While clause and the exceptions that are only its own go with it. Exceptions shared by all profiles stay.")
			p.okBtn.label:SetText("Delete")
		else
			p.title:SetText(kind == "new" and "New profile" or kind == "copy" and ('Copy of "%s"'):format(name) or ('Rename "%s"'):format(name))
			p.okBtn.label:SetText(kind == "rename" and "Rename" or "Create")
			p.input:SetText(kind == "rename" and name or "")
			if p.input.HighlightText then p.input:HighlightText() end
			-- the While clause is copied too, so the copy holds under the same conditions as the
			-- original; the first of them in the list is the one used
			if kind == "copy" then p.said:SetText("Queues, exceptions and the While clause are copied. The copy goes last in the list, so where both hold the original is used.") end
		end
	end
	p.field:SetShown(asksName and prompt.kind ~= "note")
	p.text:SetShown(not asksName or prompt.kind == "note")
	p:SetHeight(K.snap(168))
	p:Show()
	if asksName and prompt.kind ~= "note" then p.input:SetFocus() end
end

-- A yes/no for an import, which rewrites every queue in the profile. `work` runs on OK. The profile
-- is read here rather than passed in: E.dressFrom writes the viewed one, so naming any other in the
-- question would not match what happens.
function prompt.openImport(source, work)
	local p = prompt.frame
	local profile = E.viewed()
	prompt.kind, prompt.name, prompt.work = "import", profile, work
	p.said:SetText("")
	p.title:SetText(("Import %s?"):format(source))
	p.text:SetText(("Each item goes first in its slot's queue in \"%s\"."):format(profile))
	p.okBtn.label:SetText("Import")
	p.okBtn:Show()
	p.no.label:SetText("Cancel")
	p.no:ClearAllPoints()
	p.no:SetPoint("LEFT", p.okBtn, "RIGHT", 8, 0)
	p.field:Hide()
	p.text:Show()
	p:SetHeight(K.snap(168))
	p:Show()
end

function prompt.close()
	prompt.frame:Hide()
	ns.refreshWindow()
end

function prompt.ok()
	local p = prompt.frame
	local d = E.settings()
	local kind, from = prompt.kind, prompt.name
	if kind == "import" then
		local work = prompt.work
		prompt.work = nil
		prompt.close()
		if work then work() end
		return true
	end
	if kind == "paste" then
		local clip = E.profileClip()
		if not clip then p.said:SetText("Nothing is copied any more."); return false end
		if not d.profiles[from] then p.said:SetText(('"%s" is gone: it was deleted meanwhile.'):format(from)); return false end
		if E.pasteProfile(from) then
			ns.say(('pasted "%s" over "%s".'):format(clip.from, from))
		end
		ns.arm()
		prompt.close()
		return true
	end
	if kind == "delete" then
		if E.deleteProfile(from) then ns.say(('profile "%s" deleted. Now showing "%s".'):format(from, E.viewed())) end
		ns.arm()
		prompt.close()
		return true
	end
	local name = (p.input:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" then p.said:SetText("Type a name first."); return false end
	if name:find("|", 1, true) then p.said:SetText("A name cannot contain the | sign."); return false end
	if kind ~= "new" and not d.profiles[from] then p.said:SetText(('"%s" is gone: it was deleted meanwhile.'):format(from)); return false end
	if d.profiles[name] and not (kind == "rename" and name == from) then
		p.said:SetText(('"%s" is taken.'):format(name))
		return false
	end
	if kind == "new" then
		E.newProfile(name); E.setProfile(name)
	elseif kind == "copy" then
		E.copyProfile(from, name); E.setProfile(name)
	elseif kind == "rename" and name ~= from then
		E.renameProfile(from, name)
	end
	ns.arm()
	prompt.close()
	return true
end

----------------------------------------------------------------------------------------------------
-- Built with the window

function ns.buildPhase4(win, right, profilePanel, profBtn)
	K, COL = ns.kit, ns.kit.COL
	M.frame = CreateFrame("Frame", nil, win)
	M.frame:SetFrameLevel(win:GetFrameLevel() + 34)
	M.frame:EnableMouse(true)
	K.box(M.frame, COL.bar, COL.line2)
	M.frame:Hide()
	Cas.frame = CreateFrame("Frame", nil, win)
	Cas.frame:SetFrameLevel(win:GetFrameLevel() + 34)
	Cas.frame:Hide()
	edit.build(right)
	trig.build(profilePanel)
	prompt.build(win, profBtn)
	ns.matches, ns.cascade = M, Cas
end

-- What the window's click-away asks: a press that is on none of these closes them.
local fields  -- the boxes a typed-matches list can hang under
function ns.phase4Press()
	local did = false
	if M.frame:IsShown() and not M.frame:IsMouseOver() then
		fields = fields or { edit.frame.box, edit.frame.itemBox }
		local keep = false
		for i = 1, #fields do
			local b = fields[i]
			if b:IsVisible() and b:IsMouseOver() then keep = true end
		end
		if not keep then M.hide(); did = true end
	end
	if Cas.isOpen() and not Cas.over() and not (Cas.opener and Cas.opener:IsMouseOver()) then
		Cas.close(); did = true
	end
	return did
end

-- Escape, in order: what hangs open, then the editor. Returns true when it closed something.
function ns.phase4Escape()
	if prompt.frame:IsShown() then prompt.frame:Hide(); return true end
	if M.frame:IsShown() or Cas.isOpen() then M.hide(); Cas.close(); return true end
	if ed then
		ed, ns.edit = nil, nil
		edit.frame.sure = nil
		return true
	end
	return false
end

function ns.phase4Hide(all)
	if all then edit.abandon() end
	M.hide(); Cas.close()
	if edit.frame then edit.frame.input:ClearFocus(); edit.frame.item:ClearFocus() end

	if prompt.frame then prompt.frame:Hide() end
end
