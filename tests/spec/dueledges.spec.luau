--!strict
-- Pass 4 Phase 2 follow-up: a cancel beats queued input. The client's per-step edge decision (DuelEdges) drives the
-- real hand logic (DuelItems.stepHand) here, with the same queue the client keeps (pending edges + cancelPending).

local Tuning = require(Shared.Tuning)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)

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

-- ---------------------------------------------------------------------------------------------------------
-- Pass 4 Phase 4: the cut cue and the item impact cue (pure helpers the views draw from)

local function input(phase: string, kind: string?, pressTime: number, time: number, elapsed: number, duration: number): DuelEdges.CueInput
	return { phase = phase, kind = kind, pressTime = pressTime, time = time, drawElapsed = elapsed, drawDuration = duration }
end

T.test("dueledges: swingCue reads every phase and kind from the swing state", function()
	local committed = Tuning.Swing.Committed
	local quick = Tuning.Swing.Quick
	T.check(DuelEdges.swingCue(input("Idle", nil, 0, 0, 0, 0)).phase == "Idle", "idle")
	local undecided = DuelEdges.swingCue(input("Held", nil, Tuning.Swing.HoldThreshold / 2, 0, 0.05, committed.Windup))
	T.check(undecided.kind == nil and math.abs(undecided.progress - 0.5) < 1e-6, "an undecided press fills toward the hold threshold")
	local full = DuelEdges.swingCue(input("Held", "Committed", 0.5, 0, committed.Windup, committed.Windup))
	T.check(full.kind == "Committed" and full.progress == 1, "a committed draw at full is 1")
	local half = DuelEdges.swingCue(input("Windup", "Quick", 0, 0, quick.Windup / 2, quick.Windup))
	T.check(math.abs(half.progress - 0.5) < 1e-6, "a quick windup is half drawn")
	local active = DuelEdges.swingCue(input("Active", "Committed", 0, committed.Active / 4, 0, 0))
	T.check(active.phase == "Active" and math.abs(active.progress - 0.25) < 1e-6, "active progress")
	local recovery = DuelEdges.swingCue(input("Recovery", "Quick", 0, quick.Recovery * 0.75, 0, 0))
	T.check(recovery.phase == "Recovery" and math.abs(recovery.progress - 0.75) < 1e-6, "recovery progress")
	local reused = DuelEdges.swingCue(input("Idle", nil, 0, 0, 0, 0), recovery)
	T.check(reused == recovery and reused.phase == "Idle" and reused.kind == nil and reused.progress == 0, "out is reused and reset")
end)

T.test("dueledges: cueStyle tells windup, cut, recovery, quick and committed apart", function()
	local function style(phase: string, kind: string?, progress: number): DuelEdges.Style
		return DuelEdges.cueStyle({ phase = phase, kind = kind, progress = progress })
	end
	T.check(style("Idle", nil, 0).word == "" and style("Idle", nil, 0).opacity == 0, "free: no word, no overlay")
	T.check(style("Held", "Quick", 0.5).word == "WINDUP" and style("Windup", "Committed", 1).word == "WINDUP", "windup word")
	T.check(
		style("Active", "Quick", 0.5).word == "CUTTING" and style("Recovery", "Quick", 0.5).word == "RECOVERING",
		"cut and recovery words"
	)
	T.check(style("Active", "Quick", 0).glow and not style("Recovery", "Quick", 0.2).glow, "the edge glows only while cutting")
	T.check(not style("Held", "Committed", 1).glow, "a draw does not glow")
	local weak, strong = style("Held", "Committed", 0.1), style("Held", "Committed", 1)
	T.check(
		strong.preview > weak.preview and strong.previewWidth > weak.previewWidth and strong.opacity > weak.opacity,
		"the telegraph grows with the draw"
	)
	T.check(strong.pulse and not weak.pulse, "a full committed draw pulses")
	local q, c = style("Held", "Quick", 1), style("Held", "Committed", 1)
	T.check(c.previewWidth > q.previewWidth and c.color[1] == 255 and c.color[2] < q.color[2], "committed: heavier and redder than quick")
	T.check(style("Active", "Committed", 0.5).width > style("Active", "Quick", 0.5).width, "committed edge is wider")
	local early, late = style("Recovery", "Quick", 0.2), style("Recovery", "Quick", 1)
	T.check(early.opacity > 0.3 and late.opacity < 0.01, "the spent blade is shown, then fades out at the end of recovery")
	T.check(early.color[1] < 130 and early.color[3] < 130, "spent is grey")
	T.check(
		DuelEdges.cueReady("Recovery", "Idle")
			and not DuelEdges.cueReady("Windup", "Idle")
			and not DuelEdges.cueReady("Recovery", "Recovery"),
		"ready is the Recovery to Idle step"
	)
end)

T.test("dueledges: item impacts show once per rising serial; a first sighting and a reset show nothing", function()
	local point = Vector3.new(1, 2, 3)
	local function impact(serial: number, target: number, region: string?): DuelEdges.ImpactInfo
		return { serial = serial, target = target, assignment = target * 100, region = region, point = point, speed = 20 }
	end
	local seen, shown = DuelEdges.impactStep(nil, impact(7, 1, "Head"))
	T.check(seen == 7 and shown == nil, "a first sighting only records the serial")
	seen, shown = DuelEdges.impactStep(seen, impact(7, 1, "Head"))
	T.check(seen == 7 and shown == nil, "the same serial shows nothing")
	seen, shown = DuelEdges.impactStep(seen, impact(8, 2, "Torso"))
	T.check(seen == 8 and shown ~= nil and shown.target == 2, "a new serial shows once")
	seen, shown = DuelEdges.impactStep(seen, nil)
	T.check(seen == 8 and shown == nil, "no impact keeps the record")
	seen, shown = DuelEdges.impactStep(seen, impact(1, 0, nil))
	T.check(seen == 8 and shown == nil, "a lower serial (an older snapshot) shows nothing and never lowers the record")
	seen, shown = DuelEdges.impactStep(seen, impact(9, 0, nil))
	T.check(seen == 9 and shown ~= nil, "and the next new serial shows")
	local none, nothing = DuelEdges.impactStep(nil, nil)
	T.check(none == 0 and nothing == nil, "an item seen with no impact yet records 0")
	local first, firstShown = DuelEdges.impactStep(none, impact(1, 2, "Head"))
	T.check(first == 1 and firstShown ~= nil, "so its first impact shows")
end)

T.test("dueledges: a fighter flash needs the impact's assignment to match the slot's current one", function()
	local function hit(target: number, assignment: number): DuelEdges.ImpactInfo
		return { serial = 1, target = target, assignment = assignment, region = "Head", point = Vector3.zero, speed = 20 }
	end
	T.check(DuelEdges.impactAttributed(hit(2, 77), 77), "same assignment: attributed")
	T.check(not DuelEdges.impactAttributed(hit(2, 77), 78), "a replacement in the slot: not attributed")
	T.check(not DuelEdges.impactAttributed(hit(2, 77), nil), "no fighter in the slot: not attributed")
	T.check(not DuelEdges.impactAttributed(hit(0, 0), 0), "an arena impact never flashes")
	T.check(not DuelEdges.impactAttributed(hit(2, 0), 0), "assignment 0 never attributes, even against 0")
end)

T.test("dueledges: impact labels and strength", function()
	T.check(DuelEdges.impactLabel("Rock", 1, "Head") == "ROCK \u{2192} HEAD", "rock to head")
	T.check(DuelEdges.impactLabel("Rock", 2, "LeftArm") == "ROCK \u{2192} LEFT ARM", "region words are spaced")
	T.check(DuelEdges.impactLabel("Rock", 0, nil) == nil and DuelEdges.impactLabel("Rock", 0, "Head") == nil, "the arena has no label")
	T.check(DuelEdges.impactStrength(0) == 0.3 and DuelEdges.impactStrength(1000) == 1, "strength is clamped 0.3..1")
	T.check(DuelEdges.impactStrength(15) > DuelEdges.impactStrength(5), "a harder hit is stronger")
end)

-- ---------------------------------------------------------------------------------------------------------
-- Phase 7: the release is the commitment point; only a preparation still Held can be called off

local function buildFor(phase: string, extra: { [string]: any }): (DuelNet.Actions?, boolean)
	local fields: any = {
		pendingDown = false,
		pendingUp = false,
		pendingThrow = false,
		pendingPickup = 0,
		cancelPending = false,
		powerKeyDown = false,
		handMode = "Idle",
		held = 1,
		swingPhase = phase,
	}
	for key, value in extra do
		fields[key] = value
	end
	return DuelEdges.build(fields)
end

T.test("dueledges: build sends swingCancel for a pending feint or cancel only while the swing is Held", function()
	for _, phase in { "Idle", "Held", "Windup", "Active", "Recovery" } do
		local feint = buildFor(phase, { pendingFeint = true })
		local cancel = buildFor(phase, { cancelPending = true })
		local both = buildFor(phase, { pendingFeint = true, cancelPending = true })
		local expected = phase == "Held"
		T.check((feint ~= nil and feint.swingCancel == true) == expected, phase .. ": pendingFeint -> swingCancel " .. tostring(expected))
		T.check(
			(cancel ~= nil and cancel.swingCancel == true) == expected,
			phase .. ": focus loss / cursor free -> swingCancel " .. tostring(expected)
		)
		T.check((both ~= nil and both.swingCancel == true) == expected, phase .. ": both -> swingCancel " .. tostring(expected))
	end
	local none = buildFor("Held", {})
	T.check(none == nil, "Held with nothing pending sends nothing")
	-- A feint is not a cancel of the hand: it does not consume anything or cancel a power.
	local actions, cancel = buildFor("Held", { pendingFeint = true })
	T.check(
		actions ~= nil and not actions.powerDown and not actions.powerUp and not actions.throw and cancel == false,
		"feint touches only the swing"
	)
	-- The release still goes with a feint in one record (it wins on the server).
	local both, _ = buildFor("Held", { pendingFeint = true, pendingPrimaryUp = true })
	T.check(both ~= nil and both.primaryUp == true and both.swingCancel == true, "release and feint travel together")
	-- A cancel (focus) still beats the queued release.
	local focus, _ = buildFor("Held", { cancelPending = true, pendingPrimaryUp = true })
	T.check(focus ~= nil and focus.primaryUp == false and focus.swingCancel == true, "focus loss drops the release")
end)

local SWORD_DEF = Pickups.defs()[1]

local function cutSim(): (DuelNet.Hand, Swing.Swing)
	local hand = DuelItems.newHand()
	hand.held = 1
	return hand, Swing.new(nil)
end

local function recordOf(actions: DuelNet.Actions?): DuelEdges.Record
	return {
		tick = DuelNet.quantize(NONE, false, FORWARD, 0, false, actions),
		dt = STEP,
		onFeet = true,
		waist = Swing.waist(Vector3.new(0, 0, 20), 0, 0),
	}
end

local function advance(hand: DuelNet.Hand, cut: Swing.Swing, count: number)
	for _ = 1, count do
		DuelEdges.stepFighter(hand, cut, recordOf(nil))
	end
end

T.test("dueledges: stepFighter feints only a Held swing; the bit is ignored in Windup, Active and Recovery", function()
	T.check(SWORD_DEF ~= nil and SWORD_DEF.id == "Sword", "setup: item 1 is the sword")
	-- Held (tap-length and committed): the bit calls it off into a feint recovery with no cut.
	for _, drawFor in { 3, 70 } do
		local hand, cut = cutSim()
		DuelEdges.stepFighter(hand, cut, recordOf({ throw = true }))
		advance(hand, cut, drawFor)
		T.check(cut.phase == "Held", "setup: Held after " .. drawFor)
		DuelEdges.stepFighter(hand, cut, recordOf({ swingCancel = true }))
		T.check(cut.phase == "Recovery" and not cut.locked and cut.swings == 0 and cut.feints == 1, "Held " .. drawFor .. ": feinted")
		-- Another bit in the feint recovery does nothing (no second feint, no cancel to Idle).
		DuelEdges.stepFighter(hand, cut, recordOf({ swingCancel = true }))
		T.check(cut.phase == "Recovery" and cut.feints == 1 and cut.cancels == 1, "a second bit in the feint recovery is ignored")
		advance(hand, cut, math.ceil(Tuning.Swing.FeintRecovery / STEP) + 2)
		T.check(cut.phase == "Idle", "the feint recovery ends in Idle")
	end
	-- After the release: Windup, Active, Recovery ignore the bit and the cut runs once.
	for _, drawFor in { 3, 70 } do
		for _, target in { "Windup", "Active", "Recovery" } do
			if drawFor == 70 and target == "Windup" then
				continue -- a full draw released goes straight to Active
			end
			local hand, cut = cutSim()
			DuelEdges.stepFighter(hand, cut, recordOf({ throw = true }))
			advance(hand, cut, drawFor)
			DuelEdges.stepFighter(hand, cut, recordOf({ primaryUp = true }))
			local guard = 0
			while cut.phase ~= target and guard < 300 do
				advance(hand, cut, 1)
				guard += 1
			end
			T.check(cut.phase == target, "setup: " .. target)
			local before = { cut.phase, cut.time, cut.locked }
			DuelEdges.stepFighter(hand, cut, recordOf({ swingCancel = true }))
			T.check(
				cut.phase ~= "Idle" and cut.cancels == 0 and cut.feints == 0,
				target .. " (" .. drawFor .. "): the bit does not end the cut"
			)
			T.check(cut.locked == before[3] or target == "Windup", target .. ": lock unchanged")
			advance(hand, cut, 120)
			T.check(cut.phase == "Idle" and cut.swings == 1, target .. ": the cut ran once to Idle")
		end
	end
end)

T.test("dueledges: a release and a feint in one record: the release wins and the cut goes; a feint with no cut starts nothing", function()
	local hand, cut = cutSim()
	DuelEdges.stepFighter(hand, cut, recordOf({ throw = true }))
	advance(hand, cut, 4)
	DuelEdges.stepFighter(hand, cut, recordOf({ primaryUp = true, swingCancel = true }))
	T.check(cut.phase == "Windup" and cut.kind == "Quick" and cut.feints == 0, "release then bit: windup, no feint")
	advance(hand, cut, 80)
	T.check(cut.phase == "Idle" and cut.swings == 1, "the cut went")
	-- press and feint in the very same record: begin, then the bit calls it off at once.
	local hand2, cut2 = cutSim()
	DuelEdges.stepFighter(hand2, cut2, recordOf({ throw = true, swingCancel = true }))
	T.check(cut2.phase == "Recovery" and not cut2.locked and cut2.swings == 0, "press + bit in one record: begins and is called off")
	-- a bit with nothing pending changes nothing
	local hand3, cut3 = cutSim()
	DuelEdges.stepFighter(hand3, cut3, recordOf({ swingCancel = true }))
	T.check(cut3.phase == "Idle" and cut3.cancels == 0, "a bit with no swing does nothing")
end)

T.test("dueledges: swingCue measures a feint's recovery against FeintRecovery", function()
	local half = Tuning.Swing.FeintRecovery / 2
	local feint = DuelEdges.swingCue({
		phase = "Recovery",
		kind = "Committed",
		pressTime = 0,
		time = half,
		drawElapsed = 0,
		drawDuration = 0,
		locked = false,
	})
	T.check(math.abs(feint.progress - 0.5) < 1e-9, "a feint half through: " .. feint.progress)
	local cutRecovery = DuelEdges.swingCue({
		phase = "Recovery",
		kind = "Committed",
		pressTime = 0,
		time = half,
		drawElapsed = 0,
		drawDuration = 0,
		locked = true,
	})
	T.check(math.abs(cutRecovery.progress - half / Tuning.Swing.Committed.Recovery) < 1e-9, "a committed cut's recovery is longer")
	local unknown =
		DuelEdges.swingCue({ phase = "Recovery", kind = "Committed", pressTime = 0, time = half, drawElapsed = 0, drawDuration = 0 })
	T.check(math.abs(unknown.progress - cutRecovery.progress) < 1e-9, "no lock flag counts as a cut")
end)
