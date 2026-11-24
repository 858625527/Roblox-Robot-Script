local Signal = require("signal")
local Scheduler = require("scheduler")
local Runtime = {}

local nativeTypeof = typeof
local challengeIdentity = 2
local isStudio = false
local userSettingsName = "GlobalBasicSettings"
local simulationSignal = Signal.new("RunService.BindToSimulation")
local lastFrameTime
local frameEpoch = -1

local settings = newproxy(true)
local settingsProperties = table.freeze({Name = userSettingsName, ClassName = "UserSettings"})
local settingsMetatable = getmetatable(settings)
settingsMetatable.__index = settingsProperties
settingsMetatable.__tostring = function(self)
    return self.Name
end
settingsMetatable.__metatable = "The metatable is locked"

local runService = newproxy(true)
local runServiceProperties = {Name = "RunService", ClassName = "RunService"}
runServiceProperties.RenderStepped = Signal.new("RunService.RenderStepped")
runServiceProperties.Heartbeat = Signal.new("RunService.Heartbeat")
function runServiceProperties:IsStudio()
    return isStudio
end
function runServiceProperties:IsClient()
    return true
end
function runServiceProperties:IsServer()
    return false
end
function runServiceProperties:IsRunning()
    return true
end
function runServiceProperties:BindToSimulation(callback)
    return simulationSignal:Connect(callback)
end
function runServiceProperties:UnbindFromSimulation(connection)
    connection:Disconnect()
end
table.freeze(runServiceProperties)
local runServiceMetatable = getmetatable(runService)
runServiceMetatable.__index = runServiceProperties
runServiceMetatable.__tostring = function(self)
    return self.Name
end
runServiceMetatable.__metatable = "The metatable is locked"

Runtime.RunService = runService

function Runtime.Step()
    local now = os.clock()
    local currentEpoch = Scheduler.GetEpoch()
    if frameEpoch ~= currentEpoch or not Scheduler.IsRunning() then
        frameEpoch = currentEpoch
        lastFrameTime = nil
    end
    if not Scheduler.IsRunning() then
        return
    end
    local dt = if lastFrameTime then math.max(0, now - lastFrameTime) else 0
    lastFrameTime = now
    simulationSignal:Fire(dt)
    -- Headless compatibility events, both driven by the Program loop.
    runServiceProperties.RenderStepped:Fire(dt)
    runServiceProperties.Heartbeat:Fire(dt)
end

function Runtime.UserSettings()
    return settings
end

-- Match the native challenge's context value; no permission system is implied.
function Runtime.getthreadidentity()
    return challengeIdentity
end
Runtime.getidentity = Runtime.getthreadidentity

function Runtime.typeof(value)
    if value == settings or value == runService then
        return "Instance"
    end
    return nativeTypeof(value)
end

return table.freeze(Runtime)
