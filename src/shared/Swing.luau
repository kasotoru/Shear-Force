--!strict
-- Pass 3 sword swings: the state machine for left mouse with the sword held, and the one ordered attack pose (grip,
-- blade and hand) that the view draws and the hit sweep will use. Pure Luau plus Vector3, like Pickups: the client
-- view only draws what this module says, and the offline specs run it unchanged.
--
-- One left press is one gesture and chooses its action when it goes down (Swing.press):
--   a throw pending (Charging or Set)  -> throws once (Pickups.fire); the release does nothing
--   the sword held, nothing pending    -> a swing starts drawing ("Held")
--   anything else                      -> nothing (the rock or an empty hand has no attack)
-- Phases (`phase`):
--   Idle      nothing pending.
--   Held      the button is down. The blade draws back from the guard; past HoldThreshold the gesture is the
--             committed cut (`kind` = "Committed") and it holds at full draw until released. This is the only phase
--             that can be called off (Swing.feint).
--   Windup    released: a tap finishes the short quick windup; a committed cut finishes its draw. The release is the
--             COMMITMENT POINT (Phase 7): from here the cut always runs its Windup, Active and Recovery windows.
--   Active    the blade sweeps from the windup angle to the end angle. The aim (yaw and height) is locked here.
--   Recovery  the blade returns to the guard and the arm to the carry pose; then Idle. A cut's recovery has `locked`
--             true and lasts Tuning.Swing.<kind>.Recovery; a feint's (below) has `locked` false and lasts
--             Tuning.Swing.FeintRecovery (Swing.recoveryTime).
-- Any phase but Idle blocks throwing (Swing.powerPress) and a fresh press (Swing.begin).
--
-- Cancelling (Phase 7). Before the release the preparation can be called off on purpose: Swing.feint (the Throw Prep
-- press while Attack is held, sent as the swingCancel bit) lowers the blade through a short Recovery without contact.
-- After the release nothing a player does ends the cut: the swingCancel bit is ignored outside Held. Only involuntary
-- interruptions still use Swing.cancel (straight to Idle): a fall, the item lost, a grip change, an injury, reset,
-- a rebase or restore, a stale Held with no input.

local Tuning = require(script.Parent.Tuning)
local Pickups = require(script.Parent.Pickups)
local ItemFlight = require(script.Parent.ItemFlight)
local Strike = require(script.Parent.Strike)
local ArmChain = require(script.Parent.ArmChain)

local Settings = Tuning.Swing
local Rig = Tuning.Rig
local UP = Vector3.new(0, 1, 0)
-- wristSide: the weight of the first guess against the forearm's part across the blade. Both are at most 1 long, so
-- above 1 their difference is never zero and the hand's up axis never flips.
local HAND_UP_GUESS = 3

export type Phase = "Idle" | "Held" | "Windup" | "Active" | "Recovery"
export type Kind = "Quick" | "Committed"
export type Timing = typeof(Settings.Quick)

-- The attack frame: horizontal forward (the aim's yaw) and the plane's pitch toward the aim height. `side` is the
-- hand that holds the sword (Phase 4): +1 the right (the default), -1 the left, which mirrors the whole pose.
export type Aim = { forward: Vector3, pitch: number, side: number? }

-- The attack pose in world space. The sword's local Y is `blade` (grip to tip), its local X is `edge` (the leading
-- edge faces the motion during a cut) and the grip point sits at `grip`. The right hand's frame (`handRight`,
-- `handUp` toward the wrist, `handBack` = its local Z) is centred at `handCenter`; the wrist joint is at `wrist`.
export type Pose = {
	angle: number,
	weight: number, -- 0 the carry pose .. 1 the swing pose (1 throughout Active)
	center: Vector3, -- the fan's centre
	grip: Vector3,
	blade: Vector3,
	edge: Vector3,
	tip: Vector3,
	handCenter: Vector3,
	handRight: Vector3,
	handUp: Vector3,
	handBack: Vector3,
	wrist: Vector3,
	shoulder: Vector3, -- the nominal shoulder of an upright torso turned to the aim; the one the pose was built against (the combat shoulder when given)
	forward: Vector3, -- the attack frame's horizontal forward
	pitch: number, -- the aim pitch the pose was built from (FighterBody.combatShoulder reads forward and pitch).
	-- It is the swing's own clamped aim pitch, not the camera's: every machine has it exactly, so the combat torso
	-- (Posture.goal) is built from it everywhere.
	elbow: Vector3?, -- only on a resolved pose (Swing.solve): the holding arm's solved elbow
	elbowHint: Vector3, -- where the elbow bends toward
	side: number, -- the holding hand: +1 right, -1 left (Phase 4)
}

type Segment = { from: number, to: number, duration: number, elapsed: number }

-- What a swing hit (Phase 2): the first contact of its active window. `region` is nil for arena geometry.
export type Hit = {
	serial: number, -- counts every hit this session, so the view shows each one once
	swing: number, -- the swing it belongs to (Swing.swings at the time)
	cut: Kind,
	region: string?,
	part: string, -- the box hit: a target part or an arena box name
	result: string, -- "clean" or "glance"; "hilt" for a fighter contact nearer the grip than Tuning.Strike.HiltReach
	point: Vector3,
	normal: Vector3?, -- nil when the blade started its active window inside the box
	box: Strike.Box, -- the box itself (the duel names its owner from it)
	along: number, -- studs from the grip
	edge: number,
	bite: number,
	angle: number, -- blade angle at the contact
}

-- Pass 4: a compact snapshot of a swing's state (the duel's pose snapshots carry it): enough for a client to restore
-- the server's swing exactly at one input record and replay its own later records on top (Swing.capture/restore).
-- `item` is the position of the swing's item in Tuning.Pickups.Items (0 none); `yaw` is the locked or live aim forward
-- as radians (the CameraRig convention: forward = (-sin, 0, -cos)); `hit` says this swing already met something.
export type SwingState = {
	phase: Phase,
	kind: Kind?,
	item: number,
	pressTime: number,
	engaged: number,
	time: number,
	drawFrom: number,
	drawTo: number,
	drawDuration: number,
	drawElapsed: number,
	activeFrom: number,
	recoverFrom: number,
	yaw: number,
	pitch: number,
	side: number,
	locked: boolean,
	hit: boolean,
	swings: number,
	hits: number,
	interrupts: number, -- Phase 9: preparations a rock impact broke (Swing.interrupt); only rises (u16 on the wire)
	interrupted: boolean, -- this Recovery is an interruption's (Tuning.Interrupt.Recovery long)
	allowCommitted: boolean,
	enabled: boolean,
}

local Swing = {}
Swing.__index = Swing

export type Swing = typeof(setmetatable(
	{} :: {
		phase: Phase,
		kind: Kind?, -- nil while a press is still undecided
		itemId: string?, -- the item the swing started with
		pressTime: number, -- seconds the button has been held (fixed step)
		engaged: number, -- seconds since the press (the blend in)
		time: number, -- seconds into Active or Recovery
		draw: Segment, -- the windup's angle over time
		activeFrom: number,
		aim: Aim, -- live until Active, then locked
		locked: boolean,
		swings: number, -- cuts that reached Active since the session started
		quick: number,
		committed: number,
		cancels: number,
		feints: number, -- preparations called off on purpose (Swing.feint); also counted in `cancels`
		lastEvent: string,
		-- Phase 2: hits.
		scene: Strike.Scene?, -- what the blade can hit; nil sweeps nothing
		prevAngle: number, -- the active window's last swept pose
		prevWaist: Vector3?,
		prevShoulder: Vector3?, -- the last swept pose's shoulder, as an offset from its waist
		-- The holding shoulder for a sweep made through step/stepHeld with no explicit one (nil: the nominal shoulder).
		shoulderSource: ((Aim, number) -> Vector3)?,
		recoverFrom: number, -- the angle recovery starts from (the end angle, or where the blade stopped)
		hit: Hit?, -- this swing's contact, if any (kept after the swing for the debug view)
		hits: number,
		interrupts: number, -- preparations a rock impact broke (Swing.interrupt); also counted in `cancels`
		interrupted: boolean, -- the current Recovery is an interruption's, not a feint's or a cut's
		outcome: string, -- how the last cut ended: "cutting", "no contact", "<region> clean|glance|hilt", "stopped by <box>"
		trail: { Vector3 }, -- the tip's swept path through this swing's active window
		-- Phase 4 limits (Swing.setLimits): which hand holds, whether a hold may become the committed cut, whether
		-- the sword can swing at all.
		side: number,
		allowCommitted: boolean,
		enabled: boolean,
	},
	Swing
))

local function smooth(t: number): number
	local u = math.clamp(t, 0, 1)
	return u * u * (3 - 2 * u)
end

function Swing.timing(kind: Kind): Timing
	return if kind == "Committed" then Settings.Committed else Settings.Quick
end

local function drawAngle(draw: Segment): number
	return draw.from + (draw.to - draw.from) * smooth(draw.elapsed / draw.duration)
end

local function startRecovery(self: Swing, from: number)
	self.phase = "Recovery"
	self.time = 0
	self.recoverFrom = from
	self.interrupted = false
end

-- How long a recovery lasts: a cut's (`locked`) by its kind, a feint's (not locked) the short fixed lowering. A state
-- that does not say whether it is locked counts as a cut.
function Swing.recoveryLength(kind: Kind?, locked: boolean?, interrupted: boolean?): number
	if interrupted == true then
		return Tuning.Interrupt.Recovery
	end
	if locked == false then
		return Settings.FeintRecovery
	end
	return Swing.timing(kind or "Quick").Recovery
end

-- The length of this swing's Recovery (when it is in one).
function Swing.recoveryTime(self: Swing): number
	return Swing.recoveryLength(self.kind, self.locked, self.interrupted)
end

-- `scene` (Strike.scene) is what the blade can hit; without it the swing sweeps nothing (Phase 1 behaviour).
function Swing.new(scene: Strike.Scene?): Swing
	return setmetatable({
		phase = "Idle" :: Phase,
		kind = nil :: Kind?,
		itemId = nil :: string?,
		pressTime = 0,
		engaged = 0,
		time = 0,
		draw = { from = Settings.GuardAngle, to = Settings.GuardAngle, duration = 1, elapsed = 0 },
		activeFrom = Settings.GuardAngle,
		aim = { forward = Vector3.new(0, 0, -1), pitch = 0, side = 1 },
		locked = false,
		swings = 0,
		quick = 0,
		committed = 0,
		cancels = 0,
		feints = 0,
		lastEvent = "",
		scene = scene,
		prevAngle = Settings.GuardAngle,
		prevWaist = nil :: Vector3?,
		prevShoulder = nil :: Vector3?,
		shoulderSource = nil :: ((Aim, number) -> Vector3)?,
		recoverFrom = Settings.GuardAngle,
		hit = nil :: Hit?,
		hits = 0,
		interrupts = 0,
		interrupted = false,
		outcome = "",
		trail = {},
		side = 1,
		allowCommitted = true,
		enabled = true,
	}, Swing)
end

-- Phase 4: the injuries' limits. `side` is the holding hand (+1 right, -1 left); changing it cancels a swing in
-- progress (the grip moved to the other hand). Without `allowCommitted` a hold stays the quick cut; without
-- `enabled` the sword does not swing (throws still work).
function Swing.setLimits(self: Swing, side: number, allowCommitted: boolean, enabled: boolean)
	if side ~= self.side or (not enabled and self.enabled) then
		self:cancel(if side ~= self.side then "grip changed" else "cannot swing")
	end
	self.side = side
	self.aim.side = side
	self.allowCommitted = allowCommitted
	self.enabled = enabled
end

-- Whether a swing is under way (any phase but Idle): throwing is blocked.
function Swing.busy(self: Swing): boolean
	return self.phase ~= "Idle"
end

-- Whether the item in hand can swing.
function Swing.canSwing(item: Pickups.Item?): boolean
	return item ~= nil and item.id == Settings.Item
end

-- Back to Idle at once. Returns whether a swing was pending (counted as a cancel).
function Swing.cancel(self: Swing, why: string): boolean
	local was = self.phase ~= "Idle"
	if was then
		self.cancels += 1
		self.lastEvent = "cancelled (" .. why .. ")"
	end
	self.phase = "Idle"
	self.kind = nil
	self.itemId = nil
	self.pressTime, self.engaged, self.time = 0, 0, 0
	self.locked = false
	self.interrupted = false
	return was
end

-- Call off the preparation on purpose (Phase 7): only while Held, i.e. before the release (the commitment point). The
-- blade lowers from where the draw has got to through a short Recovery (Tuning.Swing.FeintRecovery, `locked` stays false
-- which tells it from a cut's recovery); no swing is counted, nothing is swept, and no new action starts until it ends.
-- Returns whether it took effect; in any other phase it does nothing.
function Swing.feint(self: Swing): boolean
	if self.phase ~= "Held" then
		return false
	end
	self.kind = self.kind or "Quick"
	startRecovery(self, drawAngle(self.draw))
	self.locked = false
	self.hit = nil
	self.outcome = "feinted"
	table.clear(self.trail)
	self.cancels += 1
	self.feints += 1
	self.lastEvent = "feinted"
	return true
end

-- A rock impact breaks the preparation (Phase 9): only while Held (before the release), like a feint, so a cut after its
-- release is never interrupted. The blade lowers from where the draw has got to through a Recovery of
-- Tuning.Interrupt.Recovery (longer than a feint's, so it can be punished); no swing is counted and nothing is swept.
-- Returns whether it took effect; in any other phase it does nothing. The caller applies the strength, region and
-- immunity rules (DuelSession).
function Swing.interrupt(self: Swing): boolean
	if self.phase ~= "Held" then
		return false
	end
	self.kind = self.kind or "Quick"
	startRecovery(self, drawAngle(self.draw))
	self.locked = false
	self.interrupted = true
	self.hit = nil
	self.outcome = "interrupted"
	table.clear(self.trail)
	self.cancels += 1
	self.interrupts += 1
	self.lastEvent = "interrupted"
	return true
end

-- Reset (R): Idle, nothing pending. Counters are kept for review.
function Swing.reset(self: Swing)
	self:cancel("reset")
	self.lastEvent = ""
end

-- The live aim; once the active window starts the swing keeps the aim it had then.
function Swing.setAim(self: Swing, forward: Vector3, pitch: number)
	if self.locked then
		return
	end
	local flat = Vector3.new(forward.X, 0, forward.Z)
	if flat.Magnitude > 1e-6 then
		self.aim.forward = flat.Unit
	end
	self.aim.pitch = math.clamp(pitch, -Settings.MaxPitchDown, Settings.MaxPitchUp)
end

-- The waist (the pivot the torso turns about) for a body, as the view draws it: the hips at the stance crouch plus
-- the stumble crouch, then half the pelvis.
function Swing.waist(position: Vector3, crouch: number, stumbleBlend: number): Vector3
	return position + UP * (Rig.HipHeight - crouch - Rig.StumbleCrouch * stumbleBlend + Rig.PelvisSize.Y * 0.5)
end

local function frame(forward: Vector3): (Vector3, Vector3)
	return forward, Vector3.new(-forward.Z, 0, forward.X) -- forward, right
end

-- The deep-aim ramp: 0 at and above -DeepOnset, rising as a square to 1 at the lowest aim (-MaxPitchDown). Only a deep
-- downward aim gets the extra tilt below, so a moderate low cut still reaches the legs and only the lowest ones
-- sweep down to the crate top (cover).
local function deep(pitch: number): number
	local s = math.clamp((-pitch - Settings.DeepOnset) / math.max(Settings.MaxPitchDown - Settings.DeepOnset, 1e-6), 0, 1)
	return s * s
end

-- How far the fan's centre has risen (negative: dropped) at aim `pitch`, and by how much the plane tilts. Level and up are
-- the plain linear rules; a deep downward aim adds DeepPlaneTilt radians (at the lowest aim). The centre is not dropped
-- further: it would pull the grip out of the arm's reach.
local function centerRise(pitch: number): number
	return pitch * Settings.CenterRisePerPitch
end

local function planeTilt(pitch: number): number
	return pitch * Settings.PlaneTilt - Settings.DeepPlaneTilt * deep(pitch)
end

-- The fan's centre for a waist and aim (it rises and drops with the aim height).
function Swing.center(waist: Vector3, aim: Aim): Vector3
	local forward, right = frame(aim.forward)
	right *= aim.side or 1
	local c = Settings.Center
	return waist + right * c.X + UP * (c.Y + centerRise(aim.pitch)) + forward * (c.Z + Settings.DeepCenterForward * deep(aim.pitch))
end

-- The plane pitch that makes a cut pass `rise` studs above the level fan centre at `ahead` studs along the aim: the
-- centre rises CenterRisePerPitch per radian and the plane tilts by PlaneTilt of the pitch (plus the deep-aim extras), so it solves centerRise(p) + ahead * tan(planeTilt(p)) = rise
-- (increasing in p) by bisection, clamped to the pitch limits.
local function pitchFor(rise: number, ahead: number): number
	local lo, hi = -Settings.MaxPitchDown, Settings.MaxPitchUp
	local function height(p: number): number
		-- The deep aim moves the centre forward too, which shortens the distance still to cover.
		return centerRise(p) + (ahead - Settings.DeepCenterForward * deep(p)) * math.tan(planeTilt(p))
	end
	if rise <= height(lo) then
		return lo
	elseif rise >= height(hi) then
		return hi
	end
	for _ = 1, 24 do
		local mid = (lo + hi) * 0.5
		if height(mid) < rise then
			lo = mid
		else
			hi = mid
		end
	end
	return (lo + hi) * 0.5
end

-- Aim height from the crosshair. When the crosshair's first hit (`hitDistance` along the ray: the target or the arena)
-- lies within the blade's reach ahead of the fan's centre, the plane pitches toward that point, so the cut passes
-- through what the crosshair is on. Otherwise it pitches toward the ray's point `StrikeReach` studs ahead (measured
-- along the aim's horizontal forward). Clamped.
function Swing.aimPitch(waist: Vector3, forward: Vector3, rayOrigin: Vector3, rayDirection: Vector3, hitDistance: number?): number
	local flat = Vector3.new(forward.X, 0, forward.Z)
	local f = if flat.Magnitude > 1e-6 then flat.Unit else Vector3.new(0, 0, -1)
	local level = { forward = f, pitch = 0 }
	local center = Swing.center(waist, level)
	if hitDistance ~= nil then
		local point = rayOrigin + rayDirection * hitDistance
		local ahead = (point - center):Dot(f)
		if ahead <= Settings.AimReach then
			return pitchFor(point.Y - center.Y, math.max(ahead, Settings.MinAimAhead))
		end
	end
	local along = rayDirection:Dot(f)
	local point: Vector3
	if along > 1e-3 then
		local t = (Settings.StrikeReach - (rayOrigin - center):Dot(f)) / along
		point = rayOrigin + rayDirection * math.max(t, 0)
	else
		point = rayOrigin + rayDirection * Settings.StrikeReach
	end
	return pitchFor(point.Y - center.Y, Settings.StrikeReach)
end

-- Left button down. `ready` is whether the robot can act (on its feet, cursor locked). A pending throw has priority
-- and fires once through Pickups.fire with `makeLaunch`; otherwise a held sword starts a swing. Returns the action
-- taken ("throw", "swing" or ""), and for a throw its launch and charge.
function Swing.press(
	self: Swing,
	pickups: Pickups.Pickups,
	ready: boolean,
	makeLaunch: (Pickups.Item, number) -> ItemFlight.Launch
): (string, ItemFlight.Launch?, number)
	if not ready then
		return "", nil, 0
	end
	if pickups:charging() then
		if self.phase ~= "Idle" then
			return "", nil, 0 -- cannot happen (charging is refused while swinging), kept as a guard
		end
		local launch, charge = pickups:fire(makeLaunch)
		if launch ~= nil then
			return "throw", launch, charge
		end
		return "", nil, 0
	end
	if Swing.begin(self, pickups:heldItem()) then
		return "swing", nil, 0
	end
	return "", nil, 0
end

-- Start drawing a swing with `item` in hand (the left press that no throw claims): only the sword, only from Idle, only
-- when the sword can swing at all. Returns whether it started. The duel drives it straight from a fighter's hand.
function Swing.begin(self: Swing, item: Pickups.Item?): boolean
	if self.phase ~= "Idle" or not self.enabled or not Swing.canSwing(item) then
		return false
	end
	self.phase = "Held"
	self.kind = nil
	self.itemId = (item :: Pickups.Item).id
	self.pressTime, self.engaged, self.time = 0, 0, 0
	self.locked = false
	-- A hold draws toward the committed cut's windup; when only quick cuts are possible, toward the quick one.
	local draw = if self.allowCommitted then Settings.Committed else Settings.Quick
	self.draw = { from = Settings.GuardAngle, to = draw.WindupAngle, duration = draw.Windup, elapsed = 0 }
	self.lastEvent = "drawing"
	return true
end

local function startActive(self: Swing)
	self.phase = "Active"
	self.time = 0
	self.activeFrom = drawAngle(self.draw)
	self.locked = true
	self.swings += 1
	if self.kind == "Committed" then
		self.committed += 1
	else
		self.quick += 1
	end
	self.lastEvent = (if self.kind == "Committed" then "committed" else "quick") .. " cut"
	self.prevAngle = self.activeFrom
	self.prevWaist = nil
	self.prevShoulder = nil
	self.recoverFrom = Swing.timing(self.kind :: Kind).EndAngle
	self.hit = nil
	self.outcome = "cutting"
	table.clear(self.trail)
end

local function activeAngle(self: Swing, time: number): number
	local timing = Swing.timing(self.kind :: Kind)
	return self.activeFrom + (timing.EndAngle - self.activeFrom) * smooth(time / timing.Active)
end

-- Everything a contact test needs about one swept interval, captured when the sweep happens (Swing.request), so the
-- same interval can be judged later against other boxes (the duel's deferred verdict) and give what an immediate sweep
-- against them would have given.
export type Sweep = {
	fromAngle: number,
	fromWaist: Vector3,
	angle: number,
	waist: Vector3,
	fromShoulder: Vector3, -- the holding shoulder at each end, as offsets from that end's waist
	shoulder: Vector3,
	aim: Aim,
	roll: number,
	kind: Kind,
	swing: number,
}

-- Capture the sweep to (angle, waist) and make it the swept pose: the next sweep starts here. No contact is tested.
-- `shoulder` is the holding arm's posed shoulder at this pose (FighterBody.combatShoulder; nil: the nominal one).
function Swing.request(self: Swing, angle: number, waist: Vector3, shoulder: Vector3?): Sweep
	local at = shoulder or Swing.shoulder(waist, self.aim.forward, self.aim.side)
	local offset = at - waist
	local request: Sweep = {
		fromAngle = self.prevAngle,
		fromWaist = self.prevWaist or waist,
		angle = angle,
		waist = waist,
		fromShoulder = self.prevShoulder or offset,
		shoulder = offset,
		aim = { forward = self.aim.forward, pitch = self.aim.pitch, side = self.aim.side },
		roll = self:roll(),
		kind = self.kind :: Kind,
		swing = self.swings,
	}
	self.prevAngle, self.prevWaist, self.prevShoulder = angle, waist, offset
	return request
end

-- The pure half of a sweep: the blade's poses through the interval, and the first contact against `scene` (nil: none).
-- The hit's `serial` is 0 until Swing.sweep or Swing.settle counts it. Also returns the poses and the tip at the contact.
local function probe(request: Sweep, scene: Strike.Scene?): (Hit?, { Pose }, Vector3?)
	local fromAngle, angle, aim, roll = request.fromAngle, request.angle, request.aim, request.roll
	local steps = math.max(1, math.ceil(math.abs(angle - fromAngle) / Tuning.Strike.MaxSubAngle))
	local poses: { Pose } = table.create(steps + 1)
	local angles = table.create(steps + 1)
	local waists = table.create(steps + 1)
	local offsets = table.create(steps + 1)
	for i = 0, steps do
		local s = i / steps
		local a = fromAngle + (angle - fromAngle) * s
		local w = request.fromWaist:Lerp(request.waist, s)
		table.insert(angles, a)
		table.insert(waists, w)
		local offset = request.fromShoulder:Lerp(request.shoulder, s)
		table.insert(offsets, offset)
		table.insert(poses, Swing.combatPoseAt(w, aim, roll, a, w + offset))
	end
	if scene == nil then
		return nil, poses, nil
	end
	local blades: { Strike.BladePose } = table.create(#poses)
	for _, pose in poses do
		table.insert(blades, { grip = pose.grip, blade = pose.blade, tip = pose.tip, edge = pose.edge })
	end
	local contact = Strike.firstContact(scene, blades)
	if contact == nil then
		return nil, poses, nil
	end
	local k = contact.interval
	local contactAngle = angles[k] + (angles[k + 1] - angles[k]) * contact.t
	local contactWaist = waists[k]:Lerp(waists[k + 1], contact.t)
	local contactShoulder = contactWaist + offsets[k]:Lerp(offsets[k + 1], contact.t)
	local atContact = Swing.combatPoseAt(contactWaist, aim, roll, contactAngle, contactShoulder)
	-- The bite: the same arc carried on BiteDistance at the contact point.
	local direction = if angle >= fromAngle then 1 else -1
	local ahead = Swing.combatPoseAt(
		contactWaist,
		aim,
		roll,
		contactAngle + direction * Tuning.Strike.BiteDistance / (Settings.GripRadius + contact.along),
		contactShoulder
	)
	local bite = Strike.bite(scene, contact.box, ahead)
	local edge = Strike.edgeAlignment(contact, poses[k])
	return {
		serial = 0,
		swing = request.swing,
		cut = request.kind,
		region = contact.box.region :: string?,
		part = contact.box.name,
		box = contact.box,
		result = if contact.box.region ~= nil and Strike.zone(contact.along) == "hilt"
			then "hilt"
			else Strike.classify(edge, bite, contact.normal == nil),
		point = contact.point,
		normal = contact.normal,
		along = contact.along,
		edge = edge,
		bite = bite,
		angle = contactAngle,
	},
		poses,
		atContact.tip
end

-- The first contact of a captured sweep against `scene`. Pure: nothing in any swing changes.
function Swing.contact(request: Sweep, scene: Strike.Scene?): Hit?
	local hit = probe(request, scene)
	return hit
end

-- Sweep the blade from the last swept pose to (angle, waist) through sub-steps of at most MaxSubAngle along the arc.
-- Returns the hit, or nil. `scene` is what the blade can hit (the duel builds one per simulation time).
function Swing.sweep(self: Swing, scene: Strike.Scene?, angle: number, waist: Vector3, shoulder: Vector3?): Hit?
	local request = Swing.request(self, angle, waist, shoulder)
	local hit, poses, contactTip = probe(request, scene)
	if hit == nil then
		for i = 2, #poses do
			table.insert(self.trail, poses[i].tip)
		end
		return nil
	end
	table.insert(self.trail, contactTip :: Vector3)
	self.hits += 1
	hit.serial = self.hits
	return hit
end

-- A sweep whose verdict waits (the duel's pending queue): the swept pose advances and the tip path is drawn, but no
-- contact is tested or counted. Returns the captured sweep for Swing.contact and Swing.settle.
function Swing.defer(self: Swing, angle: number, waist: Vector3, shoulder: Vector3?): Sweep
	local request = Swing.request(self, angle, waist, shoulder)
	local _, poses = probe(request, nil)
	for i = 2, #poses do
		table.insert(self.trail, poses[i].tip)
	end
	return request
end

-- A decided contact for an earlier sweep of this swing (`swingNo`, made when the swing was `activeTime` seconds into
-- Active). Counts the hit (serial, hits) as an immediate one would. The swing has kept advancing provisionally: when it
-- is still the same swing and still Active or Recovery, it takes the state an immediate hit would have left by now:
-- Recovery from the hit angle, advanced by the steps since (no rewind). Otherwise (it ended, was cancelled, or a newer
-- swing runs) it is left alone. Returns whether the swing state was set.
function Swing.settle(self: Swing, hit: Hit, swingNo: number, activeTime: number): boolean
	self.hits += 1
	hit.serial = self.hits
	-- A feint's recovery (not locked) belongs to no cut: a verdict of an earlier swing must not act on it.
	if self.swings ~= swingNo or not self.locked or (self.phase ~= "Active" and self.phase ~= "Recovery") then
		return false
	end
	local timing = Swing.timing(self.kind :: Kind)
	local elapsed = if self.phase == "Active" then self.time - activeTime else (timing.Active - activeTime) + self.time
	elapsed = math.max(elapsed, 0)
	self.hit = hit
	self.outcome = if hit.region then string.format("%s %s", hit.region, hit.result) else "stopped by " .. hit.part
	self.lastEvent = string.format("%s cut: %s", hit.cut, self.outcome)
	startRecovery(self, hit.angle)
	self.time = elapsed
	if elapsed >= Swing.recoveryTime(self) - 1e-9 then
		self.phase = "Idle"
		self.kind = nil
		self.itemId = nil
		self.locked = false
		self.lastEvent = "recovered"
	end
	return true
end

-- Left button up. Only a swing still Held responds: a tap becomes the quick cut, a hold lets the committed cut go.
-- Returns the cut released ("Quick" or "Committed") or "" (nothing: a throw's release, a cancelled gesture, no
-- swing).
function Swing.release(self: Swing): string
	if self.phase ~= "Held" then
		return ""
	end
	if self.kind == nil then
		self.kind = "Quick"
		local quick = Settings.Quick
		local current = drawAngle(self.draw)
		self.draw = { from = current, to = math.max(current, quick.WindupAngle), duration = quick.Windup, elapsed = 0 }
	end
	self.phase = "Windup"
	if self.draw.elapsed >= self.draw.duration - 1e-6 then
		startActive(self)
	end
	return if self.kind == "Committed" then "Committed" else "Quick"
end

-- Right button down: refused while swinging ("blocked"), otherwise Pickups.beginCharge's answer.
function Swing.powerPress(self: Swing, pickups: Pickups.Pickups): string
	if self.phase ~= "Idle" then
		return "blocked"
	end
	return pickups:beginCharge()
end

-- One fixed tick, after Pickups.step. A swing whose item left the hand, or with the robot off its feet, is cancelled.
-- `waist` (Swing.waist of the body this tick) lets the active window sweep the blade against the scene; without it
-- nothing is swept.
function Swing.step(self: Swing, dt: number, pickups: Pickups.Pickups, onFeet: boolean, waist: Vector3?)
	Swing.stepHeld(self, dt, pickups.held, onFeet, waist)
end

-- Swing.step for a caller with no Pickups (the duel's hand): `held` is the id of the item in hand, or nil.
function Swing.stepHeld(self: Swing, dt: number, held: string?, onFeet: boolean, waist: Vector3?)
	local angle = Swing.advance(self, dt, held, onFeet)
	if angle == nil then
		return
	end
	local hit: Hit? = nil
	if waist ~= nil then
		local source = self.shoulderSource
		local shoulder = if source then source(self.aim, self.side) else nil
		hit = Swing.sweep(self, self.scene, angle, waist, shoulder)
	end
	Swing.resolve(self, angle, hit, waist ~= nil)
end

-- The time half of a tick: everything Swing.step does but the sweep. `held` is the id of the item in hand. Returns the
-- blade angle to sweep when the swing is in its active window this tick (then Swing.resolve must follow with the
-- contact, or nil), else nil.
function Swing.advance(self: Swing, dt: number, held: string?, onFeet: boolean): number?
	if self.phase == "Idle" then
		return nil
	end
	if held == nil or held ~= self.itemId then
		self:cancel("item lost")
		return nil
	end
	if not onFeet then
		self:cancel("fell")
		return nil
	end
	self.engaged += dt
	local phase = self.phase
	if phase == "Held" then
		self.pressTime += dt
		self.draw.elapsed = math.min(self.draw.elapsed + dt, self.draw.duration)
		if self.kind == nil and self.allowCommitted and self.pressTime >= Settings.HoldThreshold then
			self.kind = "Committed"
			self.lastEvent = "committed: drawn, release to cut"
		end
	elseif phase == "Windup" then
		self.draw.elapsed = math.min(self.draw.elapsed + dt, self.draw.duration)
		if self.draw.elapsed >= self.draw.duration - 1e-6 then
			startActive(self)
		end
	elseif phase == "Active" then
		local duration = Swing.timing(self.kind :: Kind).Active
		self.time = math.min(self.time + dt, duration)
		return activeAngle(self, self.time)
	elseif phase == "Recovery" then
		self.time += dt
		if self.time >= Swing.recoveryTime(self) - 1e-9 then
			self.phase = "Idle"
			self.kind = nil
			self.itemId = nil
			self.locked = false
			self.lastEvent = "recovered"
		end
	end
	return nil
end

-- The end of an active tick: `hit` is what the sweep to `angle` met first (nil: nothing); `swept` whether a sweep was
-- made at all (a swing with no body to sweep reports no contact verdict).
function Swing.resolve(self: Swing, angle: number, hit: Hit?, swept: boolean)
	if self.phase ~= "Active" then
		return
	end
	if hit ~= nil then
		self.hit = hit
		self.outcome = if hit.region then string.format("%s %s", hit.region, hit.result) else "stopped by " .. hit.part
		self.lastEvent = string.format("%s cut: %s", hit.cut, self.outcome)
		startRecovery(self, hit.angle)
		return
	end
	local duration = Swing.timing(self.kind :: Kind).Active
	if self.time >= duration - 1e-9 then
		if self.hit == nil and swept then
			self.outcome = "no contact"
			self.lastEvent = (if self.kind == "Committed" then "Committed" else "Quick") .. " cut: no contact"
		end
		startRecovery(self, angle)
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Snapshots (Pass 4)

local function itemIndex(id: string?): number
	if id == nil then
		return 0
	end
	for index, def in Tuning.Pickups.Items do
		if def.id == id then
			return index
		end
	end
	return 0
end

function Swing.capture(self: Swing): SwingState
	local forward = self.aim.forward
	return {
		phase = self.phase,
		kind = self.kind,
		item = itemIndex(self.itemId),
		pressTime = self.pressTime,
		engaged = self.engaged,
		time = self.time,
		drawFrom = self.draw.from,
		drawTo = self.draw.to,
		drawDuration = self.draw.duration,
		drawElapsed = self.draw.elapsed,
		activeFrom = self.activeFrom,
		recoverFrom = self.recoverFrom,
		yaw = math.atan2(-forward.X, -forward.Z) % (2 * math.pi),
		pitch = self.aim.pitch,
		side = self.side,
		locked = self.locked,
		hit = self.hit ~= nil,
		swings = self.swings,
		hits = self.hits,
		interrupts = self.interrupts,
		interrupted = self.phase == "Recovery" and self.interrupted,
		allowCommitted = self.allowCommitted,
		enabled = self.enabled,
	}
end

-- Put a captured state into `self` (counters of quick/committed/cancels and the trail stay as they are; the scene too).
-- A restored swing has no `hit` record: the state's `hit` only says it met something.
function Swing.restore(self: Swing, state: SwingState)
	self.phase = state.phase
	self.kind = state.kind
	local def = if state.item ~= 0 then Tuning.Pickups.Items[state.item] else nil
	self.itemId = if def then def.id else nil
	self.pressTime, self.engaged, self.time = state.pressTime, state.engaged, state.time
	self.draw = { from = state.drawFrom, to = state.drawTo, duration = state.drawDuration, elapsed = state.drawElapsed }
	self.activeFrom, self.recoverFrom = state.activeFrom, state.recoverFrom
	self.aim = { forward = Vector3.new(-math.sin(state.yaw), 0, -math.cos(state.yaw)), pitch = state.pitch, side = state.side }
	self.side = state.side
	self.locked = state.locked
	self.hit = nil
	self.swings, self.hits = state.swings, state.hits
	self.interrupts, self.interrupted = state.interrupts, state.interrupted
	self.allowCommitted, self.enabled = state.allowCommitted, state.enabled
	self.prevAngle = self.activeFrom
	self.prevWaist = nil
	self.prevShoulder = nil
	table.clear(self.trail)
end

-- 0..1 through the active window (nil outside it).
function Swing.activeProgress(self: Swing): number?
	if self.phase ~= "Active" then
		return nil
	end
	return math.clamp(self.time / Swing.timing(self.kind :: Kind).Active, 0, 1)
end

-- The blade angle and the carry-to-swing weight now.
function Swing.angleAndWeight(self: Swing): (number, number)
	local phase = self.phase
	if phase == "Held" or phase == "Windup" then
		return drawAngle(self.draw), smooth(self.engaged / Settings.BlendIn)
	elseif phase == "Active" then
		return activeAngle(self, self.time), 1
	elseif phase == "Recovery" then
		local u = smooth(self.time / Swing.recoveryTime(self))
		return self.recoverFrom + (Settings.GuardAngle - self.recoverFrom) * u, 1 - u
	end
	return Settings.GuardAngle, 0
end

-- The roll of the cut plane now: a press still undecided draws on the quick cut's flat plane; once it is the
-- committed cut the plane rolls over to the diagonal through the rest of the draw, so nothing jumps.
function Swing.roll(self: Swing): number
	local quick, committed = Settings.Quick.Roll, Settings.Committed.Roll
	if self.kind ~= "Committed" then
		return quick
	end
	if self.phase == "Held" or self.phase == "Windup" or (self.phase == "Recovery" and not self.locked) then
		local span = Settings.Committed.Windup - Settings.HoldThreshold
		return quick + (committed - quick) * smooth((self.draw.elapsed - Settings.HoldThreshold) / span)
	end
	return committed
end

-- The elbow hint in world space for an attack frame (`side` -1 mirrors it for the left hand).
function Swing.elbowHint(forward: Vector3, side: number?): Vector3
	local f, right = frame(forward)
	right *= side or 1
	local h = Settings.ElbowHint
	return right * h.X + UP * h.Y + f * h.Z
end

-- The elbow hint for an arm from `shoulder` to `wrist`. The elbow is undefined where the wrist lies along the hint from
-- the shoulder (ArmChain.reachTo projects the hint off that line, and nothing is left), and the combat wrist crosses
-- there. So as the wrist comes within ElbowBlendNone of the hint, a share of ElbowHintNear (square to the hint) is added,
-- ElbowNearShare of it from ElbowBlendFull inward. The sum then lies along the wrist only about 55 degrees from the
-- hint toward ElbowHintNear (out to the side and back, level with the shoulder), where the low cuts do not take the
-- wrist, instead of on the hint itself. (It cannot be removed altogether: a direction square to the wrist that varies
-- with it must vanish somewhere.) A function of the two points and the attack frame alone (no state); ElbowBlendNone
-- or more from the hint it is Swing.elbowHint exactly. The hint's other side is left alone: the wrist stays clear of it.
function Swing.elbowPole(forward: Vector3, side: number, shoulder: Vector3, wrist: Vector3): Vector3
	local hint = Swing.elbowHint(forward, side)
	local reach = wrist - shoulder
	if reach.Magnitude < 1e-6 then
		return hint
	end
	local along = hint.Unit
	local none, full = math.cos(Settings.ElbowBlendNone), math.cos(Settings.ElbowBlendFull)
	local u = math.clamp((reach.Unit:Dot(along) - none) / (full - none), 0, 1)
	if u == 0 then
		return hint
	end
	local f, right = frame(forward)
	right *= side
	local n = Settings.ElbowHintNear
	local near = right * n.X + UP * n.Y + f * n.Z
	near = (near - along * near:Dot(along)).Unit
	return along + near * (Settings.ElbowNearShare * u * u * (3 - 2 * u))
end

-- The nominal shoulder of the holding arm for a waist and attack frame (an upright torso turned to the aim).
function Swing.shoulder(waist: Vector3, forward: Vector3, side: number?): Vector3
	local _, right = frame(forward)
	right *= side or 1
	return waist + UP * (Rig.TorsoSize.Y - 0.2) + right * (Rig.TorsoSize.X * 0.5 + Rig.ArmThickness * 0.5 + 0.05)
end

-- The shoulder the view draws the holding arm from (`side` is Pose.side: +1 the right, -1 the left).
function Swing.shoulderOf(waist: Vector3, forward: Vector3, side: number): Vector3
	return Swing.shoulder(waist, forward, side)
end

-- How far the cut has reached out at blade angle `angle`: 1 at Settings.ExtensionAngle, falling in a parabola to 0 at
-- ExtensionSpan either side (and 0 beyond it). The draw angles (Windup) and the end of the cut sit outside it.
function Swing.extension(angle: number): number
	local u = (angle - Settings.ExtensionAngle) / Settings.ExtensionSpan
	return math.max(0, 1 - u * u)
end

-- The hand's up axis (across the blade, toward the wrist) for a grip held from `shoulder`: `guess`, turned away from the
-- part of the forearm that lies across the blade. One fixed pass (no search), continuous in the pose; a hand it leaves
-- too near the forearm is cocked and rolled clear by Swing.armChain.
local function wristSide(grip: Vector3, blade: Vector3, guess: Vector3, shoulder: Vector3, forward: Vector3, side: number): Vector3
	local offset = Tuning.Arm.GripOffset
	local handBack = -blade
	local handUp = guess
	local target = grip
	for _ = 1, 1 do
		local elbow, _, wrist = ArmChain.reachTo(shoulder, target, Swing.elbowPole(forward, side, shoulder, target))
		local forearm = (wrist - elbow).Unit
		local up = guess * HAND_UP_GUESS - (forearm - blade * forearm:Dot(blade))
		if up.Magnitude > 1e-4 then
			handUp = up.Unit
		end
		local handRight = handUp:Cross(handBack)
		local center = grip - (handRight * (offset.X * side) + handUp * offset.Y + handBack * offset.Z)
		target = center + handUp * (Rig.HandSize.Y * 0.5)
	end
	return handUp
end

-- The attack pose at blade angle `angle` on the plane given by `aim` and `roll`, for a body whose waist is `waist`.
-- Everything about the blade comes from here: the view draws it and the hit sweep sweeps it.
-- `reach` (default 1) scales the cut's reaching out (Swing.extension): the sweep and the Active pose use 1, the draw 0.
local function buildPose(
	waist: Vector3,
	aim: Aim,
	roll: number,
	angle: number,
	weight: number,
	reach: number,
	push: number,
	at: Vector3?
): Pose
	local side = aim.side or 1
	local forward, right = frame(aim.forward)
	right *= side -- the left hand's pose is the right's mirror image
	-- The plane is tilted by only PlaneTilt of the aim pitch (the rest of the aim height is the centre's rise).
	local tilt = planeTilt(aim.pitch)
	local cp, sp = math.cos(tilt), math.sin(tilt)
	-- The plane: its forward pitched toward the aim height, its side axis rolled up on the right.
	local planeForward = forward * cp + UP * sp
	local pitchedUp = UP * cp - forward * sp
	local planeSide = right * math.cos(roll) + pitchedUp * math.sin(roll)
	local normal = planeForward:Cross(planeSide).Unit * side -- the blade's flat faces this way (mirrored with the side)
	local radial = planeForward * math.cos(angle) + planeSide * math.sin(angle)
	local tangent = planeSide * math.cos(angle) - planeForward * math.sin(angle) -- toward the windup side
	local center = Swing.center(waist, aim)
	local grip = center + radial * (Settings.GripRadius + Settings.Extension * Swing.extension(angle) * reach + push)
	local blade = radial
	local edge = -tangent -- a cut runs from the windup side across: the leading edge faces that way
	local item = Pickups.findDef(Settings.Item)
	local gripToTip = if item then item.Bounds.Y * 0.5 - item.GripPoint.Y else 4.3
	local shoulder = at or Swing.shoulder(waist, forward, side)
	-- The hand: its front (-Z) along the blade, its up (toward the wrist) pointing back at the shoulder as far as the
	-- blade allows. Where the blade points nearly straight away from the shoulder that direction is ill-defined, so a
	-- fixed share of the plane's upper normal keeps it continuous. For a posed shoulder `at`, wristSide then turns it to
	-- the side of the elbow the arm will have.
	local handBack = -blade
	local toShoulder = shoulder - grip
	-- The direction fades out as the grip comes near the shoulder (no unit vector there: it would swing wildly).
	local toShoulderDir = toShoulder / math.max(toShoulder.Magnitude, Settings.HandUpFade)
	local handUp = (toShoulderDir - blade * toShoulderDir:Dot(blade)) * Settings.HandUpShoulder - normal * Settings.HandUpNormal
	if handUp.Magnitude < 1e-4 then
		handUp = -normal
	end
	handUp = handUp.Unit
	if at then
		handUp = wristSide(grip, blade, handUp, shoulder, forward, side)
	end
	local handRight = handUp:Cross(handBack)
	-- The wrist is cocked back along the blade (the hand turns about its own right axis) the way a fist wraps a hilt,
	-- so the forearm meets the hand at an obtuse angle even when the arm is stretched along the blade.
	local cock, turn = math.cos(Settings.WristCock), math.sin(Settings.WristCock)
	handUp, handBack = handUp * cock + handBack * turn, handBack * cock - handUp * turn
	local offset = Tuning.Arm.GripOffset
	-- grip = handCenter + handRight*offset.X + handUp*offset.Y + handBack*offset.Z
	-- The mirrored hand is a left hand: its grip offset across the palm mirrors too.
	local handCenter = grip - (handRight * (offset.X * side) + handUp * offset.Y + handBack * offset.Z)
	local wrist = handCenter + handUp * (Rig.HandSize.Y * 0.5)
	return {
		angle = angle,
		weight = weight,
		center = center,
		grip = grip,
		blade = blade,
		edge = edge,
		tip = grip + blade * gripToTip,
		handCenter = handCenter,
		handRight = handRight,
		handUp = handUp,
		handBack = handBack,
		wrist = wrist,
		shoulder = shoulder,
		forward = forward,
		pitch = aim.pitch,
		elbowHint = Swing.elbowHint(forward, side),
		side = side,
	}
end

-- The grip's path (how far the cut reaches out, `t`, and how far the grip is drawn in or pushed out, `push`) is that of
-- the upright torso's nominal shoulder, so a bent torso never makes a cut reach further or lower (low cover stays). With
-- `shoulder` (the posed combat shoulder) the hand is turned for that shoulder's arm; Swing.solve then holds the arm's
-- own limits from there, moving the grip only when it must.
function Swing.poseAt(waist: Vector3, aim: Aim, roll: number, angle: number, weight: number, reach: number?, shoulder: Vector3?): Pose
	local scale = reach or 1
	local t, push = scale, 0
	local function build(nextT: number, nextPush: number): (Pose, number)
		t, push = nextT, nextPush
		local built = buildPose(waist, aim, roll, angle, weight, nextT, nextPush, nil)
		return built, (built.wrist - built.shoulder).Magnitude
	end
	local pose, d = build(scale, 0)
	local arm = Rig.UpperArmLength + Rig.ForeArmLength
	-- A high or low aim moves the fan's centre away from the shoulder: the reaching out gives way so the wrist stays
	-- within MaxArmReach of the arm's length (the cut then reaches less far, never beyond the arm).
	local cap = arm * Settings.MaxArmReach
	if scale > 0 and d > cap then
		local bent, d0 = build(0, 0)
		if d0 >= cap then
			-- Even unextended the grip is beyond the arm (a very high or low aim): draw the grip in toward the centre.
			local pull = 0
			pose, d = bent, d0
			for _ = 1, 4 do
				pull = math.max(pull - (d - cap) / 0.8, 0.2 - Settings.GripRadius)
				pose, d = build(0, pull)
				if d <= cap + 1e-3 then
					break
				end
			end
		else
			local share = scale
			for _ = 1, 3 do
				share *= math.clamp((cap - d0) / math.max(d - d0, 1e-6), 0, 1)
				pose, d = build(share, 0)
				if d <= cap + 1e-3 then
					break
				end
			end
		end
	end
	-- The draw over the shoulder would put the wrist almost on the shoulder, the forearm folded flat on the upper arm and
	-- the hand on it: the grip's radius grows until the wrist is at least MinArmReach of the arm's length away.
	local floor = arm * Settings.MinArmReach
	if d < floor then
		local out = 0
		for _ = 1, 4 do
			out += (floor - d) / 0.8
			pose, d = build(scale, out)
			if d >= floor - 1e-3 then
				break
			end
		end
	end
	if shoulder then
		return buildPose(waist, aim, roll, angle, weight, t, push, shoulder)
	end
	return pose
end

-- The combat geometry at full swing from a posed shoulder: what the sweep sweeps.
function Swing.combatPoseAt(waist: Vector3, aim: Aim, roll: number, angle: number, shoulder: Vector3): Pose
	return Swing.solve(Swing.poseAt(waist, aim, roll, angle, 1, 1, shoulder), shoulder)
end

-- The attack pose now for a body whose waist is `waist`, or nil when Idle. With `shoulder` (the holding arm's posed
-- shoulder) it is the resolved pose (Swing.solve): the geometry drawn, swept and hit.
function Swing.pose(self: Swing, waist: Vector3, shoulder: Vector3?): Pose?
	if self.phase == "Idle" then
		return nil
	end
	local angle, weight = self:angleAndWeight()
	-- The draw and a feint's lowering keep the arm bent; the cut reaches out; the recovery draws it back in (fast: weight to the fourth keeps the wrist step small).
	local phase = self.phase
	local reach = if phase == "Active" then 1 elseif phase == "Recovery" and self.locked then weight * weight * weight * weight else 0
	local pose = Swing.poseAt(waist, self.aim, self:roll(), angle, weight, reach, shoulder)
	return if shoulder then Swing.solve(pose, shoulder) else pose
end

-- ---------------------------------------------------------------------------------------------------------
-- The holding arm as one reachable chain

export type ArmChain = {
	shoulder: Vector3,
	elbow: Vector3,
	pole: Vector3, -- the elbow hint the arm was solved with (Swing.elbowPole)
	wrist: Vector3,
	handCenter: Vector3,
	handUp: Vector3, -- the hand's frame as drawn (the pose's, rolled about the blade only to keep clear of the forearm)
	handRight: Vector3,
	grip: Vector3,
	reached: boolean,
	shortBy: number, -- studs the pose's wrist lay beyond reach (0 when reached)
	bend: number, -- radians at the elbow: 0 is straight
	handClear: number, -- radians between the hand's up axis and the forearm: larger is clearer (pi: a straight wrist)
}

-- Resolve shoulder, elbow, wrist, hand and grip as one chain of the rig's arm lengths for `pose` from `shoulder`. The
-- elbow bends toward `elbowHint` (default: the continuous Swing.elbowPole for the pose). When the pose's own hand frame
-- would fold the hand back on the forearm (below Settings.HandClear), the hand cocks further back about the grip and
-- then rolls about the blade through the grip toward clear (`handUp`, `handRight` and the wrist follow). Continuity
-- comes first: a nearly folded wrist can stay below HandClear rather than flip sides (Founder decision). The wrist is never further than MaxArmReach of the arm from the shoulder: out of reach, the wrist is drawn in
-- along the line to the shoulder and the hand and grip move with it (the sword stays in the hand); `shortBy` says how
-- far.
function Swing.armChain(pose: Pose, shoulder: Vector3, elbowHint: Vector3?): ArmChain
	local offset = Tuning.Arm.GripOffset
	-- A hand frame for a roll about the blade's axis (the grip is the pivot) and a further turn about the hand's own right
	-- axis (the wrist cocked more or less), and the arm chain that reaches it.
	local function attempt(roll: number, cock: number)
		local c, s = math.cos(roll), math.sin(roll)
		local up = pose.handUp * c + pose.blade:Cross(pose.handUp) * s
		local back = pose.handBack * c + pose.blade:Cross(pose.handBack) * s + pose.blade * (pose.blade:Dot(pose.handBack) * (1 - c))
		local cc, sc = math.cos(cock), math.sin(cock)
		local handUp, handBack = up * cc + back * sc, back * cc - up * sc
		local handRight = handUp:Cross(handBack)
		local handCenter = pose.grip - (handRight * (offset.X * pose.side) + handUp * offset.Y + handBack * offset.Z)
		local target = handCenter + handUp * (Rig.HandSize.Y * 0.5)
		-- The arm is never stretched past MaxArmReach: a wrist further out comes in, the hand and grip with it.
		local cap = (Rig.UpperArmLength + Rig.ForeArmLength) * Settings.MaxArmReach
		local out = target - shoulder
		local within = out.Magnitude <= cap + 1e-3
		local aimed = if within then target else shoulder + out.Unit * cap
		local pole = elbowHint or Swing.elbowPole(pose.forward, pose.side, shoulder, aimed)
		local elbow, _, wrist = ArmChain.reachTo(shoulder, aimed, pole)
		local reached = within
		local forearm = wrist - elbow
		local dir = if forearm.Magnitude > 1e-6 then forearm.Unit else Vector3.new(0, -1, 0)
		local clear = math.acos(math.clamp(handUp:Dot(dir), -1, 1))
		return {
			handUp = handUp,
			handBack = handBack,
			handRight = handRight,
			handCenter = handCenter,
			target = target,
			elbow = elbow,
			pole = pole,
			reached = reached,
			wrist = wrist,
			forearm = forearm,
			clear = clear,
		}
	end
	-- Only a deficit cocks the hand: back about its own right axis by a share of the shortfall (one step, no search), at
	-- most MaxCock.
	local best = attempt(0, 0)
	local cock = 0
	if best.clear < Settings.HandClear then
		cock = math.clamp((Settings.HandClear - best.clear) * Settings.CockGain, 0, Settings.MaxCock)
		best = attempt(0, cock)
	end
	-- Where the up axis still lies toward the forearm, the hand rolls about the blade (the grip is the pivot, so the sword
	-- stays where it is and in the hand) and the arm is solved again to the new wrist. The up axis's roll `turn` is
	-- measured from the direction away from the forearm across the blade; about `open` radians of it either way clear the
	-- forearm. The roll is a continuous one-to-one map of the circle: unchanged to HandRollFrom inside `open`, then
	-- pressed up to `open`, and only within (pi - open) / HandRollRate of straight toward the forearm let out again at
	-- HandRollRate, through to it. It must pass there: a roll that leaves clear hands alone cannot also be continuous and
	-- clear every hand (rolling to whichever side was nearer flipped from one side to the other). So the hand is not
	-- clear in that narrow band, nor where the solved arm's forearm has moved from the one the roll was measured on.
	-- Where the forearm has less than cos(HandClear) across the blade, every roll is clear and nothing turns.
	local forearm = best.forearm
	if forearm.Magnitude > 1e-6 then
		local blade, along = pose.blade, forearm.Unit
		local across = along - blade * along:Dot(blade)
		local size = across.Magnitude
		local limit = math.cos(Settings.HandClear)
		if size > limit then
			local away = -across / size
			local turn = math.atan2(pose.handUp:Dot(blade:Cross(away)), pose.handUp:Dot(away))
			local open = math.acos(-limit / size)
			local band = (math.pi - open) / Settings.HandRollRate
			local from = math.max(open - Settings.HandRollFrom, 0)
			local at = math.abs(turn)
			if at > from and band > 1e-9 then
				local rolled = if at <= math.pi - band
					then from + (open - from) * (at - from) / (math.pi - band - from)
					else open + (math.pi - open) * (at - (math.pi - band)) / band
				best = attempt((rolled - at) * math.sign(turn), cock)
			end
		end
	end
	local elbow, wrist = best.elbow, best.wrist
	local shift = wrist - best.target -- the hand follows the wrist when the target was out of reach
	forearm = best.forearm
	local clear = best.clear
	local handUp, handRight = best.handUp, best.handRight
	local handCenter = best.handCenter + shift
	local grip = pose.grip + shift
	local upperDir = (shoulder - elbow)
	local bend = math.pi
	if upperDir.Magnitude > 1e-6 and forearm.Magnitude > 1e-6 then
		bend = math.pi - math.acos(math.clamp(upperDir.Unit:Dot(forearm.Unit), -1, 1))
	end
	return {
		shoulder = shoulder,
		elbow = elbow,
		pole = best.pole,
		wrist = wrist,
		handCenter = handCenter,
		handUp = handUp,
		handRight = handRight,
		grip = grip,
		reached = best.reached,
		shortBy = if best.reached then 0 else shift.Magnitude,
		bend = bend,
		handClear = clear,
	}
end

-- The one combat geometry: a copy of `pose` with the grip, tip, hand frame, wrist and elbow of the holding arm solved
-- from `shoulder` (Swing.armChain). The blade's direction and edge are unchanged. A wrist the arm cannot reach from
-- there brings the hand and sword in with it. Solve a pose from Swing.poseAt (built against the same shoulder) once,
-- not an already solved one.
function Swing.solve(pose: Pose, shoulder: Vector3): Pose
	local chain = Swing.armChain(pose, shoulder)
	local resolved = table.clone(pose)
	resolved.grip = chain.grip
	resolved.tip = chain.grip + (pose.tip - pose.grip)
	resolved.handCenter = chain.handCenter
	resolved.handUp = chain.handUp
	resolved.handRight = chain.handRight
	resolved.handBack = chain.handRight:Cross(chain.handUp)
	resolved.wrist = chain.wrist
	resolved.shoulder = shoulder
	resolved.elbow = chain.elbow
	resolved.elbowHint = chain.pole
	return resolved
end

return Swing
