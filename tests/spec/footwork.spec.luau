-- Phase 2 footwork: balance comes from where the planted feet are. Ordinary manoeuvres never stumble, a single
-- hard sprint cut is at most a short stumble and never a fall, mirrored manoeuvres give mirrored outcomes, and lateral or backward loads never leave both planted feet
-- bunched on one side of the hips.

local Controller = require(Shared.Controller)
local Footing = require(Shared.Footing)
local World = require(Shared.World)

local OPEN = World.fromLayout({
	{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(600, 1, 600) },
})
local F, B = Drive.FORWARD, Drive.BACK
local DT = 1 / 120

local function dirAt(deg: number): Vector3
	local a = math.rad(deg)
	return Vector3.new(math.sin(a), 0, -math.cos(a))
end

-- Run on open ground; returns the final state.
local function run(sprint: boolean, seconds: number, moveFn: (number) -> Vector3)
	local c = Drive.new(Vector3.new(0, 0, 200), OPEN)
	Drive.run(c, seconds, 120, function(t)
		return moveFn(t), sprint
	end)
	return c:getState()
end

-- Worst bunching seen while both feet are planted: how far the foot on the "wrong" side sits past the hips
-- toward the other foot's side, measured along the body's right. Positive = bunched on one side.
local function bunching(s): number?
	local a, b = s.feet[1], s.feet[2]
	if a.state ~= "Planted" or b.state ~= "Planted" then
		return nil
	end
	local right = Footing.right(s.facing)
	local oa = (a.position - s.position):Dot(right) * a.sideSign
	local ob = (b.position - s.position):Dot(right) * b.sideSign
	-- Bunched means both feet on the same side: one is on its own side, the other crossed past the hips.
	return -math.min(oa, ob)
end

T.test("footwork: walking cuts, zigzags and reversals never stumble", function()
	for _, deg in { 45, 90, 135, 180, -90, -135 } do
		local s = run(false, 3.5, function(t)
			return if t < 1.5 then F else dirAt(deg)
		end)
		T.check(s.counters.stumbles == 0, string.format("walk cut %d: no stumble (got %d)", deg, s.counters.stumbles))
	end
	local zig = run(false, 4, function(t)
		if t < 1.2 then
			return F
		end
		return if math.floor(t / 0.25) % 2 == 0 then dirAt(-80) else dirAt(80)
	end)
	T.check(zig.counters.stumbles == 0, "walk zigzag every 0.25 s: no stumble")
	local rev = run(false, 4, function(t)
		if t < 1.2 then
			return F
		end
		return if math.floor((t - 1.2) / 0.25) % 2 == 0 then B else F
	end)
	T.check(rev.counters.stumbles == 0, "walk reversal every 0.25 s: no stumble")
end)

T.test("footwork: sprint cuts of any sharpness, at any stride phase, stay under control and mirror left and right", function()
	-- Each cut is tried at several moments in the stride, so the result does not hinge on which foot was in the air.
	local PHASES = 6
	local function sweep(deg: number): (number, number, boolean)
		local stumbles, falls, settled = 0, 0, true
		for k = 0, PHASES - 1 do
			local cutAt = 1.5 + k * 0.05
			local s = run(true, 4, function(t)
				return if t < cutAt then F else dirAt(deg)
			end)
			stumbles += math.min(s.counters.stumbles, 1)
			falls += s.counters.falls
			settled = settled and s.mode == "Upright"
		end
		return stumbles, falls, settled
	end
	for _, deg in { 60, 90, 135, 180 } do
		local right, rightFalls, rightSettled = sweep(deg)
		local left, leftFalls, leftSettled = sweep(-deg)
		print(string.format("sprint cut %d: stumbles right %d/%d, left %d/%d", deg, right, PHASES, left, PHASES))
		T.check(rightFalls + leftFalls == 0, string.format("sprint cut %d: never falls", deg))
		T.check(rightSettled and leftSettled, string.format("sprint cut %d: upright at the end", deg))
		T.check(right + left == 0, string.format("sprint cut %d: never stumbles on clear floor (%d, %d)", deg, right, left))
	end
	for _, deg in { 90, 135, 180 } do
		local s = run(false, 4, function(t)
			return if t < 1.5 then F else dirAt(deg)
		end)
		T.check(s.counters.stumbles == 0, string.format("a %d degree cut at walk never stumbles", deg))
	end
end)

T.test("footwork: strafing, cuts and backpedal starts never bunch both planted feet on one side", function()
	local worst = -math.huge
	local function watch(sprint: boolean, aim: Vector3?, moveFn: (number) -> Vector3, seconds: number)
		local c = Controller.new(OPEN, Vector3.new(0, 0, 200), Vector3.new(0, 0, -1))
		for i = 1, math.floor(seconds / DT) do
			local t = i * DT
			c:step({ move = moveFn(t), sprint = sprint, aim = aim }, DT)
			local s = c:getState()
			if s.mode == "Upright" or s.mode == "Stumble" then
				local b = bunching(s)
				if b then
					worst = math.max(worst, b)
				end
			end
		end
	end
	local AIM = Vector3.new(0, 0, -1)
	for _, sprint in { false, true } do
		for _, side in { Drive.RIGHT, Drive.LEFT } do
			watch(sprint, AIM, function()
				return side
			end, 3)
			watch(sprint, AIM, function(t)
				return if t < 1 then F else side
			end, 3)
			watch(sprint, AIM, function(t)
				return if t < 1 then side else -side
			end, 3)
		end
		watch(sprint, AIM, function(t)
			return if t < 1 then F else B
		end, 3)
		watch(sprint, nil, function(t)
			return if t < 1.5 then F else dirAt(135)
		end, 3.5)
		watch(sprint, nil, function(t)
			return if t < 1.5 then F else dirAt(-135)
		end, 3.5)
	end
	print(string.format("worst bunching %.2f studs", worst))
	T.check(worst < 0, string.format("planted feet never bunch on one side (worst %.2f studs past the hips)", worst))
end)

T.test("footwork: running into a wall slides along it instead of tipping over", function()
	local Tuning = require(Shared.Tuning)
	for _, sprint in { false, true } do
		local aim = Tuning.Arena.SpawnFacing
		local c = Controller.new(Drive.arenaWorld(), Tuning.Arena.SpawnPosition, aim)
		local back = -aim
		local right = Vector3.new(-aim.Z, 0, aim.X)
		for i = 1, 360 do
			local t = i * DT
			-- Backpedal into the wall behind the spawn, then keep pushing into it diagonally (3 s in all: any longer
			-- and the sprint reaches the side wall, which is the corner case below).
			c:step({ move = if t < 1.5 then back else (back + right).Unit, sprint = sprint, aim = aim }, DT)
		end
		local s = c:getState()
		T.check(s.counters.falls == 0, string.format("sprint %s: no fall (%s)", tostring(sprint), s.lastReason))
		T.check(s.mode == "Upright", string.format("sprint %s: upright against the wall, mode %s", tostring(sprint), s.mode))
		T.check(s.velocity:Dot(right) > 3, string.format("sprint %s: still moving along the wall", tostring(sprint)))
	end
	-- Into a corner: sprint diagonally until both walls stop the body, and keep pushing.
	local aim = Tuning.Arena.SpawnFacing
	local right = Vector3.new(-aim.Z, 0, aim.X)
	local c = Controller.new(Drive.arenaWorld(), Tuning.Arena.SpawnPosition, aim)
	for _ = 1, 960 do
		c:step({ move = (aim + right).Unit, sprint = true, aim = aim }, DT)
	end
	local s = c:getState()
	T.check(s.velocity.Magnitude < 1, "the corner stopped the body")
	T.check(s.counters.falls == 0 and s.mode == "Upright", string.format("pinned in a corner, still upright (%s)", s.lastReason))
end)
