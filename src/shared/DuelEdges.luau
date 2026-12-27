--!strict
-- Pass 4 Phase 2 follow-up: which input edges go into the next fixed-step record.
--
-- Pure, so the client's real edge decision is testable offline. A pending cancel (cursor freed, focus lost) beats any
-- queued input: the record never carries a throw or a charge start while a cancel is pending, so a click queued in the
-- same step as the cancel cannot throw the item the cancel is meant to keep.
--
-- Phase 3: the left button is one PRIMARY edge pair. Down is always sent when the robot can act (the server decides:
-- a pending power throws, otherwise a held sword starts a cut); up is sent so a tap or hold releases the cut; a cancel
-- that finds a cut still drawing (Held) sends a swing cancel. The power key is refused while a cut is busy.
--
-- Phase 7: the release (Held -> Windup) is the commitment point. Before it, the swing cancel (a focus loss or a cursor
-- freed, or the deliberate `pendingFeint`: Throw Prep pressed while Attack is held) calls the preparation off (Swing.feint,
-- a short lowering, no contact). After it nothing cancels the cut: build() sends no swing cancel and stepFighter and the
-- server ignore the bit outside Held. The client resolves the order of a release and a feint at callback time through
-- throwPrepPress and acceptsPrimaryUp: a release first commits the cut (the later feint is refused), and a feint first
-- consumes the release (no primary-up is queued). A record therefore never carries both from the client. A crafted record
-- with both still commits, because the server order is begin, release, cancel.

local Tuning = require(script.Parent.Tuning)
local Damage = require(script.Parent.Damage)
local PracticeTarget = require(script.Parent.PracticeTarget)
local DuelInjury = require(script.Parent.DuelInjury)
local DuelNet = require(script.Parent.DuelNet)
local DuelItems = require(script.Parent.DuelItems)
local Pickups = require(script.Parent.Pickups)
local Swing = require(script.Parent.Swing)
local Shove = require(script.Parent.Shove)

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
	pendingShove: boolean?, -- Phase 10: F or the touch Shove button was pressed since the last record
	pendingFeint: boolean?, -- Phase 7: Throw Prep pressed while the predicted swing is Held: call the preparation off
	swingPhase: string?, -- the predicted swing's phase ("Idle" when nil)
}

-- What a Throw Prep press does at callback time, given the predicted swing phase and whether an Attack release is already
-- queued for the next record. Held with no release queued is a feint; Held with a release queued means the release came
-- first (the cut goes: no feint, no charge); any other non-Idle phase is busy; Idle (or nil) starts the charge.
export type ThrowPrepOutcome = "feint" | "committed" | "busy" | "charge"
function DuelEdges.throwPrepPress(phase: string?, pendingPrimaryUp: boolean): ThrowPrepOutcome
	if phase == "Held" then
		return if pendingPrimaryUp then "committed" else "feint"
	elseif phase ~= nil and phase ~= "Idle" then
		return "busy"
	end
	return "charge"
end

-- Whether an Attack release at callback time queues a primary-up edge: not when a feint is already queued (the cancel
-- came first and consumes the release).
function DuelEdges.acceptsPrimaryUp(pendingFeint: boolean): boolean
	return not pendingFeint
end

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
	local swingCancel = (cancel or input.pendingFeint == true) and phase == "Held"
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
	local shove = input.pendingShove == true
	if down or up or throw or pickup ~= 0 or primaryUp or swingCancel or shove then
		local edges: DuelNet.Actions = {}
		edges.powerDown, edges.powerUp, edges.throw, edges.pickup = down, up, throw, pickup
		edges.primaryUp, edges.swingCancel, edges.shove = primaryUp, swingCancel, shove
		return edges, cancel
	end
	return nil, cancel
end

-- ---------------------------------------------------------------------------------------------------------
-- One record through a fighter's hand and cut (the client's prediction, and the specs' stand-in for the server's order)

-- What a replayed record carries: the tick, the step, whether the fighter was on its feet, and the swing's pivot (the
-- waist of the body after the step).
-- `cap` is the throw cap in force (DuelInjury.throwCap: light throws only with no legs; nil is 1).
-- `shove` is the fighter's Shove timers (nil: none) and `upright` whether its mode is Upright (nil: onFeet): a shove starts
-- only from an upright body.
export type Record = {
	tick: DuelNet.Tick,
	dt: number,
	onFeet: boolean,
	waist: Vector3,
	cap: number?,
	shove: Shove.Shove?,
	upright: boolean?,
}

-- Whether a shove record starts one: the Shove timers allow it, the body is upright, no cut is under way (before or
-- after this record's own edges) and no throw is pending. The server and the owner's prediction call this in the same
-- place in the record's order, so they agree. Starting it spends the timers; the effect on a target is the server's.
function DuelEdges.startsShove(shove: Shove.Shove?, tick: DuelNet.Tick, upright: boolean, cutBusy: boolean, handMode: string): boolean
	if shove == nil or not DuelNet.shoves(tick) then
		return false
	end
	return Shove.tryStart(shove, upright and not cutBusy and handMode == "Idle")
end

-- One record, in the server's per-record order: power down/up (refused while a cut is under way), primary down (a throw
-- when a power is pending, otherwise a held sword starts a cut), primary up (releases the cut), a swing cancel, then
-- the swing's step. `hand` and `cut` are changed in place; returns the hand's result ("throw" among them). A swing with
-- no scene never sweeps: the server's contacts reach the client through the snapshot's Swing state.
function DuelEdges.stepFighter(hand: DuelNet.Hand, cut: Swing.Swing, record: Record): string
	local tick = record.tick
	local def = if hand.held ~= 0 then Pickups.defs()[hand.held] else nil
	local item = if def then { id = def.id } else nil
	local pendingBefore = hand.mode ~= "Idle"
	local shove = record.shove
	if shove then
		Shove.step(shove, record.dt)
	end
	local lockout = shove ~= nil and Shove.busy(shove) -- a shove's recovery refuses a power press and a cut
	local result = DuelItems.stepHand(hand, tick, record.dt, hand.held ~= 0, record.onFeet, def, cut:busy() or lockout, record.cap)
	-- The aim is the record's own quantized yaw and pitch (the server's rule: no crosshair ray). A press starts a cut only
	-- with no throw pending before or after this record's power edges, and none thrown by it.
	cut:setAim(DuelNet.aimOf(tick), DuelNet.pitchOf(tick))
	if DuelNet.primaryDown(tick) and record.onFeet and not pendingBefore and hand.mode == "Idle" and result ~= "throw" and not lockout then
		cut:begin(item :: any)
	end
	if DuelNet.primaryUp(tick) then
		cut:release()
	end
	if DuelNet.swingCancel(tick) then
		-- Only a preparation still Held can be called off; after the release the cut is committed (Phase 7).
		if cut.phase == "Held" then
			cut:feint()
		end
	end
	DuelEdges.startsShove(shove, tick, if record.upright == nil then record.onFeet else record.upright, cut:busy(), hand.mode)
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
	local lockout = record.shove ~= nil and record.shove.recovery - record.dt > 1e-9 -- as stepFighter sees it after stepping the timer
	return DuelItems.stepHand(probe, record.tick, record.dt, true, record.onFeet, def, cut:busy() or lockout, record.cap) == "throw"
end

-- ---------------------------------------------------------------------------------------------------------
-- Replicated injuries as the client shows them (pure, so the offline specs cover what the client does)

-- What a hit did, from the target's six damages (PracticeTarget.REGIONS order) in the previous and the current pose and the
-- region the cue names. Nil with no previous pose (a first snapshot), no region (an arena contact), an unknown region, or
-- no increase. `result` and `cut` are the cue's own: the caller fills them in (they are empty here).
function DuelEdges.cueDamage(before: { number }?, after: { number }, region: string?): Damage.Event?
	if before == nil or region == nil then
		return nil
	end
	local index = table.find(PracticeTarget.REGIONS, region)
	if index == nil then
		return nil
	end
	local was, now = before[index] or 0, after[index] or 0
	if now <= was then
		return nil
	end
	local threshold = Damage.threshold(region)
	local broke = now >= threshold and was < threshold
	return {
		region = region,
		result = "",
		cut = "",
		amount = now - was,
		dealt = now - was,
		before = was,
		after = now,
		threshold = threshold,
		broke = broke,
		down = broke and Damage.isVital(region),
		ignored = nil,
	}
end

-- The own fighter's HUD line: "" when intact; "LOST: right arm  ·  quick cuts only" and so on; the destroyed line counts
-- down from `destroyedFor` (seconds since the client first saw it destroyed; nil is 0).
function DuelEdges.injuryNotice(values: { number }, destroyedFor: number?): string
	local injury = DuelInjury.fromDamage(values)
	if injury:destroyed() then
		local left = Tuning.Duel.DisabledResetTime - (destroyedFor or 0)
		return string.format("DESTROYED (%s lost)  ·  restoring in %d s", tostring(injury.damage.downBy), math.max(0, math.ceil(left)))
	end
	local lost = {}
	for _, id in PracticeTarget.REGIONS do
		if injury:isBroken(id) then
			table.insert(lost, string.lower((string.gsub(id, "(%l)(%u)", "%1 %2"))))
		end
	end
	if #lost == 0 then
		return ""
	end
	local legs = injury:legs()
	local how = if legs == 0 then "crawling, light throws only" elseif legs == 1 then "hopping" else ""
	if injury:gripSide() == nil then
		how = (if how ~= "" then how .. ", " else "") .. "no hands"
	elseif not injury:canCommit() then
		how = (if how ~= "" then how .. ", " else "") .. "quick cuts only"
	end
	return "LOST: " .. table.concat(lost, ", ") .. (if how ~= "" then "  ·  " .. how else "")
end

local function lossCount(values: { number }): number
	local injury = DuelInjury.fromDamage(values)
	local count = 0
	for _, id in PracticeTarget.REGIONS do
		if injury:isBroken(id) then
			count += 1
		end
	end
	return count
end

-- True when a rebase snapshot holds fewer losses than the pose in force (the 5 s restore): that pose must not re-apply them.
function DuelEdges.supersededBy(rebaseValues: { number }, poseValues: { number }): boolean
	return lossCount(rebaseValues) < lossCount(poseValues)
end

-- The damage array a rebase's controller state implies, on top of the pose in force: the vitals and the legs follow the
-- rebase (destroyed, legMissing[1] left, [2] right); the arms are not part of a controller state and stay as in the pose.
function DuelEdges.rebaseValues(poseValues: { number }, destroyed: boolean, legMissing: { boolean }): { number }
	local out = table.clone(poseValues)
	for index, id in PracticeTarget.REGIONS do
		local broken = if Damage.isVital(id)
			then destroyed
			elseif id == "LeftLeg" then legMissing[1] == true
			elseif id == "RightLeg" then legMissing[2] == true
			else nil
		if broken == true then
			out[index] = math.max(out[index] or 0, Damage.threshold(id))
		elseif broken == false then
			out[index] = 0
		end
	end
	return out
end

-- ---------------------------------------------------------------------------------------------------------
-- Pass 4 Phase 4: reading a cut at normal speed. The cue is a pure function of a fighter's swing state (the own predicted
-- swing, which follows the server's rule, or the opponent's replicated SwingState), so both fighters read the same.

-- `phase` is Idle|Held|Windup|Active|Recovery; `kind` is Quick, Committed, or nil while a press is undecided. `progress`
-- is 0..1 within the phase: Held and Windup the draw toward full (an undecided press: toward the committed threshold),
-- Active and Recovery the share of that phase's time.
export type Cue = { phase: string, kind: string?, progress: number }

-- The fields of Swing.SwingState the cue reads (a Swing's own draw.elapsed and draw.duration fill drawElapsed and drawDuration).
export type CueInput = {
	phase: string,
	kind: string?,
	pressTime: number,
	time: number,
	drawElapsed: number,
	drawDuration: number,
	locked: boolean?, -- false in a Recovery marks a feint's (Swing.recoveryLength); nil counts as a cut's
	interrupted: boolean?, -- true in a Recovery marks a rock interruption's (Tuning.Interrupt.Recovery)
}

local function share(value: number, total: number): number
	if total <= 1e-9 then
		return 1
	end
	return math.clamp(value / total, 0, 1)
end

-- The cue for a swing state; `out` is reused when given.
function DuelEdges.swingCue(state: CueInput, out: Cue?): Cue
	local cue: Cue = out or { phase = "Idle", kind = nil, progress = 0 }
	local phase = state.phase
	cue.phase, cue.kind = phase, nil
	if phase == "Idle" then
		cue.progress = 0
		return cue
	end
	local kind = state.kind
	cue.kind = kind
	if phase == "Held" or phase == "Windup" then
		if kind == nil then
			cue.progress = share(state.pressTime, Tuning.Swing.HoldThreshold)
		else
			cue.progress = share(state.drawElapsed, state.drawDuration)
		end
	elseif phase == "Active" then
		cue.progress = share(state.time, Swing.timing((kind or "Quick") :: Swing.Kind).Active)
	else
		cue.progress = share(state.time, Swing.recoveryLength(kind :: Swing.Kind?, state.locked, state.interrupted))
	end
	return cue
end

-- How a cue is drawn. `color` is r,g,b 0-255; `opacity` (0..1) is the blade overlay, 0 hides it; `glow` is the bright
-- cutting edge (neon) against the dull spent grey; `preview` (0..1) and `previewWidth` (studs) the cut-plane arc, 0
-- hides it; `pulse` marks a committed draw at full; `word` is the HUD word ("" when free).
export type Style = {
	word: string,
	color: { number },
	opacity: number,
	width: number,
	glow: boolean,
	preview: number,
	previewWidth: number,
	pulse: boolean,
}

local QUICK_DRAW = { 255, 205, 80 }
local COMMITTED_DRAW = { 255, 60, 30 }
local UNDECIDED = { 235, 235, 235 }
local QUICK_EDGE = { 215, 245, 255 }
local COMMITTED_EDGE = { 255, 232, 150 }
local SPENT = { 105, 108, 114 }
local SPENT_OPACITY = 0.6
local SPENT_FADE = 0.85 -- share of recovery after which the spent blade fades back to normal

-- The style for a cue. Quick draws pale amber with a thin preview; a committed draw is red-orange, heavier, grows with the
-- draw and pulses at full. Active is a bright edge (committed wider and warmer); recovery is the spent blade, grey with no
-- glow, fading out in the last share so the return to Idle is clear. `out` is reused when given.
function DuelEdges.cueStyle(cue: Cue, out: Style?): Style
	local style: Style = out
		or { word = "", color = UNDECIDED, opacity = 0, width = 0.08, glow = false, preview = 0, previewWidth = 0, pulse = false }
	local p = cue.progress
	local committed = cue.kind == "Committed"
	style.word, style.glow, style.pulse = "", false, false
	style.opacity, style.preview, style.previewWidth = 0, 0, 0
	style.width = if committed then 0.14 else 0.08
	if cue.phase == "Held" or cue.phase == "Windup" then
		style.word = "WINDUP"
		if cue.kind == nil then
			style.color = UNDECIDED
			style.opacity, style.preview, style.previewWidth = 0.2 * p, 0.25 * p, 0.04
		elseif committed then
			style.color = COMMITTED_DRAW
			style.opacity = 0.4 + 0.5 * p
			style.preview, style.previewWidth = 0.5 + 0.5 * p, 0.06 + 0.07 * p
			style.pulse = p >= 1 - 1e-6
		else
			style.color = QUICK_DRAW
			style.opacity = 0.35 + 0.4 * p
			style.preview, style.previewWidth = 0.4 + 0.3 * p, 0.045
		end
	elseif cue.phase == "Active" then
		style.word = "CUTTING"
		style.color = if committed then COMMITTED_EDGE else QUICK_EDGE
		style.opacity, style.glow = 1, true
	elseif cue.phase == "Recovery" then
		style.word = "RECOVERING"
		style.color = SPENT
		local fade = math.clamp((p - SPENT_FADE) / (1 - SPENT_FADE), 0, 1)
		style.opacity = SPENT_OPACITY * (1 - fade * fade * (3 - 2 * fade))
	end
	return style
end

-- True on the frame a fighter becomes free again after recovering (the "ready" flash).
function DuelEdges.cueReady(before: string, after: string): boolean
	return before == "Recovery" and after == "Idle"
end

-- ---------------------------------------------------------------------------------------------------------
-- Pass 4 Phase 4: the server's item impact cue (PoseItem.impact), shown once per rising serial.

export type ImpactInfo = { serial: number, target: number, assignment: number, region: string?, point: Vector3, speed: number }

-- Whether an impact may flash the fighter now in its slot: it struck a fighter (target and assignment non-zero) and that
-- fighter's assignment is still `current`. A replacement in a reused slot has another assignment, so never flashes.
function DuelEdges.impactAttributed(impact: ImpactInfo, current: number?): boolean
	return impact.target ~= 0 and impact.assignment ~= 0 and current ~= nil and impact.assignment == current
end

-- One item's impact record: returns the new seen serial and the impact to show (nil for none). A first sighting (seen nil)
-- only records the serial; an unchanged serial shows nothing; a lower serial (the item was reset) records without showing.
-- An item seen with no impact yet records 0, so its first impact (serial 1) shows, as the sword cue does.
function DuelEdges.impactStep(seen: number?, impact: ImpactInfo?): (number?, ImpactInfo?)
	local newSeen, fresh = DuelEdges.impactSteps(seen, if impact then { impact } else nil)
	return newSeen, fresh[#fresh]
end

-- One item's recent impacts (oldest first): returns the new seen serial and the impacts to draw, in order, each exactly
-- once (serial > seen). A first sighting (seen nil) records the newest serial and draws none (a late join shows no
-- history); an item seen with no impacts records 0, so the session's first impacts all draw. A duplicate or reordered
-- (older) snapshot draws nothing and never lowers `seen`.
function DuelEdges.impactSteps(seen: number?, impacts: { ImpactInfo }?): (number?, { ImpactInfo })
	local fresh: { ImpactInfo } = {}
	if impacts == nil or #impacts == 0 then
		return seen or 0, fresh
	end
	local newest = seen
	for _, impact in impacts do
		if seen ~= nil and impact.serial > seen then
			table.insert(fresh, impact)
		end
		if newest == nil or impact.serial > newest then
			newest = impact.serial
		end
	end
	table.sort(fresh, function(a, b)
		return a.serial < b.serial
	end)
	return newest, fresh
end

-- "ROCK -> HEAD", "ROCK -> LEFT ARM" (with an arrow); nil for an arena contact (dust only) or a hit with no region.
function DuelEdges.impactLabel(itemId: string, target: number, region: string?): string?
	if target == 0 or region == nil then
		return nil
	end
	local spaced = string.gsub(region, "(%l)(%u)", "%1 %2")
	return string.upper(itemId) .. " \u{2192} " .. string.upper(spaced)
end

local IMPACT_FULL_SPEED = 30 -- studs/s of a hard throw: the burst at full size

-- 0.3..1 burst size from the impact speed.
function DuelEdges.impactStrength(speed: number): number
	return 0.3 + 0.7 * math.clamp(speed / IMPACT_FULL_SPEED, 0, 1)
end

return DuelEdges
