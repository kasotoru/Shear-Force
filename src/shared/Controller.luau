--!strict
-- The single movement owner for the Pass 1 robot. Pure simulation: World queries and Vector3 only, so the
-- same code runs in the client and in the offline tests.
--
-- Modes
--   Upright    camera-relative intent drives planar velocity; feet alternate through Footing.
--   Stumble    lean passed StumbleThreshold; the torso pitches and catch steps aim toward the lean. Easing off
--              or steering with the fall lets the catch steps win; fighting it, or having nowhere to step,
--              tips the robot over.
--   Fallen     a constrained knockdown about the support point, sliding with momentum, then lying still.
--   GettingUp  Space after MinDownTime, once a clear standing spot is found; ends in a clean stance.
--
-- Lean is a planar vector: how far the body's momentum has carried it past what the feet can hold. It grows
-- from demand the grip cannot hold (Locomotion excess), from trips, wall impacts and missing support, and it
-- shrinks through upright decay and catch steps.

local Tuning = require(script.Parent.Tuning)
local World = require(script.Parent.World)
local Locomotion = require(script.Parent.Locomotion)
local Footing = require(script.Parent.Footing)

local Movement = Tuning.Movement
local Balance = Tuning.Balance
local Fall = Tuning.Fall
local Rig = Tuning.Rig
local Ragdoll = Tuning.Ragdoll
local FootTuning = Tuning.Footing

local ZERO = Vector3.new(0, 0, 0)
local MAX_EVENTS = 48
local BODY_HEIGHT_SHARPNESS = 12

export type Mode = "Upright" | "Stumble" | "Fallen" | "GettingUp"

export type Input = {
	move: Vector3, -- planar, world space, magnitude <= 1 (camera-relative WASD already resolved)
	sprint: boolean,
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
	lean: Vector3,
	feet: { Footing.Foot },
	lastStepped: number,
	support: number,
	supported: boolean,
	excess: Vector3,
	demandReason: string,
	stumbleTime: number,
	fallLimit: number, -- lean that tips this stumble over (latched when it starts)
	catchSteps: number,
	strain: number, -- leg strain from catching falls; 0 fresh, Balance.StrainLimit overworked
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
		feet[index] = Footing.newFoot(if sideSign < 0 then "Left" else "Right", sideSign, Vector3.new(hip.X, y, hip.Z))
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
		feet = feet,
		lastStepped = 2,
		support = 1,
		supported = true,
		excess = ZERO,
		demandReason = "",
		stumbleTime = 0,
		fallLimit = Balance.FallThreshold,
		catchSteps = 0,
		strain = 0,
		nextPlant = nil,
		fall = nil,
		getUp = nil,
		lastReason = "none",
		lastNotice = "",
		events = {},
		counters = newCounters(),
	}
end

-- Lean that starts a stumble at this speed: StumbleThreshold at walk speed and below, StumbleThresholdSprint from
-- StumbleSprintSpeed up, blended linearly between (so a sprint that has slowed into a turn still counts).
function Controller.stumbleThreshold(speed: number): number
	local a = math.clamp((speed - Movement.WalkSpeed) / (Balance.StumbleSprintSpeed - Movement.WalkSpeed), 0, 1)
	return Balance.StumbleThreshold + (Balance.StumbleThresholdSprint - Balance.StumbleThreshold) * a
end

-- Lean that tips the robot over at this speed: FallThreshold at walk speed and below, FallThresholdSprint from
-- StumbleSprintSpeed up (a sprinter's longer stride can hold a bigger lean), blended the same way.
function Controller.fallThreshold(speed: number): number
	local a = math.clamp((speed - Movement.WalkSpeed) / (Balance.StumbleSprintSpeed - Movement.WalkSpeed), 0, 1)
	return Balance.FallThreshold + (Balance.FallThresholdSprint - Balance.FallThreshold) * a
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
	-- Both feet swinging in a run is brief, normal flight: it counts as one foot's worth of support.
	local stepping = 0
	for _, foot in state.feet do
		if foot.state == "Stepping" then
			stepping += 1
		end
	end
	if reachable == 0 and stepping == 2 then
		reachable = 1
	end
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

-- Where this foot would ideally land if it swung for `swingTime` from now.
local function idealLanding(state: State, foot: Footing.Foot, swingTime: number, stepTime: number): (Vector3, Vector3)
	local hipNow = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
	local hipAtLanding = hipNow + state.velocity * swingTime
	return hipAtLanding + leadVector(state.velocity, stepTime), hipAtLanding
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
		-- A sprinting foot cannot plant on something a stride-length swing could not lift over: it is aimed at
		-- the floor, and the swing meets the low obstacle's face instead (the trip).
		stepUp = if state.velocity.Magnitude >= Balance.TripMinSpeed then FootTuning.StepUpAtSprint else nil,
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
			end
		end
	end
end

local function startGaitStep(self: Controller, moving: boolean)
	local state = self.state
	local speed = state.velocity.Magnitude
	local stepTime = Footing.stepTime(speed)
	local errors = {}
	for index, foot in state.feet do
		errors[index] = 0
		if foot.state == "Planted" then
			-- Error from the hip: a foot that landed ahead or has fallen behind wants to step again.
			local hip = Footing.hipAnchor(state.position, state.facing, foot.sideSign)
			errors[index] = Footing.planarDistance(foot.position, hip)
		end
	end
	-- One foot in the air at a time, except in a run: a planted foot that has nearly run out of leg leaves while
	-- the other is still swinging (never during a catch step), so no foot is left behind further than it reaches.
	local airborne = false
	for _, foot in state.feet do
		if foot.state == "Recovering" then
			state.nextPlant = foot.target
			return
		elseif foot.state ~= "Planted" then
			airborne = true
			state.nextPlant = foot.target
		end
	end
	if airborne and math.max(errors[1], errors[2]) < FootTuning.FlightTrigger then
		return
	end
	local trigger = if airborne then FootTuning.FlightTrigger elseif moving then FootTuning.StepTrigger else FootTuning.SettleTrigger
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
	if Footing.planarDistance(landing, foot.position) < 0.15 then
		return
	end
	Footing.startSwing(self.world, foot, landing, stepTime, false)
	state.lastStepped = choice
	state.nextPlant = landing
	state.counters.steps += 1
end

-- ---------------------------------------------------------------------------------------------------------
-- Balance transitions

local function leanDirection(state: State): Vector3
	if state.lean.Magnitude > 1e-4 then
		return state.lean.Unit
	end
	return travelDirection(state)
end

local function enterStumble(self: Controller, reason: string)
	local state = self.state
	state.mode = "Stumble"
	state.stumbleTime = 0
	state.fallLimit = Controller.fallThreshold(state.velocity.Magnitude)
	state.catchSteps = 0
	state.lastReason = reason
	state.counters.stumbles += 1
	pushEvent(state, "stumble", reason)
end

local function enterFall(self: Controller, reason: string)
	local state = self.state
	state.turnRate = 0
	state.bank = 0
	local direction = leanDirection(state)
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
	state.fall = {
		pivot = pivot,
		direction = direction,
		angle = 0,
		restAngle = rest,
		entryTilt = math.min(state.lean.Magnitude * Balance.TorsoPitchPerLean, 0.9),
		entryStumble = state.mode == "Stumble",
		footOffsets = footOffsets,
		external = false,
		stillTime = 0,
		externalTime = 0,
		angularSpeed = Fall.StartAngularSpeed,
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

-- Studs of foot placement needed per unit of lean: lean at this stumble's fall limit needs exactly the full catch reach.
local function leanToDistance(state: State): number
	return Balance.RecoveryReach / state.fallLimit
end

local function planCatchStep(self: Controller): boolean
	local state = self.state
	local direction = leanDirection(state)
	-- Use a foot already in the air if there is one; otherwise the foot furthest behind the lean.
	local chosen: Footing.Foot? = nil
	for _, foot in state.feet do
		if foot.state == "Stepping" then
			chosen = foot
		end
	end
	if chosen == nil then
		local bestScore = math.huge
		for _, foot in state.feet do
			local score = (foot.position - state.position):Dot(direction)
			if foot.state == "Planted" and score < bestScore then
				bestScore = score
				chosen = foot
			end
		end
	end
	if chosen == nil then
		return false
	end
	local duration = Balance.RecoveryStepTime
	local hip = Footing.hipAnchor(state.position, state.facing, chosen.sideSign) + state.velocity * duration
	-- Aim where the fall will have carried the body by the time the foot lands (lean keeps growing in flight).
	local anticipated = state.lean.Magnitude * math.exp(Balance.TipGrowth * duration)
	local desired = hip + direction * (anticipated * leanToDistance(state))
	local query = landingQuery(state, desired, hip, Balance.RecoveryReach)
	query.pullBack = direction
	local landing, reason = Footing.findLanding(self.world, query)
	if landing == nil then
		state.lastReason = "no reachable catch foothold (" .. (reason or "?") .. ")"
		return false
	end
	if chosen.state == "Stepping" then
		-- Redirect the swing already in flight: restart it from where the foot is now.
		chosen.state = "Planted"
	end
	Footing.startSwing(self.world, chosen, landing, duration, true)
	state.nextPlant = landing
	return true
end

local function applyTrip(self: Controller, event: Footing.SwingEvent)
	local state = self.state
	local speed = state.velocity.Magnitude
	local name = if event.box then event.box.name else "obstacle"
	if speed >= Balance.TripMinSpeed then
		local a = math.clamp((speed - Balance.TripMinSpeed) / (Movement.SprintSpeed - Balance.TripMinSpeed), 0, 1)
		state.lean += travelDirection(state) * (Balance.TripLeanBase + Balance.TripLeanAtSprint * a)
		state.counters.trips += 1
		local reason = "trip: swing foot caught on " .. name .. " edge"
		pushEvent(state, "trip", reason)
		if state.mode == "Upright" then
			enterStumble(self, reason)
		else
			state.lastReason = reason
		end
	else
		state.lean += travelDirection(state) * Balance.ScuffLean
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
	if event.recovery and state.mode == "Stumble" and state.lean.Magnitude > 1e-4 then
		-- A foot that lands under the fall removes that much of it: the share of the needed distance it covered.
		local needed = state.lean.Magnitude * leanToDistance(state)
		local covered = (event.position - state.position):Dot(state.lean.Unit)
		-- Strained legs push less: the same footfall removes less of the fall.
		local fitness = 1 - Balance.StrainCatchLoss * math.clamp(state.strain / Balance.StrainLimit, 0, 1)
		local share = math.clamp(covered / needed, 0, 1) * fitness
		local magnitude = state.lean.Magnitude * (1 - share)
		state.strain += (state.lean.Magnitude - magnitude) * Balance.StrainPerLean
		state.lean = if magnitude > 1e-6 then state.lean.Unit * magnitude else ZERO
		state.catchSteps += 1
		state.counters.catches += 1
		pushEvent(state, "catch", string.format("covered %.0f%%, lean now %.2f, strain %.2f", share * 100, magnitude, state.strain))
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

	-- Lean: momentum the feet could not hold carries the body the other way.
	state.lean -= excess * (Balance.LeanPerExcess * dt)
	-- Upright lean decays; a stumbling body tips. The rate slides between the two instead of jumping.
	if stumbling then
		state.lean *= math.exp((-Balance.UprightDecay + (Balance.TipGrowth + Balance.UprightDecay) * blend) * dt)
	elseif state.support >= Movement.SingleSupportGrip then
		state.lean *= math.exp(-Balance.UprightDecay * (1 - blend) * dt)
	end
	if not state.supported then
		state.lean += travelDirection(state) * (Balance.UnsupportedLeanRate * dt)
		state.demandReason = "no planted foot within reach"
	end
	state.lean = planar(state.lean)

	-- Facing follows intent (travel stays separate: a sharp cut slides before the body catches up).
	local speedFraction = Locomotion.speedFraction(speed)
	local maxTurn = Movement.FacingTurnRateWalk + (Movement.FacingTurnRateSprint - Movement.FacingTurnRateWalk) * speedFraction
	local turnAccel = Movement.FacingTurnAccelWalk + (Movement.FacingTurnAccelSprint - Movement.FacingTurnAccelWalk) * speedFraction
	maxTurn *= 1 - 0.5 * blend
	turnAccel *= 1 - 0.5 * blend
	state.facing, state.turnRate = Locomotion.turnSpring(
		state.facing,
		if hasInput then move else nil,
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
				state.lean -= n * ((into - Balance.WallImpactSpeed) * Balance.WallImpactLean)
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
		startGaitStep(self, hasInput or speed > 0.5)
	end

	-- Body height follows the planted feet.
	local targetY = supportHeight(state)
	if targetY then
		local y = state.position.Y + (targetY - state.position.Y) * (1 - math.exp(-BODY_HEIGHT_SHARPNESS * dt))
		state.position = Vector3.new(state.position.X, y, state.position.Z)
	end

	-- Mode transitions.
	local leanMagnitude = state.lean.Magnitude
	if state.mode == "Upright" and leanMagnitude < Balance.StrainSteadyLean then
		state.strain = math.max(0, state.strain - Balance.StrainRecovery * dt)
	end
	if state.mode == "Upright" then
		if leanMagnitude >= Controller.fallThreshold(state.velocity.Magnitude) then
			enterFall(self, state.demandReason ~= "" and state.demandReason or "lean beyond recovery")
		elseif leanMagnitude >= Controller.stumbleThreshold(state.velocity.Magnitude) then
			enterStumble(self, state.demandReason ~= "" and state.demandReason or "lean")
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
		if state.lean.Magnitude >= state.fallLimit then
			enterFall(self, "tipped past what the legs can catch (" .. state.lastReason .. ")")
		elseif state.strain >= Balance.StrainLimit then
			enterFall(self, "legs overworked: too many catches in a row (" .. state.lastReason .. ")")
		elseif state.lean.Magnitude < Balance.StumbleExit and not inFlight then
			state.mode = "Upright"
			pushEvent(state, "recovered", string.format("after %.2fs", state.stumbleTime))
		elseif state.stumbleTime > Balance.RecoveryWindow then
			enterFall(self, "no support regained within the recovery window")
		elseif not inFlight then
			planCatchStep(self)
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
