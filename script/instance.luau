local Vector3 = require("vector3")
local CFrame = require("cframe")
local Signal = require("signal")
local Scheduler = require("scheduler")
local Instance = {}

-- Internal construction: owner is the replication session, not Parent.
function Instance.create(className, owner)
    local self = setmetatable({}, Instance)
    self.m_properties = {Name = className, ClassName = className}
    self.m_valueReferences = {}
    self.m_children = {}
    self.m_game = owner
    self.m_destroyed = false
    self.m_generation = owner and owner.m_generation or 0
    if className == "RemoteEvent" then
        self.m_properties.OnClientEvent = Signal.new("RemoteEvent.OnClientEvent")
    elseif className == "Animation" then
        self.m_properties.AnimationId = ""
    elseif className == "Attachment" then
        self.m_properties.CFrame = CFrame.new()
    end
    return self
end

function Instance.new(className, parent)
    if type(className) ~= "string" or className == "" then
        error("Instance.new expects a class name", 2)
    elseif className == "AnimationTrack" then
        error("AnimationTrack cannot be created; use Animator:LoadAnimation", 2)
    end
    if parent ~= nil and not Instance.is(parent) then
        error("Instance.new parent must be an Instance", 2)
    end
    local owner = parent and parent.m_game
    local self
    if className == "Animator" then
        self = require("animator").new(owner)
    elseif className == "Humanoid" then
        self = require("humanoid").new(owner)
    elseif className == "Player" then
        self = require("player").new(owner)
    elseif className == "ClickDetector" then
        self = require("click_detector").new(owner)
    elseif className == "Tool" then
        self = require("tool").new(owner)
    elseif className == "RemoteFunction" then
        self = require("remote_function").new(owner)
    else
        self = Instance.create(className, owner)
    end
    if parent ~= nil then
        self.Parent = parent
    end
    return self
end

function Instance.is(value)
    return type(value) == "table" and rawget(value, "m_properties") ~= nil
        and rawget(value, "m_children") ~= nil
end

function Instance.__tostring(self)
    return self.Name
end

function Instance.__index(self, key)
    if string.sub(key, 1, 2) == "m_" then
        return nil
    elseif key == "index" or key == "wireScope" then
        local reference = rawget(self, "m_reference")
        if reference == nil or self.m_destroyed then
            return nil
        end
        return reference[key]
    elseif key == "Parent" then
        return rawget(self, "m_parent")
    elseif key == "Position" and self.m_positionFromCFrame then
        local transform = self.m_properties.CFrame
        return transform and transform.Position
    elseif key == "Orientation" and self.m_orientationFromCFrame then
        local transform = self.m_properties.CFrame
        if transform then
            local x, y, z = transform:ToOrientation()
            return Vector3.new(math.deg(x), math.deg(y), math.deg(z))
        end
        return nil
    end
    local method = Instance[key]
    if method then
        return method
    end
    local reference = self.m_valueReferences[key]
    if reference ~= nil then
        return self.m_game:ResolveValue(reference)
    end
    local value = self.m_properties[key]
    if value ~= nil then
        return value
    end
    return self:FindFirstChild(key)
end

function Instance.__newindex(self, key, value)
    if string.sub(key, 1, 2) == "m_" then
        rawset(self, key, value)
    elseif key == "index" or key == "wireScope" then
        error("Instance." .. key .. " is read-only", 2)
    elseif key == "Parent" then
        self:SetParent(value)
    elseif key == "AnimationId" and self.ClassName == "Animation" and self.m_reference == nil then
        if type(value) ~= "string" then
            error("AnimationId expects a ContentId string", 2)
        end
        self.m_properties.AnimationId = value
    elseif key == "Position" and self.m_positionFromCFrame then
        if not Vector3.is(value) then
            error("Position expects Vector3", 2)
        end
        self.m_properties.CFrame = (self.m_properties.CFrame or CFrame.new()):WithPosition(value)
    elseif key == "Orientation" and self.m_orientationFromCFrame then
        if not Vector3.is(value) then
            error("Orientation expects Vector3 in degrees", 2)
        end
        local position = self.Position or Vector3.new()
        self.m_properties.CFrame = CFrame.fromOrientation(
            math.rad(value.X), math.rad(value.Y), math.rad(value.Z)):WithPosition(position)
    else
        self.m_valueReferences[key] = nil
        self.m_properties[key] = value
    end
end

function Instance:SetParent(parent)
    if parent ~= nil and not Instance.is(parent) then
        error("Parent expects Instance or nil", 2)
    end
    local ancestor = parent
    while ancestor do
        if ancestor == self then
            error("Instance parent cycle", 2)
        end
        ancestor = ancestor.Parent
    end
    local parentKey = self.m_parentKey
    local waiting = self.m_game and self.m_game.m_waitingParents
    if parentKey and waiting and waiting[parentKey] then
        waiting[parentKey][self] = nil
        if next(waiting[parentKey]) == nil then
            waiting[parentKey] = nil
        end
    end
    self.m_parentKey = nil
    local previous = self.Parent
    if previous == parent then
        return
    end
    if previous then
        local index = table.find(previous.m_children, self)
        if index then
            table.remove(previous.m_children, index)
        end
    end
    self.m_parent = parent
    if parent then
        table.insert(parent.m_children, self)
    end
end

function Instance:GetChildren()
    return table.clone(self.m_children)
end

function Instance:GetDescendants()
    local result = self:GetChildren()
    local index = 1
    while index <= #result do
        for _, child in ipairs(result[index].m_children) do
            table.insert(result, child)
        end
        index += 1
    end
    return result
end

function Instance:FindFirstChild(name, recursive)
    for _, child in ipairs(self.m_children) do
        if child.Name == name then
            return child
        end
    end
    if recursive then
        for _, child in ipairs(self.m_children) do
            local found = child:FindFirstChild(name, true)
            if found then
                return found
            end
        end
    end
    return nil
end

function Instance:FindFirstChildOfClass(className)
    for _, child in ipairs(self.m_children) do
        if child.ClassName == className then
            return child
        end
    end
    return nil
end

function Instance:WaitForChild(name, timeout)
    if type(name) ~= "string" then
        error("WaitForChild expects a child name", 2)
    end
    if timeout ~= nil and (type(timeout) ~= "number" or timeout ~= timeout or timeout < 0) then
        error("WaitForChild timeout must be a nonnegative number", 2)
    end
    local child = self:FindFirstChild(name)
    if child then
        return child
    end
    if self.m_destroyed or timeout == 0 then
        return nil
    end
    return Scheduler.Await(function()
        if self.m_destroyed then
            return true, nil
        end
        local found = self:FindFirstChild(name)
        return found ~= nil, found
    end, timeout)
end

function Instance:IsA(className)
    return className == "Instance" or self.ClassName == className
        or (className == "BasePart" and self.m_isPart == true)
end

function Instance:GetFullName()
    local path = {self.Name}
    local parent = self.Parent
    while parent and parent.ClassName ~= "DataModel" do
        table.insert(path, 1, parent.Name)
        parent = parent.Parent
    end
    return table.concat(path, ".")
end

function Instance:FireServer(...)
    if self.ClassName ~= "RemoteEvent" then
        error("FireServer requires a RemoteEvent", 2)
    end
    if self.m_destroyed or self.m_game == nil then
        error("RemoteEvent is not bound to a live session", 2)
    end
    return self.m_game:SendRemote(self, table.pack(...))
end

function Instance:Destroy()
    if self.m_destroyed then
        return
    end
    self.m_destroyed = true
    while #self.m_children > 0 do
        self.m_children[#self.m_children]:Destroy()
    end
    if self.ClassName == "RemoteEvent" then
        self.OnClientEvent:DisconnectAll()
    end
    self:SetParent(nil)
    if self.m_game then
        self.m_game:Forget(self)
    end
end

return Instance
