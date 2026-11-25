local Instance = require("instance")
local Animator = require("animator")
local Humanoid = require("humanoid")
local ClickDetector = require("click_detector")
local Tool = require("tool")
local RemoteFunction = require("remote_function")
local Players = require("players")
local Player = require("player")
local Vector3 = require("vector3")
local CFrame = require("cframe")
local RemoteCodec = require("remote_codec")
local Encoding = require("encode_util")
local BinaryStream = require("binary_stream")
local PhysicsCodec = require("physics_codec")
local Runtime = require("roblox_runtime")
local Scheduler = require("scheduler")
local Pathfinding = require("pathfinding")
local Game = {}
Game.__newindex = Instance.__newindex
Game.__tostring = Instance.__tostring

local sendOptions = {priority = 2, reliability = 3, channel = 0, joinData = false}
local traceRemoteEvents = true -- Temporary: inspect the exact application payload passed to SendPacket.
-- Full snapshots need no local ACK receipt tracking; reliability 0 has the same
-- wire representation as native UNRELIABLE_WITH_ACK_RECEIPT (5).
local physicsSendOptions = {priority = 2, reliability = 0, channel = 0, joinData = false}
local physicsPacketLimit = 1000 -- leaves room for RakNet, encryption and RUPP at MTU 1200
local physicsStepsPerSecond = 240
local uint32Modulus = 4294967296

local function referenceKey(reference)
    if reference == nil then
        return nil
    end
    return string.format("%u:%u", reference.wireScope, reference.index)
end

function Game.__index(self, key)
    if key == "JobId" then
        local info = GetJoinGameInfo()
        return if type(info) == "table" and type(info.GameId) == "string" then info.GameId else ""
    end
    return Game[key] or Instance.__index(self, key)
end

function Game.new()
    local self = setmetatable(Instance.create("DataModel"), Game)
    self.Name = "game"
    self.m_game = self
    self.m_generation = 0
    self.m_nextLocalIndex = 0
    self.m_instances = {}
    self.m_waitingParents = {}
    self.m_characterPlayers = {}
    self.m_sharedStrings = {}
    self.m_schema = nil
    self.m_localUserId = nil
    self.m_initialDataReceived = false
    self.m_physicsClockMS = GetNetworkTimeMS()
    self.m_physicsTicks = 0
    self.m_physicsLastTimestamp = -1
    self.Workspace = Instance.create("Workspace", self)
    self.ReplicatedStorage = Instance.create("ReplicatedStorage", self)
    self.Players = Players.new(self)
    self.Workspace.Parent = self
    self.ReplicatedStorage.Parent = self
    self.Players.Parent = self
    return self
end

function Game:GetService(name)
    if name == "Workspace" or name == "DummyWorkspace" then
        return self.Workspace
    elseif name == "ReplicatedStorage" then
        return self.ReplicatedStorage
    elseif name == "Players" then
        return self.Players
    elseif name == "RunService" then
        return Runtime.RunService
    elseif name == "PathfindingService" then
        if self.m_pathfindingService == nil then
            self.m_pathfindingService = Pathfinding.new(self)
        end
        return self.m_pathfindingService
    end
    return nil
end

function Game:Reset()
    Scheduler.Reset()
    -- Keep public service objects stable, but revoke old session instances.
    local instances = table.clone(self.m_instances)
    for _, object in pairs(instances) do
        if object ~= self.Workspace and object ~= self.ReplicatedStorage and object ~= self.Players then
            object:Destroy()
        end
    end
    for _, service in ipairs({self.Workspace, self.ReplicatedStorage, self.Players}) do
        while #service.m_children > 0 do
            service.m_children[#service.m_children]:Destroy()
        end
        local className = service.ClassName
        service.m_properties = {Name = className, ClassName = className}
        service.m_valueReferences = {}
        service.m_reference = nil
        service.m_classId = nil
        service.m_positionFromCFrame = false
        service.m_orientationFromCFrame = false
        service.m_parentKey = nil
        service.m_destroyed = false
        service.m_isrTimestamps = nil
        service.m_generation = self.m_generation + 1
        service.Parent = self
    end
    self.m_generation += 1
    self.m_instances = {}
    self.m_waitingParents = {}
    self.m_characterPlayers = {}
    self.m_sharedStrings = {}
    self.m_schema = nil
    self.m_lastRegion = nil
    self.m_globals = nil
    self.m_isrTimestamp = nil
    self.m_isrTimestampOffset = nil
    self.m_localUserId = nil
    self.m_initialDataReceived = false
    self.m_physicsClockMS = GetNetworkTimeMS()
    self.m_physicsTicks = 0
    self.m_physicsLastTimestamp = -1
end

function Game:FindByReference(reference)
    local key = referenceKey(reference)
    return key and self.m_instances[key]
end

function Game:_CreateLocalInstance(classId)
    local reference = {wireScope = self.m_globals.peerId}
    repeat
        self.m_nextLocalIndex += 1
        if self.m_nextLocalIndex >= uint32Modulus then
            error("[Game] local instance index exhausted")
        end
        reference.index = self.m_nextLocalIndex
    until self:FindByReference(reference) == nil
    return self:Bind(reference, classId)
end

function Game:WatchCharacter(player, reference)
    local previousKey = player.m_characterKey
    local key = referenceKey(reference)
    if previousKey == key then
        return
    end
    local previous = previousKey and self.m_characterPlayers[previousKey]
    if previous then
        previous[player] = nil
        if next(previous) == nil then
            self.m_characterPlayers[previousKey] = nil
        end
    end
    player.m_characterKey = key
    if key then
        if self.m_characterPlayers[key] == nil then
            self.m_characterPlayers[key] = {}
        end
        self.m_characterPlayers[key][player] = true
    end
end

function Game:SetNetworkParent(object, reference)
    local key = referenceKey(reference)
    local parent = key and self.m_instances[key]
    object.Parent = parent
    object.m_parentKey = key
    if key and parent == nil then
        if self.m_waitingParents[key] == nil then
            self.m_waitingParents[key] = {}
        end
        self.m_waitingParents[key][object] = true
    end
end

function Game:Bind(reference, classId)
    local key = referenceKey(reference)
    local class = self.m_schema and self.m_schema.classes[classId]
    if key == nil or class == nil then
        error("[Game] invalid instance reference or Schema class")
    end
    local object = self.m_instances[key]
    if object then
        if object.m_classId ~= classId then
            error("[Game] instance class changed without deletion")
        end
        return object
    end
    if class.name == "Workspace" then
        object = self.Workspace
    elseif class.name == "ReplicatedStorage" then
        object = self.ReplicatedStorage
    elseif class.name == "Players" then
        object = self.Players
    elseif class.name == "Animator" then
        object = Animator.new(self)
    elseif class.name == "Humanoid" then
        object = Humanoid.new(self)
    elseif class.name == "Player" then
        object = Player.new(self)
    elseif class.name == "ClickDetector" then
        object = ClickDetector.new(self)
    elseif class.name == "Tool" then
        object = Tool.new(self)
    elseif class.name == "RemoteFunction" then
        object = RemoteFunction.new(self)
    else
        object = Instance.create(class.name, self)
    end
    if object.m_reference ~= nil then
        error("[Game] service was bound to more than one reference")
    end
    object.m_reference = reference
    object.m_classId = classId
    object.m_isPart = class.propertiesByName.CanCollide ~= nil
        and (class.propertiesByName.Size ~= nil or class.propertiesByName.size ~= nil)
    local transformProperty = class.propertiesByName.CFrame or class.propertiesByName.CoordinateFrame
    local hasTransform = transformProperty ~= nil
        and (transformProperty.type == 0x1A or transformProperty.type == 0x1B
            or transformProperty.type == 0x32 or transformProperty.type == 0x33)
    -- Explicit Schema properties take precedence over CFrame-derived aliases.
    object.m_positionFromCFrame = hasTransform and class.propertiesByName.Position == nil
    object.m_orientationFromCFrame = hasTransform and class.propertiesByName.Orientation == nil
    if object.m_isPart then
        object.CFrame = CFrame.new()
        object.AssemblyLinearVelocity = Vector3.new()
        object.AssemblyAngularVelocity = Vector3.new()
        -- BasePart / Primitive constructor defaults in 0735; received values override them.
        object.CanCollide = true
        object.CanQuery = true
        -- Size defaults vary by concrete class; keep nil until received.
    end
    self.m_instances[key] = object
    local children = self.m_waitingParents[key]
    if children then
        self.m_waitingParents[key] = nil
        for child in pairs(children) do
            if not child.m_destroyed and child.m_parentKey == key then
                child.Parent = object
            end
        end
    end
    local characterPlayers = self.m_characterPlayers[key]
    if characterPlayers then
        for player in pairs(characterPlayers) do
            player:_RefreshCharacter()
        end
    end
    return object
end

function Game:ResolveValue(value)
    if type(value) ~= "table" or Vector3.is(value) or CFrame.is(value) or Instance.is(value) then
        return value
    end
    if value.wireScope ~= nil and value.index ~= nil then
        return self:FindByReference(value)
    elseif value.m_sharedHash ~= nil then
        return self.m_sharedStrings[value.m_sharedHash]
    elseif value.m_valueType == 0x1D or value.m_valueType == 0x1E then
        local values = {}
        for index = 1, value.count do
            values[index] = self:ResolveValue(value.values[index])
        end
        return values
    elseif value.m_valueType == 0x1F or value.m_valueType == 0x20 then
        local values = {}
        for _, entry in ipairs(value.entries) do
            values[entry.key] = self:ResolveValue(entry.value)
        end
        return values
    end
    return value
end

function Game:ApplyProperty(object, propertyId, value)
    local property = self.m_schema.properties[propertyId]
    if property == nil then
        error("[Game] unknown property ID " .. propertyId)
    end
    local name = property.name
    if name == "Parent" then
        self:SetNetworkParent(object, value)
        return
    elseif name == "Character" and object.ClassName == "Player" then
        object:_SetCharacterReference(value)
        return
    elseif name == "ReplicationPV" then
        object.CFrame = value.CFrame
        object.AssemblyLinearVelocity = value.AssemblyLinearVelocity
        object.AssemblyAngularVelocity = value.AssemblyAngularVelocity
        if not object.m_positionFromCFrame then
            object.Position = value.CFrame.Position
        end
        if not object.m_orientationFromCFrame then
            local x, y, z = value.CFrame:ToOrientation()
            object.Orientation = Vector3.new(math.deg(x), math.deg(y), math.deg(z))
        end
        return
    elseif name == "CoordinateFrame" then
        name = "CFrame"
    elseif name == "size" then
        name = "Size"
    end
    if type(value) == "table" and (value.wireScope ~= nil or value.m_sharedHash ~= nil) then
        object.m_properties[name] = nil
        object.m_valueReferences[name] = value
        return
    end
    object[name] = self:ResolveValue(value)
end

function Game:ApplyInstance(record)
    local object = self:Bind(record.reference or record.instance, record.classId)
    for propertyId, value in pairs(record.properties) do
        self:ApplyProperty(object, propertyId, value)
    end
    if record.nonCacheableProperties then
        for propertyId, value in pairs(record.nonCacheableProperties) do
            self:ApplyProperty(object, propertyId, value)
        end
    end
    self:SetNetworkParent(object, record.parent)
    object.m_intent = record.intent
    return object
end

function Game:Forget(object)
    local key = referenceKey(object.m_reference)
    if key and self.m_instances[key] == object then
        self.m_instances[key] = nil
        local characterPlayers = self.m_characterPlayers[key]
        if characterPlayers then
            for player in pairs(characterPlayers) do
                player:_RefreshCharacter()
            end
        end
        local children = self.m_waitingParents[key]
        self.m_waitingParents[key] = nil
        if children then
            for child in pairs(children) do
                child:Destroy()
            end
        end
    end
    local parentKey = object.m_parentKey
    if parentKey and self.m_waitingParents[parentKey] then
        self.m_waitingParents[parentKey][object] = nil
    end
end

function Game:FireServer(instance, event, arguments)
    if not Instance.is(instance) or instance.m_game ~= self or instance.m_destroyed
        or instance.m_generation ~= self.m_generation or instance.m_reference == nil
        or self:FindByReference(instance.m_reference) ~= instance then
        error("[EventRpc] target must be an Instance from the active session", 2)
    end
    if type(event) ~= "table" or self.m_schema == nil
        or self.m_schema.events[event.id] ~= event or event.classId ~= instance.m_classId then
        error("[EventRpc] event must be the target class's current Schema event object", 2)
    end
    local packet = RemoteCodec.Encode(self, instance.m_reference, event, arguments)
    local queued = SendPacket(packet, sendOptions)
    if traceRemoteEvents and instance.ClassName == "RemoteEvent" then
        print(string.format("[RemoteEvent] target=%s ref=%u:%08X event=%s(0x%04X) bytes=%d queued=%s",
            instance:GetFullName(), instance.wireScope, instance.index, event.name, event.id,
            #packet, tostring(queued)))
        print("[RemoteEvent] hex=" .. Encoding.str2hex(packet))
    end
    return queued
end

function Game:AyncPart(part)
    if part == nil then
        error("[Physics] AyncPart requires a Part", 2)
    end
    return self:AyncParts({part})
end

function Game:AyncParts(parts)
    if type(parts) ~= "table" then
        error("[Physics] AyncParts requires a list of Parts", 2)
    end
    local count = #parts
    for key in pairs(parts) do
        if type(key) ~= "number" or key % 1 ~= 0 or key < 1 or key > count then
            error("[Physics] Parts must use consecutive indices starting at 1", 2)
        end
    end
    if count == 0 then
        return true
    end
    local schema = self.m_schema
    if schema == nil then
        error("[Physics] the session's 0x97 Schema is not loaded", 2)
    end
    local capabilities = GetServerCapabilities()
    if bit32.band(capabilities.high, 0x00200000) ~= 0
        or bit32.band(schema.engineNetConfiguration.low, 8) ~= 0 then
        error("[Physics] adaptive/server-authority PV encoding is not implemented", 2)
    end
    local hasHeader = bit32.band(capabilities.low, 0x40000000) ~= 0
    local improvedDirtySet = bit32.band(capabilities.low, 0x10000000) ~= 0
    local hasPayloadSize = bit32.band(capabilities.high, 1) ~= 0
    local headerSize = if hasHeader then 17 else 13
    local records = {}
    for index = 1, count do
        local part = parts[index]
        if not Instance.is(part) or not part.m_isPart or part.m_game ~= self or part.m_destroyed
            or part.m_generation ~= self.m_generation or part.m_reference == nil
            or self:FindByReference(part.m_reference) ~= part then
            error("[Physics] target must be a BasePart from the active session", 2)
        end
        local class = schema.classes[part.m_classId]
        -- Configuration bit 0 is not an ISR table-presence flag.
        if class.isrProperties == nil then
            error("[Physics] Schema has no ISR property table for " .. class.name, 2)
        end
        local propertyIndex = class.isrPropertyIndices.ReplicationPV
        if propertyIndex == nil or class.isrProperties[propertyIndex + 1].type ~= 0x39 then
            error("[Physics] Schema has no supported ReplicationPV for " .. class.name, 2)
        end
        local payload = PhysicsCodec.Encode(part)
        local bitCount = #class.isrProperties
        local bitmapSize = if improvedDirtySet then math.ceil(bitCount / 64) * 8 else math.ceil(bitCount / 8)
        local bitmap = buffer.create(bitmapSize)
        buffer.writeu8(bitmap, math.floor(propertyIndex / 8), bit32.lshift(1, propertyIndex % 8))
        local record = BinaryStream.new()
        record:writeVarUInt(part.m_reference.wireScope)
        record:writeUInt32(part.m_reference.index)
        record:writeUInt16(part.m_classId)
        record:writeUInt16(bitCount)
        record:writeBytes(bitmap)
        if hasPayloadSize then
            record:writeUInt16(buffer.len(payload))
        end
        record:writeBytes(payload)
        if record:getSize() + headerSize > physicsPacketLimit then
            error("[Physics] Part state exceeds the ISR packet limit", 2)
        end
        records[index] = record:getBuffer()
    end

    -- The BOT has no World stepper: derive a session-local 240 Hz step clock.
    local now = GetNetworkTimeMS()
    self.m_physicsTicks += ((now - self.m_physicsClockMS) % uint32Modulus) * physicsStepsPerSecond / 1000
    self.m_physicsClockMS = now
    local timestamp = math.max(math.floor(self.m_physicsTicks), self.m_physicsLastTimestamp + 1)
    self.m_physicsLastTimestamp = timestamp
    timestamp %= uint32Modulus

    local packets = {}
    local first = 1
    while first <= count do
        local last = first
        local size = headerSize + buffer.len(records[first])
        while last < count and size + buffer.len(records[last + 1]) <= physicsPacketLimit do
            last += 1
            size += buffer.len(records[last])
        end
        local packet = BinaryStream.new(size)
        packet:writeUInt8(0xA1)
        packet:writeUInt32(timestamp)
        packet:writeUInt32(1) -- one group, all objects use full serialization
        if hasHeader then
            packet:writeInt32(0x7FFFFFFF) -- no measured remote/local timestamp offset
        end
        packet:writeUInt16(last - first + 1)
        packet:writeUInt8(0) -- SerializationLevel: full
        packet:writeUInt8(0) -- DeltaTimestampId: state age in simulation ticks
        for index = first, last do
            packet:writeBytes(records[index])
        end
        packets[#packets + 1] = buffer.tostring(packet:getBuffer())
        first = last + 1
    end
    local notification = BinaryStream.new(7)
    notification:writeUInt8(0x83)
    notification:writeUInt8(0x23) -- ISRTimestampItem, same clock as A1
    notification:writeUInt32(timestamp)
    notification:writeUInt8(0)
    if not SendPacket(buffer.tostring(notification:getBuffer()), sendOptions) then
        return false
    end
    for _, packet in ipairs(packets) do
        if not SendPacket(packet, physicsSendOptions) then
            return false
        end
    end
    return true
end

function Game:SendRemote(remote, arguments)
    if not Instance.is(remote) or remote.ClassName ~= "RemoteEvent" then
        error("[RemoteEvent] SendRemote requires a RemoteEvent", 2)
    end
    local class = self.m_schema and self.m_schema.classes[remote.m_classId]
    local event = class and class.eventsByName.OnRemoteServerEvent
    if event == nil or event.argumentCount ~= 1 or event.arguments[1].type ~= 0x1D then
        error("[RemoteEvent] Schema does not provide the expected FireServer Tuple", 2)
    end
    -- The event has one Tuple parameter containing the user's varargs.
    return self:FireServer(remote, event, table.pack(arguments))
end

function Game:ReceiveEvent(item)
    local remote = self:FindByReference(item.instance)
    local event = self.m_schema.events[item.eventId]
    if remote == nil then
        return
    end
    if remote.ClassName == "RemoteFunction" then
        remote:_ReceiveEvent(item, event)
        return
    end
    if remote.ClassName ~= "RemoteEvent" or event.name ~= "OnClientEvent" then
        return
    end
    if event.classId ~= remote.m_classId or item.argumentCount ~= 1
        or event.arguments[1].type ~= 0x1D then
        error("[RemoteEvent] OnClientEvent Schema does not match the target")
    end
    local tuple = item.arguments[1]
    local values = self:ResolveValue(tuple)
    remote.OnClientEvent:Fire(table.unpack(values, 1, tuple.count))
end

return Game
