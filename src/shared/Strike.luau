--!strict
-- Pass 3 blade contact. The cutting part of the blade (from Tuning.Strike.BladeStart past the grip to the tip) is
-- sampled at fixed points; Swing hands over the ordered attack poses of one fixed tick (sub-stepped along the arc, so
-- a wide or fast cut is swept along its real path, not a chord), and every sample is swept as a small sphere from
-- each pose to the next against the arena boxes and the practice target's boxes. The earliest contact wins: the
-- arena (a crate or wall in the way) ends the swing there, and a target part names its region. Ties in time go to the
-- sample nearer the grip (the blade meets the nearer object first), then to the box listed first.
--
-- Clean or glancing, decided once at the contact and deterministic:
--   edge  how squarely the blade's leading edge drives along its motion at the contact (motion . edge), so a blade
--         dragged sideways or backwards by the body's own movement glances;
--   bite  how much of the cutting blade is inside the region a short way (BiteDistance at the contact point) further
--         along the same arc; a tip or corner clip bites only a sliver.
-- Clean needs edge >= CleanEdge and bite >= CleanBite. A blade already inside a box when its active window starts
-- glances (no entry face). Pure Luau plus Vector3.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local PracticeTarget = require(script.Parent.PracticeTarget)

local Settings = Tuning.Strike

export type Box = PracticeTarget.Box

-- The part of an attack pose the blade test reads (Swing.Pose has all of these).
export type BladePose = { grip: Vector3, blade: Vector3, tip: Vector3, edge: Vector3 }

export type Scene = {
	boxes: { Box }, -- the arena first, then the target's parts
	target: PracticeTarget.Target?,
	removed: { [string]: boolean }, -- regions that no longer take hits (Phase 3 breaks)
}

export type Contact = {
	box: Box,
	interval: number, -- which pose-to-pose interval (1-based)
	t: number, -- fraction through it
	sample: number,
	along: number, -- studs from the grip along the blade
	point: Vector3,
	normal: Vector3?, -- the entry face's outward normal; nil when the blade started inside
	motion: Vector3, -- the sample's displacement over the interval
}

local Strike = {}

-- Distances from the grip of the blade samples, from BladeStart to the tip.
function Strike.alongs(gripToTip: number): { number }
	local from = Settings.BladeStart
	local length = math.max(gripToTip - from, 0)
	local count = math.max(1, math.ceil(length / Settings.SampleSpacing))
	local result = table.create(count + 1)
	for i = 0, count do
		table.insert(result, from + length * i / count)
	end
	return result
end

-- The arena as oriented boxes (World boxes are axis-aligned).
function Strike.worldBoxes(world: World.World): { Box }
	local boxes: { Box } = {}
	for _, box in world.boxes do
		local half = (box.max - box.min) * 0.5
		table.insert(boxes, PracticeTarget.box(box.name, nil, (box.min + box.max) * 0.5, Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), half))
	end
	return boxes
end

function Strike.scene(world: World.World, target: PracticeTarget.Target?): Scene
	local boxes = Strike.worldBoxes(world)
	if target then
		for _, box in target.boxes do
			table.insert(boxes, box)
		end
	end
	return { boxes = boxes, target = target, removed = {} }
end

-- Phase 3: a broken region takes no further hits (the blade passes where its parts were).
function Strike.removeRegion(scene: Scene, region: string)
	scene.removed[region] = true
end

-- Every region takes hits again (R).
function Strike.restore(scene: Scene)
	table.clear(scene.removed)
end

-- Segment a->b against the box grown by `radius` (slab test). Returns the entry fraction (0 if a is inside) and the
-- entry face normal (nil if inside), the exit fraction, or nil when they do not meet within [0, 1].
function Strike.clip(box: Box, a: Vector3, b: Vector3, radius: number): (number?, Vector3?, number)
	local da, db = a - box.center, b - box.center
	local axes = { box.right, box.up, box.back }
	local halves = { box.half.X + radius, box.half.Y + radius, box.half.Z + radius }
	local tEnter, tExit = -math.huge, math.huge
	local normal: Vector3? = nil
	for i = 1, 3 do
		local axis = axes[i]
		local pa, pb = da:Dot(axis), db:Dot(axis)
		local d = pb - pa
		local h = halves[i]
		if math.abs(d) < 1e-12 then
			if pa < -h or pa > h then
				return nil, nil, 0
			end
		else
			local t1, t2 = (-h - pa) / d, (h - pa) / d
			local faceSign = -1 -- entering through the -h face when moving in +axis
			if t1 > t2 then
				t1, t2 = t2, t1
				faceSign = 1
			end
			if t1 > tEnter then
				tEnter = t1
				normal = axis * faceSign
			end
			if t2 < tExit then
				tExit = t2
			end
			if tEnter > tExit then
				return nil, nil, 0
			end
		end
	end
	if tExit < 0 or tEnter > 1 then
		return nil, nil, 0
	end
	if tEnter < 0 then
		return 0, nil, tExit
	end
	return tEnter, normal, tExit
end

-- Whether a point is inside the box grown by `radius`.
local function inside(box: Box, p: Vector3, radius: number): boolean
	local d = p - box.center
	return math.abs(d:Dot(box.right)) <= box.half.X + radius
		and math.abs(d:Dot(box.up)) <= box.half.Y + radius
		and math.abs(d:Dot(box.back)) <= box.half.Z + radius
end

local function samplePoints(pose: BladePose, alongs: { number }): { Vector3 }
	local points = table.create(#alongs)
	for _, along in alongs do
		table.insert(points, pose.grip + pose.blade * along)
	end
	return points
end

-- The first contact of the blade swept through `poses` (in order), or nil.
function Strike.firstContact(scene: Scene, poses: { BladePose }): Contact?
	if #poses < 2 then
		return nil
	end
	local gripToTip = (poses[1].tip - poses[1].grip).Magnitude
	local alongs = Strike.alongs(gripToTip)
	local radius = Settings.BladeRadius
	local previous = samplePoints(poses[1], alongs)
	for interval = 1, #poses - 1 do
		local current = samplePoints(poses[interval + 1], alongs)
		-- A sphere around everything this interval sweeps, to skip far boxes.
		local a, b = poses[interval], poses[interval + 1]
		local middle = (a.grip + a.tip + b.grip + b.tip) * 0.25
		local reach = math.max(
			(a.grip - middle).Magnitude,
			(a.tip - middle).Magnitude,
			(b.grip - middle).Magnitude,
			(b.tip - middle).Magnitude
		) + radius
		local best: Contact? = nil
		for _, box in scene.boxes do
			local region = box.region
			if (region == nil or not scene.removed[region]) and (box.center - middle).Magnitude <= box.radius + reach then
				for sample = 1, #alongs do
					local from, to = previous[sample], current[sample]
					local t, normal = Strike.clip(box, from, to, radius)
					if t ~= nil then
						local leader = best
						local better = leader == nil or t < leader.t - 1e-9 or (math.abs(t - leader.t) <= 1e-9 and sample < leader.sample)
						if better then
							best = {
								box = box,
								interval = interval,
								t = t,
								sample = sample,
								along = alongs[sample],
								point = from:Lerp(to, t),
								normal = normal,
								motion = to - from,
							}
						end
					end
				end
			end
		end
		if best ~= nil then
			return best
		end
		previous = current
	end
	return nil
end

-- Studs of the cutting blade (pose) inside any box of `region` (the largest single overlap), or inside `box` alone
-- for an arena box.
function Strike.bite(scene: Scene, box: Box, pose: BladePose): number
	local from = pose.grip + pose.blade * Settings.BladeStart
	local to = pose.tip
	local length = (to - from).Magnitude
	local best = 0
	for _, other in scene.boxes do
		if other == box or (box.region ~= nil and other.region == box.region) then
			local t0, _, t1 = Strike.clip(other, from, to, 0)
			if t0 ~= nil then
				best = math.max(best, (math.min(t1, 1) - t0) * length)
			end
		end
	end
	return best
end

-- How squarely the leading edge drives along the motion (1 square, 0 or less flat or backwards).
function Strike.edgeAlignment(contact: Contact, pose: BladePose): number
	local motion = contact.motion
	if motion.Magnitude < 1e-6 then
		return 0
	end
	return motion.Unit:Dot(pose.edge)
end

-- Phase 8: where along the blade a contact fell. Near the grip ("hilt") a fighter hit is crowded, not cut.
function Strike.zone(along: number): string
	return if along < Settings.HiltReach then "hilt" else "blade"
end

function Strike.classify(edge: number, bite: number, startedInside: boolean): string
	if startedInside then
		return "glance"
	end
	return if edge >= Settings.CleanEdge and bite >= Settings.CleanBite then "clean" else "glance"
end

-- The first box the ray from `origin` along unit `direction` meets within `maxDistance`, ignoring boxes it starts
-- inside: its distance and the box, or nil.
function Strike.raycast(scene: Scene, origin: Vector3, direction: Vector3, maxDistance: number): (number?, Box?)
	local finish = origin + direction * maxDistance
	local best: number? = nil
	local bestBox: Box? = nil
	for _, box in scene.boxes do
		local region = box.region
		if region == nil or not scene.removed[region] then
			local t, normal = Strike.clip(box, origin, finish, 0)
			if t ~= nil and normal ~= nil and (best == nil or t < (best :: number)) then
				best, bestBox = t, box
			end
		end
	end
	if best == nil then
		return nil, nil
	end
	return (best :: number) * maxDistance, bestBox
end

-- Whether a point is inside any live target box (for the specs and the debug view).
function Strike.insideTarget(scene: Scene, p: Vector3): Box?
	for _, box in scene.boxes do
		local region = box.region
		if region ~= nil and not scene.removed[region] and inside(box, p, 0) then
			return box
		end
	end
	return nil
end

return Strike
