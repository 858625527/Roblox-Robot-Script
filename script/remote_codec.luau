local BinaryStream = require("binary_stream")
local BinaryStreamReader = require("binary_stream_reader")
local Instance = require("instance")
local Vector3 = require("vector3")
local CFrame = require("cframe")
local RemoteCodec = {}
local maxDepth = 64

local function writeVariant(stream, value, owner, visited, depth)
    local valueType = type(value)
    if value == nil then
        stream:writeUInt8(0)
    elseif valueType == "boolean" then
        stream:writeUInt8(0x09)
        stream:writeUInt8(value and 1 or 0)
    elseif valueType == "number" then
        stream:writeUInt8(0x0C)
        stream:writeFloat64(value)
    elseif valueType == "string" then
        stream:writeUInt8(0x02)
        stream:writeString(value)
    elseif Vector3.is(value) then
        stream:writeUInt8(0x16)
        stream:writeFloat32(value.X)
        stream:writeFloat32(value.Y)
        stream:writeFloat32(value.Z)
    elseif CFrame.is(value) then
        stream:writeUInt8(0x1A)
        stream:writeFloat32(value.Position.X)
        stream:writeFloat32(value.Position.Y)
        stream:writeFloat32(value.Position.Z)
        stream:writeUInt8(0)
        for index = 1, 9 do
            stream:writeFloat32(value.Rotation[index])
        end
    elseif Instance.is(value) then
        if value.m_game ~= owner or value.m_generation ~= owner.m_generation
            or value.m_destroyed or value.m_reference == nil
            or owner:FindByReference(value.m_reference) ~= value then
            error("[RemoteEvent] argument Instance has no live server reference")
        end
        stream:writeUInt8(0x1C)
        stream:writeVarUInt(value.m_reference.wireScope)
        stream:writeUInt32(value.m_reference.index)
    elseif valueType == "table" then
        if visited[value] or depth >= maxDepth then
            error("[RemoteEvent] cyclic table or nesting limit exceeded")
        end
        visited[value] = true
        local count = 0
        local maximum = 0
        local array = true
        local dictionary = true
        for key in pairs(value) do
            count += 1
            if type(key) == "number" and key >= 1 and key == math.floor(key) then
                maximum = math.max(maximum, key)
                dictionary = false
            elseif type(key) == "string" then
                array = false
            else
                error("[RemoteEvent] table keys must be contiguous array indices or strings")
            end
        end
        if array and maximum == count then
            stream:writeUInt8(0x1E)
            stream:writeVarUInt(count)
            for index = 1, count do
                writeVariant(stream, value[index], owner, visited, depth + 1)
            end
        elseif dictionary then
            stream:writeUInt8(0x20)
            stream:writeVarUInt(count)
            for key, entry in pairs(value) do
                stream:writeString(key)
                writeVariant(stream, entry, owner, visited, depth + 1)
            end
        else
            error("[RemoteEvent] mixed or sparse tables are not supported")
        end
        visited[value] = nil
    else
        error("[RemoteEvent] unsupported argument type " .. valueType)
    end
end

local function argumentCount(arguments)
    if type(arguments) ~= "table" then
        error("[EventRpc] arguments must be an ordered list or table.pack result")
    end
    local count = arguments.n or #arguments
    if type(count) ~= "number" or count < 0 or count > 0xFFFFFFFF or count % 1 ~= 0 then
        error("[EventRpc] invalid argument count")
    end
    for key in pairs(arguments) do
        if key ~= "n" and (type(key) ~= "number" or key < 1 or key > count or key % 1 ~= 0) then
            error("[EventRpc] arguments must use indices 1..n")
        end
    end
    return count
end

local function writeContentId(stream, value, owner)
    if type(value) ~= "string" then
        error("[EventRpc] ContentId expects a URI string")
    end
    local prefix = ""
    local prefixIndex = 0
    local reader = BinaryStreamReader.new(buffer.fromstring(owner.m_schema.extensionData))
    if reader:getRemaining() > 0 then
        local count = reader:readVarUInt()
        for index = 1, count do
            local candidate = reader:readString()
            if index <= 127 and #candidate > #prefix and string.sub(value, 1, #candidate) == candidate then
                prefix = candidate
                prefixIndex = index
            end
        end
    end
    local suffix = string.sub(value, #prefix + 1)
    local numericSuffix = string.match(suffix, "^%d+$") and tonumber(suffix)
    -- Preserve leading zeros and integers outside Luau's exact range as strings.
    if numericSuffix and numericSuffix <= 9007199254740991
        and string.format("%.0f", numericSuffix) == suffix then
        stream:writeUInt8(prefixIndex * 2 + 1)
        stream:writeVarInt64(numericSuffix % 4294967296, math.floor(numericSuffix / 4294967296))
    else
        stream:writeUInt8(prefixIndex * 2)
        stream:writeString(suffix)
    end
end

local function writeValue(stream, definition, value, owner)
    local valueType = definition.type
    if valueType == 0x02 or valueType == 0x08 then -- String / BinaryString
        if type(value) ~= "string" then
            error("[EventRpc] String expects a string")
        end
        stream:writeString(value)
    elseif valueType == 0x03 then -- Void
        if value ~= nil then
            error("[EventRpc] Void expects nil")
        end
    elseif valueType == 0x07 then -- Enum: the enum type is already in Schema
        if type(value) == "table" then
            if value.enumIndex ~= definition.enumIndex then
                error("[EventRpc] enum does not match the Schema argument")
            end
            value = value.value
        end
        if type(value) ~= "number" or value < 0 or value > 0xFFFFFFFF or value % 1 ~= 0 then
            error("[EventRpc] Enum expects a UInt32 value")
        end
        stream:writeVarUInt(value)
    elseif valueType == 0x09 then -- Bool
        if type(value) ~= "boolean" then
            error("[EventRpc] Bool expects a boolean")
        end
        stream:writeUInt8(value and 1 or 0)
    elseif valueType == 0x0A then -- Int32
        if type(value) ~= "number" or value < -2147483648 or value > 2147483647 or value % 1 ~= 0 then
            error("[EventRpc] Int32 expects a signed 32-bit integer")
        end
        stream:writeVarInt(value)
    elseif valueType == 0x0B or valueType == 0x0C then -- Float / Double
        if type(value) ~= "number" then
            error("[EventRpc] Float / Double expects a number")
        end
        if valueType == 0x0B then
            stream:writeFloat32(value)
        else
            stream:writeFloat64(value)
        end
    elseif valueType == 0x16 then -- Vector3
        if not Vector3.is(value) then
            error("[EventRpc] Vector3 expects a Vector3")
        end
        stream:writeFloat32(value.X)
        stream:writeFloat32(value.Y)
        stream:writeFloat32(value.Z)
    elseif valueType == 0x1A then -- Exact CFrame
        if not CFrame.is(value) then
            error("[EventRpc] CFrame expects a CFrame")
        end
        stream:writeFloat32(value.Position.X)
        stream:writeFloat32(value.Position.Y)
        stream:writeFloat32(value.Position.Z)
        stream:writeUInt8(0)
        for index = 1, 9 do
            stream:writeFloat32(value.Rotation[index])
        end
    elseif valueType == 0x1C or valueType == 0x45 then -- Instance reference
        if value == nil then
            stream:writeVarUInt(0)
        else
            if not Instance.is(value) or value.m_game ~= owner or value.m_generation ~= owner.m_generation
                or value.m_destroyed or value.m_reference == nil
                or owner:FindByReference(value.m_reference) ~= value then
                error("[EventRpc] argument Instance has no live server reference")
            end
            stream:writeVarUInt(value.wireScope)
            stream:writeUInt32(value.index)
        end
    elseif valueType == 0x1D or valueType == 0x1E then -- Tuple / ValueArray
        local count = argumentCount(value)
        stream:writeVarUInt(count)
        local visited = {[value] = true}
        for index = 1, count do
            writeVariant(stream, value[index], owner, visited, 0)
        end
    elseif valueType == 0x1F or valueType == 0x20 then -- ValueTable / ValueMap
        if type(value) ~= "table" then
            error("[EventRpc] ValueTable / ValueMap expects a string-keyed table")
        end
        local count = 0
        for key in pairs(value) do
            if type(key) ~= "string" then
                error("[EventRpc] ValueTable / ValueMap keys must be strings")
            end
            count += 1
        end
        stream:writeVarUInt(count)
        local visited = {[value] = true}
        for key, entry in pairs(value) do
            stream:writeString(key)
            writeVariant(stream, entry, owner, visited, 0)
        end
    elseif valueType == 0x21 then -- ContentId
        writeContentId(stream, value, owner)
    else
        error(string.format("[EventRpc] unsupported Schema argument type 0x%02X", valueType))
    end
end

function RemoteCodec.Encode(owner, reference, event, arguments)
    if argumentCount(arguments) ~= event.argumentCount then
        error(string.format("[EventRpc] %s expects %d Schema arguments", event.name, event.argumentCount))
    end
    local stream = BinaryStream.new()
    stream:writeUInt8(0x83)
    stream:writeUInt8(0x07)
    stream:writeVarUInt(reference.wireScope)
    stream:writeUInt32(reference.index)
    stream:writeUInt16(event.id)
    -- Fixed signatures have no argument count or type tags; Tuple contents do.
    for index = 1, event.argumentCount do
        writeValue(stream, event.arguments[index], arguments[index], owner)
    end
    stream:writeUInt8(0)
    return buffer.tostring(stream:getBuffer())
end

return RemoteCodec
