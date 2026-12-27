--!strict
-- Pass 4 Phase 6 Step 2/3: the two-thumb layout's gesture tracker (pure, numbers only) and the way its events reach the
-- existing duel action paths. TouchControls (the GUI) is not loadable offline; its job is only to forward began/moved/
-- ended and apply the returned events, which the Path counters below stand in for.

local TouchGestures = require(Shared.TouchGestures)
local TouchLayout = require(Shared.TouchLayout)
local Tuning = require(Shared.Tuning)

-- Phone landscape, 844x390 points. Left thumb: stick zone. Right thumb: aim zone with the buttons on top of it.
local function layout(): TouchGestures.Layout
	return {
		stickZone = { x = 0, y = 120, w = 400, h = 270 },
		aimZone = { x = 420, y = 0, w = 424, h = 390 },
		buttons = {
			Attack = { x = 730, y = 280, w = 90, h = 90 },
			ThrowPrep = { x = 640, y = 310, w = 70, h = 70 },
			Interact = { x = 740, y = 190, w = 70, h = 70 },
			Recover = { x = 650, y = 220, w = 70, h = 70 },
			Shove = { x = 560, y = 310, w = 60, h = 60 },
		},
		stickRadius = 60,
		deadzone = 0.2,
		sprintThreshold = 0.9,
		dragAims = { Attack = true, ThrowPrep = true },
	}
end

local ATTACK = { 775, 325 }
local PREP = { 675, 345 }
local INTERACT = { 775, 225 }
local RECOVER = { 685, 255 }
local SHOVE = { 590, 340 }
local STICK = { 150, 280 }
local AIM = { 520, 100 }

local function count(events: { TouchGestures.Event }, kind: string, button: string): number
	local n = 0
	for _, e in events do
		if e.kind == kind and e.button == button then
			n += 1
		end
	end
	return n
end

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-6
end

-- Counters standing in for the Duel handlers the TouchControls wiring calls.
local function newPath()
	local path = {
		throw = 0,
		throwReleased = 0,
		powerPressed = 0,
		powerReleased = 0,
		pickUp = 0,
		recover = 0,
		order = {} :: { string },
	}
	function path.apply(events: { TouchGestures.Event })
		for _, e in events do
			local name: string? = nil
			if e.button == "Attack" then
				if e.kind == "press" then
					path.throw += 1
					name = "throw"
				else
					path.throwReleased += 1
					name = "throwReleased"
				end
			elseif e.button == "ThrowPrep" then
				if e.kind == "press" then
					path.powerPressed += 1
					name = "powerPressed"
				else
					path.powerReleased += 1
					name = "powerReleased"
				end
			elseif e.button == "Interact" and e.kind == "press" then
				path.pickUp += 1
				name = "pickUp"
			elseif e.button == "Recover" and e.kind == "press" then
				path.recover += 1
				name = "recover"
			end
			if name then
				table.insert(path.order, name)
			end
		end
	end
	return path
end

-- ---------------------------------------------------------------------------------------------------------
-- Stick and aim

T.test("touch: stick and aim fingers work at the same time", function()
	local g = TouchGestures.new(layout())
	T.check(#g:began(1, STICK[1], STICK[2]) == 0, "stick down emits nothing")
	T.check(#g:began(2, AIM[1], AIM[2]) == 0, "aim down emits nothing")
	g:moved(1, STICK[1], STICK[2] - 60) -- up = forward
	g:moved(2, AIM[1] + 30, AIM[2] - 10)
	g:moved(2, AIM[1] + 50, AIM[2] + 5)
	local mx, my = g:move()
	T.check(near(mx, 0) and near(my, 1), "full push up is forward, magnitude 1")
	local dx, dy = g:takeAimDelta()
	T.check(near(dx, 50) and near(dy, 5), "aim deltas accumulate while the stick is held")
	local mx2, my2 = g:move()
	T.check(near(mx2, 0) and near(my2, 1), "taking the aim delta does not touch the stick")
	T.check(#g:ended(1) == 0 and #g:ended(2) == 0, "zone fingers release nothing")
	local ex, ey = g:move()
	T.check(ex == 0 and ey == 0, "stick zero after the finger lifts")
end)

T.test("touch: takeAimDelta zeroes; the delta is x right, y down in pixels", function()
	local g = TouchGestures.new(layout())
	g:began(5, AIM[1], AIM[2])
	g:moved(5, AIM[1] - 12, AIM[2] + 7)
	local dx, dy = g:takeAimDelta()
	T.check(near(dx, -12) and near(dy, 7), "delta")
	local ax, ay = g:takeAimDelta()
	T.check(ax == 0 and ay == 0, "zeroed after the take")
end)

T.test("touch: move() deadzone rescale, magnitude clamp, direction, screen-up = forward", function()
	local g = TouchGestures.new(layout()) -- radius 60, deadzone 0.2
	g:began(1, STICK[1], STICK[2])
	g:moved(1, STICK[1] + 6, STICK[2]) -- 0.1 of radius: inside the deadzone
	local x, y = g:move()
	T.check(x == 0 and y == 0, "inside the deadzone is zero")
	g:moved(1, STICK[1] + 12, STICK[2]) -- exactly the edge (0.2)
	x, y = g:move()
	T.check(math.abs(x) < 1e-6 and y == 0, "output starts at 0 at the deadzone edge")
	g:moved(1, STICK[1] + 36, STICK[2]) -- 0.6 -> (0.6 - 0.2) / 0.8 = 0.5
	x, y = g:move()
	T.near(x, 0.5, 1e-6, "rescaled magnitude")
	T.check(near(y, 0), "no forward component")
	g:moved(1, STICK[1], STICK[2] + 48) -- pull back: 0.8 -> 0.75 backward
	x, y = g:move()
	T.near(y, -0.75, 1e-6, "screen-down is backward")
	g:moved(1, STICK[1] - 300, STICK[2] - 300) -- far past the radius
	x, y = g:move()
	T.check(math.sqrt(x * x + y * y) <= 1 + 1e-9, "magnitude clamps to 1")
	T.check(x < 0 and y > 0 and near(math.abs(x), math.abs(y)), "diagonal up-left is left and forward")
end)

T.test("touch: sprint is the raw stick magnitude against the threshold", function()
	local g = TouchGestures.new(layout()) -- threshold 0.9 of the radius 60 = 54px
	T.check(g:sprinting() == false, "idle")
	g:began(1, STICK[1], STICK[2])
	g:moved(1, STICK[1], STICK[2] - 40)
	T.check(g:sprinting() == false, "walk")
	g:moved(1, STICK[1], STICK[2] - 56)
	T.check(g:sprinting() == true, "past the threshold sprints")
	g:moved(1, STICK[1], STICK[2] - 200)
	T.check(g:sprinting() == true, "clamped push sprints")
	g:ended(1)
	T.check(g:sprinting() == false, "lifting stops it")
	local disabled = layout()
	disabled.sprintThreshold = 2
	local h = TouchGestures.new(disabled)
	h:began(1, STICK[1], STICK[2])
	h:moved(1, STICK[1], STICK[2] - 300)
	T.check(h:sprinting() == false, "a threshold above 1 disables sprint")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Buttons

T.test("touch: Attack tap is one press and one release", function()
	local g = TouchGestures.new(layout())
	local down = g:began(1, ATTACK[1], ATTACK[2])
	T.check(#down == 1 and count(down, "press", "Attack") == 1, "one press")
	T.check(g:held("Attack") == true, "held")
	local up = g:ended(1)
	T.check(#up == 1 and count(up, "release", "Attack") == 1, "one release")
	T.check(g:held("Attack") == false, "not held")
	T.check(#g:ended(1) == 0, "a repeated end emits nothing")
end)

T.test("touch: Attack hold aims by dragging the same finger, releases once on lift", function()
	local g = TouchGestures.new(layout())
	g:began(1, ATTACK[1], ATTACK[2])
	T.check(#g:moved(1, ATTACK[1] - 20, ATTACK[2] - 15) == 0, "moves never emit")
	g:moved(1, ATTACK[1] - 50, ATTACK[2] - 40)
	local dx, dy = g:takeAimDelta()
	T.check(near(dx, -50) and near(dy, -40), "drag aims while the button stays held")
	T.check(g:held("Attack") == true, "still held after a drag far outside the button")
	local up = g:ended(1)
	T.check(#up == 1 and count(up, "release", "Attack") == 1, "released once")
end)

T.test("touch: Interact and Recover are press-only paths; their release is an event the wiring ignores", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	path.apply(g:began(1, INTERACT[1], INTERACT[2]))
	path.apply(g:ended(1))
	path.apply(g:began(2, RECOVER[1], RECOVER[2]))
	path.apply(g:ended(2))
	T.check(path.pickUp == 1 and path.recover == 1, "each reached its handler once")
	T.check(path.throw == 0 and path.powerPressed == 0, "nothing else fired")
	-- Interact does not aim with a drag.
	g:began(3, INTERACT[1], INTERACT[2])
	g:moved(3, INTERACT[1] - 60, INTERACT[2] - 60)
	local dx, dy = g:takeAimDelta()
	T.check(dx == 0 and dy == 0, "Interact is not a drag-aim button")
	g:ended(3)
end)

T.test("touch: ThrowPrep press, hold with drag aim, a separate aim finger adjusts, then Attack tap throws once", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	path.apply(g:began(1, PREP[1], PREP[2]))
	T.check(path.powerPressed == 1, "power pressed")
	g:moved(1, PREP[1] - 10, PREP[2] - 30)
	local dx, dy = g:takeAimDelta()
	T.check(near(dx, -10) and near(dy, -30), "the Throw Prep finger aims while held")
	path.apply(g:ended(1))
	T.check(path.powerReleased == 1, "power released once (sets the power)")
	-- Power is set; now adjust aim with the right thumb in the aim zone.
	g:began(2, AIM[1], AIM[2])
	g:moved(2, AIM[1] + 40, AIM[2] + 20)
	dx, dy = g:takeAimDelta()
	T.check(near(dx, 40) and near(dy, 20), "a separate aim finger adjusts")
	path.apply(g:ended(2))
	T.check(path.throw == 0, "aiming alone throws nothing")
	path.apply(g:began(3, ATTACK[1], ATTACK[2]))
	path.apply(g:ended(3))
	T.check(path.throw == 1 and path.throwReleased == 1, "Attack tap is one press, one release")
	T.check(path.powerPressed == 1 and path.powerReleased == 1, "power path not repeated")
end)

T.test("touch: Attack can be held while the left thumb moves; both keep their roles", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	g:began(1, STICK[1], STICK[2])
	path.apply(g:began(2, ATTACK[1], ATTACK[2]))
	g:moved(1, STICK[1] + 60, STICK[2])
	g:moved(2, ATTACK[1] - 30, ATTACK[2])
	local mx = g:move()
	local dx = g:takeAimDelta()
	T.check(near(mx, 1) and near(dx, -30), "move and aim at the same time with a held Attack")
	path.apply(g:ended(2))
	T.check(path.throw == 1 and path.throwReleased == 1, "attack one press/one release")
	T.check(near((g:move()), 1), "the stick is not disturbed by the release")
	g:ended(1)
end)

-- ---------------------------------------------------------------------------------------------------------
-- Finger ownership

T.test("touch: a drag from the aim zone or the stick across a button never presses it", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	g:began(1, AIM[1], AIM[2])
	for _, p in { ATTACK, PREP, INTERACT, RECOVER, SHOVE } do
		path.apply(g:moved(1, p[1], p[2]))
		path.apply(g:moved(1, p[1] + 2, p[2] + 2))
	end
	path.apply(g:ended(1))
	g:began(2, STICK[1], STICK[2])
	for _, p in { ATTACK, PREP, INTERACT, RECOVER } do
		path.apply(g:moved(2, p[1], p[2]))
	end
	path.apply(g:ended(2))
	T.check(
		path.throw + path.throwReleased + path.powerPressed + path.powerReleased + path.pickUp + path.recover == 0,
		"no button reached an action path"
	)
	T.check(not g:held("Attack") and not g:held("ThrowPrep") and not g:held("Interact"), "nothing held")
end)

T.test("touch: a drag from a button onto another button does not press it", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	path.apply(g:began(1, ATTACK[1], ATTACK[2]))
	path.apply(g:moved(1, PREP[1], PREP[2]))
	path.apply(g:moved(1, INTERACT[1], INTERACT[2]))
	T.check(path.powerPressed == 0 and path.pickUp == 0, "the Attack finger presses nothing else")
	path.apply(g:ended(1))
	T.check(path.throw == 1 and path.throwReleased == 1 and path.powerReleased == 0, "only Attack, once")
end)

T.test("touch: a second finger onto an already-held button does nothing", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	path.apply(g:began(1, ATTACK[1], ATTACK[2]))
	local second = g:began(2, ATTACK[1] + 3, ATTACK[2] + 3)
	T.check(#second == 0, "no second press")
	path.apply(g:moved(2, ATTACK[1] - 40, ATTACK[2] - 40))
	local dx = g:takeAimDelta()
	T.check(dx == 0, "the role-none finger does not aim")
	path.apply(g:ended(2))
	T.check(g:held("Attack") == true, "the first finger still holds it")
	T.check(path.throwReleased == 0, "the extra finger's lift did not release")
	path.apply(g:ended(1))
	T.check(path.throw == 1 and path.throwReleased == 1, "one press, one release")
end)

T.test("touch: only one stick finger and one aim finger; extras are ignored", function()
	local g = TouchGestures.new(layout())
	g:began(1, STICK[1], STICK[2])
	g:began(2, STICK[1] + 30, STICK[2])
	g:moved(2, STICK[1] + 200, STICK[2])
	local x = g:move()
	T.check(near(x, 0), "the second stick-zone finger does not steer")
	g:began(3, AIM[1], AIM[2])
	g:began(4, AIM[1] + 10, AIM[2])
	g:moved(4, AIM[1] + 80, AIM[2])
	local dx = g:takeAimDelta()
	T.check(near(dx, 0), "the second aim-zone finger does not aim")
	g:moved(3, AIM[1] + 9, AIM[2])
	dx = g:takeAimDelta()
	T.check(near(dx, 9), "the first aim finger does")
end)

T.test("touch: unknown ids and a repeated began are ignored", function()
	local g = TouchGestures.new(layout())
	T.check(#g:moved(99, 10, 10) == 0 and #g:ended(99) == 0, "unknown ids emit nothing")
	local dx = g:takeAimDelta()
	T.check(dx == 0, "an unknown move added nothing")
	T.check(#g:began(1, ATTACK[1], ATTACK[2]) == 1, "first began presses")
	T.check(#g:began(1, ATTACK[1], ATTACK[2]) == 0, "a duplicate began for a live id is ignored")
	T.check(#g:began(1, PREP[1], PREP[2]) == 0, "even at another place")
	T.check(not g:held("ThrowPrep"), "the duplicate did not move the role")
	T.check(count(g:ended(1), "release", "Attack") == 1, "one release")
end)

T.test("touch: disabled Recover falls through to the zone; Shove is enabled by default", function()
	local g = TouchGestures.new(layout())
	g:setEnabled("Recover", false)
	T.check(#g:began(1, RECOVER[1], RECOVER[2]) == 0, "disabled Recover does not press")
	g:moved(1, RECOVER[1] + 25, RECOVER[2])
	local dx = g:takeAimDelta()
	T.check(near(dx, 25), "the touch fell through to the aim zone")
	g:ended(1)
	T.check(count(g:began(2, SHOVE[1], SHOVE[2]), "press", "Shove") == 1, "a touch on Shove presses Shove")
	T.check(g:held("Shove"), "Shove held while down")
	g:ended(2)
	T.check(not g:held("Shove"), "Shove released")
	-- A finger that began elsewhere and slides onto Shove presses nothing.
	g:began(4, AIM[1], AIM[2])
	T.check(
		count(g:moved(4, SHOVE[1], SHOVE[2]), "press", "Shove") == 0 and not g:held("Shove"),
		"a finger that began elsewhere does not press Shove"
	)
	g:ended(4)
	g:setEnabled("Recover", true)
	T.check(count(g:began(3, RECOVER[1], RECOVER[2]), "press", "Recover") == 1, "enabled Recover presses")
	g:ended(3)
end)

T.test("touch: a button disabled while held still releases once", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	g:began(1, RECOVER[1], RECOVER[2])
	T.check(path.recover == 0, "sanity")
	g:setEnabled("Recover", false)
	local up = g:ended(1)
	T.check(count(up, "release", "Recover") == 1, "the held button still releases")
	T.check(#g:ended(1) == 0, "once")
	local h = TouchGestures.new(layout())
	h:began(2, ATTACK[1], ATTACK[2])
	h:setEnabled("Attack", false)
	T.check(count(h:ended(2), "release", "Attack") == 1, "Attack disabled mid-hold releases once")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Cancellation, layout

T.test("touch: cancelAll releases each held button exactly once, zeroes stick and aim, later ends emit nothing", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	g:began(1, STICK[1], STICK[2])
	g:moved(1, STICK[1] + 60, STICK[2])
	path.apply(g:began(2, ATTACK[1], ATTACK[2]))
	path.apply(g:began(3, PREP[1], PREP[2]))
	g:moved(2, ATTACK[1] - 20, ATTACK[2])
	g:began(4, AIM[1], AIM[2])
	g:moved(4, AIM[1] + 15, AIM[2])
	local cancel = g:cancelAll()
	T.check(#cancel == 2, "two held buttons release")
	T.check(count(cancel, "release", "Attack") == 1 and count(cancel, "release", "ThrowPrep") == 1, "once each")
	path.apply(cancel)
	local mx, my = g:move()
	local dx, dy = g:takeAimDelta()
	T.check(mx == 0 and my == 0 and dx == 0 and dy == 0, "stick and aim delta are zero")
	T.check(not g:sprinting() and not g:held("Attack") and not g:held("ThrowPrep"), "nothing held or sprinting")
	for id = 1, 4 do
		T.check(#g:ended(id) == 0, "ended after cancel emits nothing for id " .. id)
		T.check(#g:moved(id, 400, 100) == 0, "moved after cancel emits nothing for id " .. id)
	end
	dx = g:takeAimDelta()
	T.check(dx == 0, "stale moves added no aim")
	T.check(path.throwReleased == 1 and path.powerReleased == 1 and #g:cancelAll() == 0, "a second cancel is empty")
end)

T.test("touch: setLayout (screen resize) with a finger down resets, then new touches use the new layout", function()
	local g = TouchGestures.new(layout())
	g:began(1, ATTACK[1], ATTACK[2])
	g:began(2, STICK[1], STICK[2])
	local resized = layout()
	resized.stickZone = { x = 0, y = 100, w = 380, h = 250 }
	resized.buttons.Attack = { x = 600, y = 200, w = 80, h = 80 }
	-- Phase 6 follow-up: a layout without `viewport` counts as changed geometry, so held fingers are reset (the roles are
	-- NOT kept any more: a finger's role belongs to the geometry it began on).
	local ev = g:setLayout(resized)
	T.check(#ev == 1 and count(ev, "release", "Attack") == 1, "the held Attack released once by the reset")
	T.check(g:held("Attack") == false, "not held after the reset")
	T.check(#g:moved(1, ATTACK[1] - 10, ATTACK[2]) == 0 and #g:ended(1) == 0, "the old Attack finger is ignored")
	T.check(near((g:move()), 0), "the stick finger was forgotten")
	T.check(#g:began(3, ATTACK[1], ATTACK[2]) == 0, "the old Attack spot is no longer a button")
	T.check(count(g:began(4, 640, 240), "press", "Attack") == 1, "the new spot is")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Action path simulation

T.test("touch action path: overlapping gesture sequences reach each handler exactly once", function()
	local g = TouchGestures.new(layout())
	local path = newPath()

	-- 1. move + aim, nothing else
	g:began(1, STICK[1], STICK[2])
	g:began(2, AIM[1], AIM[2])
	g:moved(1, STICK[1], STICK[2] - 50)
	g:moved(2, AIM[1] + 40, AIM[2])
	-- 2. tap Attack while moving and aiming (quick cut)
	path.apply(g:began(3, ATTACK[1], ATTACK[2]))
	path.apply(g:ended(3))
	T.check(path.throw == 1 and path.throwReleased == 1, "tap: one press, one release")
	-- 3. hold Attack (committed cut) and aim with that finger, left thumb still moving
	path.apply(g:began(4, ATTACK[1], ATTACK[2]))
	g:moved(4, ATTACK[1] - 60, ATTACK[2] - 20)
	g:moved(1, STICK[1] + 20, STICK[2] - 40)
	T.check(path.throw == 2 and path.throwReleased == 1, "hold pressed, not yet released")
	path.apply(g:ended(4))
	T.check(path.throw == 2 and path.throwReleased == 2, "hold released once on lift")
	-- 4. set-power throw: ThrowPrep press, aim, release; adjust with the aim zone; Attack throws once
	path.apply(g:began(5, PREP[1], PREP[2]))
	g:moved(5, PREP[1] - 15, PREP[2] - 25)
	path.apply(g:ended(5))
	g:moved(2, AIM[1] + 70, AIM[2] + 10)
	path.apply(g:began(6, ATTACK[1], ATTACK[2]))
	path.apply(g:ended(6))
	T.check(path.powerPressed == 1 and path.powerReleased == 1, "power once")
	T.check(path.throw == 3 and path.throwReleased == 3, "the throw press/release once")
	-- 5. contextual recovery and pickup
	path.apply(g:began(7, RECOVER[1], RECOVER[2]))
	path.apply(g:ended(7))
	path.apply(g:began(8, INTERACT[1], INTERACT[2]))
	path.apply(g:ended(8))
	T.check(path.recover == 1 and path.pickUp == 1, "recover and pickup once")
	-- 6. cancel mid-hold (focus loss), then late lifts, then switch back and use again
	path.apply(g:began(9, ATTACK[1], ATTACK[2]))
	path.apply(g:began(10, PREP[1], PREP[2]))
	path.apply(g:cancelAll())
	T.check(path.throw == 4 and path.throwReleased == 4, "cancel released the held Attack once")
	T.check(path.powerPressed == 2 and path.powerReleased == 2, "cancel released the held ThrowPrep once")
	for id = 1, 10 do
		path.apply(g:ended(id))
	end
	T.check(path.throwReleased == 4 and path.powerReleased == 2, "late lifts after the cancel emit nothing")
	T.check(near((g:move()), 0) and not g:sprinting(), "no stuck movement")
	-- Switch back to touch: fresh ids work normally.
	path.apply(g:began(11, ATTACK[1], ATTACK[2]))
	path.apply(g:ended(11))
	T.check(path.throw == 5 and path.throwReleased == 5, "the first tap after switching back works once")
	T.check(path.pickUp == 1 and path.recover == 1, "no stray pickup or recovery")
	-- Press/release balance for the paired buttons.
	T.check(path.throw == path.throwReleased and path.powerPressed == path.powerReleased, "every press has exactly one release")
end)

T.test("touch action path: reused touch ids after a cancel are fresh fingers", function()
	local g = TouchGestures.new(layout())
	local path = newPath()
	path.apply(g:began(1, ATTACK[1], ATTACK[2]))
	path.apply(g:cancelAll())
	-- The engine may hand the same id back for a new touch.
	path.apply(g:began(1, ATTACK[1], ATTACK[2]))
	T.check(path.throw == 2 and path.throwReleased == 1, "the reused id is a new press")
	path.apply(g:ended(1))
	T.check(path.throw == 2 and path.throwReleased == 2, "and a new release")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Production layouts (Phase 6 follow-up: responsive layout) and the resize reset

local function center(r: TouchGestures.Rect): (number, number)
	return r.x + r.w / 2, r.y + r.h / 2
end

local function portrait(): TouchGestures.Layout
	return TouchLayout.compute(Tuning.Touch, 390, 844, nil)
end

local function landscape(): TouchGestures.Layout
	return TouchLayout.compute(Tuning.Touch, 844, 390, nil)
end

-- A point in the middle of the stick zone and one in the aim zone's free strip above the arc.
local function stickPoint(L: TouchGestures.Layout): (number, number)
	return L.stickZone.x + L.stickZone.w / 2, L.stickZone.y + L.stickZone.h / 2
end

local function aimPoint(L: TouchGestures.Layout): (number, number)
	return L.aimZone.x + L.aimZone.w / 2, L.aimZone.y + 20
end

T.test("touch portrait layout: movement and aim work together", function()
	local L = portrait()
	local g = TouchGestures.new(L)
	local sx, sy = stickPoint(L)
	local ax, ay = aimPoint(L)
	T.check(#g:began(1, sx, sy) == 0 and #g:began(2, ax, ay) == 0, "stick and aim fingers emit nothing")
	g:moved(1, sx, sy - L.stickRadius)
	g:moved(2, ax + 25, ay + 10)
	local mx, my = g:move()
	local dx, dy = g:takeAimDelta()
	T.check(near(mx, 0) and near(my, 1), "full push up is forward")
	T.check(near(dx, 25) and near(dy, 10), "aim deltas while moving")
end)

T.test("touch portrait layout: held Attack drags to aim and releases once", function()
	local L = portrait()
	local g = TouchGestures.new(L)
	local path = newPath()
	local cx, cy = center(L.buttons.Attack)
	path.apply(g:began(1, cx, cy))
	g:moved(1, cx - 40, cy - 30)
	local dx, dy = g:takeAimDelta()
	T.check(near(dx, -40) and near(dy, -30), "drag aims")
	path.apply(g:ended(1))
	T.check(path.throw == 1 and path.throwReleased == 1, "one press, one release")
end)

T.test("touch portrait layout: ThrowPrep held, then Attack press throws once", function()
	local L = portrait()
	local g = TouchGestures.new(L)
	local path = newPath()
	local px, py = center(L.buttons.ThrowPrep)
	local ax, ay = center(L.buttons.Attack)
	path.apply(g:began(1, px, py))
	path.apply(g:began(2, ax, ay))
	T.check(path.powerPressed == 1 and path.throw == 1, "both pressed once while Power is held")
	path.apply(g:ended(2))
	path.apply(g:ended(1))
	T.check(path.throwReleased == 1 and path.powerReleased == 1, "each released once")
end)

T.test("touch resize: portrait to landscape mid-gesture resets once, before the release, and drops old fingers", function()
	local P, Ls = portrait(), landscape()
	local g = TouchGestures.new(P)
	local path = newPath()
	local sx, sy = stickPoint(P)
	local ax, ay = center(P.buttons.Attack)
	g:began(1, sx, sy)
	g:moved(1, sx + P.stickRadius, sy)
	path.apply(g:began(2, ax, ay))
	local order: { string } = {}
	local beforeCalls = 0
	local events = g:setLayout(Ls, function()
		beforeCalls += 1
		table.insert(order, "before:throwReleased=" .. path.throwReleased)
	end)
	T.check(beforeCalls == 1, "beforeReset called exactly once")
	T.check(order[1] == "before:throwReleased=0", "beforeReset ran before the release was applied")
	T.check(#events == 1 and count(events, "release", "Attack") == 1, "Attack releases exactly once")
	path.apply(events)
	T.check(path.throw == 1 and path.throwReleased == 1, "press/release balanced")
	local mx, my = g:move()
	T.check(mx == 0 and my == 0 and not g:sprinting() and not g:held("Attack"), "stick zeroed, nothing held")
	T.check(#g:moved(2, ax - 30, ay) == 0 and #g:ended(2) == 0, "old Attack finger is ignored")
	T.check(#g:moved(1, sx, sy - 80) == 0 and #g:ended(1) == 0, "old stick finger is ignored")
	local dx, dy = g:takeAimDelta()
	T.check(dx == 0 and dy == 0, "no aim from stale fingers")
	T.check(path.throwReleased == 1, "no extra release later")
	-- A new touch hits the NEW layout.
	local nx, ny = center(Ls.buttons.Attack)
	T.check(count(g:began(3, nx, ny), "press", "Attack") == 1, "new Attack spot presses")
	g:ended(3)
	local ox, oy = center(P.buttons.ThrowPrep)
	local hits = g:began(4, ox, oy)
	T.check(count(hits, "press", "ThrowPrep") == 0, "the portrait Power spot is no longer a button")
end)

T.test("touch resize: identical geometry while held does nothing; nothing held never calls beforeReset", function()
	local P = portrait()
	local g = TouchGestures.new(P)
	local ax, ay = center(P.buttons.Attack)
	g:began(1, ax, ay)
	local calls = 0
	local ev = g:setLayout(portrait(), function()
		calls += 1
	end)
	T.check(#ev == 0 and calls == 0, "same geometry: no reset, no callback")
	T.check(g:held("Attack"), "still held")
	T.check(count(g:ended(1), "release", "Attack") == 1, "the finger still releases normally")
	local ev2 = g:setLayout(landscape(), function()
		calls += 1
	end)
	T.check(#ev2 == 0 and calls == 0, "nothing held: adopted without beforeReset")
	local nx, ny = center(landscape().buttons.Attack)
	T.check(count(g:began(2, nx, ny), "press", "Attack") == 1, "the new layout is live")
end)

T.test("touch resize: cancelAll after a reset produces no duplicate releases", function()
	local P = portrait()
	local g = TouchGestures.new(P)
	local path = newPath()
	local ax, ay = center(P.buttons.Attack)
	local px, py = center(P.buttons.ThrowPrep)
	path.apply(g:began(1, ax, ay))
	path.apply(g:began(2, px, py))
	path.apply(g:setLayout(landscape()))
	T.check(path.throwReleased == 1 and path.powerReleased == 1, "reset released each once")
	path.apply(g:cancelAll())
	path.apply(g:ended(1))
	path.apply(g:ended(2))
	T.check(path.throwReleased == 1 and path.powerReleased == 1, "no duplicates after cancelAll or late lifts")
end)
