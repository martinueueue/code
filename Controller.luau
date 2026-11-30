--[[
	CELESTIAL ENERGY BURST  -  premium cyan / electric-blue energy detonation

	Timeline: ~0.3s charge-up (inward streaks, light threads, contracting ring)
	          -> impact (flash, core pop, 3 shockwave rings, comets, burst layers)
	          -> ~3s of lingering embers / twinkles / fade.

	Usage (client or server; a LocalScript is smoothest):
		local Burst = require(game.ReplicatedStorage.CelestialEnergyBurst.Controller)
		Burst.Play(Vector3.new(0, 10, 0))
		Burst.Play(part.CFrame, { Scale = 1.5 })
		Burst.Play(character.HumanoidRootPart, {
			OnImpact = function(fx) ... end, -- fires at the detonation: sync damage / sound here
		})

	Options:
		Scale       number   default 1
		Parent      Instance default workspace
		Charge      boolean  default true  (false = skip the charge-up, detonate instantly)
		Quality     number   0.3 - 1 particle density; default auto from graphics settings
		ScreenPulse boolean  default false (brief Bloom + tint in Lighting; client only)
		OnImpact    function called with the effect model at the moment of detonation

	Burst.ImpactDelay = seconds from Play() to the detonation
	Burst.Duration    = seconds until the effect has fully cleaned itself up
]]

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local ContentProvider = game:GetService("ContentProvider")

local Template = script.Parent:WaitForChild("Effect")

local CHARGE = 0.30
local LIFETIME = CHARGE + 3.5
local COMETS, ARCS = 7, 5

local EASE, DIR = Enum.EasingStyle, Enum.EasingDirection
local WHITE = Color3.fromRGB(235, 255, 255)
local ICE = Color3.fromRGB(170, 245, 255)
local CYAN = Color3.fromRGB(0, 225, 255)
local AZURE = Color3.fromRGB(0, 150, 255)
local ELECTRIC = Color3.fromRGB(20, 90, 255)

local Controller = {}
Controller.ImpactDelay = CHARGE
Controller.Duration = LIFETIME

local function tween(instance, duration, style, direction, goal, delay)
	local t = TweenService:Create(instance, TweenInfo.new(duration, style, direction, 0, false, delay or 0), goal)
	t:Play()
	return t
end

local function resolveOrigin(target)
	if typeof(target) == "CFrame" then return target end
	if typeof(target) == "Vector3" then return CFrame.new(target) end
	if typeof(target) == "Instance" then
		if target:IsA("BasePart") then return target.CFrame end
		if target:IsA("Attachment") then return target.WorldCFrame end
	end
	error("CelestialEnergyBurst.Play expects a Vector3, CFrame, BasePart or Attachment", 3)
end

local function quality()
	if not RunService:IsClient() then return 1 end
	local ok, level = pcall(function() return UserSettings().GameSettings.SavedQualityLevel.Value end)
	if not ok or level == 0 then return 1 end
	if level <= 3 then return 0.45 end
	if level <= 6 then return 0.7 end
	return 1
end

local function scaleSequence(seq, s)
	local pts = {}
	for i, k in ipairs(seq.Keypoints) do
		pts[i] = NumberSequenceKeypoint.new(k.Time, k.Value * s, k.Envelope * s)
	end
	return NumberSequence.new(pts)
end

local function scaleEmitters(fx, s)
	if s == 1 then return end
	for _, d in ipairs(fx:GetDescendants()) do
		if d:IsA("ParticleEmitter") then
			d.Size = scaleSequence(d.Size, s)
			d.Speed = NumberRange.new(d.Speed.Min * s, d.Speed.Max * s)
			d.Acceleration = d.Acceleration * s
		end
	end
end

local function fibDirs(count, rng)
	local dirs = {}
	local golden = math.pi * (3 - math.sqrt(5))
	local rot = CFrame.Angles(rng:NextNumber(0, 6.28), rng:NextNumber(0, 6.28), rng:NextNumber(0, 6.28))
	for i = 0, count - 1 do
		local y = count > 1 and (1 - (i / (count - 1)) * 2) or 0
		local r = math.sqrt(1 - y * y)
		local th = golden * i
		dirs[i + 1] = rot:VectorToWorldSpace(Vector3.new(math.cos(th) * r, y * 0.8, math.sin(th) * r)).Unit
	end
	return dirs
end

local function findGround(position, s)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore = {}
	for _ = 1, 3 do
		params.FilterDescendantsInstances = ignore
		local hit = workspace:Raycast(position, Vector3.new(0, -14 * s, 0), params)
		if not hit then return nil end
		local model = hit.Instance:FindFirstAncestorOfClass("Model")
		local isCharacter = model and model:FindFirstChildOfClass("Humanoid")
		if hit.Instance.CanCollide and not isCharacter then return hit end
		table.insert(ignore, isCharacter and model or hit.Instance)
	end
	return nil
end

local function framesOf(part)
	local out = {}
	for _, d in ipairs(part:GetDescendants()) do
		if d:IsA("Frame") then
			out[d.Name] = out[d.Name] or {}
			table.insert(out[d.Name], d)
		end
	end
	return out
end

local RING_SPECS = {
	ShockFlat = {
		Core = { delay = 0,    dur = 0.95, max = 0.92, thick = { 12, 3 },  alpha = 0 },
		Halo = { delay = 0.02, dur = 1.0,  max = 0.80, thick = { 36, 12 }, alpha = 0.7 },
		Echo = { delay = 0.16, dur = 1.2,  max = 0.90, thick = { 6, 2 },   alpha = 0.25 },
	},
	ShockTiltA = {
		Core = { delay = 0.06, dur = 1.0,  max = 0.92, thick = { 10, 3 },  alpha = 0 },
		Halo = { delay = 0.07, dur = 1.05, max = 0.80, thick = { 36, 12 }, alpha = 0.72 },
		Echo = { delay = 0.20, dur = 1.2,  max = 0.90, thick = { 5, 2 },   alpha = 0.3 },
	},
	ShockTiltB = {
		Core = { delay = 0.12, dur = 0.95, max = 0.92, thick = { 9, 3 },  alpha = 0.05 },
		Halo = { delay = 0.13, dur = 1.0,  max = 0.80, thick = { 30, 10 }, alpha = 0.75 },
	},
}

function Controller.Preload()
	ContentProvider:PreloadAsync({ Template })
end

function Controller.Play(target, options)
	options = options or {}
	local s = options.Scale or 1
	local q = math.clamp(options.Quality or quality(), 0.3, 1)
	local useCharge = options.Charge ~= false
	local origin = resolveOrigin(target)
	local rng = Random.new()
	local spin = rng:NextInteger(0, 1) == 0 and 1 or -1
	local function count(n) return math.max(1, math.floor(n * q + 0.5)) end

	local fx = Template:Clone()
	fx.Name = "CelestialEnergyBurst_Active"
	local root = fx.PrimaryPart
	local center = root.Center
	local E = {}
	for _, n in ipairs({ "PreGlow", "Glow", "Flare", "Burst", "Orbs", "Streaks", "Embers", "Twinkles", "Mist" }) do
		E[n] = center[n]
	end
	local chargeEm = root.Charge
	local hotCore, midCore, shell = fx.CoreHot, fx.CoreMid, fx.Shell
	local flat, tiltA, tiltB = fx.ShockFlat, fx.ShockTiltA, fx.ShockTiltB
	local lightCore, lightWide = root.FlashCore, root.FlashWide

	-- scale ------------------------------------------------------------------
	root.Size = root.Size * s
	for _, p in ipairs({ flat, tiltA, tiltB }) do p.Size = p.Size * s end
	scaleEmitters(fx, s)

	-- per-play variation ------------------------------------------------------
	tiltA.CFrame = CFrame.Angles(0, rng:NextNumber(0, 6.28), 0) * CFrame.Angles(rng:NextNumber(-0.2, 0.2), 0, rng:NextNumber(-0.2, 0.2)) * tiltA.CFrame
	tiltB.CFrame = CFrame.Angles(0, rng:NextNumber(0, 6.28), 0) * CFrame.Angles(rng:NextNumber(-0.2, 0.2), 0, rng:NextNumber(-0.2, 0.2)) * tiltB.CFrame

	-- starting state -----------------------------------------------------------
	hotCore.Size = Vector3.one * 0.5 * s
	midCore.Size = Vector3.one * 3 * s
	shell.Size = Vector3.one * 4 * s
	for _, p in ipairs({ hotCore, midCore, shell }) do p.Transparency = 1 end

	local arcDirs = fibDirs(ARCS, rng)
	local arcs = {}
	for i = 1, ARCS do
		local out = root["Arc" .. i .. "_Out"]
		out.Position = arcDirs[i] * 8 * s
		local bm = root["Arc" .. i]
		bm.Width0 = 0.6 * s
		bm.Width1 = 0.05 * s
		bm.CurveSize0 = rng:NextNumber(-4, 4) * s
		bm.CurveSize1 = rng:NextNumber(-4, 4) * s
		arcs[i] = { out = out, beam = bm }
	end

	fx:PivotTo(origin)

	-- snap the flat shockwave onto nearby ground
	local hit = findGround(origin.Position, s)
	if hit then
		local n = hit.Normal
		local right = math.abs(n.Y) < 0.99 and n:Cross(Vector3.yAxis).Unit or Vector3.xAxis
		flat.CFrame = CFrame.fromMatrix(hit.Position + n * 0.12, right, n)
	end

	fx.Parent = options.Parent or workspace
	Debris:AddItem(fx, LIFETIME) -- hard guarantee; tweens, trails and particles die with it

	local function after(seconds, fn)
		task.delay(seconds, function()
			if fx.Parent then fn() end
		end)
	end

	-- CHARGE-UP ------------------------------------------------------------------
	local frames = { Flat = framesOf(flat), A = framesOf(tiltA), B = framesOf(tiltB) }
	if useCharge then
		chargeEm:Emit(count(16))
		after(0.08, function() chargeEm:Emit(count(14)) end)
		after(0.16, function() chargeEm:Emit(count(12)) end)
		E.PreGlow:Emit(1)
		after(0.14, function() E.PreGlow:Emit(2) end)

		hotCore.Transparency = 0
		tween(hotCore, CHARGE, EASE.Quad, DIR.In, { Size = Vector3.one * 1.7 * s })

		lightCore.Range = 6 * s
		lightWide.Range = math.min(60, 20 * s)
		tween(lightCore, CHARGE, EASE.Quad, DIR.In, { Brightness = 6, Range = math.min(60, 20 * s) })
		tween(lightWide, CHARGE, EASE.Quad, DIR.In, { Brightness = 1.5, Range = math.min(60, 30 * s) })

		for _, a in ipairs(arcs) do
			a.beam.Enabled = true
			tween(a.out, CHARGE, EASE.Quad, DIR.In, { Position = Vector3.zero })
		end
		for _, f in ipairs(frames.Flat.Charge or {}) do
			local stroke = f:FindFirstChildOfClass("UIStroke")
			f.Size = UDim2.fromScale(0.8, 0.8)
			stroke.Thickness = 3
			stroke.Transparency = 0.6
			tween(f, CHARGE, EASE.Quad, DIR.In, { Size = UDim2.fromScale(0.1, 0.1) })
			tween(stroke, CHARGE, EASE.Quad, DIR.In, { Thickness = 9, Transparency = 0.05 })
		end
	end

	-- IMPACT ----------------------------------------------------------------------
	local function animateRing(frame, spec)
		local stroke = frame:FindFirstChildOfClass("UIStroke")
		local grad = stroke:FindFirstChildOfClass("UIGradient")
		frame.Size = UDim2.fromScale(0.03, 0.03)
		stroke.Thickness = spec.thick[1]
		stroke.Transparency = 1
		tween(frame, spec.dur, EASE.Exponential, DIR.Out, { Size = UDim2.fromScale(spec.max, spec.max) }, spec.delay)
		tween(stroke, spec.dur, EASE.Quad, DIR.Out, { Thickness = spec.thick[2] }, spec.delay)
		tween(grad, spec.dur, EASE.Quad, DIR.Out, { Rotation = grad.Rotation + 160 * spin }, spec.delay)
		local fadeIn = tween(stroke, 0.05, EASE.Linear, DIR.Out, { Transparency = spec.alpha }, spec.delay)
		fadeIn.Completed:Once(function()
			if stroke.Parent then
				tween(stroke, spec.dur - 0.05, EASE.Quad, DIR.In, { Transparency = 1 })
			end
		end)
	end

	local function precess(part, degrees, duration, delay)
		local c = origin.Position
		local goal = CFrame.new(c) * CFrame.fromAxisAngle(origin.UpVector, math.rad(degrees)) * CFrame.new(-c) * part.CFrame
		tween(part, duration, EASE.Quart, DIR.Out, { CFrame = goal }, delay)
	end

	local function impact()
		for _, a in ipairs(arcs) do a.beam.Enabled = false end
		for _, f in ipairs(frames.Flat.Charge or {}) do
			f:FindFirstChildOfClass("UIStroke").Transparency = 1
		end

		hotCore.Transparency = 0
		hotCore.Size = Vector3.one * 1.7 * s
		tween(hotCore, 0.14, EASE.Exponential, DIR.Out, { Size = Vector3.one * 8 * s })
		tween(hotCore, 0.30, EASE.Quad, DIR.In, { Transparency = 1 }, 0.04)

		midCore.Transparency = 0.4
		tween(midCore, 0.42, EASE.Exponential, DIR.Out, { Size = Vector3.one * 19 * s })
		tween(midCore, 0.60, EASE.Sine, DIR.In, { Transparency = 1 })

		shell.Transparency = 0.8
		tween(shell, 0.55, EASE.Quint, DIR.Out, { Size = Vector3.one * 38 * s })
		tween(shell, 0.50, EASE.Quad, DIR.In, { Transparency = 1 })

		lightCore.Color = ICE
		lightCore.Brightness = 9
		lightCore.Range = math.min(60, 46 * s)
		tween(lightCore, 1.0, EASE.Exponential, DIR.Out, { Brightness = 0 })
		tween(lightCore, 0.9, EASE.Quad, DIR.Out, { Color = CYAN })
		lightWide.Color = ICE
		lightWide.Brightness = 4
		lightWide.Range = math.min(60, 60 * s)
		tween(lightWide, 1.5, EASE.Quad, DIR.Out, { Brightness = 0 })
		tween(lightWide, 1.3, EASE.Quad, DIR.Out, { Color = ELECTRIC })

		for key, specs in pairs(RING_SPECS) do
			local set = (key == "ShockFlat" and frames.Flat) or (key == "ShockTiltA" and frames.A) or frames.B
			for name, spec in pairs(specs) do
				for _, f in ipairs(set[name] or {}) do animateRing(f, spec) end
			end
		end
		precess(tiltA, 70 * spin, 1.8, 0.06)
		precess(tiltB, -90 * spin, 1.8, 0.12)

		local dirs = fibDirs(COMETS, rng)
		for i = 1, COMETS do
			local a, b, trail = root["Comet" .. i .. "_A"], root["Comet" .. i .. "_B"], root["Comet" .. i]
			local d = dirs[i]
			local side = (math.abs(d.Y) < 0.95 and d:Cross(Vector3.yAxis) or d:Cross(Vector3.xAxis)).Unit * 0.5 * s
			local len = (18 + rng:NextNumber() * 16) * s
			local wait = rng:NextNumber(0, 0.05)
			a.Position = d * 1.5 * s
			b.Position = a.Position + side
			after(wait, function()
				trail.Enabled = true
				tween(a, 0.6, EASE.Quart, DIR.Out, { Position = d * len })
				tween(b, 0.6, EASE.Quart, DIR.Out, { Position = d * len + side })
				after(0.62, function() trail.Enabled = false end)
			end)
		end

		E.Glow:Emit(count(3))
		E.Flare:Emit(1)
		E.Burst:Emit(count(44))
		E.Orbs:Emit(count(34))
		E.Streaks:Emit(count(22))
		E.Embers:Emit(count(26))
		E.Twinkles:Emit(count(16))
		E.Mist:Emit(count(10))
		after(0.16, function()
			E.Burst:Emit(count(14))
			E.Orbs:Emit(count(10))
			E.Embers:Emit(count(12))
			E.Twinkles:Emit(count(8))
		end)
		after(0.40, function() E.Embers:Emit(count(8)) end)

		if options.ScreenPulse and RunService:IsClient() then
			local bloom = Instance.new("BloomEffect")
			bloom.Name = "CelestialBurstBloom"
			bloom.Intensity = 0; bloom.Size = 28; bloom.Threshold = 0.85
			bloom.Parent = Lighting
			local cc = Instance.new("ColorCorrectionEffect")
			cc.Name = "CelestialBurstTint"
			cc.Parent = Lighting
			Debris:AddItem(bloom, 2.5)
			Debris:AddItem(cc, 2.5)
			local up = tween(bloom, 0.08, EASE.Quad, DIR.Out, { Intensity = 1.6 })
			tween(cc, 0.08, EASE.Quad, DIR.Out, { TintColor = Color3.fromRGB(215, 245, 255), Brightness = 0.05 })
			up.Completed:Once(function()
				tween(bloom, 0.9, EASE.Quad, DIR.Out, { Intensity = 0 })
				tween(cc, 0.9, EASE.Quad, DIR.Out, { TintColor = Color3.new(1, 1, 1), Brightness = 0 })
			end)
		end

		if options.OnImpact then
			task.spawn(function()
				local ok, err = pcall(options.OnImpact, fx)
				if not ok then warn("CelestialEnergyBurst OnImpact error: " .. tostring(err)) end
			end)
		end
	end

	if useCharge then
		after(CHARGE, impact)
	else
		impact()
	end

	return fx
end

return Controller
