--!strict
-- Pass 4 Phase 2 follow-up: which input edges go into the next fixed-step record.
--
-- Pure, so the client's real edge decision is testable offline. A pending cancel (cursor freed, focus lost) beats any
-- queued input: the record never carries a throw or a charge start while a cancel is pending, so a click queued in the
-- same step as the cancel cannot throw the item the cancel is meant to keep.
--
-- Phase 3: the left button is one PRIMARY edge pair. Down is always sent when the robot can act (the server decides:
-- a pending power throws, otherwise a held sword starts a cut); up is sent so a tap or hold releases the cut; a cancel
-- that finds a cut still drawing (Held or Windup) sends a swing cancel. The power key is refused while a cut is busy.

local DuelNet = require(script.Parent.DuelNet)
local DuelItems = require(script.Parent.DuelItems)
local Pickups = require(script.Parent.Pickups)
local Swing = require(script.Parent.Swing)

local DuelEdges = {}

export type Input = {
	pendingDown: boolean,
	pendingUp: boolean,
	pendingThrow: boolean,
	pendingPickup: number,
	cancelPending: boolean,
	powerKeyDown: boolean,
	handMode: DuelNet.HandMode,
	held: number,
	pendingPrimaryUp: boolean?, -- the left button came up since the last record
	swingPhase: string?, -- the predicted swing's phase ("Idle" when nil)
}

-- Returns this record's actions (nil when it carries none) and the new cancelPending.
-- A power cancel is two records: up while the hand charges, then down once it is set (which cancels the set power).
-- A power key that is up while the hand still charges (the up edge was dropped by a rebase) sends the up again.
-- A click (primary down) is sent whenever it was queued: the server (and the client's prediction of it) throws from a
-- pending power and otherwise starts a cut with the sword. A pending cancel drops the click and the release.
function DuelEdges.build(input: Input): (DuelNet.Actions?, boolean)
	local down, up, throw, pickup = input.pendingDown, input.pendingUp, false, input.pendingPickup
	local cancel = input.cancelPending
	local mode = input.handMode
	local phase = input.swingPhase or "Idle"
	local swingCancel = cancel and (phase == "Held" or phase == "Windup")
	local primaryUp = (input.pendingPrimaryUp == true) and not cancel
	if phase ~= "Idle" then
		down = false -- a power press is refused while a cut is under way
	end
	if cancel then
		-- Cancellation wins: no queued charge start, no throw, in any record until the cancel is done.
		down = false
		if mode == "Charging" then
			up = true
		elseif mode == "Set" then
			down = true
			cancel = false
		else
			cancel = false
		end
	end
	if not input.powerKeyDown and mode == "Charging" then
		up = true
	end
	if not input.cancelPending and input.pendingThrow then
		throw = true
	end
	if down or up or throw or pickup ~= 0 or primaryUp or swingCancel then
		local edges: DuelNet.Actions = {}
		edges.powerDown, edges.powerUp, edges.throw, edges.pickup = down, up, throw, pickup
		edges.primaryUp, edges.swingCancel = primaryUp, swingCancel
		return edges, cancel
	end
	return nil, cancel
end

-- ---------------------------------------------------------------------------------------------------------
-- One record through a fighter's hand and cut (the client's prediction, and the specs' stand-in for the server's order)

-- What a replayed record carries: the tick, the step, whether the fighter was on its feet, and the swing's pivot (the
-- waist of the body after the step).
export type Record = { tick: DuelNet.Tick, dt: number, onFeet: boolean, waist: Vector3 }

-- One record, in the server's per-record order: power down/up (refused while a cut is under way), primary down (a throw
-- when a power is pending, otherwise a held sword starts a cut), primary up (releases the cut), a swing cancel, then
-- the swing's step. `hand` and `cut` are changed in place; returns the hand's result ("throw" among them). A swing with
-- no scene never sweeps: the server's contacts reach the client through the snapshot's Swing state.
function DuelEdges.stepFighter(hand: DuelNet.Hand, cut: Swing.Swing, record: Record): string
	local tick = record.tick
	local def = if hand.held ~= 0 then Pickups.defs()[hand.held] else nil
	local item = if def then { id = def.id } else nil
	local pendingBefore = hand.mode ~= "Idle"
	local result = DuelItems.stepHand(hand, tick, record.dt, hand.held ~= 0, record.onFeet, def, cut:busy())
	-- The aim is the record's own quantized yaw and pitch (the server's rule: no crosshair ray). A press starts a cut only
	-- with no throw pending before or after this record's power edges, and none thrown by it.
	cut:setAim(DuelNet.aimOf(tick), DuelNet.pitchOf(tick))
	if DuelNet.primaryDown(tick) and record.onFeet and not pendingBefore and hand.mode == "Idle" and result ~= "throw" then
		cut:begin(item :: any)
	end
	if DuelNet.primaryUp(tick) then
		cut:release()
	end
	if DuelNet.swingCancel(tick) then
		cut:cancel("cancelled")
	end
	local heldDef = if hand.held ~= 0 then Pickups.defs()[hand.held] else nil
	cut:stepHeld(record.dt, if heldDef then heldDef.id else nil, record.onFeet, record.waist)
	return result
end

-- Whether `record` is a throw as the server will decide it: the hand (a copy) steps to a throw with the cut's busy state.
function DuelEdges.predictsThrow(hand: DuelNet.Hand, cut: Swing.Swing, record: Record): boolean
	if not DuelNet.throws(record.tick) or hand.held == 0 then
		return false
	end
	local probe = DuelItems.copyHand(hand)
	local def = Pickups.defs()[hand.held]
	return DuelItems.stepHand(probe, record.tick, record.dt, true, record.onFeet, def, cut:busy()) == "throw"
end

return DuelEdges
