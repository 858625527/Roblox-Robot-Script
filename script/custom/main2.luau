local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local LocalPlayer = Players.LocalPlayer

local LINEAR_VEL = Vector3.new(0, 214748364, 0)
local ANGULAR_VEL = Vector3.new(0, 214748364, 0)
local MAX_BOUND = 1000
local STEP_INTERVAL = 2 -- 物理默认240Hz，240 / 30 = 8，每8物理步切换一个目标，等效30次/秒

local stepCounter = 0
local targetIndex = 1
local playerList = {}

local simConn = RunService:BindToSimulation(function(dtSim)
    stepCounter += 1
    if stepCounter < STEP_INTERVAL then
        return
    end
    stepCounter = 0

    playerList = Players:GetPlayers()
    local total = #playerList
    if total == 0 then
        targetIndex = 1
        return
    end

    if targetIndex > total then
        targetIndex = 1
    end
    local targetPlayer = playerList[targetIndex]
    targetIndex += 1

    local targetChar = targetPlayer.Character
    if not targetChar then return end
    local targetRoot = targetChar:FindFirstChild("HumanoidRootPart")
    if not targetRoot then return end

    local targetPos = targetRoot.Position
    if math.abs(targetPos.X) > MAX_BOUND or math.abs(targetPos.Y) > MAX_BOUND or math.abs(targetPos.Z) > MAX_BOUND then
        return
    end

    local myChar = LocalPlayer.Character
    if not myChar then return end
    local myRoot = myChar:FindFirstChild("HumanoidRootPart")
    if not myRoot then return end

    local myPos = myRoot.Position
    if math.abs(myPos.X) > MAX_BOUND or math.abs(myPos.Y) > MAX_BOUND or math.abs(myPos.Z) > MAX_BOUND then
        return
    end

    myRoot.CFrame = targetRoot.CFrame
    myRoot.AssemblyLinearVelocity = LINEAR_VEL
    myRoot.AssemblyAngularVelocity = ANGULAR_VEL
    game:AyncPart(myRoot)
end)

-- RunService:UnbindFromSimulation(simConn)
