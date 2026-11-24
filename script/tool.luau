local Instance = require("instance")
local Signal = require("signal")
local CFrame = require("cframe")
local Tool = {}
Tool.__newindex = Instance.__newindex
Tool.__tostring = Instance.__tostring

function Tool.__index(self, key)
    return Tool[key] or Instance.__index(self, key)
end

function Tool.new(owner)
    local self = setmetatable(Instance.create("Tool", owner), Tool)
    -- 0735 ToolProp constructor defaults; replicated properties override them.
    self.Enabled = true
    self.ManualActivationOnly = false
    self.RequiresHandle = true
    self.Grip = CFrame.new()
    self.Activated = Signal.new("Tool.Activated")
    self.Deactivated = Signal.new("Tool.Deactivated")
    return self
end

function Tool:_FireActivation(eventName)
    local owner = self.m_game
    local player = owner and owner.Players.LocalPlayer
    if not self.Enabled or player == nil or self.Parent == nil or self.Parent ~= player.Character then
        return
    end
    if self.RequiresHandle then
        local handle = self:FindFirstChild("Handle")
        if handle == nil or not handle:IsA("BasePart") then
            return
        end
    end

    local event = owner.m_schema.classes[self.m_classId].eventsByName[eventName]
    if event == nil or event.argumentCount ~= 0 then
        error("[Tool] Schema must provide " .. eventName .. "()", 2)
    end
    self[eventName]:Fire()
    if not owner:FireServer(self, event, table.pack()) then
        error("[Tool] could not queue " .. eventName, 2)
    end
end

function Tool:Activate()
    -- Explicit script activation bypasses ManualActivationOnly, as luaActivate does.
    self:_FireActivation("Activated")
end

function Tool:Deactivate()
    self:_FireActivation("Deactivated")
end

function Tool:Destroy()
    self.Activated:DisconnectAll()
    self.Deactivated:DisconnectAll()
    Instance.Destroy(self)
end

return Tool
