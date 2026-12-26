--!strict
-- Pass 4 Phase 6 Step 1: a throw release uses ONE camera sample. The reviewed Phase 5 build paired the previous frame's
-- camera origin (previewReport) with this frame's yaw/pitch (the record's tick). After a fast turn the shoulder camera
-- has moved, so that pair is not the reticle ray the player sees. The fix pairs the origin and direction of the same
-- frame (ReleaseSample tracker + fill after the camera update). Offline: CameraFraming rebuilds the rendered ray,
-- DuelItems.throwLaunch is the server's aim, ReleaseSample is the tracker that decides which frame's camera is used.

local Tuning = require(Shared.Tuning)
local World = require(Shared.World)
local DuelNet = require(Shared.DuelNet)
local DuelItems = require(Shared.DuelItems)
local CameraFraming = require(Shared.CameraFraming)
local ReleaseSample = require(Shared.ReleaseSample)

local world = World.fromLayout(Tuning.Arena.Boxes)
local Duel = Tuning.Camera.Duel
local Items = Tuning.Duel.Items
local DEFS = Tuning.Pickups.Items
local NONE = Vector3.new(0, 0, 0)
local TOLERANCE = (math.pi / 2 / 127) / 2 + math.pi / 65536 + 1e-4

local function degrees(radians: number): number
	return math.deg(radians)
end

local function angleBetween(a: Vector3, b: Vector3): number
	return math.acos(math.clamp(a.Unit:Dot(b.Unit), -1, 1))
end

local function forwardOf(yaw: number): Vector3
	return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
end

local function sampleTick(yaw: number, pitch: number)
	return DuelNet.quantize(NONE, false, forwardOf(yaw), pitch, false)
end

local function rendered(base: Vector3, yaw: number, pitch: number, boom: number): (Vector3, Vector3)
	local focus = base + Vector3.new(0, Duel.Height, 0)
	return CameraFraming.centerRay(focus, yaw, pitch, Duel.ShoulderRight, Duel.ShoulderUp, Duel.Distance, boom)
end

-- What the server aims along for a throw record: `origin` is the camera origin the client put in the hand report (encoded in
-- the body frame of the record's own state), `tick` carries the aim sample. Returns the launch and the decoded view.
local function release(def: any, state: any, origin: Vector3, tick: any)
	local hold = DuelNet.quantizeHand({
		item = Items.DefaultHold,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		view = DuelNet.toBody(state.position, state.facing, origin, true),
	}) :: DuelNet.HandReport
	local launch = DuelItems.throwLaunch(world, def, state, hold, tick, 1)
	local _, _, _, view = DuelItems.heldPose(state, hold)
	return launch, view
end

-- Perpendicular distance of a point from the reticle line.
local function offLine(point: Vector3, origin: Vector3, ray: Vector3): number
	local d = point - origin
	return (d - ray * d:Dot(ray)).Magnitude
end

-- ---------------------------------------------------------------------------------------------------------
-- 1. The same-frame release regression

local function fastTurnCase(boomOld: number, boomNew: number, label: string)
	local baseOld = Vector3.new(10, 0, 12)
	local baseNew = Vector3.new(10.9, 0, 11.2) -- the fighter moved a little this frame; the focus follows
	local facing = forwardOf(1.0)
	local worstOld, worstNew = 0, math.huge
	local minOld, maxNew = math.huge, 0
	for _, turn in { 60, 75, 90 } do
		for _, pitchChange in { 0.25, -0.35 } do
			local yaw0, pitch0 = 0.2, -0.3
			local yawN = yaw0 + math.rad(turn)
			local pitchN = math.clamp(pitch0 + pitchChange, Duel.MinPitch, Duel.MaxPitch)
			local oldOrigin = rendered(baseOld, yaw0, pitch0, boomOld) -- frame N-1: the reviewed previewReport
			local newOrigin, newRay = rendered(baseNew, yawN, pitchN, boomNew) -- frame N: what the reticle shows
			local tick = sampleTick(yawN, pitchN)
			local state = { position = baseNew, facing = facing, velocity = NONE }
			T.check(angleBetween(DuelNet.lookOf(tick), newRay) <= TOLERANCE, "the record aim is the rendered ray this frame")
			for _, def in DEFS do
				local oldLaunch, oldView = release(def, state, oldOrigin, tick)
				local newLaunch, newView = release(def, state, newOrigin, tick)
				local oldOff = offLine(oldLaunch.aimPoint, newOrigin, newRay)
				local newOff = offLine(newLaunch.aimPoint, newOrigin, newRay)
				local newAngle = angleBetween(newLaunch.aimPoint - newOrigin, newRay)
				T.check((oldView - oldOrigin).Magnitude < 0.02, "old: the server decodes the old origin")
				T.check((newView - newOrigin).Magnitude < 0.02, "new: the server decodes this frame's origin")
				T.check(
					newAngle <= TOLERANCE,
					string.format("%s %s turn %d: new aim angle %.5f degrees", label, def.id, turn, degrees(newAngle))
				)
				T.check(
					newOff < 0.5,
					string.format("%s %s turn %d: new aim point %.3f studs off the reticle ray", label, def.id, turn, newOff)
				)
				T.check(
					oldOff > 2,
					string.format("%s %s turn %d: old pairing is %.3f studs off the reticle ray", label, def.id, turn, oldOff)
				)
				worstOld = math.max(worstOld, oldOff)
				minOld = math.min(minOld, oldOff)
				maxNew = math.max(maxNew, newOff)
				worstNew = math.min(worstNew, newOff)
			end
		end
	end
	T.note(
		string.format(
			"%s: aim point off the reticle ray - old (N-1 origin + N direction) %.2f..%.2f studs, new (one sample) max %.4f studs",
			label,
			minOld,
			worstOld,
			maxNew
		)
	)
end

T.test(
	"release sample: fast turn, release on the same frame - the old origin/direction pairing misses the reticle, one sample does not",
	function()
		fastTurnCase(1, 1, "full boom")
	end
)

T.test("release sample: shortened boom on the release frame (wall or crate pulled the camera in)", function()
	fastTurnCase(1, 0.35, "boom 1 -> 0.35")
	fastTurnCase(0.35, 0.35, "boom 0.35 both")
	fastTurnCase(0.5, 1, "boom 0.5 -> 1")
end)

-- ---------------------------------------------------------------------------------------------------------
-- 2. Tracker semantics

local P1 = Vector3.new(1, 0, 2)
local F1 = Vector3.new(0, 0, -1)

local function builder(log: { any }, camera: { value: any })
	return function(entry: any): any?
		table.insert(log, entry)
		return { camera = camera.value, position = entry.position, facing = entry.facing, item = entry.item }
	end
end

T.test("release sample: a 0-step frame marks nothing and fill does nothing", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local log: { any } = {}
	local camera = { value = "N" }
	T.check(tracker:pendingCount() == 0, "starts empty")
	T.check(tracker:fill(samples, builder(log, camera)) == 0, "fill with nothing pending returns 0")
	T.check(next(samples) == nil and #log == 0, "nothing built")
	T.check(tracker:pendingCount() == 0, "still empty")
end)

T.test("release sample: a 1-step frame is filled once with that frame's camera", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local log: { any } = {}
	local camera = { value = "frame 5" }
	tracker:mark(40, P1, F1, 3)
	T.check(tracker:pendingCount() == 1, "one pending")
	T.check(tracker:fill(samples, builder(log, camera)) == 1, "one filled")
	T.check(samples[40] ~= nil and samples[40].camera == "frame 5", "the sample is this frame's camera")
	T.check(samples[40].item == 3 and (samples[40].position - P1).Magnitude == 0, "the entry carried item and position")
	T.check(tracker:pendingCount() == 0, "pending cleared")
end)

T.test("release sample: multi-step frame - the throw on the first or a middle step uses its own state and this frame's camera", function()
	for _, throwStep in { 1, 2 } do
		local tracker = ReleaseSample.new()
		local samples: { [number]: any } = {}
		local log: { any } = {}
		local camera = { value = "frame 9" }
		-- Three steps; only the throw step marks. The state advances by one stud per step.
		for step = 1, 3 do
			if step == throwStep then
				tracker:mark(100 + step, Vector3.new(step, 0, 0), Vector3.new(0, 0, -step), 2)
			end
		end
		T.check(tracker:pendingCount() == 1, "only the throw step is pending")
		T.check(tracker:fill(samples, builder(log, camera)) == 1, "one filled")
		for step = 1, 3 do
			if step == throwStep then
				local s = samples[100 + step]
				T.check(s ~= nil and s.camera == "frame 9", "this frame's camera")
				T.check(s.position.X == step and s.facing.Z == -step, "the throw record's own state, not the last step's")
			else
				T.check(samples[100 + step] == nil, "non-throw steps stay unset")
			end
		end
	end
end)

T.test("release sample: two throw marks on one frame are both filled with the same camera", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local log: { any } = {}
	local camera = { value = "frame 2" }
	tracker:mark(7, P1, F1, 1)
	tracker:mark(8, P1 + Vector3.new(1, 0, 0), F1, 1)
	T.check(tracker:fill(samples, builder(log, camera)) == 2, "both filled")
	T.check(samples[7].camera == "frame 2" and samples[8].camera == "frame 2", "same camera")
end)

T.test("release sample: a filled sample is frozen across resends, later frames and re-marks", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local log: { any } = {}
	local camera = { value = "frame A" }
	tracker:mark(12, P1, F1, 1)
	tracker:fill(samples, builder(log, camera))
	local first = samples[12]
	-- Resend frames: nothing pending, the camera has moved on.
	camera.value = "frame B"
	T.check(tracker:fill(samples, builder(log, camera)) == 0, "a later frame fills nothing")
	T.check(samples[12] == first and first.camera == "frame A", "the stored sample is untouched")
	-- Even if the same seq is marked again (a resend of the record), the stored sample wins.
	tracker:mark(12, P1 + Vector3.new(5, 0, 0), F1, 1)
	T.check(tracker:fill(samples, builder(log, camera)) == 0, "no overwrite")
	T.check(samples[12] == first, "still the first sample")
	T.check(tracker:pendingCount() == 0, "the re-mark did not stay pending")
	T.check(#log == 1, "build ran once")
end)

T.test("release sample: build returning nil leaves the sample unset (server default hold)", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	tracker:mark(3, P1, F1, 9)
	T.check(tracker:fill(samples, function(_entry: any): any?
		return nil
	end) == 0, "nothing filled")
	T.check(samples[3] == nil, "unset")
	T.check(tracker:pendingCount() == 0, "pending is dropped, not carried")
	-- A later frame with a camera does not backfill it.
	local log: { any } = {}
	T.check(tracker:fill(samples, builder(log, { value = "later" })) == 0, "no backfill")
	T.check(samples[3] == nil, "still unset")
end)

T.test("release sample: pending never carries to the next frame; clear drops it", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local log: { any } = {}
	tracker:mark(20, P1, F1, 1)
	tracker:fill(samples, builder(log, { value = "frame 1" }))
	T.check(tracker:pendingCount() == 0, "empty after fill")
	T.check(tracker:fill(samples, builder(log, { value = "frame 2" })) == 0, "next frame has nothing")
	tracker:mark(21, P1, F1, 1)
	tracker:mark(22, P1, F1, 1)
	T.check(tracker:pendingCount() == 2, "two pending")
	tracker:clear()
	T.check(tracker:pendingCount() == 0, "clear empties")
	T.check(tracker:fill(samples, builder(log, { value = "frame 3" })) == 0, "nothing after clear")
	T.check(samples[21] == nil and samples[22] == nil, "cleared marks are never filled")
end)

T.test("release sample: end to end - a tracker-filled sample releases along the reticle on a fast-turn frame", function()
	local tracker = ReleaseSample.new()
	local samples: { [number]: any } = {}
	local baseNew = Vector3.new(10.9, 0, 11.2)
	local facing = forwardOf(1.0)
	local yawN, pitchN = 0.2 + math.rad(80), -0.1
	local origin, ray = rendered(baseNew, yawN, pitchN, 0.4)
	local tick = sampleTick(yawN, pitchN)
	tracker:mark(55, baseNew, facing, 1)
	tracker:fill(samples, function(entry: any): any?
		return { view = DuelNet.toBody(entry.position, entry.facing, origin, true) }
	end)
	local state = { position = baseNew, facing = facing, velocity = NONE }
	local hold = DuelNet.quantizeHand({
		item = Items.DefaultHold,
		right = Vector3.new(1, 0, 0),
		up = Vector3.new(0, 1, 0),
		view = samples[55].view,
	}) :: DuelNet.HandReport
	local launch = DuelItems.throwLaunch(world, DEFS[1], state, hold, tick, 1)
	T.check(angleBetween(launch.aimPoint - origin, ray) <= TOLERANCE, "aim point on the reticle ray")
end)
