--!strict
-- Pass 4 Phase 7: sword commitment and spacing, end to end. The commitment point is the Attack release (Held -> Windup);
-- before it the preparation can be called off (Throw Prep pressed while Attack is held: a feint), after it the cut runs
-- its normal windows. Covers tap versus hold, a feint on either side of the commitment point, recovery and the next
-- legal action, repeated input, a cut against a throw, delayed and duplicated records, and the cue words.
-- The client side runs the real edge decision (DuelEdges.build and stepFighter); the server side the real DuelSession.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local DuelEdges = require(Shared.DuelEdges)
local DuelSession = require(Shared.DuelSession)
local Pickups = require(Shared.Pickups)
local Swing = require(Shared.Swing)
local SwingCue = require(Shared.SwingCue)

local STEP = 1 / Tuning.Simulation.StepRate
local FRAME = 1 / 60
local NONE = Vector3.new(0, 0, 0)
local NORTH, SOUTH = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1)
local WAIST = Vector3.new(-6.5, 4.5, -3.5)
local SWORD = 1
local world = World.fromLayout(Tuning.Arena.Boxes)
local QUICK, COMMITTED = Tuning.Swing.Quick, Tuning.Swing.Committed

local function steps(seconds: number): number
	return math.floor(seconds / STEP + 0.5)
end

local function near(value: number, expected: number, tolerance: number): boolean
	return math.abs(value - expected) <= tolerance
end

-- ---------------------------------------------------------------------------------------------------------
-- The client: the queue Duel.luau keeps, the real edge decision, the shared record step

type Sim = {
	hand: DuelNet.Hand,
	cut: Swing.Swing,
	pendingDown: boolean,
	pendingUp: boolean,
	pendingThrow: boolean,
	pendingPrimaryUp: boolean,
	pendingFeint: boolean,
	cancelPending: boolean,
	powerKeyDown: boolean,
	ticks: { DuelNet.Tick },
}

local function newSim(): Sim
	local hand = DuelItems.newHand()
	hand.held = SWORD
	local cut = Swing.new(nil)
	cut:setLimits(1, true, true)
	return {
		hand = hand,
		cut = cut,
		pendingDown = false,
		pendingUp = false,
		pendingThrow = false,
		pendingPrimaryUp = false,
		pendingFeint = false,
		cancelPending = false,
		powerKeyDown = false,
		ticks = {},
	}
end

local function simStep(sim: Sim): DuelNet.Tick
	local actions: DuelNet.Actions?
	actions, sim.cancelPending = DuelEdges.build({
		pendingDown = sim.pendingDown,
		pendingUp = sim.pendingUp,
		pendingThrow = sim.pendingThrow,
		pendingPickup = 0,
		cancelPending = sim.cancelPending,
		powerKeyDown = sim.powerKeyDown,
		handMode = sim.hand.mode,
		held = sim.hand.held,
		pendingPrimaryUp = sim.pendingPrimaryUp,
		pendingFeint = sim.pendingFeint,
		swingPhase = sim.cut.phase,
	})
	sim.pendingDown, sim.pendingUp, sim.pendingThrow, sim.pendingPrimaryUp, sim.pendingFeint = false, false, false, false, false
	local tick = DuelNet.quantize(NONE, false, NORTH, 0.2, false, actions)
	table.insert(sim.ticks, tick)
	DuelEdges.stepFighter(sim.hand, sim.cut, { tick = tick, dt = STEP, onFeet = true, waist = WAIST })
	return tick
end

local function simRun(sim: Sim, count: number)
	for _ = 1, count do
		simStep(sim)
	end
end

-- Steps until the cut leaves `phase` (at most `limit`); returns how many it took.
local function stepsIn(sim: Sim, phase: string, limit: number): number
	local n = 0
	while sim.cut.phase == phase and n < limit do
		simStep(sim)
		n += 1
	end
	return n
end

local function press(sim: Sim)
	sim.pendingThrow = true
	simStep(sim)
end

-- What Duel.onPowerPressed does (mouse RMB and touch POWER share it): the outcome is decided at callback time from the
-- cut's phase and whether the Attack release is already queued. Returns the outcome.
local function throwPrepPressed(sim: Sim): DuelEdges.ThrowPrepOutcome
	sim.powerKeyDown = true
	local outcome = DuelEdges.throwPrepPress(sim.cut.phase, sim.pendingPrimaryUp)
	if outcome == "feint" then
		sim.pendingFeint = true
	elseif outcome == "charge" then
		sim.pendingDown = true
	end
	return outcome
end

-- What Duel.onThrowReleased does (mouse LMB up and touch CUT up): the release is dropped when a feint is already queued.
local function primaryReleased(sim: Sim)
	if DuelEdges.acceptsPrimaryUp(sim.pendingFeint) then
		sim.pendingPrimaryUp = true
	end
end

-- What Duel.focusReset does: every queued edge dropped, a pending cancel raised.
local function focusLoss(sim: Sim)
	sim.pendingDown, sim.pendingUp, sim.pendingThrow = false, false, false
	sim.pendingPrimaryUp, sim.pendingFeint = false, false
	sim.powerKeyDown = false
	sim.cancelPending = true
end

-- ---------------------------------------------------------------------------------------------------------
T.test("commitment: a tap is the quick cut, a hold the committed one, with the baseline windows", function()
	local tap = newSim()
	press(tap)
	simRun(tap, 4)
	T.check(tap.cut.phase == "Held" and tap.cut.kind == nil, "undecided while the button is down under the threshold")
	primaryReleased(tap)
	simStep(tap)
	T.check(tap.cut.phase == "Windup" and tap.cut.kind == "Quick", "released: the quick cut's windup")
	local windup = stepsIn(tap, "Windup", 100)
	local active = stepsIn(tap, "Active", 100)
	local recovery = stepsIn(tap, "Recovery", 200)
	T.check(near(windup * STEP, QUICK.Windup, 0.02), "quick windup " .. windup * STEP)
	T.check(near(active * STEP, QUICK.Active, 0.02), "quick active " .. active * STEP)
	T.check(near(recovery * STEP, QUICK.Recovery, 0.02), "quick recovery " .. recovery * STEP)
	T.check(tap.cut.phase == "Idle" and tap.cut.swings == 1 and tap.cut.quick == 1, "back to Idle after one quick swing")

	local hold = newSim()
	press(hold)
	simRun(hold, steps(Tuning.Swing.HoldThreshold) + 2)
	T.check(hold.cut.kind == "Committed" and hold.cut.phase == "Held", "held past the threshold: committed, still preparing")
	simRun(hold, steps(COMMITTED.Windup)) -- the draw completes
	primaryReleased(hold)
	simStep(hold)
	T.check(hold.cut.phase == "Windup" or hold.cut.phase == "Active", "released after the full draw: the cut goes at once")
	local drawn = stepsIn(hold, "Windup", 100)
	local cutting = stepsIn(hold, "Active", 100)
	local recovering = stepsIn(hold, "Recovery", 400)
	T.check(drawn <= 1, "a full draw has no further windup: " .. drawn)
	T.check(near(cutting * STEP, COMMITTED.Active, 0.02), "committed active " .. cutting * STEP)
	T.check(near(recovering * STEP, Swing.recoveryLength("Committed", true), 0.02), "committed recovery " .. recovering * STEP)
	T.check(hold.cut.phase == "Idle" and hold.cut.committed == 1, "one committed swing")
	T.note(
		string.format(
			"commitment: quick windup/active/recovery %.3f/%.3f/%.3f s; committed active %.3f s, recovery %.3f s (feint recovery %.3f s)",
			windup * STEP,
			active * STEP,
			recovery * STEP,
			cutting * STEP,
			recovering * STEP,
			Tuning.Swing.FeintRecovery
		)
	)
end)

T.test("commitment: Throw Prep while the cut is drawn calls it off, with no contact and no charge", function()
	for _, mode in { "undecided", "committed drawn" } do
		local sim = newSim()
		press(sim)
		simRun(sim, if mode == "undecided" then 4 else steps(Tuning.Swing.HoldThreshold) + 10)
		T.check(sim.cut.phase == "Held" and (sim.cut.kind == "Committed") == (mode ~= "undecided"), mode .. ": setup")
		throwPrepPressed(sim)
		local record = simStep(sim)
		T.check(DuelNet.swingCancel(record), mode .. ": the record carries the cancel")
		T.check(not DuelNet.powerDown(record) and sim.hand.mode == "Idle", mode .. ": no charge starts from that press")
		T.check(sim.cut.phase == "Recovery" and not sim.cut.locked, mode .. ": a feint recovery (not a cut's)")
		T.check(sim.cut.swings == 0 and sim.cut.hits == 0, mode .. ": no swing counted, no contact")
		local lowering = stepsIn(sim, "Recovery", 200)
		T.check(near(lowering * STEP, Tuning.Swing.FeintRecovery, 0.02), mode .. ": the lowering lasts " .. lowering * STEP)
		T.check(sim.cut.phase == "Idle" and sim.cut.swings == 0, mode .. ": free again, nothing was cut")
	end
end)

T.test("commitment: after the release nothing cancels the cut; it runs its normal windows", function()
	for _, how in { "feint press", "focus loss" } do
		local sim = newSim()
		press(sim)
		simRun(sim, 3)
		primaryReleased(sim)
		simStep(sim)
		T.check(sim.cut.phase == "Windup", how .. ": committed (released)")
		if how == "feint press" then
			throwPrepPressed(sim)
		else
			sim.cancelPending = true
		end
		local record = simStep(sim)
		T.check(not DuelNet.swingCancel(record), how .. ": the client sends no cancel after the commitment point")
		T.check(sim.cut.phase ~= "Recovery" and sim.cut.phase ~= "Idle", how .. ": still committed")
		local active = stepsIn(sim, "Windup", 100) + stepsIn(sim, "Active", 100)
		T.check(sim.cut.swings == 1, how .. ": the cut reached Active")
		T.check(sim.cut.phase == "Recovery" and sim.cut.locked, how .. ": into a cut's recovery")
		local before = sim.cut.phase
		-- A late or crafted cancel bit on a record changes nothing in any phase after the release.
		local crafted = DuelNet.quantize(NONE, false, NORTH, 0.2, false, { swingCancel = true })
		DuelEdges.stepFighter(sim.hand, sim.cut, { tick = crafted, dt = STEP, onFeet = true, waist = WAIST })
		T.check(sim.cut.phase == before and sim.cut.locked, how .. ": a cancel bit in Recovery is ignored")
		T.check(active > 0, how .. ": " .. active .. " steps of windup and cut")
	end
	-- A crafted bit while Active.
	local sim = newSim()
	press(sim)
	primaryReleased(sim)
	simStep(sim)
	stepsIn(sim, "Windup", 100)
	T.check(sim.cut.phase == "Active", "setup: Active")
	local crafted = DuelNet.quantize(NONE, false, NORTH, 0.2, false, { swingCancel = true })
	DuelEdges.stepFighter(sim.hand, sim.cut, { tick = crafted, dt = STEP, onFeet = true, waist = WAIST })
	T.check(sim.cut.phase == "Active", "a cancel bit in Active does not end the cut")
end)

T.test("commitment: a release and a feint in one record let the cut go", function()
	local sim = newSim()
	press(sim)
	simRun(sim, 3)
	primaryReleased(sim)
	local outcome = throwPrepPressed(sim)
	T.check(outcome == "committed", "the press after a queued release is a committed press, not a feint: " .. outcome)
	local record = simStep(sim)
	T.check(DuelNet.primaryUp(record) and not DuelNet.swingCancel(record), "the record carries the release only")
	T.check(sim.cut.phase == "Windup" and sim.cut.kind == "Quick", "begin, release, then the press: the release wins")
	stepsIn(sim, "Windup", 100)
	T.check(sim.cut.phase == "Active" and sim.cut.swings == 1, "the cut goes")
	-- A crafted record with both bits (never sent by this client) is still processed release first: the cut goes.
	local crafted = newSim()
	press(crafted)
	simRun(crafted, 3)
	local both = DuelNet.quantize(NONE, false, NORTH, 0.2, false, { primaryUp = true, swingCancel = true })
	DuelEdges.stepFighter(crafted.hand, crafted.cut, { tick = both, dt = STEP, onFeet = true, waist = WAIST })
	T.check(crafted.cut.phase == "Windup" and crafted.cut.feints == 0, "a crafted record with both bits commits the cut")
end)

T.test("commitment: DuelEdges.throwPrepPress and acceptsPrimaryUp decide every outcome", function()
	T.check(DuelEdges.throwPrepPress("Held", false) == "feint", "Held, no release queued: a feint")
	T.check(DuelEdges.throwPrepPress("Held", true) == "committed", "Held, release queued first: committed")
	for _, phase in { "Windup", "Active", "Recovery" } do
		T.check(DuelEdges.throwPrepPress(phase, false) == "busy", phase .. ": busy")
		T.check(DuelEdges.throwPrepPress(phase, true) == "busy", phase .. " with a queued release: busy")
	end
	T.check(DuelEdges.throwPrepPress("Idle", false) == "charge", "Idle: a charge")
	T.check(DuelEdges.throwPrepPress("Idle", true) == "charge", "Idle with a stale release: a charge")
	T.check(DuelEdges.throwPrepPress(nil, false) == "charge", "no cut: a charge")
	T.check(DuelEdges.acceptsPrimaryUp(false), "a release is accepted with no feint queued")
	T.check(not DuelEdges.acceptsPrimaryUp(true), "a release is dropped when a feint is already queued")
end)

T.test("commitment: feint then release in one frame is a feint, for a tap and for a committed draw", function()
	for _, mode in { "tap", "committed draw" } do
		local sim = newSim()
		press(sim)
		simRun(sim, if mode == "tap" then 4 else steps(Tuning.Swing.HoldThreshold) + 10)
		T.check(sim.cut.phase == "Held", mode .. ": setup")
		-- Both callbacks before the next fixed step: the feint first, the Attack release after it.
		T.check(throwPrepPressed(sim) == "feint", mode .. ": the press is a feint")
		primaryReleased(sim)
		T.check(not sim.pendingPrimaryUp and sim.pendingFeint, mode .. ": only the feint is queued")
		local record = simStep(sim)
		T.check(DuelNet.swingCancel(record) and not DuelNet.primaryUp(record), mode .. ": the record is a cancel with no release")
		T.check(not DuelNet.powerDown(record) and sim.hand.mode == "Idle", mode .. ": no charge")
		T.check(sim.cut.phase == "Recovery" and not sim.cut.locked, mode .. ": the lowering recovery")
		T.check(sim.cut.swings == 0 and sim.cut.hits == 0 and sim.cut.feints == 1, mode .. ": no swing counted, no contact")
		local sawCut = false
		local lowering = 0
		while sim.cut.phase ~= "Idle" and lowering < 200 do
			simStep(sim)
			lowering += 1
			if sim.cut.phase == "Windup" or sim.cut.phase == "Active" then
				sawCut = true
			end
		end
		T.check(not sawCut and sim.cut.swings == 0, mode .. ": never entered Windup or Active")
		T.check(near((lowering + 1) * STEP, Tuning.Swing.FeintRecovery, 0.03), mode .. ": free after the lowering " .. lowering * STEP)
		T.check(sim.hand.mode == "Idle" and sim.cut.phase == "Idle", mode .. ": free and idle")
	end
end)

T.test("commitment: release then feint in one frame commits the cut, with no feint and no charge", function()
	for _, mode in { "tap", "committed draw" } do
		local sim = newSim()
		press(sim)
		simRun(sim, if mode == "tap" then 4 else steps(Tuning.Swing.HoldThreshold) + 10)
		primaryReleased(sim)
		T.check(throwPrepPressed(sim) == "committed", mode .. ": the press arrives after the release")
		T.check(not sim.pendingFeint and sim.pendingPrimaryUp, mode .. ": only the release is queued")
		local record = simStep(sim)
		T.check(DuelNet.primaryUp(record) and not DuelNet.swingCancel(record), mode .. ": a release record")
		T.check(sim.cut.phase == "Windup" or sim.cut.phase == "Active", mode .. ": committed: " .. sim.cut.phase)
		T.check(sim.cut.feints == 0 and sim.hand.mode == "Idle" and not DuelNet.powerDown(record), mode .. ": no feint, no charge")
		stepsIn(sim, "Windup", 100)
		stepsIn(sim, "Active", 100)
		T.check(sim.cut.swings == 1 and sim.cut.phase == "Recovery" and sim.cut.locked, mode .. ": the cut ran into its recovery")
	end
end)

T.test("commitment: the same two orders across ticks resolve by which came first", function()
	for _, mode in { "tap", "committed draw" } do
		-- Feint, a step, then the release.
		local feint = newSim()
		press(feint)
		simRun(feint, if mode == "tap" then 4 else steps(Tuning.Swing.HoldThreshold) + 10)
		T.check(throwPrepPressed(feint) == "feint", mode .. ": feint first")
		simStep(feint)
		T.check(feint.cut.phase == "Recovery" and not feint.cut.locked, mode .. ": feinted")
		primaryReleased(feint)
		local late = simStep(feint)
		T.check(not DuelNet.swingCancel(late), mode .. ": nothing to cancel any more")
		T.check(
			feint.cut.swings == 0 and feint.cut.phase ~= "Windup" and feint.cut.phase ~= "Active",
			mode .. ": the late release starts no cut"
		)
		simRun(feint, steps(Tuning.Swing.FeintRecovery) + 4)
		T.check(feint.cut.phase == "Idle" and feint.cut.swings == 0 and feint.hand.mode == "Idle", mode .. ": free, nothing cut")

		-- Release, a step, then the press.
		local release = newSim()
		press(release)
		simRun(release, if mode == "tap" then 4 else steps(Tuning.Swing.HoldThreshold) + 10)
		primaryReleased(release)
		simStep(release)
		T.check(release.cut.phase == "Windup" or release.cut.phase == "Active", mode .. ": released: committed")
		T.check(throwPrepPressed(release) == "busy", mode .. ": the later press is busy")
		local after = simStep(release)
		T.check(not DuelNet.swingCancel(after) and not DuelNet.powerDown(after), mode .. ": the busy press sends nothing")
		stepsIn(release, "Windup", 100)
		stepsIn(release, "Active", 100)
		T.check(
			release.cut.swings == 1 and release.cut.feints == 0 and release.hand.mode == "Idle",
			mode .. ": one cut, no feint, no charge"
		)
	end
end)

T.test("commitment: touch cancellation and focus loss never let a cut go", function()
	-- Touch POWER and CUT call the same handlers: a touch cancel is the same feint, in either order.
	local touch = newSim()
	press(touch)
	simRun(touch, 4)
	throwPrepPressed(touch) -- POWER down
	primaryReleased(touch) -- CUT finger lifts in the same frame
	touch.pendingUp, touch.powerKeyDown = true, false -- POWER lifts too
	simStep(touch)
	T.check(touch.cut.phase == "Recovery" and not touch.cut.locked and touch.cut.swings == 0, "touch: the feint stands")
	simRun(touch, steps(Tuning.Swing.FeintRecovery) + 4)
	T.check(touch.cut.phase == "Idle" and touch.hand.mode == "Idle" and touch.cut.swings == 0, "touch: free, nothing cut or charged")

	-- Focus loss while Held, nothing queued: a feint through the cancel path.
	local lost = newSim()
	press(lost)
	simRun(lost, 4)
	focusLoss(lost)
	local record = simStep(lost)
	T.check(DuelNet.swingCancel(record) and not DuelNet.primaryUp(record), "focus loss: a cancel record")
	T.check(lost.cut.phase == "Recovery" and not lost.cut.locked and lost.cut.swings == 0, "focus loss: feinted")

	-- A queued feint, then focus loss: still no cut.
	local queued = newSim()
	press(queued)
	simRun(queued, 4)
	throwPrepPressed(queued)
	focusLoss(queued)
	local queuedRecord = simStep(queued)
	T.check(DuelNet.swingCancel(queuedRecord) and not DuelNet.primaryUp(queuedRecord), "feint then focus loss: a cancel record")
	T.check(queued.cut.swings == 0 and queued.cut.phase == "Recovery" and not queued.cut.locked, "feint then focus loss: no cut")

	-- Touch fingers follow the reset with their releases: the release is dropped by the pending cancel.
	local follow = newSim()
	press(follow)
	simRun(follow, 4)
	focusLoss(follow)
	primaryReleased(follow)
	local followRecord = simStep(follow)
	T.check(not DuelNet.primaryUp(followRecord) and follow.cut.swings == 0 and follow.cut.phase == "Recovery", "reset then release: no cut")
end)

T.test("commitment: after a feint-first feint, a set-power throw still takes priority", function()
	local sim = newSim()
	press(sim)
	simRun(sim, 4)
	throwPrepPressed(sim)
	primaryReleased(sim)
	simStep(sim)
	T.check(sim.cut.phase == "Recovery" and not sim.cut.locked, "setup: feinted")
	sim.pendingUp, sim.powerKeyDown = true, false -- the key comes up
	simRun(sim, steps(Tuning.Swing.FeintRecovery) + 4)
	T.check(sim.cut.phase == "Idle" and sim.hand.mode == "Idle", "free after the lowering")
	T.check(throwPrepPressed(sim) == "charge", "Throw Prep with the cut Idle charges")
	simStep(sim)
	T.check(sim.hand.mode == "Charging", "charging")
	sim.pendingUp, sim.powerKeyDown = true, false
	simStep(sim)
	T.check(sim.hand.mode == "Set", "the power is set")
	press(sim)
	T.check(sim.hand.held == 0 and sim.cut.swings == 0 and sim.cut.phase == "Idle", "the click threw the sword; no cut began")
end)

T.test("commitment: recovery drops presses, does not buffer them, and the next legal action starts only when Idle", function()
	for _, how in { "cut", "feint" } do
		local sim = newSim()
		press(sim)
		if how == "cut" then
			primaryReleased(sim)
			simStep(sim)
			stepsIn(sim, "Windup", 100)
			stepsIn(sim, "Active", 100)
		else
			throwPrepPressed(sim)
			simStep(sim)
		end
		T.check(sim.cut.phase == "Recovery" and sim.cut.locked == (how == "cut"), how .. ": in recovery")
		local swingsBefore = sim.cut.swings
		-- Attack spam and Throw Prep spam through the whole recovery.
		local presses = 0
		while sim.cut.phase == "Recovery" do
			sim.pendingThrow = true
			throwPrepPressed(sim)
			local record = simStep(sim)
			presses += 1
			T.check(not DuelNet.powerDown(record), how .. ": no charge starts while the cut recovers")
			T.check(presses < 400, "recovery ends")
		end
		T.check(sim.cut.phase == "Idle" and sim.cut.swings == swingsBefore, how .. ": the spam started nothing: " .. sim.cut.phase)
		T.check(sim.hand.mode == "Idle", how .. ": and nothing was buffered into a charge")
		-- Free again: the next press starts a fresh cut.
		sim.powerKeyDown = false
		simStep(sim)
		press(sim)
		T.check(sim.cut.phase == "Held", how .. ": the next legal action is a fresh press")
	end
end)

T.test("commitment: Throw Prep with the cut Idle charges; a set power makes the click a throw, not a cut", function()
	local sim = newSim()
	throwPrepPressed(sim)
	simStep(sim)
	T.check(sim.hand.mode == "Charging", "Throw Prep with the hand free charges")
	sim.pendingUp, sim.powerKeyDown = true, false
	simStep(sim)
	T.check(sim.hand.mode == "Set", "released: the power is set")
	press(sim)
	T.check(sim.hand.held == 0 and sim.cut.phase == "Idle" and sim.cut.swings == 0, "the click threw the sword; no cut began")
	-- The Throw Prep press that feints is not a power press: a cut drawn, then the key held through the cancel.
	local feint = newSim()
	press(feint)
	throwPrepPressed(feint)
	simStep(feint)
	feint.pendingUp, feint.powerKeyDown = true, false
	simStep(feint)
	simRun(feint, steps(Tuning.Swing.FeintRecovery) + 2)
	T.check(feint.cut.phase == "Idle" and feint.hand.mode == "Idle", "after the feint the key must be pressed again to charge")
end)

-- ---------------------------------------------------------------------------------------------------------
-- The server (DuelSession): the same records, real contacts

type Pilot = { id: number, seq: number, actions: { [number]: DuelNet.Actions }, paused: boolean, log: { [number]: DuelNet.Tick } }
type Rig = { session: DuelSession.Session, pilots: { Pilot }, frames: number }

local HOLD: DuelNet.HandReport = DuelNet.quantizeHand({
	item = Vector3.new(1.2, 4.2, -1.0),
	right = Vector3.new(1, 0, 0),
	up = Vector3.new(0, 1, 0),
	view = Vector3.new(3, 6.3, 14),
}) :: DuelNet.HandReport

local function newRig(distance: number): Rig
	local a = { position = Vector3.new(-6.5, 0, -3.5), facing = NORTH }
	local b = { position = Vector3.new(-6.5, 0, -3.5 - distance), facing = SOUTH }
	local session = DuelSession.new(world, { a, b })
	session:join(1, "a")
	session:join(2, "b")
	session:drain()
	local sword = session.items:itemAt(SWORD) :: Pickups.Item
	sword.position = Vector3.new(a.position.X + 0.4, sword.position.Y, a.position.Z)
	local pilots: { Pilot } = {}
	for id = 1, 2 do
		table.insert(pilots, { id = id, seq = 0, actions = {}, paused = false, log = {} })
	end
	pilots[1].actions[1] = { pickup = SWORD }
	return { session = session, pilots = pilots, frames = 0 }
end

local function recordOf(p: Pilot, seq: number): DuelNet.Tick
	local tick = DuelNet.quantize(NONE, false, if p.id == 1 then NORTH else SOUTH, 0.2, false, p.actions[seq])
	p.log[seq] = tick
	return tick
end

local function send(rig: Rig, p: Pilot, first: number, count: number)
	local ticks = {}
	local throws: { DuelNet.ThrowSample } = {}
	for i = 0, count - 1 do
		local tick = recordOf(p, first + i)
		table.insert(ticks, tick)
		if DuelNet.throws(tick) and #throws < DuelNet.MaxThrowSamples then
			table.insert(throws, { seq = first + i, hand = HOLD })
		end
	end
	local packet: DuelNet.InputPacket = { first = first, ticks = ticks, ack = 0, hand = HOLD, throws = if #throws > 0 then throws else nil }
	rig.session:receive(p.id, DuelNet.decodeInput(DuelNet.encodeInput(packet)) :: DuelNet.InputPacket)
end

-- Two records per fighter per frame (smooth delivery), then the server steps. `extra` runs after each frame's sends.
local function frame(rig: Rig, extra: ((Rig) -> ())?)
	for _, p in rig.pilots do
		if not p.paused then
			send(rig, p, p.seq + 1, 2)
			p.seq += 2
		end
	end
	if extra then
		extra(rig)
	end
	rig.session:step(FRAME)
	rig.session:drain()
	rig.frames += 1
end

local function run(rig: Rig, frames: number, extra: ((Rig) -> ())?)
	for _ = 1, frames do
		frame(rig, extra)
	end
end

local function plan(p: Pilot, seq: number, actions: DuelNet.Actions)
	local existing = p.actions[seq]
	if existing then
		for key, value in actions :: any do
			(existing :: any)[key] = value
		end
	else
		p.actions[seq] = actions
	end
end

local function fighter(rig: Rig, slot: number): DuelSession.Fighter
	return rig.session.slots[slot] :: DuelSession.Fighter
end

local function hitsOn(rig: Rig, attacker: number): { DuelSession.HitEvent }
	local out = {}
	for _, hit in rig.session.hits do
		if hit.attacker == attacker then
			table.insert(out, hit)
		end
	end
	return out
end

T.test("commitment: the server feints a Held cut with no contact; the same bit after the release is ignored", function()
	-- A feint while drawn (A's cut would reach B), then a tap is still a fresh cut later.
	local rig = newRig(3.5)
	local a = rig.pilots[1]
	plan(a, 20, { throw = true })
	plan(a, 30, { swingCancel = true }) -- Held: a feint
	plan(a, 31, { primaryUp = true }) -- the late release of the called-off cut does nothing
	run(rig, 40)
	local f = fighter(rig, 1)
	T.check(#rig.session.hits == 0 and f.swing.swings == 0, "a feint ends the preparation with no contact")
	T.check(f.swing.phase == "Idle" and f.swing.feints == 1, "free again after the lowering: " .. f.swing.phase)

	-- The cancel bit one record after the release: the cut still goes and lands.
	local late = newRig(3.5)
	local b = late.pilots[1]
	plan(b, 20, { throw = true })
	plan(b, 21, { primaryUp = true })
	plan(b, 22, { swingCancel = true }) -- Windup: committed
	plan(b, 30, { swingCancel = true }) -- Active
	plan(b, 40, { swingCancel = true }) -- Recovery
	run(late, 50)
	local g = fighter(late, 1)
	T.check(g.swing.swings == 1 and #hitsOn(late, 1) == 1, "the committed cut was cut and hit once: " .. g.swing.swings)
	T.check(g.swing.feints == 0, "no feint after the commitment point")

	-- A release and a cancel in one record: the cut goes.
	local same = newRig(3.5)
	local c = same.pilots[1]
	plan(c, 20, { throw = true })
	plan(c, 24, { primaryUp = true, swingCancel = true })
	run(same, 50)
	T.check(fighter(same, 1).swing.swings == 1 and #hitsOn(same, 1) == 1, "release plus cancel in one record: the release wins")
end)

T.test("commitment: on the server a cut ignores a power press and a throw; a click with a power set throws and never cuts", function()
	local rig = newRig(3.5)
	local a = rig.pilots[1]
	plan(a, 20, { throw = true })
	plan(a, 22, { powerDown = true }) -- Held: refused
	plan(a, 24, { primaryUp = true })
	plan(a, 28, { powerDown = true }) -- Windup/Active: refused
	run(rig, 10)
	local f = fighter(rig, 1)
	T.check(f.hand.mode == "Idle" and f.swing:busy(), "no charge while the cut is under way: " .. f.hand.mode)
	run(rig, 60)
	T.check(f.hand.held == SWORD and not f.swing:busy() and f.hand.mode == "Idle", "the sword is kept and nothing was buffered")
	T.check(#hitsOn(rig, 1) == 1, "the cut hit once")

	local thrown = newRig(3.5)
	local b = thrown.pilots[1]
	plan(b, 10, { powerDown = true })
	plan(b, 11, { powerUp = true })
	plan(b, 30, { throw = true })
	plan(b, 31, { primaryUp = true })
	run(thrown, 40)
	local g = fighter(thrown, 1)
	T.check(g.hand.held == 0 and g.swing.swings == 0 and g.swing.phase == "Idle", "a set power: the click throws, no cut")
end)

T.test("commitment: the server runs the next legal action only when free; spam is dropped and every swing has one result", function()
	local rig = newRig(3.5)
	local a = rig.pilots[1]
	-- Quick taps on every other record for a long stretch.
	for seq = 20, 400, 2 do
		plan(a, seq, { throw = true })
		plan(a, seq + 1, { primaryUp = true })
	end
	run(rig, 220)
	local f = fighter(rig, 1)
	local cycle = QUICK.Windup + QUICK.Active + QUICK.Recovery
	local ceiling = math.floor((220 * FRAME) / cycle) + 1
	T.check(
		f.swing.swings >= 2 and f.swing.swings <= ceiling,
		"spam makes cuts only as fast as they recover: " .. f.swing.swings .. " <= " .. ceiling
	)
	local seen: { [number]: boolean } = {}
	for _, hit in hitsOn(rig, 1) do
		T.check(not seen[hit.swing], "one result per swing (swing " .. hit.swing .. ")")
		seen[hit.swing] = true
	end
	T.check(#hitsOn(rig, 1) <= f.swing.swings, "never more results than swings")
end)

T.test("commitment: duplicated, late and replayed records do not extend the active window or add hits", function()
	local function timeline(extra: ((Rig) -> ())?, delay: boolean?): ({ string }, Rig)
		local rig = newRig(3.5)
		local a = rig.pilots[1]
		plan(a, 20, { throw = true })
		plan(a, 21, { primaryUp = true })
		local phases: { string } = {}
		for index = 1, 50 do
			if delay and index >= 8 and index < 20 then
				a.paused = true
			else
				a.paused = false
			end
			frame(rig, extra)
			table.insert(phases, fighter(rig, 1).swing.phase)
		end
		return phases, rig
	end
	local clean, cleanRig = timeline(nil)
	local function lastActive(phases: { string }): number
		local last = 0
		for index, phase in phases do
			if phase == "Active" then
				last = index
			end
		end
		return last
	end
	T.check(#hitsOn(cleanRig, 1) == 1, "setup: one hit")
	-- Every frame the whole record log so far arrives again (duplicates and stale resends).
	local dup, dupRig = timeline(function(rig: Rig)
		local a = rig.pilots[1]
		local n = a.seq
		if n > 0 then
			local first = math.max(1, n - 22)
			send(rig, a, first, n - first + 1)
		end
	end)
	T.check(
		lastActive(dup) == lastActive(clean),
		"duplicates do not move the active window: " .. lastActive(dup) .. " vs " .. lastActive(clean)
	)
	T.check(#hitsOn(dupRig, 1) == 1 and fighter(dupRig, 1).swing.swings == 1, "and add no hit or swing")
	-- Records delayed in a burst: the same swing, the same single result, never a second window.
	local late, lateRig = timeline(nil, true)
	T.check(#hitsOn(lateRig, 1) == 1 and fighter(lateRig, 1).swing.swings == 1, "delayed records: one swing, one hit")
	local activeFrames = 0
	for _, phase in late do
		if phase == "Active" then
			activeFrames += 1
		end
	end
	local cleanActive = 0
	for _, phase in clean do
		if phase == "Active" then
			cleanActive += 1
		end
	end
	T.check(activeFrames <= cleanActive + 2, "the active window is not longer: " .. activeFrames .. " frames vs " .. cleanActive)
	T.note(
		string.format(
			"commitment: active window %d frames clean, %d with duplicates, %d delayed (1/60 s frames)",
			cleanActive,
			cleanActive + lastActive(dup) - lastActive(clean),
			activeFrames
		)
	)
end)

-- ---------------------------------------------------------------------------------------------------------
T.test("commitment: the server and the client prediction agree through a feint and through a committed cut", function()
	local scripts: { { name: string, run: (Sim) -> () } } = {
		{
			name = "feint then cut",
			run = function(sim: Sim)
				press(sim)
				simRun(sim, 6)
				throwPrepPressed(sim)
				simRun(sim, steps(Tuning.Swing.FeintRecovery) + 4)
				press(sim)
				simRun(sim, 5)
				primaryReleased(sim)
				simRun(sim, 120)
			end,
		},
		{
			name = "committed hold, cancel too late",
			run = function(sim: Sim)
				press(sim)
				simRun(sim, steps(Tuning.Swing.HoldThreshold) + 20)
				primaryReleased(sim)
				simStep(sim)
				throwPrepPressed(sim)
				simRun(sim, 160)
			end,
		},
	}
	for _, script in scripts do
		local sim = newSim()
		script.run(sim)
		-- The server gets the same records, from record 2 on (record 1 picks the sword up).
		local rig = newRig(3.5)
		local p = rig.pilots[1]
		local seq = 1
		for _, tick in sim.ticks do
			seq += 1
			p.actions[seq] = {
				throw = DuelNet.primaryDown(tick),
				primaryUp = DuelNet.primaryUp(tick),
				swingCancel = DuelNet.swingCancel(tick),
				powerDown = DuelNet.powerDown(tick),
				powerUp = DuelNet.powerUp(tick),
			}
		end
		run(rig, math.ceil(seq / 2) + 8)
		local f = fighter(rig, 1)
		T.check(f.swing.swings == sim.cut.swings, script.name .. ": swings " .. f.swing.swings .. " vs predicted " .. sim.cut.swings)
		T.check(f.swing.feints == sim.cut.feints, script.name .. ": feints agree")
		T.check(
			f.swing.phase == "Idle" and sim.cut.phase == "Idle",
			script.name .. ": both free again: " .. f.swing.phase .. "/" .. sim.cut.phase
		)
	end
end)

-- ---------------------------------------------------------------------------------------------------------
T.test("commitment: the server feints on a feint-first record alone, delayed or duplicated, and a both-bits record commits", function()
	-- The client's record for feint-then-release in one frame: a cancel alone (the release was dropped client side).
	local sim = newSim()
	press(sim)
	simRun(sim, 4)
	throwPrepPressed(sim)
	primaryReleased(sim)
	local feintRecord = simStep(sim)
	T.check(DuelNet.swingCancel(feintRecord) and not DuelNet.primaryUp(feintRecord), "setup: the client's record is a cancel only")

	local function scenario(extra: ((Rig) -> ())?, delay: boolean?): Rig
		local rig = newRig(3.5)
		local a = rig.pilots[1]
		plan(a, 20, { throw = true })
		plan(a, 24, { swingCancel = true })
		for index = 1, 50 do
			a.paused = delay == true and index >= 8 and index < 20
			frame(rig, extra)
		end
		return rig
	end
	for _, case in
		{
			{ name = "clean", extra = nil, delay = false },
			{
				name = "duplicated",
				extra = function(rig: Rig)
					local a = rig.pilots[1]
					if a.seq > 0 then
						local first = math.max(1, a.seq - 22)
						send(rig, a, first, a.seq - first + 1)
					end
				end,
				delay = false,
			},
			{ name = "delayed", extra = nil, delay = true },
		}
	do
		local rig = scenario(case.extra :: any, case.delay)
		local f = fighter(rig, 1)
		T.check(#rig.session.hits == 0 and f.swing.swings == 0, case.name .. ": the server cut nothing and made no contact")
		T.check(f.swing.feints == sim.cut.feints and f.swing.feints == 1, case.name .. ": one feint, as predicted")
		T.check(f.swing.phase == "Idle" and f.hand.mode == "Idle", case.name .. ": free and uncharged")
	end

	-- A crafted record with both bits: the server still commits (the late cancel is ignored).
	local both = newRig(3.5)
	local a = both.pilots[1]
	plan(a, 20, { throw = true })
	plan(a, 24, { primaryUp = true, swingCancel = true })
	run(both, 50)
	local f = fighter(both, 1)
	T.check(f.swing.swings == 1 and f.swing.feints == 0 and #hitsOn(both, 1) == 1, "both bits in one record: the cut goes and hits")
end)

T.test("commitment: the cue words name the cancel control before the commitment point and the opening after it", function()
	local function own(phase: string, kind: string?, locked: boolean, touch: boolean, ready: boolean?): string
		return SwingCue.own({ phase = phase, kind = kind, locked = locked }, touch, ready).word
	end
	T.check(
		own("Held", nil, false, false) == "CUT · RMB cancels",
		"undecided, mouse: right mouse cancels: " .. own("Held", nil, false, false)
	)
	T.check(own("Held", nil, false, true) == "CUT · POWER cancels", "undecided, touch: POWER cancels")
	T.check(own("Held", "Committed", false, false) == "DRAWN · RMB cancels", "a committed draw")
	T.check(own("Held", "Committed", false, true) == "DRAWN · POWER cancels", "a committed draw, touch")
	for _, phase in { "Windup", "Active", "Recovery" } do
		T.check(not string.find(own(phase, "Quick", true, false), "cancel"), phase .. ": no cancel hint after the commitment point")
		T.check(not string.find(own(phase, "Quick", true, true), "cancel"), phase .. ": no cancel hint on touch either")
	end
	T.check(own("Windup", "Quick", false, false) == "COMMITTED", "after the release: COMMITTED")
	T.check(own("Active", "Quick", true, false) == "CUTTING", "cutting")
	T.check(own("Recovery", "Quick", true, false) == "RECOVERING", "a cut's recovery")
	T.check(own("Recovery", "Quick", false, false) == "CANCELLED", "a feint's recovery")
	T.check(own("Idle", nil, false, false) == "" and own("Idle", nil, false, false, false) == "", "free: nothing")
	T.check(own("Idle", nil, false, false, true) == "READY", "READY just after the fighter can act again")
	local function foe(phase: string, locked: boolean): string
		return SwingCue.opponent({ phase = phase, kind = "Committed", locked = locked }).word
	end
	T.check(foe("Held", false) == "" and foe("Idle", false) == "", "a draw or an idle opponent says nothing")
	T.check(foe("Windup", false) == "FOE COMMITTED" and foe("Active", true) == "FOE COMMITTED", "the opponent's release is announced")
	T.check(foe("Recovery", true) == "FOE OPENING", "the opponent's cut recovery is the opening")
	T.check(foe("Recovery", false) == "", "a feint's lowering is not an opening")
	local longest = 0
	for _, word in { own("Held", "Committed", false, true), "FOE COMMITTED", "FOE OPENING", "RECOVERING" } do
		longest = math.max(longest, utf8.len(word) or #word)
	end
	T.check(longest <= 21, "every word fits the 260 px centre label at 18 pt (about 12 px a letter): " .. longest)
end)
