--!strict
-- Pass 4 Phase 6 follow-up: the two-thumb layout fits phone viewports. Part A reproduces the failure with a copy of the
-- OLD height-only formula (git e5fdfeb, TouchControls.layoutFor); part B checks the production TouchLayout.compute on
-- real Tuning.Touch for portrait, landscape, small and inset viewports; part C checks that drawing (layout rects) and
-- hit testing (TouchGestures built from the same layout) agree.

local Tuning = require(Shared.Tuning)
local TouchGestures = require(Shared.TouchGestures)
local TouchLayout = require(Shared.TouchLayout)

type Rect = TouchGestures.Rect
local Settings = Tuning.Touch

local ACTIVE = { "Attack", "ThrowPrep", "Interact", "Recover" }
local ALL = { "Attack", "ThrowPrep", "Interact", "Recover", "Shove" }

-- Strict overlap: rects that only touch edges (Attack and Interact are exactly tangent at landscape) do not overlap.
local function overlaps(a: Rect, b: Rect): boolean
	local e = 1e-6
	return a.x < b.x + b.w - e and b.x < a.x + a.w - e and a.y < b.y + b.h - e and b.y < a.y + a.h - e
end

local function inside(outer: Rect, r: Rect): boolean
	local e = 1e-6
	return r.x >= outer.x - e and r.y >= outer.y - e and r.x + r.w <= outer.x + outer.w + e and r.y + r.h <= outer.y + outer.h + e
end

-- ---------------------------------------------------------------------------------------------------------
-- A. Old formula reproduction (kept only to document the failure; production no longer uses it)

local function oldLayout(W: number, H: number): { buttons: { [string]: Rect }, stickZone: Rect }
	local buttons: { [string]: Rect } = {}
	for name, entry in Settings.Buttons do
		local spec = entry :: { right: number, bottom: number, size: number }
		local d = spec.size * H
		buttons[name :: string] = { x = W - spec.right * H - d / 2, y = H - spec.bottom * H - d / 2, w = d, h = d }
	end
	local z = Settings.StickZone
	return { buttons = buttons, stickZone = { x = z.x * W, y = z.y * H, w = z.w * W, h = z.h * H } }
end

T.test("old formula reproduction: 390x844 throws Power and Take off-screen and Cut onto the stick zone", function()
	local old = oldLayout(390, 844)
	local p = old.buttons.ThrowPrep
	T.near(p.x, -99.5, 0.1, "old ThrowPrep left edge")
	T.near(p.x + p.w, 69.3, 0.1, "old ThrowPrep right edge")
	T.near(old.buttons.Interact.x, -36.2, 0.1, "old Interact left edge is off-screen")
	T.check(overlaps(old.buttons.Attack, old.stickZone), "old Attack overlaps the stick zone")
	T.check(overlaps(p, old.stickZone), "old ThrowPrep also sits in the stick zone")
end)

T.test("old formula reproduction: 600x800 intrudes into the stick zone", function()
	local old = oldLayout(600, 800)
	T.check(overlaps(old.buttons.ThrowPrep, old.stickZone), "old ThrowPrep intrudes")
	T.check(overlaps(old.buttons.Interact, old.stickZone), "old Interact intrudes")
end)

T.test("old formula reproduction: 844x390 keeps every button on-screen and clear of the stick", function()
	local old = oldLayout(844, 390)
	local screen: Rect = { x = 0, y = 0, w = 844, h = 390 }
	for _, name in ALL do
		T.check(inside(screen, old.buttons[name]), "old " .. name .. " on-screen at landscape")
		T.check(not overlaps(old.buttons[name], old.stickZone), "old " .. name .. " clear of the stick at landscape")
	end
end)

-- ---------------------------------------------------------------------------------------------------------
-- B. Production layout regressions

-- minButton: the smallest active button diameter the case must keep (44 px; 320x568 is a stress size, see below).
type Case = { name: string, w: number, h: number, insets: TouchLayout.Insets?, minButton: number }
local CASES: { Case } = {
	{ name = "844x390 landscape", w = 844, h = 390, minButton = 44 },
	{ name = "390x844 portrait", w = 390, h = 844, minButton = 44 },
	{ name = "600x800 tablet-ish", w = 600, h = 800, minButton = 44 },
	{ name = "390x844 portrait + notch insets", w = 390, h = 844, insets = { left = 0, top = 47, right = 0, bottom = 34 }, minButton = 44 },
	{
		name = "844x390 landscape + notch insets",
		w = 844,
		h = 390,
		insets = { left = 47, top = 0, right = 47, bottom = 21 },
		minButton = 44,
	},
	{ name = "320x568 small", w = 320, h = 568, minButton = 40 },
}

local function compute(c: Case): TouchGestures.Layout
	return TouchLayout.compute(Settings, c.w, c.h, c.insets)
end

for _, c in CASES do
	T.test("touch layout " .. c.name .. ": buttons fit, are separate, and clear of the stick and the reticle", function()
		local L = compute(c)
		local safe = L.safe :: Rect
		local clear = L.centreClear :: Rect
		T.check(safe ~= nil and clear ~= nil and L.stickRest ~= nil and L.unit ~= nil, "layout carries safe, centreClear, stickRest, unit")
		local viewport: Rect = { x = 0, y = 0, w = c.w, h = c.h }
		T.check(inside(viewport, safe), "safe rect is inside the viewport")
		for _, name in ALL do
			local r = L.buttons[name]
			T.check(inside(safe, r), name .. " fully inside the safe rect")
			T.check(not overlaps(r, L.stickZone), name .. " clear of the stick zone")
		end
		for i, a in ALL do
			for j = i + 1, #ALL do
				T.check(not overlaps(L.buttons[a], L.buttons[ALL[j]]), a .. " and " .. ALL[j] .. " do not overlap")
			end
		end
		for _, name in ACTIVE do
			T.check(not overlaps(L.buttons[name], clear), name .. " clear of the reticle and meter box")
			T.check(L.buttons[name].w >= c.minButton and L.buttons[name].h >= c.minButton, name .. " is at least " .. c.minButton .. " px")
		end
		local rest = L.stickRest :: { x: number, y: number }
		local ring: Rect = { x = rest.x - L.stickRadius, y = rest.y - L.stickRadius, w = 2 * L.stickRadius, h = 2 * L.stickRadius }
		T.check(inside(safe, ring), "stick rest ring inside the safe rect")
	end)

	T.test("touch layout " .. c.name .. ": the aim zone keeps a usable drag area above the button arc", function()
		-- Drag area = the aim zone strip above the highest button (Shove included). It must be at least 0.3 of the safe
		-- width wide and 0.25 of the safe height tall, so a thumb can sweep a full flick while Attack or Power is held
		-- elsewhere. (Buttons take hit precedence over the aim zone, so the area below the arc is a bonus.)
		local L = compute(c)
		local safe = L.safe :: Rect
		local top = math.huge
		for _, name in ALL do
			top = math.min(top, L.buttons[name].y)
		end
		local w = L.aimZone.w
		local h = top - L.aimZone.y
		T.check(w >= 0.3 * safe.w, "aim zone width " .. w .. " >= 0.3 safe width")
		T.check(h >= 0.25 * safe.h, "drag area height " .. h .. " >= 0.25 safe height")
		T.check(inside(safe, L.aimZone), "aim zone inside the safe rect")
		T.check(not overlaps(L.aimZone, L.stickZone), "aim zone and stick zone do not overlap")
	end)
end

T.test("touch layout 844x390 with no insets equals the old landscape formula exactly", function()
	local L = TouchLayout.compute(Settings, 844, 390, nil)
	local old = oldLayout(844, 390)
	for _, name in ALL do
		local a, b = L.buttons[name], old.buttons[name]
		T.near(a.x, b.x, 1e-6, name .. " x")
		T.near(a.y, b.y, 1e-6, name .. " y")
		T.near(a.w, b.w, 1e-6, name .. " w")
		T.near(a.h, b.h, 1e-6, name .. " h")
	end
	local s = L.stickZone
	T.near(s.x, old.stickZone.x, 1e-6, "stick zone x")
	T.near(s.y, old.stickZone.y, 1e-6, "stick zone y")
	T.near(s.w, old.stickZone.w, 1e-6, "stick zone w")
	T.near(s.h, old.stickZone.h, 1e-6, "stick zone h")
	T.near(L.stickRadius, Settings.StickRadius * 390, 1e-6, "stick radius")
	T.near(L.unit :: number, 390, 1e-6, "unit stays the viewport height at landscape")
end)

T.test("touch layout: an inset shrinks the safe rect and keeps everything inside it", function()
	local plain = TouchLayout.compute(Settings, 390, 844, nil)
	local inset = TouchLayout.compute(Settings, 390, 844, { left = 0, top = 47, right = 0, bottom = 34 })
	local safe = inset.safe :: Rect
	T.near(safe.y, 47, 1e-6, "safe top")
	T.near(safe.h, 844 - 47 - 34, 1e-6, "safe height")
	T.check((inset.unit :: number) <= (plain.unit :: number) + 1e-6, "less room never grows the unit")
	T.near((inset.viewport :: { w: number, h: number }).w, 390, 1e-6, "viewport recorded")
end)

-- ---------------------------------------------------------------------------------------------------------
-- C. Draw and hit test agree

for _, c in CASES do
	T.test("touch layout " .. c.name .. ": a touch at each drawn button's centre presses it, just outside does not", function()
		local L = compute(c)
		for _, name in ACTIVE do
			local r = L.buttons[name]
			local cx, cy = r.x + r.w / 2, r.y + r.h / 2
			local g = TouchGestures.new(L)
			local down = g:began(1, cx, cy)
			T.check(#down == 1 and down[1].kind == "press" and down[1].button == name, name .. " pressed at its centre")
			T.check(g:held(name), name .. " held")
			g:ended(1)
			for _, p in { { r.x - 1, cy }, { r.x + r.w + 1, cy }, { cx, r.y - 1 }, { cx, r.y + r.h + 1 } } do
				local h = TouchGestures.new(L)
				local ev = h:began(1, p[1], p[2])
				local hit = false
				for _, e in ev do
					if e.kind == "press" and e.button == name then
						hit = true
					end
				end
				T.check(not hit, name .. " not pressed just outside its rect")
			end
		end
		local g = TouchGestures.new(L)
		local r = L.buttons.Shove
		local pressed = 0
		for _, e in g:began(1, r.x + r.w / 2, r.y + r.h / 2) do
			if e.kind == "press" and e.button == "Shove" then
				pressed += 1
			end
		end
		T.check(pressed == 1, "a touch on the Shove button presses Shove")
	end)
end
