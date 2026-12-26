--!strict
-- Pass 4 Phase 6 follow-up: the responsive two-thumb layout, pure (numbers only) so it is tested offline.
--
-- Everything is in viewport pixels (origin top-left of the full screen). The zones are fractions of the SAFE rect (the
-- viewport minus the device insets). The buttons are laid out in units of one scale u: on a wide screen u is the safe
-- height (the original layout); on a tall or narrow one u shrinks until the whole button arc clears the stick zone and
-- the top bar, and until no active button touches the centre box the throw HUD uses.

local TouchGestures = require(script.Parent.TouchGestures)

local TouchLayout = {}

export type Insets = { left: number, top: number, right: number, bottom: number }

type Rect = TouchGestures.Rect

local function overlaps(a: Rect, b: Rect): boolean
	return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

local ACTIVE = { "Attack", "ThrowPrep", "Interact", "Recover" }

-- settings = Tuning.Touch
function TouchLayout.compute(settings: any, W: number, H: number, insets: Insets?): TouchGestures.Layout
	local ins = insets or { left = 0, top = 0, right = 0, bottom = 0 }
	local left, top = math.max(ins.left, 0), math.max(ins.top, 0)
	local right, bottom = math.max(ins.right, 0), math.max(ins.bottom, 0)
	local Ws, Hs = math.max(W - left - right, 1), math.max(H - top - bottom, 1)
	local safe: Rect = { x = left, y = top, w = Ws, h = Hs }

	local function zone(z: { x: number, y: number, w: number, h: number }): Rect
		return { x = safe.x + z.x * Ws, y = safe.y + z.y * Hs, w = z.w * Ws, h = z.h * Hs }
	end
	local stickZone, aimZone = zone(settings.StickZone), zone(settings.AimZone)

	local cc = settings.CentreClear
	local centreClear: Rect = { x = W / 2 - cc.halfWidth, y = H / 2 - cc.above, w = cc.halfWidth * 2, h = cc.above + cc.below }

	-- The arc's extent in units, over every button (the disabled Shove included).
	local leftUnits, topUnits = 0, 0
	for _, entry in settings.Buttons do
		leftUnits = math.max(leftUnits, entry.right + entry.size / 2)
		topUnits = math.max(topUnits, entry.bottom + entry.size / 2)
	end
	local stickRight = stickZone.x + stickZone.w
	local fit = math.min(Hs, (safe.x + Ws - (stickRight + settings.ZoneGap)) / leftUnits, (Hs * (1 - settings.AimZone.y)) / topUnits)
	fit = math.max(fit, 1)

	local function buttonsFor(u: number): { [string]: Rect }
		local out: { [string]: Rect } = {}
		for name, entry in settings.Buttons do
			local d = entry.size * u
			out[name :: string] = { x = safe.x + Ws - entry.right * u - d / 2, y = safe.y + Hs - entry.bottom * u - d / 2, w = d, h = d }
		end
		return out
	end
	local function clearOfCentre(buttons: { [string]: Rect }): boolean
		for _, name in ACTIVE do
			local rect = buttons[name]
			if rect ~= nil and overlaps(rect, centreClear) then
				return false
			end
		end
		return true
	end

	-- Shrink to clear the centre, but not below MinUnit (fit wins over the minimum: u never exceeds the fit).
	local u = fit
	local floor = math.min(settings.MinUnit, fit)
	local buttons = buttonsFor(u)
	for _ = 1, 60 do
		if clearOfCentre(buttons) or u * 0.97 < floor then
			break
		end
		u *= 0.97
		buttons = buttonsFor(u)
	end

	local stickRadius = settings.StickRadius * math.min(Hs, Ws)
	local restX = stickZone.x + stickZone.w * 0.5
	local restY = stickZone.y + stickZone.h * 0.62
	local function clampTo(v: number, lo: number, hi: number): number
		if lo > hi then
			return (lo + hi) / 2
		end
		return math.clamp(v, lo, hi)
	end
	restX = clampTo(restX, math.max(safe.x, stickZone.x) + stickRadius, math.min(safe.x + Ws, stickRight) - stickRadius)
	restY = clampTo(restY, safe.y + stickRadius, safe.y + Hs - stickRadius)

	return {
		stickZone = stickZone,
		aimZone = aimZone,
		buttons = buttons,
		stickRadius = stickRadius,
		deadzone = settings.Deadzone,
		sprintThreshold = settings.SprintThreshold,
		dragAims = { Attack = true, ThrowPrep = true },
		viewport = { w = W, h = H },
		safe = safe,
		unit = u,
		stickRest = { x = restX, y = restY },
		centreClear = centreClear,
		minUnitMet = u >= settings.MinUnit,
	}
end

return TouchLayout
