--!strict
-- The single movement owner for the Pass 1 robot. Pure simulation: World queries and Vector3 only, so the
-- same code runs in the client and in the offline tests.
--
-- Modes
--   Upright    camera-relative intent drives planar velocity; feet alternate through Footing.
--   Stumble    the torso is tipped past StumbleTilt; the feet keep trying to catch it, retargeting a swing in
--              flight if it can still plant. The robot falls only when the current support cannot arrest the
--              tipping, no reachable step can land in time, and the torso is tipped at least MinFallTilt.
--   Fallen     a constrained knockdown about the support point, sliding with momentum, then lying still.
--   GettingUp  Space after MinDownTime, once a clear standing spot is found; ends in a clean stance.
--
-- Balance is physical (TorsoBody.luau): the torso is an inverted pendulum on the hips with a tilt vector and an
-- angular velocity. Locomotion owns the hips' velocity (the movement vector stays player intent, and ordinary
-- steering, braking and reversing never tip the torso); trips, impacts and missing support push the torso, gravity
-- tips it, and a compliant drive limited by the planted feet's footprints pushes it back. `lean` is just tilt in
-- display units.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Locomotion = require(script.Parent.Locomotion)
local Footing = require(script.Parent.Footing)
local TorsoBody = require(script.Parent.TorsoBody)
local Legs = require(script.Parent.Legs)

local Movement = Tuning.Movement
local Balance = Tuning.Balance
local Fall = Tuning.Fall
local Rig = Tuning.Rig
local Ragdoll = Tuning.Ragdoll
local FootTuning = Tuning.Footing
local Body = Tuning.Body
local Injury = Tuning.Injury

local ZERO = Vector3.new(0, 0, 0)
local DuelModes: { [string]: boolean } = { Upright = true, Stumble = true } -- the modes stepOnFeet runs
local UP = Vector3.new(0, 1, 0)
local MAX_EVENTS = 48
local BODY_HEIGHT_SHARPNESS = 12

export type Mode = "Upright" | "Stumble" | "Fallen" | "GettingUp"

export type Input = {
	move: Vector3, -- planar, world space, magnitude <= 1 (camera-relative WASD already resolved)
	sprint: boolean,
	aim: Vector3?, -- planar direction to face (the camera's); when absent the body faces its travel intent
}

export type Event = { time: number, kind: string, detail: string }

-- The last physical event that disrupted support: a swing foot caught at speed ("clip"), the body hitting something
-- hard ("collision"), or no ground the legs can use ("ground"). Only these start a stumble.
export type Disruption = { time: number, kind: string, detail: string }

export type FallState = {
	pivot: Vector3, -- support point the body tips about (Y = surface height)
	direction: Vector3, -- planar unit direction of the fall
	angle: number, -- 0 upright .. LyingAngle flat
	restAngle: number,
	entryTilt: number, -- torso pitch (radians) the robot had when it started to fall; the view fades it out
	entryStumble: boolean, -- whether it was already stumbling (crouched, arms flailing) when it fell
	footOffsets: { Vector3 }, -- each foot relative to the pivot when the fall began (the view keeps the feet there)
	external: boolean, -- a physics ragdoll owns the body; the view feeds samples instead of the kinematic knockdown
	stillTime: number, -- seconds the ragdoll has been below Ragdoll.SettleSpeed
	externalTime: number, -- seconds since the ragdoll attached
	angularSpeed: number,
	linearVelocity: Vector3, -- measured centre-of-mass velocity when the fall began (the ragdoll starts with it)
	angularVelocity: Vector3, -- measured torso angular velocity (rad/s) when the fall began
	slide: Vector3,
	settled: boolean,
	timeDown: number,
}

export type GetUpState = {
	from: Vector3,
	to: Vector3,
	fromAngle: number,
	direction: Vector3,
	elapsed: number,
}

export type RagdollSample = {
	position: Vector3, -- pelvis position
	speed: number, -- fastest main-part speed in studs/s
}

-- What the balance model saw this tick, for the F3 display and the specs.
export type BalanceInfo = {
	planted: number, -- planted feet in reach that count as support
	room: number, -- studs of support along the lean (the limit of the restoring torque)
	outside: number, -- studs the centre of mass projects outside the support polygon (0 inside)
	capturePoint: Vector3, -- where a foot would have to land right now to arrest the motion (world)
	catchPoint: Vector3?, -- the same, forecast to the moment the best catch foot would land
	bestLanding: Vector3?, -- best reachable landing found for a catch step
	catchTime: number, -- seconds until that landing
	catchViable: boolean,
	catchReason: string, -- why a catch failed ("" when viable or not needed)
	-- How the current or last stumble's catch went, for F3: "" (none needed yet), "stepping", "landed ...",
	-- "held by support", "blocked: ...", "no reachable ground: ..." or "too late: ...".
	catchOutcome: string,
	arrested: boolean, -- the current support alone brings the torso back
	inevitable: boolean, -- neither support nor a step can stop the fall
	tilt: number, -- radians from vertical
	tiltRate: number, -- rad/s
	comVelocity: Vector3,
}

export type Counters = {
	steps: number,
	stumbles: number,
	catches: number,
	trips: number,
	scuffs: number,
	falls: number,
	getUps: number,
	resets: number,
}

export type State = {
	mode: Mode,
	time: number,
	position: Vector3, -- planar body centre; Y is the smoothed support height (sole level)
	velocity: Vector3,
	facing: Vector3,
	stumbleBlend: number, -- 0 upright .. 1 fully stumbling; eases in and out so the change of state is not a snap
	turnRate: number, -- facing turn speed (rad/s, positive = left)
	bank: number, -- smoothed roll into the turn (radians, positive = leaning left); visual only
	lean: Vector3, -- tilt in display units (tilt / TorsoPitchPerLean)
	tilt: Vector3, -- torso tilt vector (radians): direction it leans, length = angle
	tiltRate: Vector3, -- rad/s
	balance: BalanceInfo,
	accel: Vector3, -- low-passed planar acceleration (studs/s^2) the gait reads
	slide: Vector3, -- Phase 11: a shove's planar slide velocity (studs/s), decaying at Tuning.Shove.SlideDecay; carries the body and its planted soles
	push: Vector3, -- the planar acceleration Locomotion applied this tick (exact, for predicting where the hips go)
	demand: Vector3, -- low-passed acceleration the feet are making the body do; the feet brace against it
	crouch: number, -- studs the pelvis is dropped so the legs reach their feet (the stance frame the view draws)
	walls: { { normal: Vector3, age: number } }, -- planar normals of walls or crate sides the body touched lately (up to two: a corner)
	intentTime: number, -- seconds the move input has been held
	lastLandTime: number,
	feet: { Footing.Foot },
	lastStepped: number,
	support: number, -- share of movement control the footing allows (1, or Movement.UnsupportedControl)
	supported: boolean,
	disruption: Disruption?,
	stumbleTime: number,
	catchSteps: number,
	nextPlant: Vector3?, -- intended next contact for the debug display
	fall: FallState?,
	getUp: GetUpState?,
	lastReason: string, -- last stumble or fall reason
	lastNotice: string, -- last rejected request (e.g. get-up blocked)
	events: { Event },
	counters: Counters,
	-- Pass 3 Phase 4: injuries. legMissing[i] for feet[i] (1 left, 2 right): a missing leg never plants, counts as
	-- support or steps; with one leg the robot hops, with none it crawls (stepInjured). `destroyed` (head or torso
	-- lost) ends the attempt: the robot falls and only R brings it back.
	legMissing: { boolean },
	destroyed: string?,
}

local Controller = {}
Controller.__index = Controller

export type Controller = typeof(setmetatable(
	{} :: {
		world: World.World,
		spawnPosition: Vector3,
		spawnFacing: Vector3,
		state: State,
		recoverRequested: boolean,
		ragdollSample: RagdollSample?,
	},
	Controller
))

local function planar(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function newCounters(): Counters
	return { steps = 0, stumbles = 0, catches = 0, trips = 0, scuffs = 0, falls = 0, getUps = 0, resets = 0 }
end

local function pushEvent(state: State, kind: string, detail: string)
	table.insert(state.events, { time = state.time, kind = kind, detail = detail })
	if #state.events > MAX_EVENTS then
		table.remove(state.events, 1)
	end
end

-- Record a disrupting event (and log it). A condition that lasts (no ground) is logged once, not every tick.
local function disrupt(state: State, kind: string, detail: string)
	local last = state.disruption
	if last and last.kind == kind and state.time - last.time <= Balance.EventWindow then
		last.time, last.detail = state.time, detail
		return
	end
	state.disruption = { time = state.time, kind = kind, detail = detail }
	pushEvent(state, kind, detail)
end

-- The disruption still recent enough to explain a tip, or nil.
local function recentDisruption(state: State): Disruption?
	local last = state.disruption
	if last and state.time - last.time <= Balance.EventWindow then
		return last
	end
	return nil
end

-- What a failed catch forecast means for the player (F3 and the fall reason).
local function catchFailure(reason: string): string
	if string.find(reason, "swing blocked", 1, true) then
		return "blocked: " .. reason
	elseif string.find(reason, "too late", 1, true) then
		return reason
	end
	return "no reachable ground: " .. reason
end

-- Fresh upright stance at a planar position: both feet planted under the hips, no motion, no lean.
local function standingState(world: World.World, position: Vector3, facing: Vector3, groundY: number): State
	local feet = {}
	for index, sideSign in { -1, 1 } do
		local hip = Footing.hipAnchor(position, facing, sideSign)
		local y = world:groundAt(hip.X, hip.Z, groundY + FootTuning.StepUpMax) or groundY
		feet[index] = Footing.newFoot(if sideSign < 0 then "Left" else "Right", sideSign, Vector3.new(hip.X, y, hip.Z), planar(facing).Unit)
	end
	return {
		mode = "Upright",
		time = 0,
		position = Vector3.new(position.X, groundY, position.Z),
		velocity = ZERO,
		facing = planar(facing).Unit,
		stumbleBlend = 0,
		turnRate = 0,
		bank = 0,
		lean = ZERO,
		tilt = ZERO,
		tiltRate = ZERO,
		balance = {
			planted = 2,
			room = 0,
			outside = 0,
			capturePoint = Vector3.new(position.X, groundY, position.Z),
			catchPoint = nil,
			bestLanding = nil,
			catchTime = 0,
			catchViable = true,
			catchReason = "",
			catchOutcome = "",
			arrested = true,
			inevitable = false,
			tilt = 0,
			tiltRate = 0,
			comVelocity = ZERO,
		},
		accel = ZERO,
		demand = ZERO,
		slide = ZERO,
		push = ZERO,
		walls = {},
		crouch = 0,
		intentTime = 0,
		lastLandTime = -1,
		feet = feet,
		lastStepped = 2,
		support = 1,
		supported = true,
		disruption = nil,
		stumbleTime = 0,
		catchSteps = 0,
		nextPlant = nil,
		fall = nil,
		getUp = nil,
		lastReason = "none",
		lastNotice = "",
		events = {},
		counters = newCounters(),
		legMissing = { false, false },
		destroyed = nil,
	}
end

-- Tilt (radians) that starts a stumble at this speed: StumbleTilt at walk speed and below, StumbleTiltSprint from
-- StumbleSprintSpeed up, blended linearly between. It announces the stumble; it never decides a fall.
function Controller.stumbleTilt(speed: number): number
	local a = math.clamp((speed - Movement.WalkSpeed) / (Balance.StumbleSprintSpeed - Movement.WalkSpeed), 0, 1)
	return Balance.StumbleTilt + (Balance.StumbleTiltSprint - Balance.StumbleTilt) * a
end

-- Lean (display units) at which the torso is tipped Balance.MinFallTilt from vertical: no fall happens below it.
function Controller.minFallLean(): number
	return Balance.MinFallTilt / Balance.TorsoPitchPerLean
end

function Controller.new(world: World.World, spawnPosition: Vector3, spawnFacing: Vector3): Controller
	local self = setmetatable({
		world = world,
		spawnPosition = spawnPosition,
		spawnFacing = spawnFacing,
		state = (nil :: any) :: State,
		recoverRequested = false,
		ragdollSample = nil,
	}, Controller)
	self:reset()
	self.state.counters.resets = 0
	return self
end

-- Full reset to the original spawn: clears velocity, lean, contacts, swing targets, stumble and fall state.
function Controller.reset(self: Controller)
	local previous = self.state
	local groundY = self.world:groundAt(self.spawnPosition.X, self.spawnPosition.Z, self.spawnPosition.Y + 50) or 0
	self.state = standingState(self.world, self.spawnPosition, self.spawnFacing, groundY)
	self.recoverRequested = false
	self.ragdollSample = nil
	if previous then
		-- Counters survive a reset so a play session can be reviewed; everything that moves does not.
		self.state.counters = previous.counters
		self.state.counters.resets += 1
	end
	pushEvent(self.state, "reset", "spawn")
end

-- The view built a physics ragdoll for the current fall: stop the kinematic knockdown and follow the samples.
-- Returns false when the robot is not in a fall (nothing to attach to).
function Controller.attachRagdoll(self: Controller): boolean
	local state = self.state
	if state.mode ~= "Fallen" or state.fall == nil then
		return false
	end
	local fall = state.fall :: FallState
	fall.external = true
	fall.stillTime = 0
	fall.externalTime = 0
	fall.angularSpeed = 0
	-- The ragdoll decides when the body is down: forget anything the kinematic knockdown concluded.
	fall.settled = false
	fall.timeDown = 0
	return true
end

function Controller.feedRagdoll(self: Controller, position: Vector3, speed: number)
	self.ragdollSample = { position = position, speed = speed }
end

-- Pass 4 Phase 11: an external shove along the planar direction `dir`. The torso is kicked (rad/s) and the body slides
-- along the push (`speed` studs/s, dying at Tuning.Shove.SlideDecay, so about speed / SlideDecay studs in all; braking
-- would cancel a plain velocity kick within a few frames, see Tuning.Shove); nothing is scripted after that: the stumble and any fall come from the balance
-- physics, and the disruption it logs names the event so the stumble rules accept it. Only a body on its feet.
function Controller.shove(self: Controller, dir: Vector3, kick: number, speed: number): boolean
	local state = self.state
	if (state.mode ~= "Upright" and state.mode ~= "Stumble") or state.legMissing[1] or state.legMissing[2] then
		return false -- a body hopping or crawling on missing legs has no stance to push (the shove is refused)
	end
	local push = planar(dir)
	if push.Magnitude < 1e-6 then
		return false
	end
	push = push.Unit
	state.tiltRate += push * kick
	state.slide += push * speed
	disrupt(state, "shove", string.format("shoved: kick %.2f rad/s", kick))
	return true
end

-- Space: ask to stand up. Only honoured while Fallen and down long enough; otherwise ignored with a notice.
function Controller.requestRecover(self: Controller)
	self.recoverRequested = true
end

-- ---------------------------------------------------------------------------------------------------------
-- Support and gait

local function plantedFeet(state: State): { Footing.Foot }
	local result = {}
	for _, foot in state.feet do
		if foot.state == "Planted" then
			table.insert(result, foot)
		end
	end
	return result
end

-- One rule decides whether a planted foot is a contact: its leg must reach it from its hip (Legs.canReach) with the
-- hips at `center` (default: where they are now). Gait, support, the balance physics and the catch forecast all
-- use it, so a foot the leg cannot reach never props the body up.
local function contactValid(state: State, foot: Footing.Foot, center: Vector3?): boolean
	if foot.state ~= "Planted" then
		return false
	end
	local hip = Footing.hipAnchor(center or state.position, state.facing, foot.sideSign)
	return Legs.canReach(state.position.Y, hip, foot.position)
end

local CORNERS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }

local function addFootprint(points: { Vector3 }, position: Vector3, facing: Vector3, origin: Vector3)
	local right = Footing.right(facing)
	local center = Vector3.new(position.X - origin.X, 0, position.Z - origin.Z)
	local halfLength, halfWidth = Rig.FootSize.Z * 0.5, Rig.FootSize.X * 0.5
	for _, corner in CORNERS do
		table.insert(points, center + facing * (halfLength * corner[1]) + right * (halfWidth * corner[2]))
	end
end

type Footprint = { position: Vector3, facing: Vector3 }

-- Support polygon (convex hull of the contacts' footprints) relative to the hips at `center`, nil with no contact.
-- `without` leaves out a foot that is about to lift; `extra` adds footprints that will be down by then.
local function supportHull(state: State, center: Vector3?, without: Footing.Foot?, extra: { Footprint }?): TorsoBody.Support
	local origin = center or state.position
	local points = {}
	for _, foot in state.feet do
		if foot ~= without and contactValid(state, foot, origin) then
			addFootprint(points, foot.position, foot.facing, origin)
		end
	end
	if extra then
		for _, footprint in extra do
			addFootprint(points, footprint.position, footprint.facing, origin)
		end
	end
	if #points == 0 then
		return nil
	end
	return TorsoBody.hull(points)
end

-- Support over the next moments, for the forecasts. The planted contacts stay where they are while the hips carry
-- on at the current velocity (a contact drops out once its leg cannot reach it). A swing foot joins only from its
-- predicted landing time, and only if its leg can reach that landing. From then on the gait is assumed to repeat
-- that stance, so the support is held as it is at that moment, relative to the hips.
local function supportForecast(state: State): (number) -> TorsoBody.Support
	local landingTime = math.huge
	local landing: Footing.Foot? = nil
	for _, foot in state.feet do
		if foot.state ~= "Planted" then
			local remaining = math.max(0, foot.duration - foot.elapsed)
			if remaining < landingTime then
				landingTime, landing = remaining, foot
			end
		end
	end
	local freezeAt = if landing then landingTime else 0
	local frozen: TorsoBody.Support = nil
	local frozenSet = false
	return function(t: number): TorsoBody.Support
		if frozenSet and t >= freezeAt then
			return frozen
		end
		local at = math.min(t, freezeAt)
		local center = state.position + state.velocity * at
		local extra: { Footprint }? = nil
		if landing and t >= landingTime then
			local hip = Footing.hipAnchor(center, state.facing, landing.sideSign)
			if Legs.canReach(state.position.Y, hip, landing.target) then
				extra = { { position = landing.target, facing = landing.targetFacing } }
			end
		end
		local hull = supportHull(state, center, nil, extra)
		if t >= freezeAt then
			frozen, frozenSet = hull, true
		end
		return hull
	end
end

-- Support the torso drive has right now: the planted contacts, plus the landing of an ordinary gait step already in
-- the air when its leg can reach it there. One planted foot carries a normal stride this way, as the next foot is on
-- its way under the body. A catch step counts only once it has landed, and a stance with no step coming (both feet
-- bunched to one side) gets no help at all: the body tips away from the feet until a step fixes it.
local function strideSupport(state: State): TorsoBody.Support
	local extra: { Footprint } = {}
	for _, foot in state.feet do
		-- An ordinary swing and a catch step alike: support about to arrive.
		if foot.state ~= "Planted" then
			local remaining = math.max(0, foot.duration - foot.elapsed)
			local hip = Footing.hipAnchor(state.position + state.velocity * remaining, state.facing, foot.sideSign)
			if Legs.canReach(state.position.Y, hip, foot.target) then
				table.insert(extra, { position = foot.target, facing = foot.targetFacing })
			end
		end
	end
	return supportHull(state, nil, nil, extra)
end

-- Support while `lifted` swings (the other contacts only, as the hips carry on), for a catch step's forecast.
local function supportWithout(state: State, lifted: Footing.Foot): (number) -> TorsoBody.Support
	return function(t: number): TorsoBody.Support
		return supportHull(state, state.position + state.velocity * t, lifted, nil)
	end
end

local function updateSupport(state: State)
	local reachable = 0
	local inFlight = false
	for _, foot in state.feet do
		if foot.state ~= "Planted" then
			inFlight = true
		elseif contactValid(state, foot) then
			reachable += 1
		end
	end
	-- A foot in flight is support about to arrive; only a robot with nothing planted in reach and nothing
	-- swinging (every landing refused) is unsupported.
	state.supported = reachable > 0 or inFlight
	state.support = if state.supported then 1 else Movement.UnsupportedControl
end

local function supportHeight(state: State): number?
	local planted = plantedFeet(state)
	if #planted == 0 then
		return nil
	end
	local sum = 0
	for _, foot in planted do
		sum += foot.position.Y
	end
	return sum / #planted
end

local function leadVector(velocity: Vector3, stepTime: number): Vector3
	local lead = velocity * (stepTime * FootTuning.StanceLead)
	if lead.Magnitude > FootTuning.MaxLead then
		lead = lead.Unit * FootTuning.MaxLead
	end
	return lead
end

local function travelDirection(state: State): Vector3
	if state.velocity.Magnitude > 0.5 then
		return state.velocity.Unit
	end
	return state.facing
end

-- Keep each foot on its own side of the body's centreline so the legs do not cross.
local function keepOnOwnSide(state: State, foot: Footing.Foot, desired: Vector3, hipAtLanding: Vector3): Vector3
	local right = Footing.right(state.facing)
	local center = hipAtLanding - right * (foot.sideSign * Rig.StanceHalfWidth)
	local side = (desired - center):Dot(right) * foot.sideSign
	if side < FootTuning.MinSideOffset then
		desired += right * (foot.sideSign * (FootTuning.MinSideOffset - side))
	end
	-- Nor may it land past the other foot (a body sliding sideways ahead of its trailing foot): the other foot
	-- steps next instead.
	for _, other in state.feet do
		if other ~= foot then
			local otherPosition = if other.state == "Planted" then other.position else other.target
			local gap = (desired - otherPosition):Dot(right) * foot.sideSign
			if gap < FootTuning.MinFootGap then
				desired += right * (foot.sideSign * (FootTuning.MinFootGap - gap))
			end
		end
	end
	return desired
end

-- The facing `t` seconds from now. The facing spring eases out at FacingTurnStiffness, so the body turns about
-- omega (1 - e^(-k t)) / k further, and the hips swing round with it.
local function predictedFacing(state: State, t: number): Vector3
	local k = Movement.FacingTurnStiffness
	local angle = state.turnRate * (1 - math.exp(-k * t)) / k
	if math.abs(angle) < 1e-4 then
		return state.facing
	end
	local f = state.facing
	local c, s = math.cos(angle), math.sin(angle)
	return Vector3.new(f.X * c + f.Z * s, 0, -f.X * s + f.Z * c).Unit
end

-- Where this leg's hip will be `t` seconds from now (planar), from the body's actual velocity, acceleration and turn.
-- Landings are planned from the smoothed acceleration (`exact` false), so they stay put while it flickers; the
-- comfort checks and the crouch use the acceleration applied this tick (`exact` true), so a sudden brake or push is
-- seen at once.
local function predictedHip(state: State, sideSign: number, t: number, exact: boolean?): Vector3
	local accel = if exact then state.push else state.accel
	local center = state.position + state.velocity * t + accel * (0.5 * t * t)
	-- Never predict the body backwards past a stop: braking ends at rest, it does not reverse.
	if state.velocity.Magnitude > 0.5 and (center - state.position):Dot(state.velocity) < 0 then
		center = state.position
	end
	return Footing.hipAnchor(center, predictedFacing(state, t), sideSign)
end

-- Where this foot would ideally land if it swung for `swingTime` from now. The body's acceleration is included:
-- a speeding-up body lands its foot further ahead, a braking one lands it under itself.
local function idealLanding(state: State, foot: Footing.Foot, swingTime: number, stepTime: number): (Vector3, Vector3)
	local hipAtLanding = predictedHip(state, foot.sideSign, swingTime)
	local expectedVelocity = state.velocity + state.accel * (0.5 * stepTime)
	if expectedVelocity:Dot(state.velocity) < 0 then
		expectedVelocity = ZERO
	end
	local desired = hipAtLanding + leadVector(expectedVelocity, stepTime)
	-- Brace: land against the push being asked for, so the centre of pressure can sit where that push needs it (a
	-- braking foot lands ahead, a turning foot lands to the outside of the turn).
	local brace = -state.demand * FootTuning.BraceGain
	if brace.Magnitude > FootTuning.BraceMax then
		brace = brace.Unit * FootTuning.BraceMax
	end
	-- Moving sideways the stance widens, so each sideways push has a foot out under it.
	local right = Footing.right(state.facing)
	local widen = math.min(FootTuning.WidenMax, math.abs(state.velocity:Dot(right)) * FootTuning.WidenPerSpeed)
	desired += planar(brace) + right * (foot.sideSign * widen)
	-- Balance by foot placement: every step also lands toward where the torso is falling (its capture point), so the
	-- stance it then sweeps over pushes the torso back upright. This is what keeps a running gait balanced.
	desired += planar(TorsoBody.capture(state.tilt, state.tiltRate)) * FootTuning.BalanceGain
	return keepOnOwnSide(state, foot, desired, hipAtLanding), hipAtLanding
end

-- Swing duration for the current motion: the speed sets the base cadence, and a body that is accelerating or
-- braking hard steps up to Footing.AccelCadence quicker.
local function dynamicStepTime(state: State): number
	local base = Footing.stepTime(state.velocity.Magnitude)
	local effort = math.clamp(state.accel.Magnitude / Movement.Acceleration, 0, 1)
	local time = base * (1 - FootTuning.AccelCadence * effort)
	-- Feet may not cross, so moving sideways the two feet leapfrog by at most the spread the legs can span: the
	-- faster the sideways travel, the quicker the small steps.
	local lateralSpeed = math.abs(state.velocity:Dot(Footing.right(state.facing)))
	if lateralSpeed > 1 then
		time = math.min(time, FootTuning.SideSpread / (2 * lateralSpeed))
	end
	return math.max(FootTuning.MinStepTime, time)
end

local function landingQuery(state: State, desired: Vector3, hip: Vector3, reach: number): Footing.LandingQuery
	local travel = travelDirection(state)
	return {
		desired = desired,
		hip = hip,
		supportY = state.position.Y,
		reach = reach,
		along = state.facing,
		pullBack = travel,
		-- Walking, a foot steps up onto a low surface in reach rather than over or short of it; running it does not
		-- look for one (and a sprint swing may be too short to lift onto it anyway).
		preferHigher = state.mode == "Upright" and state.velocity.Magnitude < Balance.TripMinSpeed,
	}
end

-- Planar reach of an ordinary step: where the leg lands with at most Footing.ComfortCrouch of crouch.
local COMFORT_REACH = Legs.horizontalReach(FootTuning.ComfortCrouch)

-- Would this leg need more than the comfortable crouch to reach `sole` from its hip `t` seconds from now?
local function beyondComfort(state: State, foot: Footing.Foot, t: number, sole: Vector3): boolean
	return Legs.requiredCrouch(state.position.Y, predictedHip(state, foot.sideSign, t, true), sole) > FootTuning.ComfortCrouch + 1e-6
end

-- A valid landing for an ordinary step near `desired`: within comfortable reach if there is one, else anywhere the
-- leg can reach. If nothing near `desired` will do (a wall or an edge in the way), a shorter step toward the hip does.
local function ordinaryLanding(self: Controller, foot: Footing.Foot, desired: Vector3, hip: Vector3): (Vector3?, string?)
	local state = self.state
	local query = landingQuery(state, desired, hip, COMFORT_REACH)
	query.shorten = true
	local landing = Footing.findLanding(self.world, query)
	if landing then
		return landing, nil
	end
	query.reach = FootTuning.MaxStepReach
	local reason: string?
	landing, reason = Footing.findLanding(self.world, query)
	if landing then
		return landing, nil
	end
	-- The predicted hips can run into a wall or off an edge the body will not actually reach: last, a step under the
	-- hip where it is now.
	local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
	local under = landingQuery(state, hipNow, hipNow, COMFORT_REACH)
	under.shorten = true
	local fallback = Footing.findLanding(self.world, under)
	if fallback then
		return fallback, nil
	end
	return nil, reason
end

-- Ordinary swings keep a stable landing. One is moved only when its leg would no longer reach it comfortably at
-- landing time, or the ideal spot has moved materially (a real change of direction), and then the path bends from
-- where the foot is (Footing.redirect). Catch steps are aimed by planCatch, not here.
local function retargetSwings(self: Controller, dt: number)
	if not FootTuning.RetargetSwing then
		return
	end
	local state = self.state
	local stepTime = Footing.stepTime(state.velocity.Magnitude)
	for _, foot in state.feet do
		if foot.state == "Stepping" then
			-- This runs after this tick's body move and before the feet advance, so the foot comes down after one
			-- body move fewer than its remaining time suggests.
			local remaining = math.max(0, foot.duration - foot.elapsed - dt)
			local desired, hip = idealLanding(state, foot, remaining, stepTime)
			-- A landing is no longer good if the leg would not reach it comfortably, or if the body's turn will have
			-- carried it across the centreline by the time it lands (the legs would cross).
			local landingFacing = predictedFacing(state, remaining)
			local landingCenter = hip - Footing.right(landingFacing) * (foot.sideSign * Rig.StanceHalfWidth)
			local crossesAtLanding = (foot.target - landingCenter):Dot(Footing.right(landingFacing)) * foot.sideSign
				< FootTuning.MinSideOffset * 0.5
			local comfortable = not beyondComfort(state, foot, remaining, foot.target) and not crossesAtLanding
			if comfortable and Footing.planarDistance(desired, foot.target) <= FootTuning.RetargetMaterial then
				continue
			end
			local landing = ordinaryLanding(self, foot, desired, hip)
			if landing and Footing.planarDistance(landing, foot.target) > 0.05 then
				-- A swing keeps the surface it chose (the crate top, or the floor past it) unless its leg could not
				-- reach that landing at all: changing height mid-swing would need a different arc.
				local sameSurface = math.abs(landing.Y - foot.target.Y) <= FootTuning.FlatTolerance
				local reachable = Legs.canReach(state.position.Y, hip, foot.target)
				if sameSurface or not reachable then
					-- A landing the leg would struggle to reach may still be moved a little later in the swing than one
					-- that is merely no longer ideal.
					local limit = if comfortable then FootTuning.RetargetLimit else FootTuning.RetargetLimitReach
					if Footing.redirect(foot, landing, state.facing, limit) and not sameSurface then
						Footing.replanArc(self.world, foot)
					end
				end
			end
		end
	end
end

-- The short first step: with intent and little speed, the foot that suits the stance and direction swings a
-- short way toward the intent while the other foot pushes off. Returns true when a step was started.
local function startFirstStep(self: Controller, intent: Vector3, sprint: boolean): boolean
	local state = self.state
	local right = Footing.right(state.facing)
	local forward = intent:Dot(state.facing)
	local lateral = intent:Dot(right)
	-- Forward or backward: the foot that is furthest behind the intent steps. Sideways: the foot on the side of
	-- travel leads out. A tie alternates from the last foot.
	local along = {}
	for index, foot in state.feet do
		along[index] = (foot.position - state.position):Dot(intent)
	end
	local first: number
	if math.abs(along[1] - along[2]) < 0.05 then
		first = 3 - state.lastStepped
	elseif math.abs(lateral) > math.abs(forward) then
		first = if along[1] > along[2] then 1 else 2
	else
		first = if along[1] < along[2] then 1 else 2
	end
	local length = if sprint then FootTuning.FirstStepLengthSprint else FootTuning.FirstStepLengthWalk
	if forward < -0.5 * intent.Magnitude then
		-- Stepping backward: the first foot reaches further back, so the hips have a foot behind them to move onto.
		length = FootTuning.FirstStepLengthBack
	end
	for _, choice in { first, 3 - first } do
		local foot = state.feet[choice]
		local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
		local hipAtLanding = hipNow + state.velocity * FootTuning.FirstStepTime
		local desired = keepOnOwnSide(state, foot, hipAtLanding + intent * length, hipAtLanding)
		local query = landingQuery(state, desired, hipAtLanding, FootTuning.MaxStepReach)
		query.pullBack = intent
		local landing = Footing.findLanding(self.world, query)
		if landing and (landing - foot.position):Dot(intent) >= FootTuning.FirstStepMinProgress then
			Footing.startSwing(self.world, foot, landing, FootTuning.FirstStepTime, false, state.facing)
			state.lastStepped = choice
			state.nextPlant = landing
			state.counters.steps += 1
			return true
		end
	end
	return false
end

local function startGaitStep(self: Controller, moving: boolean, intent: Vector3?, sprint: boolean)
	local state = self.state
	local speed = state.velocity.Magnitude
	local stepTime = dynamicStepTime(state)
	-- One foot in the air at a time.
	for _, foot in state.feet do
		if foot.state ~= "Planted" then
			state.nextPlant = foot.target
			return
		end
	end
	if
		intent ~= nil
		and speed < FootTuning.FirstStepSpeed
		and state.intentTime >= FootTuning.FirstStepDelay
		and state.time - state.lastLandTime >= FootTuning.FirstStepSettle
	then
		if startFirstStep(self, intent, sprint) then
			return
		end
	end
	local errors = {}
	local lookahead = FootTuning.StepLookahead
	for index, foot in state.feet do
		-- Error from where the hip will be a moment from now: a foot that landed ahead or has fallen behind
		-- wants to step again, sooner while the body is speeding up or changing direction.
		local hip = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
		hip += state.velocity * lookahead + state.accel * (0.5 * lookahead * lookahead)
		errors[index] = Footing.planarDistance(foot.position, hip)
		-- A planted foot does not pivot with the body: once the body has turned away from where the foot points,
		-- the foot wants to step round instead of the sole twisting on the floor.
		local yawError = Footing.facingError(foot.facing, state.facing)
		errors[index] += math.max(0, yawError - FootTuning.YawTolerance) * FootTuning.YawWeight
		-- A foot the leg will soon need more than the comfortable crouch for steps now (replant early), so the hips
		-- never dip to keep a stride going.
		if moving and beyondComfort(state, foot, FootTuning.ReplantLookahead, foot.position) then
			errors[index] = math.max(errors[index], FootTuning.StepTrigger + 1)
		end
	end
	local trigger = if moving then FootTuning.StepTrigger else FootTuning.SettleTrigger
	local choice = if errors[1] >= errors[2] then 1 else 2
	if choice == state.lastStepped and errors[3 - choice] > trigger then
		choice = 3 - choice
	end
	local foot = state.feet[choice]
	local desired, hip = idealLanding(state, foot, stepTime, stepTime)
	state.nextPlant = Vector3.new(desired.X, state.position.Y, desired.Z)
	if errors[choice] <= trigger then
		return
	end
	-- A standing robot keeps a foot down while the other alone could not hold the torso through the swing: the
	-- support foot stays planted until the other foot can take the load.
	-- Mid-stumble at low speed the same holds for any foot: one that is carrying the fall stays down until the stance
	-- is safe. Running, the legs must keep stepping, and each step lands toward the fall instead.
	if state.mode == "Stumble" and speed < FootTuning.FirstStepSpeed then
		if not TorsoBody.arrestsWith(state.tilt, state.tiltRate, supportWithout(state, foot), ZERO) then
			return
		end
	elseif not moving then
		local tilt = TorsoBody.forecastWith(state.tilt, state.tiltRate, supportWithout(state, foot), ZERO, stepTime)
		if tilt.Magnitude > Controller.stumbleTilt(speed) * FootTuning.LiftTiltShare then
			return
		end
	end
	local landing, reason = ordinaryLanding(self, foot, desired, hip)
	if landing == nil then
		disrupt(state, "ground", "no foothold ahead (" .. (reason or "?") .. ")")
		return
	end
	-- Refuse steps that would land where the foot already is (keeps a blocked foot from twitching).
	if
		Footing.planarDistance(landing, foot.position) < 0.15
		and Footing.facingError(foot.facing, state.facing) < FootTuning.YawTolerance
	then
		return
	end
	Footing.startSwing(self.world, foot, landing, stepTime, false, state.facing)
	state.lastStepped = choice
	state.nextPlant = landing
	state.counters.steps += 1
end

-- ---------------------------------------------------------------------------------------------------------
-- Balance transitions

local function tiltDirection(state: State): Vector3
	if state.tilt.Magnitude > 1e-4 then
		return planar(state.tilt).Unit
	end
	if state.tiltRate.Magnitude > 1e-4 then
		return planar(state.tiltRate).Unit
	end
	return travelDirection(state)
end

-- Studs the support polygon reaches from the hips along `direction` (planar unit), and the number of contacts. Shown
-- on F3; the physics uses the polygon itself.
local function supportRoom(state: State, hull: TorsoBody.Support, direction: Vector3): (number, number)
	local count = 0
	for _, foot in state.feet do
		if contactValid(state, foot) then
			count += 1
		end
	end
	if hull == nil then
		return 0, count
	end
	local best = -math.huge
	for _, point in hull do
		best = math.max(best, point:Dot(direction))
	end
	return best, count
end

-- Walls touched within WALL_MEMORY seconds: in a corner the body touches two (and the push-out normal flickers
-- between them and their sum), so up to two distinct normals are kept.
local WALL_MEMORY = 0.15
local function rememberWall(state: State, normal: Vector3)
	for _, wall in state.walls do
		if wall.normal:Dot(normal) > 0.95 then
			wall.normal = normal
			wall.age = 0
			return
		end
	end
	if #state.walls >= 2 then
		local oldest = if state.walls[1].age >= state.walls[2].age then 1 else 2
		table.remove(state.walls, oldest)
	end
	table.insert(state.walls, { normal = normal, age = 0 })
end

local function enterStumble(self: Controller, reason: string)
	local state = self.state
	state.mode = "Stumble"
	state.stumbleTime = 0
	state.catchSteps = 0
	state.balance.catchOutcome = "stepping"
	state.lastReason = reason
	state.counters.stumbles += 1
	pushEvent(state, "stumble", reason)
end

local function enterFall(self: Controller, reason: string)
	local state = self.state
	state.slide = ZERO
	state.turnRate = 0
	state.bank = 0
	local direction = tiltDirection(state)
	local surfaceY = supportHeight(state) or state.position.Y
	local rest = Fall.LyingAngle
	-- Lying across something higher (the crate) props the body up short of flat.
	for d = 1, 4 do
		local probe = state.position + direction * d
		local y = self.world:groundAt(probe.X, probe.Z, surfaceY + 3)
		if y and y > surfaceY + 0.05 then
			rest = math.min(rest, Fall.LyingAngle - math.atan((y - surfaceY) / d))
		end
	end
	local pivot = Vector3.new(state.position.X, surfaceY, state.position.Z)
	local footOffsets = {}
	for index, foot in state.feet do
		footOffsets[index] = foot.position - pivot
	end
	-- The body goes down with the motion the physics measured: the hips' velocity plus the torso swinging about
	-- them, and the torso's angular velocity (the tilt rate, about the axis that tips the top toward the lean).
	local comVelocity = state.velocity + TorsoBody.centerVelocity(state.tilt, state.tiltRate)
	local angularVelocity = UP:Cross(state.tiltRate)
	state.fall = {
		pivot = pivot,
		direction = direction,
		angle = 0,
		restAngle = rest,
		entryTilt = math.min(state.tilt.Magnitude, 1.2),
		entryStumble = state.mode == "Stumble",
		footOffsets = footOffsets,
		external = false,
		stillTime = 0,
		externalTime = 0,
		angularSpeed = math.max(state.tiltRate:Dot(direction), 0.3),
		linearVelocity = comVelocity,
		angularVelocity = angularVelocity,
		slide = state.velocity,
		settled = false,
		timeDown = 0,
	}
	state.mode = "Fallen"
	state.lastReason = reason
	state.counters.falls += 1
	state.nextPlant = nil
	-- Swings stop where they are: the knockdown owns the body now.
	for _, foot in state.feet do
		foot.state = "Planted"
		foot.target = foot.position
	end
	pushEvent(state, "fall", reason)
end

-- ---------------------------------------------------------------------------------------------------------
-- Catching a fall

type CatchPlan = {
	foot: Footing.Foot,
	time: number, -- seconds until the foot lands
	landing: Vector3?, -- best reachable landing
	needed: Vector3, -- where the foot is needed (capture point forecast to landing time)
	error: number, -- distance between them
	tiltAtLanding: number, -- torso tilt forecast for the moment it lands (with only the other foot as support)
	viable: boolean,
	reason: string,
}

-- Forecast whether `foot` (from wherever it is now) can land in time to arrest the tipping, and where.
local function evaluateCatch(self: Controller, foot: Footing.Foot, push: Vector3): CatchPlan
	local state = self.state
	local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
	-- A foot on the ground needs CatchMinTime to get going; one already in the air only needs to cover what is left.
	local minTime = if foot.state == "Planted" then Body.CatchMinTime else 0.03
	local time = minTime
	local hipAtLanding = hipNow
	local landing: Vector3? = nil
	local needed = hipNow
	local reason = ""
	local tiltAtLanding = 0
	local failure = ""
	local others = supportWithout(state, foot)
	local lead = leadVector(state.velocity, Footing.stepTime(state.velocity.Magnitude))
	for _ = 1, 3 do
		local tilt, rate = TorsoBody.forecastWith(state.tilt, state.tiltRate, others, push, time)
		tiltAtLanding = tilt.Magnitude
		hipAtLanding = hipNow + state.velocity * time
		local capture = TorsoBody.capture(tilt, rate)
		-- A moving body passes over its catch foot: land the normal stride lead ahead (so the stance sweeps under
		-- the body as a running step does) plus the capture point, so the foot takes load across its whole stance.
		-- Out of reach, the stride lead gives way first: the step gets shorter before it stops reaching the fall.
		local correction = planar(capture * Body.CatchOvershoot)
		local reach = Balance.RecoveryReach
		local stride = lead
		if (correction + stride).Magnitude > reach and stride.Magnitude > 1e-3 then
			local low, high = 0, 1
			for _ = 1, 8 do
				local mid = (low + high) * 0.5
				if (correction + stride * mid).Magnitude > reach then
					high = mid
				else
					low = mid
				end
			end
			stride *= low
		end
		needed = keepOnOwnSide(state, foot, hipAtLanding + stride + correction, hipAtLanding)
		local query = landingQuery(state, needed, hipAtLanding, Balance.RecoveryReach)
		query.pullBack = if capture.Magnitude > 1e-3 then capture.Unit else travelDirection(state)
		local found, why = Footing.findLanding(self.world, query)
		landing = found
		if found == nil then
			failure = "no foothold: " .. (why or "?")
			break
		end
		-- How long the foot needs is set by how far it moves relative to the body, not the ground.
		local footRelative = (foot.position - hipNow) - (found - hipAtLanding)
		time = math.max(minTime, planar(footRelative).Magnitude / Body.FootMaxSpeed)
	end
	local error = if landing then Footing.planarDistance(landing, needed) else math.huge
	local viable = landing ~= nil
	reason = failure
	if viable and tiltAtLanding >= Body.PointOfNoReturn then
		viable, reason = false, "too late: the torso is past the point of no return before a foot can land"
	end
	if viable and error > Body.CatchTolerance then
		viable, reason = false, string.format("out of reach: needs %.1f studs beyond the farthest landing", error)
	end
	if viable and landing then
		-- Only terrain in the way can block a swing: a short swing over flat floor just lifts less.
		local required, obstructed = Footing.requiredArc(self.world, foot.position, landing)
		if obstructed and required > Tuning.Footing.LiftRate * time then
			viable, reason = false, "swing blocked: cannot lift over the obstacle in time"
		end
	end
	return {
		foot = foot,
		time = time,
		landing = landing,
		needed = needed,
		error = error,
		tiltAtLanding = tiltAtLanding,
		viable = viable,
		reason = reason,
	}
end

-- Each tick of a stumble: forecast, choose a foot (a swing already in flight is retargeted when it can still
-- plant), and keep trying even when the forecast says it cannot be saved. Fills in state.balance.
local function planCatch(self: Controller, push: Vector3)
	local state = self.state
	local info = state.balance
	local candidates: { Footing.Foot } = {}
	local airborne: { Footing.Foot } = {}
	for _, foot in state.feet do
		if foot.state ~= "Planted" then
			table.insert(airborne, foot)
		end
	end
	if #airborne > 0 then
		candidates = airborne -- the other foot is the only support: it stays down, unless it is stranded out of reach
		for _, foot in state.feet do
			if foot.state == "Planted" and not contactValid(state, foot) then
				table.insert(candidates, foot)
			end
		end
	else
		-- Both feet are down: either may swing. Each is forecast with the other as the only support, and the legs may
		-- not cross, so a sideways fall is caught by the foot on that side and a forward one by the rear foot.
		candidates = { state.feet[1], state.feet[2] }
	end
	local best: CatchPlan? = nil
	for _, foot in candidates do
		local plan = evaluateCatch(self, foot, push)
		local better = best == nil
		if best ~= nil then
			if plan.viable ~= best.viable then
				better = plan.viable
			elseif plan.viable then
				-- Lift the foot whose absence the other can best carry until the catch lands.
				better = plan.tiltAtLanding + plan.time * Body.CatchTimeWeight < best.tiltAtLanding + best.time * Body.CatchTimeWeight
			else
				better = plan.error < best.error
			end
		end
		if better then
			best = plan
		end
	end
	local plan = best :: CatchPlan
	info.catchViable = plan.viable
	info.catchReason = if plan.viable then "" else plan.reason
	if not plan.viable and not string.find(info.catchOutcome, "blocked: catch foot", 1, true) then
		info.catchOutcome = catchFailure(plan.reason)
	end
	info.catchPoint = plan.needed
	info.bestLanding = plan.landing
	info.catchTime = plan.time
	if plan.landing == nil then
		return
	end
	local foot = plan.foot
	if foot.state == "Planted" then
		-- A planted foot only lifts for a catch that moves it materially: one that is already about where it is
		-- needed stays down and takes the load (no stutter of tiny re-steps).
		if Footing.planarDistance(plan.landing, foot.position) < Body.CatchRestepMin then
			return
		end
		Footing.startSwing(self.world, foot, plan.landing, plan.time, true, state.facing)
		state.nextPlant = plan.landing
		state.lastStepped = if foot == state.feet[1] then 1 else 2
	elseif
		foot.duration - foot.elapsed > Body.RetargetCutoff
		and Footing.planarDistance(plan.landing, foot.target) > Body.RetargetTolerance
	then
		Footing.retarget(self.world, foot, plan.landing, math.min(plan.time, foot.duration - foot.elapsed), state.facing)
		state.nextPlant = plan.landing
	end
end

local function applyTrip(self: Controller, event: Footing.SwingEvent)
	local state = self.state
	local speed = state.velocity.Magnitude
	local name = if event.box then event.box.name else "obstacle"
	-- A catch step stopped by a face is a blocked catch, however fast the body is going.
	if event.recovery and state.mode == "Stumble" then
		state.balance.catchOutcome = "blocked: catch foot caught on " .. name
	end
	if speed >= Balance.TripMinSpeed then
		-- A clip: the swing foot is caught at speed. The torso is kicked over the caught foot and the robot always
		-- stumbles, so the recovery step reads.
		local a = math.clamp((speed - Balance.TripMinSpeed) / (Movement.SprintSpeed - Balance.TripMinSpeed), 0, 1)
		state.tiltRate += travelDirection(state) * (Balance.TripKickBase + Balance.TripKickAtSprint * a)
		state.counters.trips += 1
		local reason = string.format("trip: swing foot caught on %s edge at %.0f studs/s", name, speed)
		disrupt(state, "trip", reason)
		if state.mode == "Upright" then
			enterStumble(self, reason)
		else
			state.lastReason = reason
		end
	else
		-- A light scuff: a brief kick the support absorbs. It never starts a stumble by itself.
		state.tiltRate += travelDirection(state) * Balance.ScuffKick
		state.counters.scuffs += 1
		pushEvent(state, "scuff", "foot bumped " .. name)
	end
end

local function handleSwingEvent(self: Controller, event: Footing.SwingEvent)
	local state = self.state
	if event.kind == "caught" then
		applyTrip(self, event)
		return
	end
	state.lastLandTime = state.time
	if event.recovery and state.mode == "Stumble" then
		-- The foot is down: support now reaches toward the fall, and the drive does the rest.
		state.catchSteps += 1
		state.counters.catches += 1
		local detail = string.format(
			"landed %.1f studs from the hips, tilt %.2f rad, rate %.2f",
			Footing.planarDistance(event.position, state.position),
			state.tilt.Magnitude,
			state.tiltRate.Magnitude
		)
		state.balance.catchOutcome = detail
		pushEvent(state, "catch", detail)
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Pelvis height

-- The crouch moves smoothly toward what the legs will need: each planted foot until it can step again (the other
-- foot lands, at most CrouchLookahead seconds) as the hips carry on and turn, and a swinging foot at its landing. It
-- drops at most CrouchDropRate, starting just early enough to be there in time (a need d studs away in tau seconds
-- asks for d - rate x tau now), and rises at CrouchRiseSharpness. Only if a planted foot would otherwise be out of
-- reach right now does it drop at once (the guard that keeps a planted foot from being dragged); the gait's
-- comfortable reach keeps that rare.
local CROUCH_SAMPLES = 4
local function nextCrouch(state: State, dt: number): number
	local baseY = state.position.Y
	local rate = Rig.CrouchDropRate
	-- Plan against a share of the drop rate, so prediction error has room before the guard has to step in.
	local planRate = rate * Rig.CrouchPlanShare
	local now, target = 0, 0
	for index, foot in state.feet do
		if foot.state == "Planted" then
			now = math.max(now, Legs.requiredCrouch(baseY, Footing.hipAnchor(state.position, state.facing, foot.sideSign), foot.position))
			local other = state.feet[3 - index]
			local hold = if other.state == "Planted" then FootTuning.ReplantLookahead else math.max(0, other.duration - other.elapsed)
			hold = math.min(Rig.CrouchLookahead, hold)
			for k = 1, CROUCH_SAMPLES do
				local tau = hold * k / CROUCH_SAMPLES
				local hip = predictedHip(state, foot.sideSign, tau, true)
				-- Only while the foot is still a contact (one about to be lost lifts instead).
				if Legs.canReach(baseY, hip, foot.position) then
					target = math.max(target, Legs.requiredCrouch(baseY, hip, foot.position) - planRate * tau)
				end
			end
		else
			local remaining = math.max(0, foot.duration - foot.elapsed)
			local hip = predictedHip(state, foot.sideSign, remaining, true)
			target = math.max(target, Legs.requiredCrouch(baseY, hip, foot.target) - planRate * remaining)
			-- And where the foot is now, so the leg in the air stays on it too (smoothly: never the guard).
			local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
			target = math.max(target, Legs.requiredCrouch(baseY, hipNow, foot.position))
		end
	end
	target = math.max(target, now)
	local crouch = state.crouch
	if target > crouch then
		crouch = math.min(target, crouch + rate * dt)
	else
		crouch += (target - crouch) * (1 - math.exp(-Rig.CrouchRiseSharpness * dt))
	end
	return math.max(crouch, now)
end

-- ---------------------------------------------------------------------------------------------------------
-- Upright / Stumble step

local stepInjured: (self: Controller, input: Input, dt: number) -> ()

local function stepOnFeet(self: Controller, input: Input, dt: number)
	local state = self.state
	local stumbling = state.mode == "Stumble"
	local move = input.move
	if move.Magnitude > 1 then
		move = move.Unit
	end
	local hasInput = move.Magnitude > 1e-3
	-- Everything a stumble changes is eased in by this blend (and out again), not switched on at the threshold.
	local blendTime = if stumbling then Balance.StumbleBlendIn else Balance.StumbleBlendOut
	local blendStep = dt / blendTime
	state.stumbleBlend += math.clamp((if stumbling then 1 else 0) - state.stumbleBlend, -blendStep, blendStep)
	local blend = state.stumbleBlend
	local targetSpeed = if input.sprint then Movement.SprintSpeed else Movement.WalkSpeed
	-- Legs run forward fastest: sideways a little slower, backward slower still (blended by the angle to the facing).
	-- The direction is judged against the aim when there is one (the input is relative to it), so a fast camera turn
	-- does not slow the robot while its facing catches up.
	if hasInput then
		local reference = if input.aim ~= nil and planar(input.aim).Magnitude > 1e-3 then planar(input.aim).Unit else state.facing
		local forwardness = move.Unit:Dot(reference)
		local scale = if forwardness >= 0
			then Movement.StrafeSpeedScale + (1 - Movement.StrafeSpeedScale) * forwardness
			else Movement.StrafeSpeedScale + (Movement.BackpedalSpeedScale - Movement.StrafeSpeedScale) * -forwardness
		targetSpeed *= scale
	end
	local desired = planar(move) * targetSpeed
	-- Against a wall the legs run along it: the part of the input into the wall is no demand on the feet (otherwise
	-- pushing into it reads as an endless turn beyond grip and tips the robot over).
	for _ = 1, 2 do
		for _, wall in state.walls do
			local wallInto = desired:Dot(wall.normal)
			if wallInto < 0 then
				desired -= wall.normal * wallInto
			end
		end
	end
	state.intentTime = if hasInput then state.intentTime + dt else 0
	local previousVelocity = state.velocity

	updateSupport(state)
	local speed = state.velocity.Magnitude
	-- One response for every manoeuvre (Locomotion.step). Steering demand never tips the body: only control is lost,
	-- while stumbling or with nothing to stand on.
	local control = state.support * (1 + (Balance.StumbleControl - 1) * blend)
	local result = Locomotion.step(state.velocity, desired, dt, control)
	state.velocity = result.velocity
	local requested = result.requested
	state.push = planar(requested)

	-- Measured acceleration (low-passed): the gait reads it for push-off, cadence, stride and braking steps.
	local rawAccel = (state.velocity - previousVelocity) / dt
	if rawAccel.Magnitude > 3 * Movement.Acceleration then
		rawAccel = rawAccel.Unit * (3 * Movement.Acceleration)
	end
	state.accel = state.accel:Lerp(rawAccel, 1 - math.exp(-FootTuning.AccelSmoothing * dt))
	state.demand = state.demand:Lerp(planar(requested), 1 - math.exp(-FootTuning.AccelSmoothing * dt))

	-- Torso physics. A robot with nothing planted in reach tips along its travel, trips and impacts kick it, gravity
	-- does the rest, and the drive pushes back as hard as the planted feet's support allows. Ordinary steering does
	-- not push it.
	local push = ZERO
	-- Running under a sideways fall: only during a stumble at speed, the legs steer the hips toward the side the
	-- torso is falling (the travel bends, the speed does not change), and carrying the hips under the torso tips it
	-- back. Ordinary travel, including the blend out of a stumble, is never steered away from the input.
	local currentSpeed = state.velocity.Magnitude
	if stumbling and blend > 0 and currentSpeed > Body.FallDriftMinSpeed then
		local travel = state.velocity / currentSpeed
		local capture = planar(TorsoBody.capture(state.tilt, state.tiltRate))
		local sideways = capture - travel * capture:Dot(travel)
		local drift = sideways * (Body.FallDriftGain * blend)
		if drift.Magnitude > Body.FallDriftMax then
			drift = drift.Unit * Body.FallDriftMax
		end
		local steered = state.velocity + drift * dt
		state.velocity = steered.Unit * currentSpeed
		push -= drift * (Body.FallDriftCoupling / Body.CenterHeight)
	end
	if not state.supported then
		push += travelDirection(state) * Body.UnsupportedTip
		disrupt(state, "ground", "no planted foot within reach")
	end
	local capture = TorsoBody.capture(state.tilt, state.tiltRate)
	local roomDirection = if capture.Magnitude > 1e-3 then planar(capture).Unit else tiltDirection(state)
	local hull = strideSupport(state)
	local room, plantedCount = supportRoom(state, hull, roomDirection)
	state.tilt, state.tiltRate = TorsoBody.stepSupported(state.tilt, state.tiltRate, hull, push, dt)
	state.tilt, state.tiltRate = planar(state.tilt), planar(state.tiltRate)
	state.lean = state.tilt / Balance.TorsoPitchPerLean
	local info = state.balance
	info.planted = plantedCount
	info.room = room
	info.outside = if hull then TorsoBody.outside(hull, TorsoBody.centerOffset(state.tilt)) else math.huge
	info.capturePoint = state.position + planar(capture)
	info.tilt = state.tilt.Magnitude
	info.tiltRate = state.tiltRate.Magnitude
	info.comVelocity = state.velocity + TorsoBody.centerVelocity(state.tilt, state.tiltRate)

	-- Facing follows intent (travel stays separate: a sharp cut slides before the body catches up).
	local speedFraction = Locomotion.speedFraction(speed)
	local maxTurn = Movement.FacingTurnRateWalk + (Movement.FacingTurnRateSprint - Movement.FacingTurnRateWalk) * speedFraction
	local turnAccel = Movement.FacingTurnAccelWalk + (Movement.FacingTurnAccelSprint - Movement.FacingTurnAccelWalk) * speedFraction
	maxTurn *= 1 - 0.5 * blend
	turnAccel *= 1 - 0.5 * blend
	state.facing, state.turnRate = Locomotion.turnSpring(
		state.facing,
		if input.aim ~= nil and input.aim.Magnitude > 1e-3 then input.aim elseif hasInput then move else nil,
		state.turnRate,
		maxTurn,
		turnAccel,
		Movement.FacingTurnStiffness,
		dt
	)
	-- Bank into the turn, more the faster the body is going; eases in and out.
	local bankTarget = math.clamp(state.turnRate * speed * Movement.BankPerTurnSpeed, -Movement.BankMax, Movement.BankMax)
	state.bank += (bankTarget - state.bank) * (1 - math.exp(-Movement.BankSharpness * dt))

	-- A shove's slide (Controller.shove) carries the body and its planted soles together, so it moves the whole stance
	-- without tipping the torso over its own feet and without counting as running speed (the gait and the stumble rules
	-- read `velocity`, not this). It dies away exponentially.
	local slide = state.slide
	if slide.Magnitude > 1e-3 then
		local carry = slide * dt
		for _, foot in state.feet do
			-- Every sole moves with the body: a planted one stays under it, and a stepping or catching one carries its
			-- whole swing (start and target too), so a catch step is not left behind.
			foot.position += carry
			foot.start += carry
			foot.target += carry
		end
		state.slide = slide * math.exp(-Tuning.Shove.SlideDecay * dt)
	elseif slide.Magnitude > 0 then
		state.slide = ZERO
	end
	-- Integrate and collide the upright body.
	local nextPosition = state.position + (state.velocity + slide) * dt
	local corrected, normal, touched =
		self.world:pushOut(nextPosition, Rig.BodyRadius, state.position.Y + Rig.BodyClearance, state.position.Y + Rig.BodyHeight)
	for index = #state.walls, 1, -1 do
		local wall = state.walls[index]
		wall.age += dt
		if wall.age > WALL_MEMORY then
			table.remove(state.walls, index)
		end
	end
	if normal.Magnitude > 1e-4 then
		local n = normal.Unit
		local flat = planar(n)
		if flat.Magnitude > 1e-4 then
			rememberWall(state, flat.Unit)
		end
		local into = -state.velocity:Dot(n)
		if into > 0 then
			state.velocity += n * into
			if into > Balance.WallImpactSpeed then
				state.tiltRate -= n * ((into - Balance.WallImpactSpeed) * Balance.WallImpactKick)
				local name = if touched then touched.name else "an obstacle"
				local reason = string.format("collision: body hit %s at %.0f studs/s", name, into)
				disrupt(state, "collision", reason)
				-- A hard hit always stumbles; a softer one only if it tips the torso past what support holds.
				if into >= Balance.HardImpactSpeed and state.mode == "Upright" then
					enterStumble(self, reason)
				end
			end
		end
	end
	state.position = Vector3.new(corrected.X, state.position.Y, corrected.Z)

	-- Feet.
	retargetSwings(self, dt)
	for _, foot in state.feet do
		local event = Footing.advance(self.world, foot, dt)
		if event then
			handleSwingEvent(self, event)
		end
	end
	-- A planted foot the leg is about to lose (the body has moved on, or turned away) is no support: it lifts for a
	-- replacement step now, even with the other foot in the air, instead of being dragged or left behind.
	-- A planted foot the body has turned over so it sits past the centreline (the legs would cross) steps back to
	-- its own side as soon as the other foot is planted and in reach to hold the body.
	-- A planted foot the stride has stretched so far that the hips would have to drop faster than the stance frame
	-- lowers them smoothly also lifts now: it is replanted early instead of the pelvis dipping to hold it.
	do
		local soon = state.position + state.velocity * FootTuning.StrandLookahead
		-- The deepest the stance frame can smoothly reach this tick (the hips have already moved) and the next.
		local smoothNow = state.crouch + Rig.CrouchDropRate * dt + 1e-6
		local smoothNext = smoothNow + Rig.CrouchDropRate * dt
		-- Crossing is judged a moment ahead as the body turns, so a turn on the spot steps the foot back out before
		-- the legs have crossed far.
		local right = Footing.right(predictedFacing(state, FootTuning.ReplantLookahead))
		local liftedNow = { false, false }
		local function replant(index: number)
			local foot = state.feet[index]
			local stepTime = dynamicStepTime(state)
			local replacement, hip = idealLanding(state, foot, stepTime, stepTime)
			local landing = ordinaryLanding(self, foot, replacement, hip)
			if landing then
				Footing.startSwing(self.world, foot, landing, stepTime, state.mode == "Stumble", state.facing)
				liftedNow[index] = true
				state.lastStepped = index
				state.counters.steps += 1
			end
		end
		for index, foot in state.feet do
			local other = state.feet[3 - index]
			local crossed = (foot.position - state.position):Dot(right) * foot.sideSign < -FootTuning.CrossTolerance
				and contactValid(state, other)
			if foot.state == "Planted" and (crossed or not contactValid(state, foot, soon)) then
				replant(index)
			end
		end
		-- Then the stretched feet. Judged on the stride alone (a sole below the body is taken at body height): a foot
		-- that is low because it stands on lower ground than the other gains nothing from a new step on the same
		-- ground. Never the tick the other foot lifted: one of them stays down.
		for index, foot in state.feet do
			if foot.state == "Planted" and not liftedNow[3 - index] then
				local level = Vector3.new(foot.position.X, math.max(foot.position.Y, state.position.Y), foot.position.Z)
				local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
				local dipping = Legs.requiredCrouch(state.position.Y, hipNow, level) > smoothNow
					or Legs.requiredCrouch(state.position.Y, predictedHip(state, foot.sideSign, dt, true), level) > smoothNext
				if dipping then
					replant(index)
				end
			end
		end
	end
	-- The gait keeps stepping during a stumble whenever no catch step is in flight: the legs keep carrying the body
	-- (and its speed), each step landing toward the fall, and the catch plan below retargets the swing in flight.
	local catching = false
	for _, foot in state.feet do
		if foot.state == "Recovering" then
			catching = true
		end
	end
	if state.mode == "Upright" or (state.mode == "Stumble" and not catching) then
		startGaitStep(self, hasInput or speed > 0.5, if hasInput then move.Unit else nil, input.sprint)
	end

	-- Body height follows the planted feet. Stepping down, it eases toward the height it will have once the swing foot
	-- is down, as the swing goes, so the hips lower with the step instead of crouching to reach the lower foot.
	local targetY = supportHeight(state)
	if targetY then
		for index, foot in state.feet do
			local other = state.feet[3 - index]
			if foot.state == "Stepping" and other.state == "Planted" and foot.target.Y < targetY - FootTuning.FlatTolerance then
				local after = (foot.target.Y + other.position.Y) * 0.5
				local u = math.clamp(foot.elapsed / math.max(foot.duration, 1e-6), 0, 1)
				targetY += (after - targetY) * u
			end
		end
		local y = state.position.Y + (targetY - state.position.Y) * (1 - math.exp(-BODY_HEIGHT_SHARPNESS * dt))
		state.position = Vector3.new(state.position.X, y, state.position.Z)
	end
	state.crouch = nextCrouch(state, dt)

	-- Mode transitions.
	local tiltMagnitude = state.tilt.Magnitude
	if state.mode == "Upright" then
		info.catchViable, info.catchReason, info.inevitable, info.arrested = true, "", false, true
		info.catchPoint, info.bestLanding = nil, nil
		-- A stumble starts when a physical event (a clip, a hard collision, no usable ground) has tipped the torso
		-- past what the planted feet's support can bring back by itself. Ordinary movement lean is only weight: the
		-- drive and the gait bring it back. Only a torso tipped far with no event at all still stumbles, named so.
		if tiltMagnitude >= Controller.stumbleTilt(state.velocity.Magnitude) then
			info.arrested = TorsoBody.arrestsWith(state.tilt, state.tiltRate, supportForecast(state), push)
			local event = recentDisruption(state)
			if not info.arrested then
				if event then
					enterStumble(self, event.detail)
				elseif tiltMagnitude >= Balance.UnexplainedStumbleTilt then
					enterStumble(self, "torso tipped with no event")
				end
			end
		end
	end
	if state.mode == "Stumble" then
		state.stumbleTime += dt
		-- Can the support we have, or a step that can still land, stop this? Both are forecasts from the physics.
		-- Until a recovery step has landed the catch is planned even if the support could hold: the stumble is
		-- answered with a step.
		local arrested = TorsoBody.arrestsWith(state.tilt, state.tiltRate, supportForecast(state), push)
		info.arrested = arrested
		if arrested then
			info.catchViable, info.catchReason, info.inevitable = true, "", false
			info.catchPoint, info.bestLanding = nil, nil
		else
			planCatch(self, push)
			info.inevitable = not info.catchViable and not arrested
		end
		if tiltMagnitude >= Body.HardFallTilt then
			enterFall(self, string.format("%s -> torso past what anything can hold (catch %s)", state.lastReason, info.catchOutcome))
		elseif info.inevitable and tiltMagnitude >= Balance.MinFallTilt then
			enterFall(self, string.format("%s -> no catch: %s", state.lastReason, info.catchOutcome))
		elseif
			tiltMagnitude < Balance.StumbleExit
			and state.tiltRate.Magnitude < Balance.StumbleExitRate
			and arrested
			and state.stumbleTime >= Balance.StumbleMinTime
			and (state.catchSteps > 0 or state.stumbleTime >= Balance.StumbleMaxStepWait)
		then
			-- Back under control: the planted support holds by itself. At a run a foot is always in the air, so a
			-- swing still flagged as a catch just carries on as an ordinary stride instead of holding the stumble open.
			for _, foot in state.feet do
				if foot.state == "Recovering" then
					foot.state = "Stepping"
				end
			end
			if state.catchSteps == 0 then
				info.catchOutcome = "held by support"
			end
			state.mode = "Upright"
			pushEvent(state, "recovered", string.format("after %.2fs, catch %s", state.stumbleTime, info.catchOutcome))
		end
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Injured legs (Pass 3 Phase 4)

local function legCount(state: State): number
	return (if state.legMissing[1] then 0 else 1) + (if state.legMissing[2] then 0 else 1)
end

-- The index of the one remaining leg's foot, or nil (both or neither).
local function soleLeg(state: State): number?
	if state.legMissing[1] == state.legMissing[2] then
		return nil
	end
	return if state.legMissing[1] then 2 else 1
end

-- Where a one-legged hop lands if it leaves now and flies `flight` seconds: under the body (a little toward the leg's
-- own side) where the hips will be, a share of the travel ahead, and toward where the torso is falling.
local function hopLanding(self: Controller, foot: Footing.Foot, flight: number): (Vector3?, string?)
	local state = self.state
	-- The hips at landing, from the speed and the push this tick (a first hop from rest is already speeding up).
	local velocity = state.velocity + state.push * flight
	if velocity.Magnitude > Injury.HopSpeed then
		velocity = velocity.Unit * Injury.HopSpeed
	end
	local centre = state.position + (state.velocity + velocity) * (0.5 * flight)
	local right = Footing.right(state.facing)
	-- Land a share of the stance's travel ahead, so the body passes over the foot while it is down.
	local desired = centre + right * (foot.sideSign * Injury.HopSideOffset) + velocity * (Injury.HopStance * Injury.HopLead)
	desired += planar(TorsoBody.capture(state.tilt, state.tiltRate)) * Injury.HopBalanceGain
	local hip = Footing.hipAnchor(centre, state.facing, foot.sideSign)
	local query = landingQuery(state, desired, hip, FootTuning.MaxStepReach)
	query.shorten = true
	query.preferHigher = false
	return Footing.findLanding(self.world, query)
end

-- A standing one-legged stance: the remaining foot under the body, so the torso stands over it.
function Controller.placeOneLegStance(self: Controller)
	local state = self.state
	local index = soleLeg(state)
	if index == nil then
		return
	end
	local foot = state.feet[index]
	if foot.state ~= "Planted" then
		return
	end
	local spot = state.position + Footing.right(state.facing) * (foot.sideSign * Injury.HopSideOffset)
	local y = self.world:groundAt(spot.X, spot.Z, state.position.Y + FootTuning.StepUpMax)
	if y ~= nil and math.abs(y - state.position.Y) <= FootTuning.FlatTolerance then
		foot.position = Vector3.new(spot.X, y, spot.Z)
		foot.target = foot.position
		foot.facing = state.facing
	end
end

-- Remove or restore legs (true = the leg is there). A leg that goes mid-step is simply gone: its foot stops where it
-- is (drawn nowhere, never support); the other leg carries on with its own swing, or hops next.
function Controller.setLegs(self: Controller, left: boolean, right: boolean)
	local state = self.state
	local before = legCount(state)
	state.legMissing = { not left, not right }
	for index, foot in state.feet do
		if state.legMissing[index] then
			foot.state = "Planted"
			foot.target = foot.position
		elseif foot.state == "Recovering" then
			foot.state = "Stepping"
		end
	end
	local after = legCount(state)
	state.balance.planted = math.min(state.balance.planted, after) -- a missing leg's foot is no contact from now on
	if after ~= before then
		pushEvent(state, "injury", string.format("legs %d -> %d", before, after))
	end
end

function Controller.legCount(self: Controller): number
	return legCount(self.state)
end

-- Head or torso lost: the attempt ends. On the feet the robot goes down; it cannot get up again until R.
function Controller.destroy(self: Controller, reason: string)
	local state = self.state
	if state.destroyed then
		return
	end
	state.destroyed = reason
	pushEvent(state, "destroyed", reason)
	if state.mode == "Upright" or state.mode == "Stumble" then
		if state.tilt.Magnitude < 0.2 then
			-- Topple from wherever it is leaning (forward if it stands straight).
			state.tilt = state.tilt + state.facing * 0.2
		end
		enterFall(self, "destroyed: " .. reason)
	end
end

-- One tick on one leg (hopping) or none (crawling). Mode stays Upright: there are no catch steps, a stumble in
-- progress eases out, and a fall comes only from the torso tipping past what the one foot can hold.
function stepInjured(self: Controller, input: Input, dt: number)
	local state = self.state
	local legs = legCount(state)
	local index = soleLeg(state)
	local foot = if index then state.feet[index] else nil
	if state.mode == "Stumble" then
		state.mode = "Upright"
		pushEvent(state, "recovered", "no catch steps without both legs")
	end
	state.stumbleBlend = math.max(0, state.stumbleBlend - dt / Balance.StumbleBlendOut)
	local move = input.move
	if move.Magnitude > 1 then
		move = move.Unit
	end
	local hasInput = move.Magnitude > 1e-3
	local top = if legs == 1 then Injury.HopSpeed else Injury.CrawlSpeed
	local desired = planar(move) * top
	for _ = 1, 2 do
		for _, wall in state.walls do
			local into = desired:Dot(wall.normal)
			if into < 0 then
				desired -= wall.normal * into
			end
		end
	end
	state.intentTime = if hasInput then state.intentTime + dt else 0
	local previousVelocity = state.velocity

	-- Support: the one foot while it is planted and in reach; in a hop its landing, as support about to arrive.
	local planted = foot ~= nil and foot.state == "Planted"
	local inReach = foot ~= nil and (not planted or contactValid(state, foot))
	state.supported = legs == 0 or inReach
	state.support = if state.supported then 1 else Movement.UnsupportedControl
	local control = if legs == 0 then Injury.CrawlControl elseif planted then 1 else Injury.HopAirControl
	control *= state.support
	local result = Locomotion.step(state.velocity, desired, dt, control)
	state.velocity = result.velocity
	state.push = planar(result.requested)
	local rawAccel = (state.velocity - previousVelocity) / dt
	if rawAccel.Magnitude > 3 * Movement.Acceleration then
		rawAccel = rawAccel.Unit * (3 * Movement.Acceleration)
	end
	state.accel = state.accel:Lerp(rawAccel, 1 - math.exp(-FootTuning.AccelSmoothing * dt))
	state.demand = state.demand:Lerp(state.push, 1 - math.exp(-FootTuning.AccelSmoothing * dt))

	-- Torso.
	local info = state.balance
	local hull: TorsoBody.Support = nil
	if legs == 0 then
		state.tilt, state.tiltRate = state.facing * Injury.CrawlTilt, ZERO
	elseif foot then
		local points = {}
		if planted then
			if inReach then
				addFootprint(points, foot.position, foot.facing, state.position)
			end
		else
			-- In a hop: the landing, about to arrive, where it will be relative to the hips when it lands.
			local remaining = math.max(0, foot.duration - foot.elapsed)
			addFootprint(points, foot.target, foot.targetFacing, state.position + state.velocity * remaining)
		end
		hull = if #points > 0 then TorsoBody.hull(points) else nil
		local push = ZERO
		if not state.supported then
			push = travelDirection(state) * Body.UnsupportedTip
			disrupt(state, "ground", "no planted foot within reach")
		end
		state.tilt, state.tiltRate = TorsoBody.stepSupported(state.tilt, state.tiltRate, hull, push, dt)
		state.tilt, state.tiltRate = planar(state.tilt), planar(state.tiltRate)
	end
	state.lean = state.tilt / Balance.TorsoPitchPerLean
	info.planted = if planted and inReach then 1 else 0
	info.room = 0
	info.outside = if hull then TorsoBody.outside(hull, TorsoBody.centerOffset(state.tilt)) else 0
	info.capturePoint = state.position + planar(TorsoBody.capture(state.tilt, state.tiltRate))
	info.tilt = state.tilt.Magnitude
	info.tiltRate = state.tiltRate.Magnitude
	info.comVelocity = state.velocity
	info.catchViable, info.catchReason, info.inevitable = true, "", false
	info.catchPoint, info.bestLanding = nil, nil
	info.catchOutcome = if legs == 0 then "crawling" else "hopping"

	-- Facing (the walking turn rate: a hop or a crawl is never fast).
	state.facing, state.turnRate = Locomotion.turnSpring(
		state.facing,
		if input.aim ~= nil and input.aim.Magnitude > 1e-3 then input.aim elseif hasInput then move else nil,
		state.turnRate,
		Movement.FacingTurnRateWalk,
		Movement.FacingTurnAccelWalk,
		Movement.FacingTurnStiffness,
		dt
	)
	state.bank += (0 - state.bank) * (1 - math.exp(-Movement.BankSharpness * dt))

	-- Body: slides along walls; crawling it is low enough that the crate stops it.
	local clearance = if legs == 0 then Injury.CrawlClearance else Rig.BodyClearance
	local nextPosition = state.position + state.velocity * dt
	local corrected, normal =
		self.world:pushOut(nextPosition, Rig.BodyRadius, state.position.Y + clearance, state.position.Y + Rig.BodyHeight)
	for wallIndex = #state.walls, 1, -1 do
		local wall = state.walls[wallIndex]
		wall.age += dt
		if wall.age > WALL_MEMORY then
			table.remove(state.walls, wallIndex)
		end
	end
	if normal.Magnitude > 1e-4 then
		local n = normal.Unit
		local flat = planar(n)
		if flat.Magnitude > 1e-4 then
			rememberWall(state, flat.Unit)
		end
		local into = -state.velocity:Dot(n)
		if into > 0 then
			state.velocity += n * into
		end
	end
	state.position = Vector3.new(corrected.X, state.position.Y, corrected.Z)

	-- The foot: a hop in flight carries on; a planted foot hops once it has stood HopStance, while moving or when it
	-- is too far from where it should be under the body.
	local lift = 0
	if foot then
		if foot.state ~= "Planted" then
			local event = Footing.advance(self.world, foot, dt)
			if event then
				if event.kind == "caught" then
					state.tiltRate += travelDirection(state) * Balance.ScuffKick
					state.counters.scuffs += 1
					pushEvent(state, "scuff", "hopping foot bumped " .. (if event.box then event.box.name else "an obstacle"))
				else
					state.lastLandTime = state.time
				end
			end
			if (foot.state :: Footing.FootState) ~= "Planted" then -- it may just have landed
				lift = Injury.HopBodyLift * math.sin(math.pi * math.clamp(foot.elapsed / math.max(foot.duration, 1e-6), 0, 1))
			end
		elseif state.time - state.lastLandTime >= Injury.HopStance then
			local moving = hasInput or state.velocity.Magnitude > 0.5
			local under = state.position + Footing.right(state.facing) * (foot.sideSign * Injury.HopSideOffset)
			local off = Footing.planarDistance(foot.position, under)
			if moving or off > Injury.HopTrigger or not inReach then
				local landing, reason = hopLanding(self, foot, Injury.HopTime)
				if landing == nil then
					disrupt(state, "ground", "no foothold for the hop (" .. (reason or "?") .. ")")
				elseif
					Footing.planarDistance(landing, foot.position) > 0.1
					or Footing.facingError(foot.facing, state.facing) > FootTuning.YawTolerance
				then
					Footing.startSwing(self.world, foot, landing, Injury.HopTime, false, state.facing)
					state.nextPlant = landing
					state.counters.steps += 1
				end
			end
		end
	end

	-- Height: the foot's surface (hopping) or the ground under the body (crawling), and the stance frame's crouch.
	local targetY: number? = nil
	if legs == 0 then
		targetY = self.world:groundAt(state.position.X, state.position.Z, state.position.Y + 0.5)
	elseif foot and foot.state == "Planted" then
		targetY = foot.position.Y
	end
	if targetY then
		local y = state.position.Y + (targetY - state.position.Y) * (1 - math.exp(-BODY_HEIGHT_SHARPNESS * dt))
		state.position = Vector3.new(state.position.X, y, state.position.Z)
	end
	local crouchTarget: number
	if legs == 0 or foot == nil then
		crouchTarget = Rig.HipHeight - Rig.PelvisSize.Y * 0.5
	else
		local hip = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
		local needed = Legs.requiredCrouch(state.position.Y, hip, foot.position)
		crouchTarget = math.max(Injury.HopCrouch - lift, needed)
	end
	-- Into a crawl the body drops at twice the stance frame's rate (no snap); a hop lifts it at once.
	if crouchTarget > state.crouch then
		state.crouch = math.min(crouchTarget, state.crouch + Rig.CrouchDropRate * 2 * dt)
	else
		state.crouch = crouchTarget
	end

	-- A fall only when the torso is tipped past what the one foot (or its landing) can bring back.
	if legs == 1 then
		local tilt = state.tilt.Magnitude
		local support = hull
		local arrested = TorsoBody.arrestsWith(state.tilt, state.tiltRate, function()
			return support
		end, ZERO)
		info.arrested = arrested
		if tilt >= Body.HardFallTilt or (tilt >= Balance.MinFallTilt and not arrested) then
			enterFall(self, "one leg: the torso tipped past what the foot can hold")
		end
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Fallen / GettingUp

local function findStandSpot(self: Controller, fall: FallState): (Vector3?, number?)
	local base = fall.pivot + fall.direction * 1.2
	local candidates = { base }
	for _, radius in Fall.StandSearchRadii do
		for i = 0, Fall.StandSearchDirections - 1 do
			local angle = i / Fall.StandSearchDirections * math.pi * 2
			table.insert(candidates, base + Vector3.new(math.cos(angle), 0, math.sin(angle)) * radius)
		end
	end
	local facing = fall.direction
	for _, candidate in candidates do
		local groundY = self.world:groundAt(candidate.X, candidate.Z, fall.pivot.Y + FootTuning.StepUpMax)
		if groundY then
			local feetOk = true
			for _, sideSign in { -1, 1 } do
				local hip = Footing.hipAnchor(candidate, facing, sideSign)
				local y = self.world:groundAt(hip.X, hip.Z, groundY + 0.5)
				if y == nil or math.abs(y - groundY) > FootTuning.FlatTolerance then
					feetOk = false
				end
			end
			-- Legs and body need room: nothing poking above the stand surface around the stance.
			local legsClear = self.world:isClear(candidate, Rig.StanceHalfWidth + 0.4, groundY + 0.05, groundY + Rig.BodyClearance)
			local bodyClear = self.world:isClear(candidate, Rig.BodyRadius, groundY + Rig.BodyClearance, groundY + Rig.BodyHeight)
			if feetOk and legsClear and bodyClear then
				return Vector3.new(candidate.X, groundY, candidate.Z), groundY
			end
		end
	end
	return nil, nil
end

local function stepKinematicFall(self: Controller, fall: FallState, dt: number)
	local state = self.state
	if not fall.settled then
		fall.angularSpeed += Fall.TipGravity * math.sin(fall.angle) * dt
		fall.angle += fall.angularSpeed * dt
		if fall.angle >= fall.restAngle then
			fall.angle = fall.restAngle
			fall.angularSpeed = -fall.angularSpeed * Fall.BounceDamping
			if math.abs(fall.angularSpeed) < 0.6 then
				fall.angularSpeed = 0
				fall.settled = true
				pushEvent(state, "down", "lying")
			end
		end
	else
		fall.timeDown += dt
	end
	-- Slide with momentum, stopped by walls and the crate sides.
	local speed = fall.slide.Magnitude
	if speed > 0 then
		local slowed = math.max(0, speed - Fall.SlideFriction * dt)
		fall.slide = if slowed > 0 then fall.slide.Unit * slowed else ZERO
	end
	local nextPivot = fall.pivot + fall.slide * dt
	local corrected, normal = self.world:pushOut(nextPivot, Rig.BodyRadius * 0.6, fall.pivot.Y + 0.05, fall.pivot.Y + Rig.BodyHeight)
	if normal.Magnitude > 1e-4 then
		local n = normal.Unit
		local into = -fall.slide:Dot(n)
		if into > 0 then
			fall.slide += n * into
		end
	end
	local groundY = self.world:groundAt(corrected.X, corrected.Z, fall.pivot.Y + 0.1) or fall.pivot.Y
	fall.pivot = Vector3.new(corrected.X, groundY, corrected.Z)
	state.position = fall.pivot
	state.velocity = fall.slide
	state.lean = ZERO
end

-- A physics ragdoll owns the body. The view feeds the pelvis position and the fastest part speed each frame; the
-- controller follows the pelvis (for the camera and the stand-up spot) and decides when the robot lies still.
local function stepRagdollFall(self: Controller, fall: FallState, dt: number)
	local state = self.state
	fall.externalTime += dt
	local sample = self.ragdollSample
	if sample then
		local groundY = self.world:groundAt(sample.position.X, sample.position.Z, sample.position.Y + 1) or fall.pivot.Y
		fall.pivot = Vector3.new(sample.position.X, groundY, sample.position.Z)
		if sample.speed < Ragdoll.SettleSpeed then
			fall.stillTime += dt
		else
			fall.stillTime = 0
		end
	end
	state.position = fall.pivot
	state.velocity = ZERO
	if not fall.settled then
		if fall.stillTime >= Ragdoll.SettleTime or fall.externalTime >= Ragdoll.MaxTime then
			fall.settled = true
			fall.stillTime = 0
			pushEvent(state, "down", "lying")
		end
	else
		fall.timeDown += dt
	end
end

local function stepFallen(self: Controller, dt: number)
	local state = self.state
	local fall = state.fall :: FallState
	if fall.external then
		stepRagdollFall(self, fall, dt)
	else
		stepKinematicFall(self, fall, dt)
	end
	state.lean = ZERO
	state.tilt, state.tiltRate = ZERO, ZERO

	if self.recoverRequested then
		self.recoverRequested = false
		if state.destroyed then
			state.lastNotice = "destroyed (" .. (state.destroyed :: string) .. "): press R to reset"
			return
		end
		if not fall.settled or fall.timeDown < Fall.MinDownTime then
			state.lastNotice = "too soon to stand"
			return
		end
		local spot = findStandSpot(self, fall)
		if spot == nil then
			state.lastNotice = "no clear floor to stand on"
			pushEvent(state, "getup-blocked", state.lastNotice)
			return
		end
		state.getUp = {
			from = fall.pivot,
			to = spot,
			fromAngle = fall.angle,
			direction = fall.direction,
			elapsed = 0,
		}
		state.mode = "GettingUp"
		state.lastNotice = ""
		pushEvent(state, "getup", "standing")
	end
end

local function stepGettingUp(self: Controller, dt: number)
	local state = self.state
	local getUp = state.getUp :: GetUpState
	getUp.elapsed += dt
	local u = math.clamp(getUp.elapsed / Fall.GetUpTime, 0, 1)
	state.position = getUp.from:Lerp(getUp.to, u)
	state.velocity = ZERO
	if u >= 1 then
		local counters = state.counters
		local events = state.events
		local lastReason = state.lastReason
		local time = state.time
		local fresh = standingState(self.world, getUp.to, getUp.direction, getUp.to.Y)
		fresh.counters = counters
		fresh.events = events
		fresh.lastReason = lastReason
		-- F3 keeps explaining the fall after the robot is back up.
		fresh.disruption = state.disruption
		fresh.balance.catchOutcome = state.balance.catchOutcome
		fresh.time = time
		-- Injuries stay: a robot that lost a leg gets up on the one it has.
		fresh.legMissing = state.legMissing
		self.state = fresh
		if fresh.legMissing[1] ~= fresh.legMissing[2] then
			Controller.placeOneLegStance(self)
		end
		counters.getUps += 1
		pushEvent(fresh, "upright", "stood up")
	end
end

-- Advance the simulation by dt (use FixedStep for frame-rate independence).
function Controller.step(self: Controller, input: Input, dt: number)
	local state = self.state
	state.time += dt
	-- A shove's slide only exists for a two-legged body on its feet (stepOnFeet carries and decays it): a fall, a get-up
	-- and the hop or crawl of a missing leg (Controller.shove refuses those) never keep one.
	if state.slide.Magnitude > 0 and not (DuelModes[state.mode] and not (state.legMissing[1] or state.legMissing[2])) then
		state.slide = ZERO
	end
	if state.mode == "Upright" or state.mode == "Stumble" then
		self.recoverRequested = false
		if state.legMissing[1] or state.legMissing[2] then
			stepInjured(self, input, dt)
		else
			stepOnFeet(self, input, dt)
		end
	elseif state.mode == "Fallen" then
		stepFallen(self, dt)
	else
		self.recoverRequested = false
		stepGettingUp(self, dt)
	end
end

function Controller.getState(self: Controller): State
	return self.state
end

return Controller
