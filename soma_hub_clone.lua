--[[
    ╔═══════════════════════════════════╗
    ║        SOMA HUB - Clone TP        ║
    ║     Improved by Soma / SM         ║
    ╚═══════════════════════════════════╝
]]

repeat task.wait() until game.Players.LocalPlayer
repeat task.wait() until game:IsLoaded()
wait(0.2)
setfpscap(60)

local SERVICES = {
    Players           = game:GetService("Players"),
    RunService        = game:GetService("RunService"),
    TweenService      = game:GetService("TweenService"),
    ReplicatedStorage = game:GetService("ReplicatedStorage"),
    UserInputService  = game:GetService("UserInputService"),
}

local CONFIG = {
    SIMULATION_RADIUS_VALUE        = 1e9,
    SPAM_TOTAL_DURATION            = 3.05,
    BAT_CYCLES_PER_FRAME           = 15.333333333333333,
    USE_ACTIVATE_INSTEAD_OF_REMOTE = false,
    PREFER_REMOTE_NAME             = "UseItem",
    CLONE_APPEAR_GRACE_PERIOD      = 0.2,
    CLONE_TARGET_Y_OFFSET          = 2.0,
    TARGET_REFRESH_INTERVAL        = 0.15,
    TARGET_STALE_GRACE_PERIOD      = 0.75,
    TARGET_REUSE_DISTANCE          = 12,
    ROOT_WAIT_TIMEOUT              = 10,
    BEST_PET_SEARCH_OWN_PLOT_SKIP  = true,
    AUTOCLONE_FILE                 = "autoclone_state.txt",
    AUTOCLONE_RESPAWN_DELAY        = 1.0,
}

local STATE = {
    spamRunning         = false,
    spamConn            = nil,
    spamStart           = 0,
    cloneModel          = nil,
    cloneConn           = nil,
    tpConn              = nil,
    teleportActive      = false,
    autoTpActive        = false,
    autoTpLoopConn      = nil,
    targetCache         = { pos = nil, at = 0, name = nil, gen = nil, plot = nil },
    targetWorkerRunning = false,
    clonerFired         = false,
    syncModule          = nil,
    animalsModule       = nil,
    channelCache        = {},
    onCloneReady        = nil,
    tpCount             = 0,
    statusText          = "Idle",
}

local player   = SERVICES.Players.LocalPlayer
local backpack = player:WaitForChild("Backpack")

-- ─── Anti-kick ───────────────────────────────────────────────────────────────
SERVICES.RunService.Heartbeat:Connect(function()
    local char = player.Character
    if not char then return end
    pcall(sethiddenproperty, player, "SimulationRadius",    CONFIG.SIMULATION_RADIUS_VALUE)
    pcall(sethiddenproperty, player, "MaxSimulationRadius", CONFIG.SIMULATION_RADIUS_VALUE)
    pcall(setsimulationradius, CONFIG.SIMULATION_RADIUS_VALUE, CONFIG.SIMULATION_RADIUS_VALUE)
end)

task.spawn(function()
    while true do
        SERVICES.RunService.Heartbeat:Wait()
        local char = player.Character
        if not char then continue end
        local hum  = char:FindFirstChildOfClass("Humanoid")
        local root = hum and hum.RootPart
        if root then
            pcall(sethiddenproperty, root, "PhysicsRepRootPart", nil)
        end
    end
end)

-- ─── Save / Load ─────────────────────────────────────────────────────────────
local function saveState()
    pcall(function()
        writefile(CONFIG.AUTOCLONE_FILE, STATE.autoTpActive and "1" or "0")
    end)
end

local function loadState()
    local ok, data = pcall(readfile, CONFIG.AUTOCLONE_FILE)
    if ok and data then
        STATE.autoTpActive = (data:match("^%s*(.-)%s*$") == "1")
    end
end

loadState()

-- ─── Tool helpers ────────────────────────────────────────────────────────────
local function getTool(char, name)
    return backpack:FindFirstChild(name) or (char and char:FindFirstChild(name))
end

local function activateTool(tool)
    if CONFIG.USE_ACTIVATE_INSTEAD_OF_REMOTE then tool:Activate() return end
    local remote = tool:FindFirstChild(CONFIG.PREFER_REMOTE_NAME)
    if remote and remote:IsA("RemoteEvent") then
        remote:FireServer()
    elseif remote and remote:IsA("RemoteFunction") then
        pcall(remote.InvokeServer, remote)
    else
        tool:Activate()
    end
end

-- ─── Quantum Cloner Remote ───────────────────────────────────────────────────
local TeleportRemote = nil
pcall(function()
    local Packages = SERVICES.ReplicatedStorage:FindFirstChild("Packages")
    local Net = Packages and Packages:FindFirstChild("Net")
    if Net then
        local NetCloneQC = Net:Clone()
        NetCloneQC.Parent = SERVICES.ReplicatedStorage
        local NetQC = require(NetCloneQC)
        local function GetRemoteQC(oldName, remoteType)
            local success, result = xpcall(function()
                local remoteName
                if remoteType == "FireServer" then
                    remoteName = NetQC:RemoteEvent(oldName)
                elseif remoteType == "InvokeServer" then
                    remoteName = NetQC:RemoteFunction(oldName)
                else return nil end
                return Packages.Net:FindFirstChild(tostring(remoteName))
            end, function() return nil end)
            if success then return result end
            return nil
        end
        TeleportRemote = GetRemoteQC("QuantumCloner/OnTeleport", "FireServer")
    end
end)

-- ─── Modules ─────────────────────────────────────────────────────────────────
local function getModules()
    if STATE.syncModule and STATE.animalsModule then
        return STATE.syncModule, STATE.animalsModule
    end
    if _G.MorangueteHubShared and _G.MorangueteHubShared.getModules then
        STATE.syncModule, STATE.animalsModule = _G.MorangueteHubShared.getModules()
        return STATE.syncModule, STATE.animalsModule
    end
    local pkgs   = SERVICES.ReplicatedStorage:FindFirstChild("Packages")
    local shared = SERVICES.ReplicatedStorage:FindFirstChild("Shared")
    if pkgs   then local s = pkgs:FindFirstChild("Synchronizer");  if s then STATE.syncModule    = require(s) end end
    if shared then local a = shared:FindFirstChild("Animals");      if a then STATE.animalsModule = require(a) end end
    return STATE.syncModule, STATE.animalsModule
end

local function getChannel(name)
    local cache = STATE.channelCache
    if cache[name] and cache[name].Parent then return cache[name] end
    cache[name] = nil
    local sync = getModules()
    if not sync then return nil end
    local all = sync:GetAllChannels()
    local ch  = (all and all[name]) or sync:Create(nil, name, nil)
    if ch then cache[name] = ch end
    return ch
end

local function waitChannel(name, timeout)
    local ch = getChannel(name)
    if ch then return ch end
    local t = tick()
    repeat task.wait(0.1); ch = getChannel(name) until ch or tick() - t > (timeout or 10)
    return ch
end

-- ─── Format generation number ────────────────────────────────────────────────
local function parseGen(v)
    if type(v) == "number" then return v end
    if type(v) ~= "string" then return 0 end
    v = v:gsub("%s+", ""):upper()
    local n, s = v:match("([%d%.]+)([KMBTQ]?)")
    if not n then return 0 end
    local mult = ({ K=1e3, M=1e6, B=1e9, T=1e12, Q=1e15 })[s] or 1
    return (tonumber(n) or 0) * mult
end

local function fmtGen(n)
    if n >= 1e15 then return string.format("%.2fQ", n/1e15)
    elseif n >= 1e12 then return string.format("%.2fT", n/1e12)
    elseif n >= 1e9  then return string.format("%.2fB", n/1e9)
    elseif n >= 1e6  then return string.format("%.2fM", n/1e6)
    elseif n >= 1e3  then return string.format("%.2fK", n/1e3)
    else return tostring(math.floor(n)) end
end

-- ─── Best Pet Finder ─────────────────────────────────────────────────────────
local function getMyPlotName()
    local plots = workspace:FindFirstChild("Plots")
    if not plots then return nil end
    for _, plot in ipairs(plots:GetChildren()) do
        local sign  = plot:FindFirstChild("PlotSign")
        local label = sign and sign:FindFirstChildWhichIsA("TextLabel", true)
        if label then
            local t = label.Text:lower()
            if t:find(player.DisplayName:lower()) or t:find(player.Name:lower()) then
                return plot.Name
            end
        end
    end
end

local function getPartPos(model)
    if not model then return nil end
    local p = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart")
    return p and p.Position
end

local function findBestPetPosition()
    local sync, animals = getModules()
    if not sync or not animals then return nil end

    local steal = _G.MorangueteHubSelectedBrainrot
    if not steal and _G.MorangueteHubStealNearest then
        local t = _G.MorangueteHubStealNearest.currentBestPet
        if type(t) == "table" and t.PlotName and t.PodiumID then steal = t end
    end

    if steal and steal.PlotName and steal.PodiumID then
        local plots = workspace:FindFirstChild("Plots")
        local plot  = plots and plots:FindFirstChild(steal.PlotName)
        local ch    = plot and waitChannel(plot.Name)
        if ch then
            local entry = (ch:Get("AnimalList") or {})[steal.PodiumID]
            if type(entry) == "table" and not entry.Machine and entry.Index then
                return getPartPos(plot:FindFirstChild(entry.Index))
            end
        end
        return nil
    end

    local plots  = workspace:FindFirstChild("Plots")
    if not plots then return nil end

    local myPlot = CONFIG.BEST_PET_SEARCH_OWN_PLOT_SKIP and getMyPlotName()
    local minGen = parseGen((_G.MorangueteHubConfig and _G.MorangueteHubConfig.Get
        and _G.MorangueteHubConfig.Get("esp.esp brainrots.min gen", nil)) or 0)
    local bestGen, bestPos, bestName, bestPlot = -1e9, nil, nil, nil

    for _, plot in ipairs(plots:GetChildren()) do
        if plot.Name == myPlot or not plot:GetAttribute("Tier") then continue end
        local ch = waitChannel(plot.Name)
        if not ch then continue end
        for _, entry in pairs(ch:Get("AnimalList") or {}) do
            if type(entry) == "table" and not entry.Machine and entry.Index then
                local gen = animals:GetGeneration(entry.Index, entry.Mutation, entry.Traits)
                if gen >= minGen and gen > bestGen then
                    local pos = getPartPos(plot:FindFirstChild(entry.Index))
                    if pos then
                        bestGen  = gen
                        bestPos  = pos
                        bestName = entry.Index
                        bestPlot = plot.Name
                    end
                end
            end
        end
    end

    -- Update display info
    STATE.targetCache.name = bestName
    STATE.targetCache.gen  = bestGen > -1e9 and bestGen or nil
    STATE.targetCache.plot = bestPlot

    return bestPos
end

-- ─── Target Worker ───────────────────────────────────────────────────────────
local function startTargetWorker()
    if STATE.targetWorkerRunning then return end
    STATE.targetWorkerRunning = true
    task.spawn(function()
        while STATE.targetWorkerRunning do
            local pos = findBestPetPosition()
            if pos then
                STATE.targetCache.pos = pos
                STATE.targetCache.at  = tick()
            end
            task.wait(CONFIG.TARGET_REFRESH_INTERVAL)
        end
    end)
end

local function stopTargetWorker()
    STATE.targetWorkerRunning = false
end

-- ─── Clone movement ──────────────────────────────────────────────────────────
local function moveCloneToTarget(cloneModel, targetPos)
    if not cloneModel or not targetPos then return end
    local hrp = cloneModel:FindFirstChild("HumanoidRootPart")
    if not hrp then return end
    pcall(function()
        cloneModel:PivotTo(
            CFrame.new(targetPos + Vector3.new(0, CONFIG.CLONE_TARGET_Y_OFFSET, 0))
            * cloneModel:GetPivot().Rotation
        )
        hrp.AssemblyLinearVelocity  = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
    end)
end

-- ─── Clone loop ──────────────────────────────────────────────────────────────
local function startCloneLoop(cloneModel)
    if STATE.tpConn then
        STATE.tpConn:Disconnect()
        STATE.tpConn = nil
    end

    local hum = cloneModel:FindFirstChild("Humanoid")
    if hum then
        task.spawn(function()
            pcall(function() hum:ChangeState(Enum.HumanoidStateType.Ragdoll) end)
        end)
    end

    STATE.tpConn = SERVICES.RunService.Heartbeat:Connect(function()
        if not cloneModel or not cloneModel.Parent then
            STATE.tpConn:Disconnect()
            STATE.tpConn     = nil
            STATE.cloneModel = nil
            stopTargetWorker()
            return
        end
        local hr = cloneModel:FindFirstChild("HumanoidRootPart")
        if not hr then
            STATE.tpConn:Disconnect()
            STATE.tpConn     = nil
            STATE.cloneModel = nil
            stopTargetWorker()
            return
        end
        if STATE.teleportActive then
            local pos = STATE.targetCache.pos
            if pos then
                moveCloneToTarget(cloneModel, pos)
                if not STATE.clonerFired then
                    local dist = (hr.Position - pos).Magnitude
                    local isOwner = true
                    if isnetworkowner then
                        local ok, res = pcall(isnetworkowner, cloneModel.PrimaryPart or hr)
                        if ok then isOwner = res end
                    end
                    if dist < 15 and isOwner then
                        STATE.clonerFired = true
                        task.spawn(function()
                            local char = player.Character
                            if char then
                                local qc = getTool(char, "Quantum Cloner")
                                if qc then
                                    qc.Parent = char
                                    task.wait(CONFIG.CLONE_APPEAR_GRACE_PERIOD)
                                    pcall(function()
                                        if TeleportRemote then TeleportRemote:FireServer() end
                                    end)
                                    STATE.tpCount = STATE.tpCount + 1
                                end
                            end
                        end)
                    end
                end
            end
        else
            pcall(function()
                hr.AssemblyLinearVelocity  = Vector3.zero
                hr.AssemblyAngularVelocity = Vector3.zero
            end)
        end
    end)
end

-- ─── Spam ────────────────────────────────────────────────────────────────────
local function startSpam()
    if STATE.spamRunning then return end
    STATE.spamRunning = true
    STATE.spamStart   = tick()

    STATE.spamConn = SERVICES.RunService.Heartbeat:Connect(function()
        if not STATE.spamRunning then
            if STATE.spamConn then STATE.spamConn:Disconnect(); STATE.spamConn = nil end
            return
        end
        local char = player.Character
        if not char then return end
        if STATE.cloneModel and STATE.cloneModel.Parent then
            STATE.spamRunning = false
            STATE.spamConn:Disconnect(); STATE.spamConn = nil
            return
        end
        if tick() - STATE.spamStart >= CONFIG.SPAM_TOTAL_DURATION then
            STATE.spamRunning = false
            STATE.spamConn:Disconnect(); STATE.spamConn = nil
            return
        end
        local bat = getTool(char, "Bat")
        if not bat then
            STATE.spamRunning = false
            STATE.spamConn:Disconnect(); STATE.spamConn = nil
            return
        end
        local qc = getTool(char, "Quantum Cloner")
        if qc then
            qc.Parent = char
            activateTool(qc)
            qc.Parent = backpack
        end
        for _ = 1, CONFIG.BAT_CYCLES_PER_FRAME do
            bat.Parent = char
            bat.Parent = backpack
        end
    end)
end

-- ─── Clone Detection ─────────────────────────────────────────────────────────
local expectedName = ("%s_Clone"):format(player.UserId)
local function listenForClone() end

local function attachClone(child)
    STATE.spamRunning = false
    STATE.clonerFired = false

    task.wait(CONFIG.CLONE_APPEAR_GRACE_PERIOD)

    local ok, cloneRoot = pcall(function()
        return child:WaitForChild("HumanoidRootPart", CONFIG.ROOT_WAIT_TIMEOUT)
    end)
    if not ok or not cloneRoot then warn("[SOMA HUB] Clone has no HumanoidRootPart") return end

    if STATE.cloneConn then STATE.cloneConn:Disconnect(); STATE.cloneConn = nil end
    STATE.cloneModel = child

    local char = player.Character
    local bat  = getTool(char, "Bat")
    if bat then
        bat.Parent = char
        bat.Parent = child
        bat.Parent = player.Backpack
        bat.Parent = child
    end

    task.wait(0.05)

    if STATE.autoTpActive or STATE.onCloneReady then
        STATE.teleportActive = true
        if STATE.onCloneReady then STATE.onCloneReady() end
    end

    if STATE.teleportActive then startTargetWorker() end
    startCloneLoop(child)
end

listenForClone = function()
    if STATE.cloneConn then STATE.cloneConn:Disconnect() end
    STATE.cloneConn = workspace.ChildAdded:Connect(function(child)
        if child.Name ~= expectedName then return end
        task.spawn(attachClone, child)
    end)
end

listenForClone()

-- ─── Auto TP Loop ────────────────────────────────────────────────────────────
local function startAutoTpLoop()
    if STATE.autoTpLoopConn then return end
    STATE.autoTpLoopConn = SERVICES.RunService.Heartbeat:Connect(function()
        if not STATE.autoTpActive then
            STATE.autoTpLoopConn:Disconnect()
            STATE.autoTpLoopConn = nil
            return
        end
        if (not STATE.cloneModel or not STATE.cloneModel.Parent) and not STATE.spamRunning then
            STATE.cloneModel = nil
            listenForClone()
            task.delay(CONFIG.AUTOCLONE_RESPAWN_DELAY, function()
                if STATE.autoTpActive and not STATE.cloneModel and not STATE.spamRunning then
                    startSpam()
                end
            end)
            task.wait(CONFIG.AUTOCLONE_RESPAWN_DELAY + CONFIG.SPAM_TOTAL_DURATION + 1)
        end
    end)
end

-- ─── TP Once ─────────────────────────────────────────────────────────────────
local function runTpOnce()
    STATE.teleportActive = false
    STATE.clonerFired    = false

    if not STATE.cloneModel or not STATE.cloneModel.Parent then
        STATE.cloneModel = nil
        STATE.onCloneReady = function()
            STATE.teleportActive = true
            STATE.onCloneReady   = nil
        end
        listenForClone()
        startSpam()
    else
        STATE.teleportActive = true
        STATE.onCloneReady   = nil
        startTargetWorker()
        task.spawn(function()
            if not STATE.targetCache.pos then
                task.wait(CONFIG.TARGET_REFRESH_INTERVAL)
            end
            local pos = STATE.targetCache.pos
            if pos and STATE.cloneModel and STATE.cloneModel.Parent then
                moveCloneToTarget(STATE.cloneModel, pos)
            end
        end)
        startCloneLoop(STATE.cloneModel)
    end
end

-- ═════════════════════════════════════════════════════════════════════════════
--  SOMA HUB GUI
-- ═════════════════════════════════════════════════════════════════════════════
local TW     = SERVICES.TweenService
local UIS    = SERVICES.UserInputService

local PANEL_W  = 230
local CORNER   = 14
local BTN_H    = 44
local PAD      = 12

local function mktween(obj, t, props)
    return TW:Create(obj, TweenInfo.new(t, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), props)
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name           = "SomaHubCloneGui"
screenGui.ResetOnSpawn   = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.IgnoreGuiInset = true
screenGui.Parent         = player.PlayerGui

-- ── Outer glow shadow ────────────────────────────────────────────────────────
local shadow = Instance.new("Frame")
shadow.Size                   = UDim2.new(0, PANEL_W + 20, 0, 260)
shadow.Position               = UDim2.new(0, 20, 0.5, -130)
shadow.BackgroundColor3       = Color3.fromRGB(80, 0, 180)
shadow.BackgroundTransparency = 0.82
shadow.BorderSizePixel        = 0
shadow.ZIndex                 = 1
shadow.Parent                 = screenGui
Instance.new("UICorner", shadow).CornerRadius = UDim.new(0, CORNER + 6)

-- ── Main panel ───────────────────────────────────────────────────────────────
local panel = Instance.new("Frame")
panel.Name             = "SomaPanel"
panel.Size             = UDim2.new(0, PANEL_W, 0, 248)
panel.Position         = UDim2.new(0, 30, 0.5, -124)
panel.BackgroundColor3 = Color3.fromRGB(10, 8, 18)
panel.BorderSizePixel  = 0
panel.ZIndex           = 2
panel.Active           = true
panel.Parent           = screenGui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, CORNER)

-- Purple border glow
local borderStroke = Instance.new("UIStroke")
borderStroke.Color        = Color3.fromRGB(140, 60, 255)
borderStroke.Thickness    = 1.5
borderStroke.Transparency = 0.3
borderStroke.Parent       = panel

-- Background gradient
local bgGrad = Instance.new("UIGradient")
bgGrad.Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(18, 10, 40)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(8,  6,  16)),
})
bgGrad.Rotation = 135
bgGrad.Parent = panel

-- ── Title bar ────────────────────────────────────────────────────────────────
local titleBar = Instance.new("Frame")
titleBar.Size                   = UDim2.new(1, 0, 0, 42)
titleBar.BackgroundColor3       = Color3.fromRGB(90, 20, 200)
titleBar.BackgroundTransparency = 0.0
titleBar.BorderSizePixel        = 0
titleBar.ZIndex                 = 3
titleBar.Parent                 = panel
Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0, CORNER)

local titleGrad = Instance.new("UIGradient")
titleGrad.Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(130, 40, 255)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(60,  10, 160)),
})
titleGrad.Rotation = 90
titleGrad.Parent = titleBar

-- Logo dot
local logoDot = Instance.new("Frame")
logoDot.Size             = UDim2.new(0, 10, 0, 10)
logoDot.Position         = UDim2.new(0, 14, 0.5, -5)
logoDot.BackgroundColor3 = Color3.fromRGB(255, 200, 80)
logoDot.BorderSizePixel  = 0
logoDot.ZIndex           = 4
logoDot.Parent           = titleBar
Instance.new("UICorner", logoDot).CornerRadius = UDim.new(1, 0)

local titleLabel = Instance.new("TextLabel")
titleLabel.Size                   = UDim2.new(1, -30, 1, 0)
titleLabel.Position               = UDim2.new(0, 30, 0, 0)
titleLabel.BackgroundTransparency = 1
titleLabel.Text                   = "SOMA HUB  ·  Clone TP"
titleLabel.Font                   = Enum.Font.GothamBold
titleLabel.TextSize               = 13
titleLabel.TextColor3             = Color3.fromRGB(255, 255, 255)
titleLabel.TextXAlignment         = Enum.TextXAlignment.Left
titleLabel.ZIndex                 = 4
titleLabel.Parent                 = titleBar

-- ── Drag ─────────────────────────────────────────────────────────────────────
do
    local dragging, dragStart, startPos, startShadow
    titleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
            dragging    = true
            dragStart   = input.Position
            startPos    = panel.Position
            startShadow = shadow.Position
        end
    end)
    titleBar.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    UIS.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            panel.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
            shadow.Position = UDim2.new(
                startShadow.X.Scale, startShadow.X.Offset + delta.X,
                startShadow.Y.Scale, startShadow.Y.Offset + delta.Y
            )
        end
    end)
end

-- ── Info card (target info) ───────────────────────────────────────────────────
local infoCard = Instance.new("Frame")
infoCard.Size             = UDim2.new(1, -PAD*2, 0, 52)
infoCard.Position         = UDim2.new(0, PAD, 0, 48)
infoCard.BackgroundColor3 = Color3.fromRGB(20, 14, 40)
infoCard.BorderSizePixel  = 0
infoCard.ZIndex           = 3
infoCard.Parent           = panel
Instance.new("UICorner", infoCard).CornerRadius = UDim.new(0, 10)

local infoStroke = Instance.new("UIStroke")
infoStroke.Color        = Color3.fromRGB(100, 40, 200)
infoStroke.Transparency = 0.6
infoStroke.Thickness    = 1
infoStroke.Parent       = infoCard

-- Target name
local lblTargetTitle = Instance.new("TextLabel")
lblTargetTitle.Size                   = UDim2.new(1, -10, 0, 18)
lblTargetTitle.Position               = UDim2.new(0, 8, 0, 4)
lblTargetTitle.BackgroundTransparency = 1
lblTargetTitle.Text                   = "🎯  Target"
lblTargetTitle.Font                   = Enum.Font.Gotham
lblTargetTitle.TextSize               = 10
lblTargetTitle.TextColor3             = Color3.fromRGB(140, 100, 220)
lblTargetTitle.TextXAlignment         = Enum.TextXAlignment.Left
lblTargetTitle.ZIndex                 = 4
lblTargetTitle.Parent                 = infoCard

local lblTargetName = Instance.new("TextLabel")
lblTargetName.Size                   = UDim2.new(1, -10, 0, 22)
lblTargetName.Position               = UDim2.new(0, 8, 0, 20)
lblTargetName.BackgroundTransparency = 1
lblTargetName.Text                   = "—"
lblTargetName.Font                   = Enum.Font.GothamBold
lblTargetName.TextSize               = 13
lblTargetName.TextColor3             = Color3.fromRGB(220, 200, 255)
lblTargetName.TextXAlignment         = Enum.TextXAlignment.Left
lblTargetName.ZIndex                 = 4
lblTargetName.Parent                 = infoCard

-- Gen badge
local genBadge = Instance.new("Frame")
genBadge.Size             = UDim2.new(0, 70, 0, 20)
genBadge.Position         = UDim2.new(1, -78, 0, 16)
genBadge.BackgroundColor3 = Color3.fromRGB(90, 30, 180)
genBadge.BorderSizePixel  = 0
genBadge.ZIndex           = 4
genBadge.Parent           = infoCard
Instance.new("UICorner", genBadge).CornerRadius = UDim.new(0, 6)

local lblGen = Instance.new("TextLabel")
lblGen.Size                   = UDim2.new(1, 0, 1, 0)
lblGen.BackgroundTransparency = 1
lblGen.Text                   = "Gen —"
lblGen.Font                   = Enum.Font.GothamBold
lblGen.TextSize               = 11
lblGen.TextColor3             = Color3.fromRGB(255, 220, 100)
lblGen.ZIndex                 = 5
lblGen.Parent                 = genBadge

-- ── Stats row ────────────────────────────────────────────────────────────────
local statsRow = Instance.new("Frame")
statsRow.Size             = UDim2.new(1, -PAD*2, 0, 28)
statsRow.Position         = UDim2.new(0, PAD, 0, 106)
statsRow.BackgroundTransparency = 1
statsRow.ZIndex           = 3
statsRow.Parent           = panel

-- TP Count
local tpCountFrame = Instance.new("Frame")
tpCountFrame.Size             = UDim2.new(0.48, 0, 1, 0)
tpCountFrame.BackgroundColor3 = Color3.fromRGB(20, 14, 40)
tpCountFrame.BorderSizePixel  = 0
tpCountFrame.ZIndex           = 3
tpCountFrame.Parent           = statsRow
Instance.new("UICorner", tpCountFrame).CornerRadius = UDim.new(0, 8)

local lblTpCount = Instance.new("TextLabel")
lblTpCount.Size                   = UDim2.new(1, 0, 1, 0)
lblTpCount.BackgroundTransparency = 1
lblTpCount.Text                   = "🔁  TP: 0"
lblTpCount.Font                   = Enum.Font.GothamBold
lblTpCount.TextSize               = 11
lblTpCount.TextColor3             = Color3.fromRGB(180, 160, 255)
lblTpCount.ZIndex                 = 4
lblTpCount.Parent                 = tpCountFrame

-- Clone status
local cloneStatusFrame = Instance.new("Frame")
cloneStatusFrame.Size             = UDim2.new(0.48, 0, 1, 0)
cloneStatusFrame.Position         = UDim2.new(0.52, 0, 0, 0)
cloneStatusFrame.BackgroundColor3 = Color3.fromRGB(20, 14, 40)
cloneStatusFrame.BorderSizePixel  = 0
cloneStatusFrame.ZIndex           = 3
cloneStatusFrame.Parent           = statsRow
Instance.new("UICorner", cloneStatusFrame).CornerRadius = UDim.new(0, 8)

local lblCloneStatus = Instance.new("TextLabel")
lblCloneStatus.Size                   = UDim2.new(1, 0, 1, 0)
lblCloneStatus.BackgroundTransparency = 1
lblCloneStatus.Text                   = "🤖  No Clone"
lblCloneStatus.Font                   = Enum.Font.GothamBold
lblCloneStatus.TextSize               = 11
lblCloneStatus.TextColor3             = Color3.fromRGB(120, 100, 180)
lblCloneStatus.ZIndex                 = 4
lblCloneStatus.Parent                 = cloneStatusFrame

-- ── Button factory ───────────────────────────────────────────────────────────
local function createBtn(yOff, icon, label, colorOff, colorOn)
    local btn = Instance.new("TextButton")
    btn.Size             = UDim2.new(1, -PAD*2, 0, BTN_H)
    btn.Position         = UDim2.new(0, PAD, 0, yOff)
    btn.BackgroundColor3 = colorOff
    btn.BorderSizePixel  = 0
    btn.Text             = ""
    btn.AutoButtonColor  = false
    btn.ZIndex           = 3
    btn.Parent           = panel
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 10)

    local btnStroke = Instance.new("UIStroke")
    btnStroke.Color        = Color3.fromRGB(180, 140, 255)
    btnStroke.Transparency = 0.7
    btnStroke.Thickness    = 1
    btnStroke.Parent       = btn

    -- Shimmer gradient
    local shimmer = Instance.new("UIGradient")
    shimmer.Transparency = NumberSequence.new({
        NumberSequenceKeypoint.new(0, 0.6),
        NumberSequenceKeypoint.new(0.5, 0.3),
        NumberSequenceKeypoint.new(1, 0.7),
    })
    shimmer.Rotation = 90
    shimmer.Parent   = btn

    local iconL = Instance.new("TextLabel")
    iconL.Size                   = UDim2.new(0, 36, 1, 0)
    iconL.Position               = UDim2.new(0, 10, 0, 0)
    iconL.BackgroundTransparency = 1
    iconL.Text                   = icon
    iconL.Font                   = Enum.Font.GothamBold
    iconL.TextSize               = 22
    iconL.TextColor3             = Color3.fromRGB(255, 255, 255)
    iconL.ZIndex                 = 4
    iconL.Parent                 = btn

    local textL = Instance.new("TextLabel")
    textL.Size                   = UDim2.new(1, -60, 1, 0)
    textL.Position               = UDim2.new(0, 50, 0, 0)
    textL.BackgroundTransparency = 1
    textL.Text                   = label
    textL.Font                   = Enum.Font.GothamBold
    textL.TextSize               = 13
    textL.TextXAlignment         = Enum.TextXAlignment.Left
    textL.TextColor3             = Color3.fromRGB(230, 220, 255)
    textL.ZIndex                 = 4
    textL.Parent                 = btn

    -- Active indicator dot
    local dot = Instance.new("Frame")
    dot.Size             = UDim2.new(0, 8, 0, 8)
    dot.Position         = UDim2.new(1, -18, 0.5, -4)
    dot.BackgroundColor3 = Color3.fromRGB(50, 50, 70)
    dot.BorderSizePixel  = 0
    dot.ZIndex           = 4
    dot.Parent           = btn
    Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)

    -- Hover
    local ti = TweenInfo.new(0.12, Enum.EasingStyle.Quad)
    btn.MouseEnter:Connect(function()
        mktween(btn, 0.12, { BackgroundTransparency = 0.15 }):Play()
    end)
    btn.MouseLeave:Connect(function()
        mktween(btn, 0.12, { BackgroundTransparency = 0 }):Play()
    end)

    return btn, textL, dot, colorOff, colorOn
end

local Y_AUTO   = 140
local Y_ONCE   = Y_AUTO + BTN_H + 8
local Y_STATUS = Y_ONCE + BTN_H + 8

local COLOR_AUTO_OFF = Color3.fromRGB(70, 20, 160)
local COLOR_AUTO_ON  = Color3.fromRGB(120, 40, 255)
local COLOR_ONCE_OFF = Color3.fromRGB(30, 18, 70)
local COLOR_ONCE_ON  = Color3.fromRGB(80, 30, 180)

local btnAutoTp, lblAutoTp, dotAutoTp = createBtn(Y_AUTO, "🔁", "Auto TP", COLOR_AUTO_OFF, COLOR_AUTO_ON)
local btnTpOnce, lblTpOnce, dotTpOnce = createBtn(Y_ONCE, "🎯", "TP Once",  COLOR_ONCE_OFF, COLOR_ONCE_ON)

-- ── Status bar ───────────────────────────────────────────────────────────────
local statusBar = Instance.new("Frame")
statusBar.Size             = UDim2.new(1, -PAD*2, 0, 22)
statusBar.Position         = UDim2.new(0, PAD, 0, Y_STATUS)
statusBar.BackgroundColor3 = Color3.fromRGB(15, 10, 30)
statusBar.BorderSizePixel  = 0
statusBar.ZIndex           = 3
statusBar.Parent           = panel
Instance.new("UICorner", statusBar).CornerRadius = UDim.new(0, 6)

local lblStatus = Instance.new("TextLabel")
lblStatus.Size                   = UDim2.new(1, -8, 1, 0)
lblStatus.Position               = UDim2.new(0, 6, 0, 0)
lblStatus.BackgroundTransparency = 1
lblStatus.Text                   = "● Idle"
lblStatus.Font                   = Enum.Font.Gotham
lblStatus.TextSize               = 10
lblStatus.TextXAlignment         = Enum.TextXAlignment.Left
lblStatus.TextColor3             = Color3.fromRGB(120, 100, 180)
lblStatus.ZIndex                 = 4
lblStatus.Parent                 = statusBar

-- ── UI update helpers ────────────────────────────────────────────────────────
local function setStatus(text, color)
    lblStatus.Text      = "● " .. text
    lblStatus.TextColor3 = color or Color3.fromRGB(120, 100, 180)
end

local function setDot(dot, active)
    dot.BackgroundColor3 = active
        and Color3.fromRGB(100, 255, 120)
        or  Color3.fromRGB(50, 50, 70)
end

-- Live updater (target info + stats)
SERVICES.RunService.Heartbeat:Connect(function()
    -- TP count
    lblTpCount.Text = "🔁  TP: " .. tostring(STATE.tpCount)

    -- Clone status
    if STATE.cloneModel and STATE.cloneModel.Parent then
        lblCloneStatus.Text      = "🤖  Active"
        lblCloneStatus.TextColor3 = Color3.fromRGB(100, 255, 140)
    elseif STATE.spamRunning then
        lblCloneStatus.Text      = "⚡  Spawning…"
        lblCloneStatus.TextColor3 = Color3.fromRGB(255, 200, 60)
    else
        lblCloneStatus.Text      = "🤖  No Clone"
        lblCloneStatus.TextColor3 = Color3.fromRGB(120, 100, 180)
    end

    -- Target info
    if STATE.targetCache.name then
        local displayName = STATE.targetCache.name:gsub("_", " ")
        lblTargetName.Text = displayName
        if STATE.targetCache.gen then
            lblGen.Text = "Gen " .. fmtGen(STATE.targetCache.gen)
        end
    else
        lblTargetName.Text = "Searching…"
        lblGen.Text        = "Gen —"
    end
end)

-- ── Auto TP button ────────────────────────────────────────────────────────────
btnAutoTp.MouseButton1Click:Connect(function()
    STATE.autoTpActive = not STATE.autoTpActive
    saveState()

    setDot(dotAutoTp, STATE.autoTpActive)
    mktween(btnAutoTp, 0.2, {
        BackgroundColor3 = STATE.autoTpActive and COLOR_AUTO_ON or COLOR_AUTO_OFF
    }):Play()

    if STATE.autoTpActive then
        STATE.teleportActive = false
        lblAutoTp.Text = "Auto TP: ON"
        setStatus("Auto TP active", Color3.fromRGB(100, 255, 140))

        STATE.onCloneReady = function()
            STATE.teleportActive = true
            lblAutoTp.Text = "Auto TP: ON"
            setStatus("Teleporting…", Color3.fromRGB(120, 200, 255))
        end

        startAutoTpLoop()

        if not STATE.cloneModel or not STATE.cloneModel.Parent then
            STATE.cloneModel = nil
            listenForClone()
            startSpam()
            lblAutoTp.Text = "Auto TP: Spawning…"
            setStatus("Spawning clone…", Color3.fromRGB(255, 200, 60))
        end
    else
        STATE.onCloneReady   = nil
        STATE.teleportActive = false
        lblAutoTp.Text = "Auto TP"
        setStatus("Stopped", Color3.fromRGB(180, 80, 80))
        setDot(dotAutoTp, false)

        if STATE.autoTpLoopConn then
            STATE.autoTpLoopConn:Disconnect()
            STATE.autoTpLoopConn = nil
        end
        stopTargetWorker()
    end
end)

-- ── TP Once button ────────────────────────────────────────────────────────────
btnTpOnce.MouseButton1Click:Connect(function()
    lblTpOnce.Text = "Running…"
    setDot(dotTpOnce, true)
    mktween(btnTpOnce, 0.15, { BackgroundColor3 = COLOR_ONCE_ON }):Play()
    setStatus("TP Once running…", Color3.fromRGB(120, 200, 255))

    runTpOnce()

    task.delay(CONFIG.SPAM_TOTAL_DURATION + 1.5, function()
        lblTpOnce.Text = "TP Once"
        setDot(dotTpOnce, false)
        mktween(btnTpOnce, 0.15, { BackgroundColor3 = COLOR_ONCE_OFF }):Play()
        setStatus("TP Once done", Color3.fromRGB(100, 255, 140))
    end)
end)

-- ── Apply loaded auto state ───────────────────────────────────────────────────
if STATE.autoTpActive then
    setDot(dotAutoTp, true)
    btnAutoTp.BackgroundColor3 = COLOR_AUTO_ON
    lblAutoTp.Text             = "Auto TP: Spawning…"
    setStatus("Spawning clone…", Color3.fromRGB(255, 200, 60))

    STATE.onCloneReady = function()
        STATE.teleportActive = true
        lblAutoTp.Text = "Auto TP: ON"
        setStatus("Teleporting…", Color3.fromRGB(120, 200, 255))
    end

    startAutoTpLoop()
    if not STATE.cloneModel or not STATE.cloneModel.Parent then
        listenForClone()
        startSpam()
    end
end
