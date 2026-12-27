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

local Settings = Tuning.Swing
local Rig = Tuning.Rig
local UP = Vector3.new(0, 1, 0)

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
	shoulder: Vector3, -- the nominal right shoulder of an upright torso turned to the aim
	forward: Vector3, -- the attack frame's horizontal forward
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
		recoverFrom: number, -- the angle recovery starts from (the end angle, or where the blade stopped)
		hit: Hit?, -- this swing's contact, if any (kept after the swing for the debug view)
		hits: number,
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
end

-- How long a recovery lasts: a cut's (`locked`) by its kind, a feint's (not locked) the short fixed lowering. A state
-- that does not say whether it is locked counts as a cut.
function Swing.recoveryLength(kind: Kind?, locked: boolean?): number
	if locked == false then
		return Settings.FeintRecovery
	end
	return Swing.timing(kind or "Quick").Recovery
end

-- The length of this swing's Recovery (when it is in one).
function Swing.recoveryTime(self: Swing): number
	return Swing.recoveryLength(self.kind, self.locked)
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
		recoverFrom = Settings.GuardAngle,
		hit = nil :: Hit?,
		hits = 0,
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

-- The fan's centre for a waist and aim (it rises and drops with the aim height).
function Swing.center(waist: Vector3, aim: Aim): Vector3
	local forward, right = frame(aim.forward)
	right *= aim.side or 1
	local c = Settings.Center
	return waist + right * c.X + UP * (c.Y + aim.pitch * Settings.CenterRisePerPitch) + forward * c.Z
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
			local pitch = math.atan2(point.Y - center.Y, math.max(ahead, Settings.MinAimAhead))
			return math.clamp(pitch, -Settings.MaxPitchDown, Settings.MaxPitchUp)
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
	local pitch = math.atan2(point.Y - center.Y, Settings.StrikeReach)
	return math.clamp(pitch, -Settings.MaxPitchDown, Settings.MaxPitchUp)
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
	aim: Aim,
	roll: number,
	kind: Kind,
	swing: number,
}

-- Capture the sweep to (angle, waist) and make it the swept pose: the next sweep starts here. No contact is tested.
function Swing.request(self: Swing, angle: number, waist: Vector3): Sweep
	local request: Sweep = {
		fromAngle = self.prevAngle,
		fromWaist = self.prevWaist or waist,
		angle = angle,
		waist = waist,
		aim = { forward = self.aim.forward, pitch = self.aim.pitch, side = self.aim.side },
		roll = self:roll(),
		kind = self.kind :: Kind,
		swing = self.swings,
	}
	self.prevAngle, self.prevWaist = angle, waist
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
	for i = 0, steps do
		local s = i / steps
		local a = fromAngle + (angle - fromAngle) * s
		local w = request.fromWaist:Lerp(request.waist, s)
		table.insert(angles, a)
		table.insert(waists, w)
		table.insert(poses, Swing.poseAt(w, aim, roll, a, 1))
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
	local atContact = Swing.poseAt(contactWaist, aim, roll, contactAngle, 1)
	-- The bite: the same arc carried on BiteDistance at the contact point.
	local direction = if angle >= fromAngle then 1 else -1
	local ahead = Swing.poseAt(
		contactWaist,
		aim,
		roll,
		contactAngle + direction * Tuning.Strike.BiteDistance / (Settings.GripRadius + contact.along),
		1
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
function Swing.sweep(self: Swing, scene: Strike.Scene?, angle: number, waist: Vector3): Hit?
	local request = Swing.request(self, angle, waist)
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
function Swing.defer(self: Swing, angle: number, waist: Vector3): Sweep
	local request = Swing.request(self, angle, waist)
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
		hit = Swing.sweep(self, self.scene, angle, waist)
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
	self.allowCommitted, self.enabled = state.allowCommitted, state.enabled
	self.prevAngle = self.activeFrom
	self.prevWaist = nil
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

-- The nominal shoulder of the holding arm for a waist and attack frame (an upright torso turned to the aim).
function Swing.shoulder(waist: Vector3, forward: Vector3, side: number?): Vector3
	local _, right = frame(forward)
	right *= side or 1
	return waist + UP * (Rig.TorsoSize.Y - 0.2) + right * (Rig.TorsoSize.X * 0.5 + Rig.ArmThickness * 0.5 + 0.05)
end

-- The attack pose at blade angle `angle` on the plane given by `aim` and `roll`, for a body whose waist is `waist`.
-- Everything about the blade comes from here: the view draws it and the hit sweep sweeps it.
function Swing.poseAt(waist: Vector3, aim: Aim, roll: number, angle: number, weight: number): Pose
	local side = aim.side or 1
	local forward, right = frame(aim.forward)
	right *= side -- the left hand's pose is the right's mirror image
	local cp, sp = math.cos(aim.pitch), math.sin(aim.pitch)
	-- The plane: its forward pitched toward the aim height, its side axis rolled up on the right.
	local planeForward = forward * cp + UP * sp
	local pitchedUp = UP * cp - forward * sp
	local planeSide = right * math.cos(roll) + pitchedUp * math.sin(roll)
	local normal = planeForward:Cross(planeSide).Unit * side -- the blade's flat faces this way (mirrored with the side)
	local radial = planeForward * math.cos(angle) + planeSide * math.sin(angle)
	local tangent = planeSide * math.cos(angle) - planeForward * math.sin(angle) -- toward the windup side
	local center = Swing.center(waist, aim)
	local grip = center + radial * Settings.GripRadius
	local blade = radial
	local edge = -tangent -- a cut runs from the windup side across: the leading edge faces that way
	local item = Pickups.findDef(Settings.Item)
	local gripToTip = if item then item.Bounds.Y * 0.5 - item.GripPoint.Y else 4.3
	local shoulder = Swing.shoulder(waist, forward, side)
	-- The hand: its front (-Z) along the blade, its up (toward the wrist) pointing back at the shoulder as far as the
	-- blade allows, so the forearm reaches in from the shoulder side. Where the blade points nearly straight away from
	-- the shoulder that direction is ill-defined, so a fixed share of the plane's upper normal keeps it continuous.
	local handBack = -blade
	local toShoulder = shoulder - grip
	local handUp = (toShoulder - blade * toShoulder:Dot(blade)) - normal * Settings.HandUpNormal
	if handUp.Magnitude < 1e-4 then
		handUp = -normal
	end
	handUp = handUp.Unit
	local handRight = handUp:Cross(handBack)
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
		elbowHint = Swing.elbowHint(forward, side),
		side = side,
	}
end

-- The attack pose now for a body whose waist is `waist`, or nil when Idle.
function Swing.pose(self: Swing, waist: Vector3): Pose?
	if self.phase == "Idle" then
		return nil
	end
	local angle, weight = self:angleAndWeight()
	return Swing.poseAt(waist, self.aim, self:roll(), angle, weight)
end

return Swing
