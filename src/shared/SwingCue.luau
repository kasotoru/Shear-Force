--!strict
-- Pass 4 Phase 7: the words that tell both fighters when a cut is still cancellable, when it is committed and when the
-- attacker can act again. Pure (no Roblox UI), so the offline specs cover the wording.
--
-- The commitment point is the Attack release (Held -> Windup). Before it the preparation can be cancelled (Throw Prep:
-- right mouse button, or POWER on the touch layout); from the release on the cut runs its normal windows. A feint's
-- recovery is a Recovery with `locked == false` (a cut's recovery is always locked); that tells them apart with no
-- extra snapshot field.

local SwingCue = {}

-- The fields of a Swing (or Swing.SwingState) the words read (callers pass a Swing as `:: any`: its phase is a literal union).
export type State = { phase: string, kind: string?, locked: boolean, swings: number? }

-- Phase 8: the newest contact of a fighter (its Swing.Hit, or the replicated HitCue: same fields). It explains a cut's
-- Recovery only when it belongs to the swing now recovering (`swing` equals the fighter's `swings`, mod 65536 like the wire).
export type Contact = { swing: number, result: string, region: string? }

local WHITE = { 235, 235, 235 }
local DRAW = { 255, 205, 80 } -- before the commitment point: still cancellable
local COMMITTED = { 255, 90, 50 } -- after the release: no taking it back
local SPENT = { 150, 154, 160 }
local READY = { 120, 235, 150 }
local OPENING = { 90, 220, 255 } -- the opponent's chance (cool, never the sword's orange)
local HILT = { 255, 150, 210 } -- Phase 8: the hilt took the contact (too close)
local COVER = { 175, 180, 190 } -- Phase 8: cover stopped the blade

-- Why a cut's Recovery began: "hilt" (a fighter hit nearer the grip than the hilt reach), "cover" (arena geometry
-- stopped it), or "" (it swung through or hit normally, or the contact belongs to another swing).
function SwingCue.stop(state: State, contact: Contact?): string
	if contact == nil or state.swings == nil or contact.swing % 65536 ~= (state.swings :: number) % 65536 then
		return ""
	end
	if contact.result == "hilt" then
		return "hilt"
	elseif contact.region == nil then
		return "cover"
	end
	return ""
end

export type Word = { word: string, color: { number } }

-- How long "READY" shows after the own fighter can act again (the caller times it).
SwingCue.ReadyTime = 0.45

-- The word the own fighter sees. `touch` is whether the touch layout is the preferred input (POWER cancels, else right
-- click). `ready` is true during the short window after the fighter became free again.
function SwingCue.own(state: State, touch: boolean, ready: boolean?, contact: Contact?): Word
	local phase = state.phase
	local cancel = if touch then "POWER cancels" else "RMB cancels"
	if phase == "Held" then
		if state.kind == "Committed" then
			return { word = "DRAWN · " .. cancel, color = DRAW }
		end
		return { word = "CUT · " .. cancel, color = if state.kind == nil then WHITE else DRAW }
	elseif phase == "Windup" then
		return { word = "COMMITTED", color = COMMITTED }
	elseif phase == "Active" then
		return { word = "CUTTING", color = COMMITTED }
	elseif phase == "Recovery" then
		if state.locked then
			local why = SwingCue.stop(state, contact)
			if why == "hilt" then
				return { word = "HILT · TOO CLOSE", color = HILT }
			elseif why == "cover" then
				return { word = "BLOCKED · COVER", color = COVER }
			end
			return { word = "RECOVERING", color = SPENT }
		end
		return { word = "CANCELLED", color = SPENT }
	end
	if ready == true then
		return { word = "READY", color = READY }
	end
	return { word = "", color = WHITE }
end

-- The word an opponent's state gives the other fighter: committed from the release through the cut, "OPENING" while a
-- cut recovers (the chance to punish; Phase 8 names a hilt jam or a cover stop), "FOE READY" for a moment once the
-- attacker is free again (`ready`, timed by the caller like the own READY). Nothing for a draw, a cancelled draw or an idle fighter.
function SwingCue.opponent(state: State, contact: Contact?, ready: boolean?): Word
	local phase = state.phase
	if phase == "Windup" or phase == "Active" then
		return { word = "FOE COMMITTED", color = COMMITTED }
	elseif phase == "Recovery" and state.locked then
		local why = SwingCue.stop(state, contact)
		if why == "hilt" then
			return { word = "FOE JAMMED · OPEN", color = OPENING }
		elseif why == "cover" then
			return { word = "FOE BLOCKED · OPEN", color = OPENING }
		end
		return { word = "FOE OPENING", color = OPENING }
	elseif phase == "Idle" and ready == true then
		return { word = "FOE READY", color = READY }
	end
	return { word = "", color = WHITE }
end

return SwingCue
