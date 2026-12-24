--!strict
-- Pass 4 Phase 2 follow-up: which input edges go into the next fixed-step record.
--
-- Pure, so the client's real edge decision is testable offline. A pending cancel (cursor freed, focus lost) beats any
-- queued input: the record never carries a throw or a charge start while a cancel is pending, so a click queued in the
-- same step as the cancel cannot throw the item the cancel is meant to keep.

local DuelNet = require(script.Parent.DuelNet)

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
}

-- Returns this record's actions (nil when it carries none) and the new cancelPending.
-- A power cancel is two records: up while the hand charges, then down once it is set (which cancels the set power).
-- A power key that is up while the hand still charges (the up edge was dropped by a rebase) sends the up again.
-- A click throws only from a pending power (Charging or Set) with the item in hand.
function DuelEdges.build(input: Input): (DuelNet.Actions?, boolean)
	local down, up, throw, pickup = input.pendingDown, input.pendingUp, false, input.pendingPickup
	local cancel = input.cancelPending
	local mode = input.handMode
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
	if not input.cancelPending and input.pendingThrow and input.held ~= 0 and mode ~= "Idle" then
		throw = true
	end
	if down or up or throw or pickup ~= 0 then
		local edges: DuelNet.Actions = {}
		edges.powerDown, edges.powerUp, edges.throw, edges.pickup = down, up, throw, pickup
		return edges, cancel
	end
	return nil, cancel
end

return DuelEdges
