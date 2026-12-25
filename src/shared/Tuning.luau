--!strict
-- Shear-Force Pass 1 tuning. Every movement, footing, balance, fall, arena and rig number lives here.
-- Units are studs, seconds and radians. Y is up; the arena floor top is at Y = 0.
-- The server builds the arena from Arena.Boxes and the client builds its collision World from the same
-- table, so editing a box here changes both the visible part and the movement queries.

local Tuning = {}

Tuning.Simulation = {
	-- Fixed simulation step. Movement integrates at this rate whatever the render frame rate is.
	StepRate = 120,
	-- Longest frame gap the accumulator will catch up on (avoids a spiral after a hitch).
	MaxFrameTime = 0.25,
}

Tuning.Arena = {
	SpawnPosition = Vector3.new(0, 0, 30), -- planar spawn at floor level; the body stands above it
	SpawnFacing = Vector3.new(0, 0, -1), -- face down the lane toward the crate
	-- Axis-aligned boxes. kind: "floor" | "crate" | "wall". Center and size are in studs.
	Boxes = {
		{ name = "Floor", kind = "floor", center = Vector3.new(0, -0.5, 0), size = Vector3.new(80, 1, 80) },
		-- The low crate: top at Y = 1.0, faces at Z = +-1.25 across the lane, ends at X = +-2.5.
		{ name = "Crate", kind = "crate", center = Vector3.new(0, 0.5, 0), size = Vector3.new(5, 1, 2.5) },
		{ name = "WallNorth", kind = "wall", center = Vector3.new(0, 2, -40.5), size = Vector3.new(82, 4, 1) },
		{ name = "WallSouth", kind = "wall", center = Vector3.new(0, 2, 40.5), size = Vector3.new(82, 4, 1) },
		{ name = "WallEast", kind = "wall", center = Vector3.new(40.5, 2, 0), size = Vector3.new(1, 4, 80) },
		{ name = "WallWest", kind = "wall", center = Vector3.new(-40.5, 2, 0), size = Vector3.new(1, 4, 80) },
	},
	-- Painted lane markers (visual only, never queried).
	LaneWidth = 6,
	LaneLength = 64,
}

Tuning.Rig = {
	-- Sized so the whole robot is about 7.75 studs tall (the game's maximum avatar height is 8): the previous
	-- 4.9-stud robot scaled by 1.5, with a longer torso (2.5) and slightly longer arms (1.4 per segment).
	HipHeight = 3.6, -- pelvis above the average planted sole
	ThighLength = 1.5,
	ShinLength = 1.5,
	StanceHalfWidth = 0.75, -- each hip's sideways offset from the body centre
	FootSize = Vector3.new(0.98, 0.45, 1.5),
	PelvisSize = Vector3.new(2.1, 0.75, 1.35),
	TorsoSize = Vector3.new(2.7, 2.5, 1.65),
	HeadSize = Vector3.new(1.5, 1.2, 1.5),
	-- Each arm has two joints: the shoulder (torso to upper arm) and the elbow (upper arm to forearm).
	ArmThickness = 0.65,
	UpperArmLength = 1.4,
	ForeArmLength = 1.4,
	JointSize = 0.8, -- diameter of the shoulder and elbow joint caps
	LegThickness = 0.6,
	-- Logical body collider: an upright cylinder. Its bottom sits BodyClearance above the support height so
	-- the legs, not the body, deal with anything lower than that (the crate top is 1.0).
	BodyRadius = 1.4,
	BodyClearance = 1.2,
	BodyHeight = 7.7,
}

Tuning.Movement = {
	WalkSpeed = 9,
	SprintSpeed = 20,
	Acceleration = 42, -- studs/s^2 toward the requested speed along the travel direction
	Braking = 65, -- studs/s^2 when the request opposes travel or asks for less speed
	-- Grip: the largest braking or turning acceleration the current footing can hold upright. It falls with
	-- speed; demand beyond it is not applied as velocity change but pushes the body off balance (lean).
	GripAtRest = 84,
	GripAtSprint = 16.8,
	-- Fraction of grip available with only one planted foot, and when no planted foot is within reach.
	-- Turning authority: how much harder than its grip the body may be redirected (1 = exactly grip), and the share
	-- of the braking along the old direction that still applies while turning at the same or a higher speed.
	TurnAuthority = 2.6,
	TurnSpeedKeep = 0.26,
	-- The same two at full sprint speed (blended by speed): a sprinting body turns heavily.
	TurnAuthoritySprint = 1.3,
	TurnSpeedKeepSprint = 0.39,
	SingleSupportGrip = 0.8,
	UnsupportedGrip = 0.4,
	FacingTurnRateWalk = 10, -- rad/s, the fastest the body can turn
	FacingTurnRateSprint = 10,
	-- Turning is a spring, not a constant rate: the turn speed builds up at FacingTurnAccel (rad/s^2), eases out
	-- as the remaining angle shrinks (FacingTurnStiffness, 1/s) and coasts to a stop when input is released.
	-- A sprinting body is heavier, so it winds up and unwinds more slowly.
	FacingTurnAccelWalk = 60,
	FacingTurnAccelSprint = 60,
	FacingTurnStiffness = 9,
	-- Body language while turning (visual only): bank into the turn, twist the torso and lead with the head.
	BankPerTurnSpeed = 0.0035, -- radians of roll per (rad/s of turn x studs/s of speed)
	BankMax = 0.35,
	BankSharpness = 9, -- 1/s smoothing of the bank
	TorsoTwistPerTurnRate = 0.04, -- radians per rad/s
	HeadTwistPerTurnRate = 0.04,
	TwistMax = 0.4,
	StopSpeed = 0.05, -- below this the robot is treated as standing
}

Tuning.Footing = {
	StepTimeWalk = 0.34, -- swing duration at walk speed and below
	StepTimeSprint = 0.2, -- swing duration at sprint speed
	MaxStepReach = 3.45, -- planar distance from the hip (projected to landing time) a foot may land
	StepUpMax = 1.95, -- highest step up onto a surface
	StepDownMax = 2.4,
	StepTrigger = 0.68, -- planted foot error from its ideal spot that starts a step while moving
	SettleTrigger = 0.45, -- error that starts a tidy-up step while standing
	StanceLead = 0.5, -- landing lead ahead of the projected hip, as a fraction of travel during the swing
	MaxLead = 2.7,
	-- A foot never lands closer to the body's centreline than this on the wrong side of it, so the legs do not
	-- cross over when moving sideways or diagonally.
	MinSideOffset = 0.45,
	BaseArc = 0.5, -- swing lift on flat ground
	LiftRate = 5.5, -- studs of lift the foot can reach per second of swing: short sprint swings lift less
	Clearance = 0.12, -- planned sole clearance over edges in the swing path
	FootRadius = 0.3, -- swing-foot sweep radius for obstacle intercepts
	FootprintHalfLength = 0.7, -- toe/heel probes: a landing must be flat under the whole foot
	FlatTolerance = 0.2,
	-- Retarget the swing foot toward the moving body each tick (the "late" foot that can clip an edge).
	RetargetSwing = true,
}

Tuning.Balance = {
	LeanPerExcess = 0.0714, -- lean gained per (stud/s^2 of unheld demand) per second
	UprightDecay = 2.0, -- 1/s lean decay while upright with good support
	-- Lean limits depend on speed. Walking: a stumble starts at StumbleThreshold and the robot tips over at
	-- FallThreshold (1.1 to 1.7). Sprinting: StumbleThresholdSprint to FallThresholdSprint (0.7 to 1.8).
	StumbleThreshold = 1.10,
	-- Lean that starts a stumble at sprint speed. The threshold falls from StumbleThreshold at walk speed to this
	-- at sprint speed, so a sprinter stumbles over a smaller slip but can hold a bigger lean before falling.
	StumbleThresholdSprint = 0.70,
	StumbleSprintSpeed = 11, -- speed (studs/s) from which the sprint threshold applies in full; walk speed uses StumbleThreshold
	StrainSteadyLean = 0.35, -- leg strain only eases off while upright with lean below this
	StumbleExit = 0.15, -- lean below which a stumble ends upright
	FallThreshold = 1.7, -- lean that tips a walking robot over (latched when the stumble starts)
	FallThresholdSprint = 1.8, -- the same at sprint speed; blended over the same speeds as the stumble threshold
	-- Inverted-pendulum tipping: a leaning body falls faster the further it leans (1/s growth while stumbling).
	TipGrowth = 1.2,
	StumbleBlendIn = 0.2, -- seconds for grip, control, turning and tipping to move fully to their stumble values
	StumbleBlendOut = 0.5, -- and back again after a stumble ends
	StumbleGripFactor = 0.5, -- grip available while stumbling
	StumbleCoastDecel = 6, -- deceleration when input is released mid-stumble ("ease off")
	StumbleControl = 0.6, -- fraction of normal acceleration applied while stumbling
	-- Backstop only: a stumble that has neither been caught nor tipped over by itself after this long falls.
	RecoveryWindow = 2.5,
	RecoveryStepTime = 0.18, -- catch step duration at sprint speed
	RecoveryStepTimeStill = 0.10, -- ...and when standing: the slower the body, the quicker the catch steps
	-- Leg strain: catching a fall is work. Every unit of lean a catch step removes adds StrainPerLean strain.
	-- Strain eases off only while the robot is upright, steady and not stumbling. Strained legs catch less
	-- (down to StrainCatchLoss of their reach at the limit), and once strain reaches StrainLimit the next
	-- stumble cannot be held: the robot tips over. This is what stops a run of stumbles going on forever.
	StrainPerLean = 1.0,
	StrainLimit = 1.95,
	StrainRecovery = 0.35, -- strain per second shed while upright
	StrainCatchLoss = 0.4,
	-- A catch step aims at where the body is falling to: lean * (RecoveryReach / FallThreshold) studs ahead.
	-- Lean at FallThreshold therefore needs the full RecoveryReach; more than that is out of leg reach, so the
	-- robot tips over by itself. There is no fixed number of catch steps and no rule about player input.
	RecoveryReach = 3.9,
	UnsupportedLeanRate = 9, -- lean per second while no planted foot is within reach (retuned so a ledge still drops the robot near the edge)
	-- Trips: a swing foot that hits a face below the top of an obstacle.
	TripMinSpeed = 11, -- below this a caught foot is a scuff
	TripLeanBase = 0.35,
	TripLeanAtSprint = 0.4, -- extra lean at sprint speed
	ScuffLean = 0.1,
	-- Body impact on a wall or crate side, per stud/s of speed into it above WallImpactSpeed.
	WallImpactSpeed = 8,
	WallImpactLean = 0.05,
	TorsoPitchPerLean = 0.6, -- presentation: radians of torso pitch per unit lean
}

Tuning.Fall = {
	-- The knockdown starts from the pose the robot was in (no tilt jump): the body rotates about its feet from 0,
	-- with the torso pitch, crouch and arm flail of the stumble fading out as it goes.
	StartAngularSpeed = 0.9, -- rad/s: roughly the rate the stumble was already tipping at
	TipGravity = 12, -- angular acceleration scale: theta'' = TipGravity * sin(theta); lower is a slower topple
	SlideFriction = 14, -- studs/s^2 planar slowdown during the knockdown
	BounceDamping = 0.35,
	LyingAngle = math.pi / 2,
	MinDownTime = 0.8, -- seconds before Space can stand the robot up
	GetUpTime = 0.6,
	StandSearchRadii = { 1, 2, 3 }, -- rings searched for a clear spot when standing where it lies is blocked
	StandSearchDirections = 8,
}

-- Physics ragdoll used when the robot falls (client-side, built by RobotView/Ragdoll). When Enabled the
-- Controller hands the knockdown to the physics sample the view feeds back; if it is off, or no ragdoll attaches,
-- the kinematic knockdown in Tuning.Fall runs instead.
Tuning.Ragdoll = {
	Enabled = true,
	Density = 0.7,
	Friction = 0.8,
	Elasticity = 0.05,
	-- Joint limits in degrees.
	SpineAngle = 35,
	NeckAngle = 55,
	ShoulderAngle = 110,
	ElbowMin = -5, -- hinge limits: the elbow bends one way only
	ElbowMax = 150,
	HipAngle = 75,
	KneeAngle = 60,
	AnkleAngle = 35,
	TwistAngle = 35,
	-- The robot counts as lying still once its fastest main part stays under SettleSpeed (studs/s) for SettleTime
	-- (seconds). MaxTime is a backstop so a jittering ragdoll cannot keep the robot down forever.
	SettleSpeed = 1.0,
	SettleTime = 0.5,
	MaxTime = 6,
}

Tuning.Camera = {
	Distance = 22,
	Height = 5.2, -- look-at point above the body base
	MinPitch = -1.2,
	MaxPitch = 0.35,
	StartPitch = -0.35,
	Sensitivity = 0.004, -- radians per pixel of mouse movement
	FollowSharpness = 14, -- 1/s exponential follow
	BaseFov = 70,
	SprintFovBoost = 5, -- degrees added at full sprint speed
	FovSharpness = 3.5, -- spring stiffness (1/s): the field of view accelerates smoothly toward its target
	DownFollowSharpness = 8, -- 1/s: how fast the view eases to the aim while the robot is down
}

Tuning.Bindings = {
	-- Keyboard and mouse only for Pass 1. Names are Enum.KeyCode members.
	MoveUp = "W",
	MoveDown = "S",
	MoveLeft = "A",
	MoveRight = "D",
	Sprint = "LeftShift",
	Recover = "Space",
	Reset = "R",
	DebugToggle = "F3",
	CursorToggle = "M",
}

return Tuning
