--!strict
-- Pass 4 Phase 2 follow-up: a cancel beats queued input. The client's per-step edge decision (DuelEdges) drives the
-- real hand logic (DuelItems.stepHand) here, with the same queue the client keeps (pending edges + cancelPending).

local Tuning = require(Shared.Tuning)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local Pickups = require(Shared.Pickups)

local STEP = 1 / Tuning.Simulation.StepRate
local ROCK = 2
local FORWARD = Vector3.new(0, 0, -1)
local NONE = Vector3.new(0, 0, 0)

-- The client's input queue and hand, mirroring Duel.luau: handlers set the queue, step() builds one record.
type Sim = {
	hand: DuelNet.Hand,
	pendingDown: boolean,
	pendingUp: boolean,
	pendingThrow: boolean,
	pendingPickup: number,
	cancelPending: boolean,
	powerKeyDown: boolean,
	thrown: number, -- throws that left the hand
	records: { DuelNet.Tick },
}

local function newSim(held: number): Sim
	local hand = DuelItems.newHand()
	hand.held = held
	return {
		hand = hand,
		pendingDown = false,
		pendingUp = false,
		pendingThrow = false,
		pendingPickup = 0,
		cancelPending = false,
		powerKeyDown = false,
		thrown = 0,
		records = {},
	}
end

local function rightDown(s: Sim)
	s.powerKeyDown = true
	s.pendingDown = true
end

local function rightUp(s: Sim)
	s.powerKeyDown = false
	s.pendingUp = true
end

local function leftClick(s: Sim)
	s.pendingThrow = true
end

-- The new handlers (cursor freed and focus lost): clear the queued edges and ask for a cancel.
local function freeCursor(s: Sim)
	s.pendingDown, s.pendingUp, s.pendingThrow = false, false, false
	s.powerKeyDown = false
	s.cancelPending = true
end

local function loseFocus(s: Sim)
	s.pendingDown, s.pendingUp, s.pendingThrow, s.pendingPickup = false, false, false, 0
	s.powerKeyDown = false
	s.cancelPending = true
end

-- The OLD handler: the cursor toggle only set cancelPending and left the queued edges in place.
local function freeCursorOld(s: Sim)
	s.cancelPending = true
end

-- One fixed step: build the record from the queue, clear the queue, run the hand.
local function step(s: Sim, builder: ((Sim) -> (DuelNet.Actions?, boolean))?): string
	local actions: DuelNet.Actions?
	local cancel: boolean
	if builder then
		actions, cancel = builder(s)
	else
		actions, cancel = DuelEdges.build({
			pendingDown = s.pendingDown,
			pendingUp = s.pendingUp,
			pendingThrow = s.pendingThrow,
			pendingPickup = s.pendingPickup,
			cancelPending = s.cancelPending,
			powerKeyDown = s.powerKeyDown,
			handMode = s.hand.mode,
			held = s.hand.held,
		})
	end
	s.cancelPending = cancel
	s.pendingDown, s.pendingUp, s.pendingThrow, s.pendingPickup = false, false, false, 0
	local tick = DuelNet.quantize(NONE, false, FORWARD, 0, false, actions)
	table.insert(s.records, tick)
	local def = if s.hand.held ~= 0 then Pickups.defs()[s.hand.held] else nil
	local result = DuelItems.stepHand(s.hand, tick, STEP, s.hand.held ~= 0, true, def)
	if result == "throw" then
		s.thrown += 1
	end
	return result
end

local function run(s: Sim, count: number)
	for _ = 1, count do
		step(s, nil)
	end
end

-- The pre-fix edge decision, kept here only to show the bug (the cancel left the queued throw in the record).
local function oldBuild(s: Sim): (DuelNet.Actions?, boolean)
	local down, up, throw, pickup = s.pendingDown, s.pendingUp, false, s.pendingPickup
	local cancel = s.cancelPending
	if cancel then
		if s.hand.mode == "Charging" then
			up = true
		elseif s.hand.mode == "Set" then
			down = true
			cancel = false
		else
			cancel = false
		end
	end
	if not s.powerKeyDown and s.hand.mode == "Charging" then
		up = true
	end
	if s.pendingThrow and s.hand.held ~= 0 and s.hand.mode ~= "Idle" then
		throw = true
	end
	if down or up or throw or pickup ~= 0 then
		return { powerDown = down, powerUp = up, throw = throw, pickup = pickup }, cancel
	end
	return nil, cancel
end

local function charging(): Sim
	local s = newSim(ROCK)
	rightDown(s)
	run(s, 30)
	T.check(s.hand.mode == "Charging" and s.hand.throwHeld > 0, "setup: charging")
	return s
end

T.test("dueledges: left-click queued while charging, then M before the step: the item stays held", function()
	local s = charging()
	leftClick(s)
	freeCursor(s)
	run(s, 1)
	T.check(s.thrown == 0 and s.hand.held == ROCK, "the item was not thrown")
	T.check(s.hand.mode == "Set", "the first cancel record releases the power")
	local last = s.records[#s.records]
	T.check(not DuelNet.throws(last), "the record carries no throw")
	run(s, 1)
	T.check(s.hand.mode == "Idle" and s.hand.held == ROCK and s.thrown == 0, "the second record cancels; the item is held")
	run(s, 30)
	T.check(s.hand.mode == "Idle" and s.hand.held == ROCK and s.thrown == 0, "it stays held and idle")
end)

T.test("dueledges: the old ordering threw (before) and the new one does not (after)", function()
	local old = charging()
	leftClick(old)
	freeCursorOld(old)
	step(old, oldBuild)
	local oldThrew = old.thrown
	local record = old.records[#old.records]
	T.check(DuelNet.powerUp(record) and DuelNet.throws(record), "old record carried both the power up and the throw")
	T.check(oldThrew == 1 and old.hand.held == 0, "old: the item was thrown")

	local new = charging()
	leftClick(new)
	freeCursor(new)
	run(new, 2)
	T.check(new.thrown == 0 and new.hand.held == ROCK, "new: the item is held")
	print(string.format("[dueledges] bug sequence throws: before=%d after=%d", oldThrew, new.thrown))
end)

T.test("dueledges: a cancel beats a click that arrives after it in the same step", function()
	local s = charging()
	freeCursor(s)
	leftClick(s) -- a late click in the same step as the cancel
	run(s, 2)
	T.check(s.thrown == 0 and s.hand.held == ROCK and s.hand.mode == "Idle", "cancel wins; held and idle")
end)

T.test("dueledges: a charge started and the cursor freed before the next step leaves no hidden charge", function()
	local s = newSim(ROCK)
	rightDown(s)
	freeCursor(s) -- before the step that would have started the charge
	run(s, 30)
	T.check(s.hand.mode == "Idle" and s.hand.throwHeld == 0, "no hidden charge")
	T.check(not s.cancelPending, "the cancel is consumed")
	for _, tick in s.records do
		T.check(not DuelNet.powerDown(tick), "no record starts a charge")
	end
	-- Back in the game: a fresh charge starts at zero.
	rightDown(s)
	step(s, nil)
	T.check(s.hand.mode == "Charging" and s.hand.throwHeld <= STEP + 1e-9, "a fresh charge starts at zero")
end)

T.test("dueledges: a fresh charge after a cancelled one starts at zero", function()
	local s = charging()
	freeCursor(s)
	run(s, 3)
	T.check(s.hand.mode == "Idle", "cancelled")
	rightDown(s)
	step(s, nil)
	T.check(s.hand.mode == "Charging" and s.hand.throwHeld <= STEP + 1e-9, "throwHeld restarted at zero")
	run(s, 10)
	T.check(s.hand.throwHeld > 10 * STEP * 0.99, "and it grows again")
end)

T.test("dueledges: focus loss clears the queue and cancels, from Charging and from Set", function()
	local s = charging()
	leftClick(s)
	loseFocus(s)
	run(s, 3)
	T.check(s.thrown == 0 and s.hand.held == ROCK and s.hand.mode == "Idle", "charging: cancelled, still held")

	local t = charging()
	rightUp(t)
	run(t, 2)
	T.check(t.hand.mode == "Set", "setup: set")
	leftClick(t)
	loseFocus(t)
	run(t, 2)
	T.check(t.thrown == 0 and t.hand.held == ROCK and t.hand.mode == "Idle", "set: cancelled, still held")

	local u = newSim(ROCK)
	rightDown(u)
	loseFocus(u)
	run(u, 5)
	T.check(u.hand.mode == "Idle" and u.hand.throwHeld == 0 and u.thrown == 0, "queued charge dropped on focus loss")
end)

T.test("dueledges: a cancel from Set (queued click and down in the same step as the cancel) never throws", function()
	local s = charging()
	rightUp(s)
	run(s, 2)
	T.check(s.hand.mode == "Set", "setup: set")
	s.cancelPending = true -- cancel queued; a click and a right-down arrive before the step
	leftClick(s)
	rightDown(s)
	run(s, 2)
	T.check(s.thrown == 0 and s.hand.held == ROCK, "item still held")
end)

T.test("dueledges: normal gestures are unchanged (tap, hold, release, throw, cancel)", function()
	-- Tap: down and up in the same step: Charging then Set (the up applies in the same record).
	local tap = newSim(ROCK)
	rightDown(tap)
	rightUp(tap)
	step(tap, nil)
	T.check(tap.hand.mode == "Set", "tap sets the power in one record")

	-- Hold: charges while the key is down.
	local hold = newSim(ROCK)
	rightDown(hold)
	run(hold, 60)
	T.check(hold.hand.mode == "Charging" and hold.hand.throwHeld > 0.4, "hold keeps charging")

	-- Release: the up edge sets it.
	rightUp(hold)
	run(hold, 1)
	T.check(hold.hand.mode == "Set", "release sets the power")
	local setCharge = hold.hand.setCharge
	run(hold, 30)
	T.check(hold.hand.mode == "Set" and hold.hand.setCharge == setCharge, "a set power holds its charge")

	-- Throw from Set.
	leftClick(hold)
	step(hold, nil)
	T.check(hold.thrown == 1 and hold.hand.held == 0 and hold.hand.mode == "Idle", "left-click throws from Set")

	-- Throw from Charging.
	local c = charging()
	leftClick(c)
	step(c, nil)
	T.check(c.thrown == 1 and c.hand.held == 0, "left-click throws from Charging")

	-- A plain click from Idle sends only the primary-down edge (Phase 3: the server decides a cut or a throw); no power
	-- bits, and nothing is thrown.
	local idle = newSim(ROCK)
	leftClick(idle)
	step(idle, nil)
	local plain = idle.records[1]
	T.check(idle.thrown == 0 and #idle.records == 1, "plain click throws nothing")
	T.check(DuelNet.throws(plain) and not DuelNet.powerDown(plain) and not DuelNet.powerUp(plain), "plain click is the primary edge only")

	-- Right-click while Set cancels (down edge), item kept.
	local set = charging()
	rightUp(set)
	run(set, 2)
	rightDown(set)
	step(set, nil)
	T.check(set.hand.mode == "Idle" and set.hand.held == ROCK and set.thrown == 0, "right-click while Set cancels")

	-- A dropped up edge: the key is up while Charging, so the up is sent again.
	local drop = charging()
	drop.powerKeyDown = false
	step(drop, nil)
	T.check(drop.hand.mode == "Set", "stale charging with the key up is released")

	-- Pickup passes through, also during a cancel.
	local pick = newSim(0)
	pick.pendingPickup = ROCK
	pick.cancelPending = true
	local actions, cancel = DuelEdges.build({
		pendingDown = false,
		pendingUp = false,
		pendingThrow = false,
		pendingPickup = pick.pendingPickup,
		cancelPending = pick.cancelPending,
		powerKeyDown = false,
		handMode = "Idle",
		held = 0,
	})
	T.check(actions ~= nil and actions.pickup == ROCK and not cancel, "pickup is kept; the idle cancel is consumed")
end)
