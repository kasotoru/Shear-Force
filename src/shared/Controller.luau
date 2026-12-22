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
-- angular velocity. Locomotion owns the hips' velocity (the movement vector stays player intent); braking and
-- turning demand the grip cannot hold, trips, impacts and missing support push the torso, gravity tips it, and a
-- compliant drive limited by the planted feet's footprints pushes it back. `lean` is just tilt in display units.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Locomotion = require(script.Parent.Locomotion)
local Footing = require(script.Parent.Footing)
local TorsoBody = require(script.Parent.TorsoBody)

local Movement = Tuning.Movement
local Balance = Tuning.Balance
local Fall = Tuning.Fall
local Rig = Tuning.Rig
local Ragdoll = Tuning.Ragdoll
local FootTuning = Tuning.Footing
local Body = Tuning.Body

local ZERO = Vector3.new(0, 0, 0)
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
	capturePoint: Vector3, -- where a foot would have to land right now to arrest the motion (world)
	catchPoint: Vector3?, -- the same, forecast to the moment the best catch foot would land
	bestLanding: Vector3?, -- best reachable landing found for a catch step
	catchTime: number, -- seconds until that landing
	catchViable: boolean,
	catchReason: string, -- why a catch failed ("" when viable or not needed)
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
	intentTime: number, -- seconds the move input has been held
	lastLandTime: number,
	stumbleCeiling: number, -- fastest the hips may go while the legs are busy catching a stumble
	sprintEngaged: boolean, -- sprinting at or above Movement.MinSprintSpeed: the speed floor applies
	feet: { Footing.Foot },
	lastStepped: number,
	support: number,
	supported: boolean,
	excess: Vector3,
	demandReason: string,
	stumbleTime: number,
	catchSteps: number,
	nextPlant: Vector3?, -- intended next contact for the debug display
	fall: FallState?,
	getUp: GetUpState?,
	lastReason: string, -- last stumble or fall reason
	lastNotice: string, -- last rejected request (e.g. get-up blocked)
	events: { Event },
	counters: Counters,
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
			capturePoint = Vector3.new(position.X, groundY, position.Z),
			catchPoint = nil,
			bestLanding = nil,
			catchTime = 0,
			catchViable = true,
			catchReason = "",
			arrested = true,
			inevitable = false,
			tilt = 0,
			tiltRate = 0,
			comVelocity = ZERO,
		},
		accel = ZERO,
		intentTime = 0,
		lastLandTime = -1,
		stumbleCeiling = math.huge,
		sprintEngaged = false,
		feet = feet,
		lastStepped = 2,
		support = 1,
		supported = true,
		excess = ZERO,
		demandReason = "",
		stumbleTime = 0,
		catchSteps = 0,
		nextPlant = nil,
		fall = nil,
		getUp = nil,
		lastReason = "none",
		lastNotice = "",
		events = {},
		counters = newCounters(),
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

local function updateSupport(state: State)
	local planted = plantedFeet(state)
	local reachable = 0
	local inFlight = false
	for _, foot in state.feet do
		if foot.state ~= "Planted" then
			inFlight = true
		end
	end
	for _, foot in planted do
		local hip = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
		if Footing.planarDistance(hip, foot.position) <= FootTuning.MaxStepReach + 0.3 then
			reachable += 1
		end
	end
	-- A foot in flight is support about to arrive; only a robot with nothing planted in reach and nothing
	-- swinging (every landing refused) is unsupported.
	state.supported = reachable > 0 or inFlight
	if reachable >= 2 then
		state.support = 1
	elseif reachable == 1 then
		state.support = Movement.SingleSupportGrip
	else
		state.support = Movement.UnsupportedGrip
	end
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

-- Where this foot would ideally land if it swung for `swingTime` from now. The body's acceleration is included:
-- a speeding-up body lands its foot further ahead, a braking one lands it under itself.
local function idealLanding(state: State, foot: Footing.Foot, swingTime: number, stepTime: number): (Vector3, Vector3)
	local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
	local hipAtLanding = hipNow + state.velocity * swingTime + state.accel * (0.5 * swingTime * swingTime)
	-- Never predict the body backwards past a stop: braking ends at rest, it does not reverse.
	local travelled = hipAtLanding - hipNow
	if state.velocity.Magnitude > 0.5 and travelled:Dot(state.velocity) < 0 then
		hipAtLanding = hipNow
	end
	local expectedVelocity = state.velocity + state.accel * (0.5 * stepTime)
	if expectedVelocity:Dot(state.velocity) < 0 then
		expectedVelocity = ZERO
	end
	local desired = hipAtLanding + leadVector(expectedVelocity, stepTime)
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
	}
end

local function retargetSwings(self: Controller)
	if not FootTuning.RetargetSwing then
		return
	end
	local state = self.state
	local stepTime = Footing.stepTime(state.velocity.Magnitude)
	for _, foot in state.feet do
		if foot.state == "Stepping" then
			local remaining = math.max(0, foot.duration - foot.elapsed)
			local desired, hip = idealLanding(state, foot, remaining, stepTime)
			local landing = Footing.findLanding(self.world, landingQuery(state, desired, hip, FootTuning.MaxStepReach))
			if landing then
				foot.target = landing
				foot.targetFacing = state.facing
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
	local landing, reason = Footing.findLanding(self.world, landingQuery(state, desired, hip, FootTuning.MaxStepReach))
	if landing == nil then
		state.demandReason = "no foothold ahead (" .. (reason or "?") .. ")"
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

-- Studs of support the planted feet give along `direction` (planar unit) from the hips: how far the centre of
-- pressure can move toward the lean. Each planted foot in reach counts by its footprint in 3D (a foot on the crate
-- acts from a shorter lever); a foot in the air gives nothing. The ankle's own torque floors it.
local function supportRoom(state: State, direction: Vector3): (number, number)
	local best = 0
	local count = 0
	local reachLimit = FootTuning.MaxStepReach + 0.3
	for _, foot in state.feet do
		if foot.state == "Planted" then
			local offset = Vector3.new(foot.position.X - state.position.X, 0, foot.position.Z - state.position.Z)
			if offset.Magnitude <= reachLimit then
				count += 1
				local forward = foot.facing
				local right = Footing.right(forward)
				local half = math.abs(direction:Dot(forward)) * Rig.FootSize.Z * 0.5 + math.abs(direction:Dot(right)) * Rig.FootSize.X * 0.5
				local rise = foot.position.Y - state.position.Y
				local lever = Body.CenterHeight / math.max(Body.CenterHeight - rise, Body.CenterHeight * 0.5)
				best = math.max(best, (offset:Dot(direction) + half) * lever)
			end
		end
	end
	if count == 0 then
		return 0, 0
	end
	return math.clamp(math.max(best, Body.RoomFloor), 0, Body.RoomMax), count
end

local function enterStumble(self: Controller, reason: string)
	local state = self.state
	state.mode = "Stumble"
	state.stumbleTime = 0
	state.catchSteps = 0
	state.lastReason = reason
	state.counters.stumbles += 1
	pushEvent(state, "stumble", reason)
end

local function enterFall(self: Controller, reason: string)
	local state = self.state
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
	viable: boolean,
	reason: string,
}

-- Forecast whether `foot` (from wherever it is now) can land in time to arrest the tipping, and where.
local function evaluateCatch(self: Controller, foot: Footing.Foot, room: number, push: Vector3): CatchPlan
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
	for _ = 1, 3 do
		local tilt, rate = TorsoBody.forecast(state.tilt, state.tiltRate, room, push, time)
		tiltAtLanding = tilt.Magnitude
		hipAtLanding = hipNow + state.velocity * time
		local capture = TorsoBody.capture(tilt, rate)
		needed = hipAtLanding + capture * Body.CatchOvershoot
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
	return { foot = foot, time = time, landing = landing, needed = needed, error = error, viable = viable, reason = reason }
end

-- Each tick of a stumble: forecast, choose a foot (a swing already in flight is retargeted when it can still
-- plant), and keep trying even when the forecast says it cannot be saved. Fills in state.balance.
local function planCatch(self: Controller, room: number, push: Vector3)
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
			if foot.state == "Planted" and Footing.planarDistance(foot.position, state.position) > FootTuning.MaxStepReach + 0.3 then
				table.insert(candidates, foot)
			end
		end
	else
		-- Both feet are down: the one furthest behind the direction of the fall is the one that swings through (the
		-- front foot is the support), so a foot that has just landed ahead is not lifted again.
		local lean = planar(state.tilt)
		local heading = if state.velocity.Magnitude > 3
			then travelDirection(state)
			elseif lean.Magnitude > 1e-3 then lean.Unit
			else travelDirection(state)
		local rear = state.feet[1]
		local rearValue = math.huge
		for _, foot in state.feet do
			local value = (foot.position - state.position):Dot(heading)
			if value < rearValue then
				rear, rearValue = foot, value
			end
		end
		candidates = { rear }
	end
	local best: CatchPlan? = nil
	for _, foot in candidates do
		local plan = evaluateCatch(self, foot, room, push)
		local better = best == nil
		if best ~= nil then
			if plan.viable ~= best.viable then
				better = plan.viable
			elseif plan.viable then
				better = plan.time < best.time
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
	info.catchPoint = plan.needed
	info.bestLanding = plan.landing
	info.catchTime = plan.time
	if plan.landing == nil then
		return
	end
	local foot = plan.foot
	if foot.state == "Planted" then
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
	if speed >= Balance.TripMinSpeed then
		local a = math.clamp((speed - Balance.TripMinSpeed) / (Movement.SprintSpeed - Balance.TripMinSpeed), 0, 1)
		state.tiltRate += travelDirection(state) * (Balance.TripKickBase + Balance.TripKickAtSprint * a)
		state.counters.trips += 1
		local reason = "trip: swing foot caught on " .. name .. " edge"
		pushEvent(state, "trip", reason)
		if state.mode == "Upright" then
			enterStumble(self, reason)
		else
			state.lastReason = reason
		end
	else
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
		pushEvent(
			state,
			"catch",
			string.format(
				"landed %.1f studs from the hips, tilt %.2f rad, rate %.2f",
				Footing.planarDistance(event.position, state.position),
				state.tilt.Magnitude,
				state.tiltRate.Magnitude
			)
		)
	end
end

-- ---------------------------------------------------------------------------------------------------------
-- Upright / Stumble step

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
	local desired = planar(move) * targetSpeed
	state.intentTime = if hasInput then state.intentTime + dt else 0
	local previousVelocity = state.velocity

	updateSupport(state)
	local speed = state.velocity.Magnitude
	local grip = Locomotion.grip(speed, state.support)
	local excess: Vector3
	grip *= 1 + (Balance.StumbleGripFactor - 1) * blend
	if stumbling then
		-- The legs are busy catching: velocity responds less, and released input coasts instead of braking hard.
		local result = Locomotion.step(
			state.velocity,
			desired,
			grip,
			dt,
			1 + (Balance.StumbleControl - 1) * blend,
			if hasInput then nil else Balance.StumbleCoastDecel
		)
		state.velocity = result.velocity
		excess = result.excess
		if excess.Magnitude > 1e-3 then
			state.demandReason = "input beyond grip during a stumble"
		end
	else
		local result = Locomotion.step(state.velocity, desired, grip, dt, 1 + (Balance.StumbleControl - 1) * blend)
		state.velocity = result.velocity
		excess = result.excess
		if excess.Magnitude > 1e-3 then
			local travel = travelDirection(state)
			state.demandReason = if excess.Unit:Dot(travel) < -0.7 then "reversal beyond grip" else "turn beyond grip"
		end
	end
	state.excess = excess

	-- Sprint speed floor: while the robot is able to sprint (shift held, a direction, upright and not stumbling) it
	-- never drops below Movement.MinSprintSpeed once it has reached it. A turn or reversal swings the heading round
	-- at that speed instead of bleeding the sprint away.
	if input.sprint and hasInput and state.mode == "Upright" and state.stumbleBlend < 0.5 then
		local floor = Movement.MinSprintSpeed
		if state.velocity.Magnitude >= floor then
			state.sprintEngaged = true
		end
		if state.sprintEngaged and state.velocity.Magnitude < floor then
			local direction = move.Unit
			local pushed = state.velocity + direction * floor
			state.velocity = if pushed.Magnitude > 1e-6 then pushed.Unit * floor else direction * floor
		end
	else
		state.sprintEngaged = false
	end
	-- Measured acceleration (low-passed): the gait reads it for push-off, cadence, stride and braking steps.
	local rawAccel = (state.velocity - previousVelocity) / dt
	if rawAccel.Magnitude > 3 * Movement.Acceleration then
		rawAccel = rawAccel.Unit * (3 * Movement.Acceleration)
	end
	state.accel = state.accel:Lerp(rawAccel, 1 - math.exp(-FootTuning.AccelSmoothing * dt))

	-- A foot planted under or ahead of the body during a stumble takes the body's momentum: it brakes the hips
	-- (limited by the footing) instead of letting them run on past it, which is what lets a catch step arrest a fall.
	if not stumbling then
		state.stumbleCeiling = math.huge
	elseif state.velocity.Magnitude > state.stumbleCeiling then
		state.velocity = state.velocity.Unit * state.stumbleCeiling -- busy legs cannot re-accelerate mid-stumble
	end
	if stumbling and state.velocity.Magnitude > 0.5 then
		local travel = state.velocity.Unit
		local braced = false
		for _, foot in state.feet do
			if foot.state == "Planted" then
				local offset = Vector3.new(foot.position.X - state.position.X, 0, foot.position.Z - state.position.Z)
				if offset.Magnitude <= FootTuning.MaxStepReach + 0.3 and offset:Dot(travel) > -Balance.CatchBraceBehind then
					braced = true
				end
			end
		end
		if braced then
			local current = state.velocity.Magnitude
			-- It can slow the body to a near halt, but never below the sprint floor.
			local slowed = math.max(math.min(current, Movement.SprintSpeed * 0.5), current - Balance.CatchBrake * dt)
			state.velocity = travel * slowed
		end
	end
	if stumbling then
		state.stumbleCeiling = math.min(state.stumbleCeiling, state.velocity.Magnitude)
	end

	-- Torso physics. Braking and turning demand the feet could not hold carries the torso the other way, a robot
	-- with nothing planted in reach tips along its travel, gravity does the rest, and the drive pushes back as hard
	-- as the planted feet's support allows.
	local push = -excess * Body.ExcessTorque
	if not state.supported then
		push += travelDirection(state) * Body.UnsupportedTip
		state.demandReason = "no planted foot within reach"
	end
	local capture = TorsoBody.capture(state.tilt, state.tiltRate)
	local roomDirection = if capture.Magnitude > 1e-3 then planar(capture).Unit else tiltDirection(state)
	local room, plantedCount = supportRoom(state, roomDirection)
	state.tilt, state.tiltRate = TorsoBody.step(state.tilt, state.tiltRate, room, push, dt)
	state.tilt, state.tiltRate = planar(state.tilt), planar(state.tiltRate)
	state.lean = state.tilt / Balance.TorsoPitchPerLean
	local info = state.balance
	info.planted = plantedCount
	info.room = room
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

	-- Integrate and collide the upright body.
	local nextPosition = state.position + state.velocity * dt
	local corrected, normal =
		self.world:pushOut(nextPosition, Rig.BodyRadius, state.position.Y + Rig.BodyClearance, state.position.Y + Rig.BodyHeight)
	if normal.Magnitude > 1e-4 then
		local n = normal.Unit
		local into = -state.velocity:Dot(n)
		if into > 0 then
			state.velocity += n * into
			if into > Balance.WallImpactSpeed then
				state.tiltRate -= n * ((into - Balance.WallImpactSpeed) * Balance.WallImpactKick)
				state.demandReason = "body hit an obstacle"
			end
		end
	end
	state.position = Vector3.new(corrected.X, state.position.Y, corrected.Z)

	-- Feet.
	retargetSwings(self)
	for _, foot in state.feet do
		local event = Footing.advance(self.world, foot, dt)
		if event then
			handleSwingEvent(self, event)
		end
	end
	if state.mode == "Upright" then
		startGaitStep(self, hasInput or speed > 0.5, if hasInput then move.Unit else nil, input.sprint)
	end

	-- Body height follows the planted feet.
	local targetY = supportHeight(state)
	if targetY then
		local y = state.position.Y + (targetY - state.position.Y) * (1 - math.exp(-BODY_HEIGHT_SHARPNESS * dt))
		state.position = Vector3.new(state.position.X, y, state.position.Z)
	end

	-- Mode transitions.
	local tiltMagnitude = state.tilt.Magnitude
	if state.mode == "Upright" then
		info.catchViable, info.catchReason, info.inevitable, info.arrested = true, "", false, true
		info.catchPoint, info.bestLanding = nil, nil
		-- A stumble starts when the torso is tipped past what the planted feet's support can bring back by
		-- itself: stepping is needed.
		if tiltMagnitude >= Controller.stumbleTilt(state.velocity.Magnitude) then
			info.arrested = TorsoBody.arrests(state.tilt, state.tiltRate, room, push)
			if not info.arrested then
				enterStumble(self, if state.demandReason ~= "" then state.demandReason else "torso tipped")
			end
		end
	end
	if state.mode == "Stumble" then
		state.stumbleTime += dt
		local inFlight = false
		for _, foot in state.feet do
			if foot.state == "Recovering" then
				inFlight = true
			end
		end
		-- Can the support we have, or a step that can still land, stop this? Both are forecasts from the physics.
		local arrested = TorsoBody.arrests(state.tilt, state.tiltRate, room, push)
		info.arrested = arrested
		if arrested then
			info.catchViable, info.catchReason, info.inevitable = true, "", false
			info.catchPoint, info.bestLanding = nil, nil
		else
			planCatch(self, room, push)
			info.inevitable = not info.catchViable
		end
		if tiltMagnitude >= Body.HardFallTilt then
			enterFall(self, state.lastReason .. " -> torso past what anything can hold")
		elseif info.inevitable and tiltMagnitude >= Balance.MinFallTilt then
			enterFall(self, string.format("%s -> no catch: %s", state.lastReason, info.catchReason))
		elseif tiltMagnitude < Balance.StumbleExit and state.tiltRate.Magnitude < Balance.StumbleExitRate and not inFlight then
			state.mode = "Upright"
			pushEvent(state, "recovered", string.format("after %.2fs", state.stumbleTime))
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
		fresh.time = time
		self.state = fresh
		counters.getUps += 1
		pushEvent(fresh, "upright", "stood up")
	end
end

-- Advance the simulation by dt (use FixedStep for frame-rate independence).
function Controller.step(self: Controller, input: Input, dt: number)
	local state = self.state
	state.time += dt
	if state.mode == "Upright" or state.mode == "Stumble" then
		self.recoverRequested = false
		stepOnFeet(self, input, dt)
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
