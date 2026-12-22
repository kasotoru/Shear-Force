-- Aim-driven neck and waist posture (Posture.luau): vertical limits, yaw wrap, smoothing, and that aiming alone
-- never unbalances a planted robot.

local Tuning = require(Shared.Tuning)
local Posture = require(Shared.Posture)

local P = Tuning.Posture
local DT = 1 / 60

local function settle(state, yaw, pitch, instability, seconds)
	for _ = 1, math.floor(seconds / DT) do
		Posture.step(state, yaw, pitch, instability or 0, DT)
	end
end

T.test("posture: looking straight ahead leaves head and torso neutral", function()
	local s = Posture.new()
	settle(s, 0, 0, 0, 1)
	T.near(s.neckYaw + s.waistYaw + s.neckPitch + s.waistPitch, 0, 1e-6, "neutral")
end)

T.test("posture: looking down bends the torso forward and tilts the head, both within limits", function()
	local s = Posture.new()
	settle(s, 0, Tuning.Camera.MinPitch, 0, 2)
	T.check(s.waistPitch > 0.4, "torso visibly bends forward")
	T.check(s.waistPitch <= P.WaistPitchForwardMax + 1e-6, "torso bend limit")
	T.check(s.neckPitch > 0 and s.neckPitch <= P.NeckPitchDownMax + 1e-6, "head pitches down within its limit")
	T.near(s.waistPitch + s.neckPitch, -Tuning.Camera.MinPitch, 1e-3, "together they cover the aim pitch")
	T.note(string.format("look down %.2f rad: waist %.2f, neck %.2f", Tuning.Camera.MinPitch, s.waistPitch, s.neckPitch))
end)

T.test("posture: looking up leans back a little and stays inside the vertical limits", function()
	local s = Posture.new()
	settle(s, 0, Tuning.Camera.MaxPitch, 0, 2)
	T.check(s.waistPitch < 0 and s.waistPitch >= -P.WaistPitchBackMax - 1e-6, "slight backward bend")
	T.check(s.neckPitch < 0 and s.neckPitch >= -P.NeckPitchUpMax - 1e-6, "head tips up within its limit")
	local extreme = Posture.new()
	settle(extreme, 0, 5, 0, 2) -- far beyond the camera limit
	T.check(extreme.neckPitch >= -P.NeckPitchUpMax - 1e-6 and extreme.waistPitch >= -P.WaistPitchBackMax - 1e-6, "clamped")
	settle(extreme, 0, -5, 0, 2)
	T.check(extreme.neckPitch <= P.NeckPitchDownMax + 1e-6 and extreme.waistPitch <= P.WaistPitchForwardMax + 1e-6, "clamped")
end)

T.test("posture: the head leads and the torso follows partway", function()
	local s = Posture.new()
	Posture.step(s, 0.8, 0, 0, DT * 3)
	T.check(math.abs(s.neckYaw) > math.abs(s.waistYaw), "head ahead of the torso early")
	settle(s, 0.8, 0, 0, 2)
	T.check(s.waistYaw > 0.1 and s.waistYaw < 0.8, "torso turned only part of the way")
	T.near(s.waistYaw + s.neckYaw, 0.8, 1e-3, "head plus torso reach the aim")
end)

T.test("posture: yaw is bounded and wraps without a snap through straight behind", function()
	local s = Posture.new()
	settle(s, 3.0, 0, 0, 3)
	T.check(s.waistYaw <= P.WaistYawMax + 1e-6 and s.neckYaw <= P.NeckYawMax + 1e-6, "yaw limits")
	local before = s.neckYaw + s.waistYaw
	T.check(before > 0, "turned left")
	-- Sweep the aim across the +-pi seam and demand no frame-to-frame jump.
	local previous = before
	local worst = 0
	for index = 0, 120 do
		local yaw = 3.0 + index * 0.02 -- wraps past pi into negative territory
		Posture.step(s, yaw, 0, 0, DT)
		local total = s.neckYaw + s.waistYaw
		worst = math.max(worst, math.abs(total - previous))
		previous = total
	end
	T.check(worst <= (P.NeckMaxRate + P.WaistMaxRate) * DT + 1e-6, "no snap across the wrap: worst step " .. worst)
	-- Once the aim is clearly on the other side, the head follows it.
	settle(s, -2.0, 0, 0, 3)
	T.check(s.neckYaw + s.waistYaw < 0, "now turned right")
	T.near(math.abs(Posture.wrap(3 * math.pi)), math.pi, 1e-6, "wrap helper")
	T.near(Posture.wrap(2 * math.pi + 0.5), 0.5, 1e-6, "wrap helper, offset")
end)

T.test("posture: smoothing is frame-rate independent", function()
	local a, b = Posture.new(), Posture.new()
	for _ = 1, 30 do
		Posture.step(a, 0.6, -0.8, 0, 1 / 60)
	end
	for _ = 1, 120 do
		Posture.step(b, 0.6, -0.8, 0, 1 / 240)
	end
	T.near(a.waistPitch, b.waistPitch, 1e-3, "waist pitch")
	T.near(a.neckYaw, b.neckYaw, 5e-3, "neck yaw")
end)

T.test("posture: instability shrinks the limits so the physical lean stays readable", function()
	local calm, unstable = Posture.new(), Posture.new()
	settle(calm, 0, Tuning.Camera.MinPitch, 0, 2)
	settle(unstable, 0, Tuning.Camera.MinPitch, 1, 2)
	T.check(unstable.waistPitch + unstable.neckPitch < (calm.waistPitch + calm.neckPitch) * 0.6, "bounded while unstable")
end)

T.test("posture: fast mouse movement alone leaves a planted robot standing", function()
	local c = Drive.new()
	local s = Posture.new()
	local yaw = 0
	for index = 1, 600 do
		yaw += 0.9 -- violent spinning, with the pitch slamming between its limits
		local pitch = if index % 20 < 10 then Tuning.Camera.MinPitch else Tuning.Camera.MaxPitch
		local aim = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
		c:step({ move = Vector3.zero, sprint = false, aim = aim }, 1 / 120)
		c:step({ move = Vector3.zero, sprint = false, aim = aim }, 1 / 120)
		local state = c:getState()
		Posture.step(s, yaw - math.atan2(-state.facing.X, -state.facing.Z), pitch, state.stumbleBlend, 1 / 60)
		T.check(state.mode == "Upright", "still upright at frame " .. index)
	end
	local state = c:getState()
	T.check(state.lean.Magnitude < 0.2, "no lean built up")
	T.check(state.velocity.Magnitude < 0.5, "planted")
end)
