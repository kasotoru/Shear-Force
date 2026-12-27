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
export type State = { phase: string, kind: string?, locked: boolean }

local WHITE = { 235, 235, 235 }
local DRAW = { 255, 205, 80 } -- before the commitment point: still cancellable
local COMMITTED = { 255, 90, 50 } -- after the release: no taking it back
local SPENT = { 150, 154, 160 }
local READY = { 120, 235, 150 }
local OPENING = { 90, 220, 255 } -- the opponent's chance (cool, never the sword's orange)

export type Word = { word: string, color: { number } }

-- How long "READY" shows after the own fighter can act again (the caller times it).
SwingCue.ReadyTime = 0.45

-- The word the own fighter sees. `touch` is whether the touch layout is the preferred input (POWER cancels, else right
-- click). `ready` is true during the short window after the fighter became free again.
function SwingCue.own(state: State, touch: boolean, ready: boolean?): Word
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
-- cut recovers (the chance to punish). Nothing for a draw, a cancelled draw or an idle fighter.
function SwingCue.opponent(state: State): Word
	local phase = state.phase
	if phase == "Windup" or phase == "Active" then
		return { word = "FOE COMMITTED", color = COMMITTED }
	elseif phase == "Recovery" and state.locked then
		return { word = "FOE OPENING", color = OPENING }
	end
	return { word = "", color = WHITE }
end

return SwingCue
