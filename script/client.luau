local BinaryStreamReader = require("binary_stream_reader")
local Vector3 = require("vector3")
local CFrame = require("cframe")
local DataPing = require("data_ping")
local PhysicsCodec = require("physics_codec")
local FacsCodec = require("facs_codec")

local removeDeprecatedBool = 0x00010000 -- capabilities.low, bit 16
local garbageCollectionVersion = 0x00020000 -- capabilities.low, bit 17
local pingWithLuauSecurity = 0x00000200 -- capabilities.high, bit 41
local pingWithClientMemory = 0x00080000 -- capabilities.high, bit 51
local instanceIntentReplication = 0x00100000 -- capabilities.high, bit 52
local netAssetTypeFirst = 0x00000020 -- Schema engineNetConfiguration.low, bit 5
local sequenceMaxKeypoints = 20
local onDemandAdsCapability = 0x00000010 -- capabilities.low, bit 4
local streamOutToDisk = 0x00000400 -- capabilities.high, bit 42
local focusTargetRadius = 0x00000080 -- capabilities.high, bit 39
local isrImprovedBitset = 0x10000000 -- capabilities.low, bit 28
local isrTimestampOffset = 0x40000000 -- capabilities.low, bit 30
local isrPayloadSize = 0x00000001 -- capabilities.high, bit 32
local isrCompressedPV = 0x00200000 -- capabilities.high, bit 53
local uint32Modulus = 4294967296

local client = {}

local function readReference(reader)
    local wireScope = reader:readVarUInt()
    if wireScope == 0 then
        return nil
    end
    return {wireScope = wireScope, index = reader:readUInt32LE()}
end

local function readSharedStringRecord(reader, context)
    local hash = buffer.tostring(reader:readBytes(16))
    local format = reader:readUInt8()
    if format == 0 then
        context.sharedStrings[hash] = reader:readString()
    elseif format == 1 then
        if context.sharedStrings[hash] == nil then
            error("[Client] shared string echo refers to an unknown cache entry")
        end
    else
        error("[Client] unknown shared string format " .. format)
    end
    return hash
end

local function readSharedStringTrailer(reader, context)
    while next(context.deferred) ~= nil do
        local hash = readSharedStringRecord(reader, context)
        if context.deferred[hash] == nil then
            error("[Client] shared string trailer does not match a deferred hash")
        end
        context.deferred[hash] = nil
    end
end

local function readRegion(reader)
    if reader:readUInt8() ~= 0 then
        return {x = reader:readInt32LE(), y = reader:readInt32LE(), z = reader:readInt32LE()}
    end
    return {x = reader:readInt8(), y = reader:readInt8(), z = reader:readInt8()}
end

local function readIntent(reader, class, capabilities)
    if bit32.band(capabilities.high, instanceIntentReplication) == 0 or class.name == "Workspace" then
        return nil
    end
    if class.name == "Folder" then
        -- Folder intent also depends on two engine flags absent from the Schema.
        error("[Client] Folder intent requires TagRuleFolderSupport/TagRuleCoreEnabled state")
    elseif class.propertiesByName.ModelStreamingMode ~= nil then
        return reader:readUInt8()
    end
    return nil
end

local function readInt64VarInt(reader)
    local low = 0
    local high = 0
    for shift = 0, 63, 7 do
        local byte = reader:readUInt8()
        local payload = bit32.band(byte, 0x7F)
        if shift == 63 and byte > 1 then
            error("[Client] Int64 VarInt overflow")
        end
        if shift < 32 then
            low = bit32.bor(low, bit32.lshift(payload, shift))
            if shift > 25 then
                high = bit32.bor(high, bit32.rshift(payload, 32 - shift))
            end
        else
            high = bit32.bor(high, bit32.lshift(payload, shift - 32))
        end
        if byte < 0x80 then
            local negative = bit32.band(low, 1) ~= 0
            low = bit32.bor(bit32.rshift(low, 1), bit32.lshift(high, 31))
            high = bit32.rshift(high, 1)
            if negative then
                low = bit32.bnot(low)
                high = bit32.bnot(high)
            end
            -- Keep all 64 bits, including values outside Luau's exact integer range.
            return {low = low, high = high}
        end
    end
end

local function readDictionaries(context)
    if context.prefixes ~= nil then
        return
    end
    local reader = BinaryStreamReader.new(buffer.fromstring(context.schema.extensionData))
    context.prefixes = {[0] = ""}
    context.fixedStrings = {}
    if reader:getRemaining() > 0 then
        local count = reader:readVarUInt()
        for index = 1, count do
            context.prefixes[index] = reader:readString()
        end
    end
    if reader:getRemaining() > 0 then
        local count = reader:readVarUInt()
        for index = 0, count - 1 do
            context.fixedStrings[index] = reader:readString()
        end
    end
end

local function readContentId(reader, context)
    if not context.prefixed then
        return reader:readString()
    end
    readDictionaries(context)
    local flags = reader:readUInt8()
    local prefixIndex = bit32.rshift(flags, 1)
    local prefix = context.prefixes[prefixIndex]
    if prefix == nil then
        error(string.format("[Client] unknown ContentId prefix %d", prefixIndex))
    end
    if bit32.band(flags, 1) == 0 then
        return prefix .. reader:readString()
    end
    -- Keep the numeric suffix exact without converting an Int64 through a double.
    return {prefix = prefix, suffix = readInt64VarInt(reader)}
end

local function readNetAssetHandle(reader, schema)
    local value = {}
    -- Only NetAssetRef uses the negotiated LR format. Standalone / batch handles do not.
    if schema ~= nil and bit32.band(schema.engineNetConfiguration.low, netAssetTypeFirst) ~= 0 then
        value.networkTypeId = reader:readVarUInt()
        if value.networkTypeId > 0xFFFF then
            error("[Client] NetAsset type ID exceeds UInt16 range")
        end
        if value.networkTypeId == 0xFFFF then
            return value
        end
    end
    value.guid = {low = reader:readUInt32LE(), high = reader:readUInt32LE()}
    value.version = reader:readVarUInt()
    if value.networkTypeId == nil then
        value.assetType = {low = reader:readUInt32LE(), high = reader:readUInt32LE()}
    end
    return value
end

local readValue

local function readVariant(reader, context)
    local valueType = reader:readUInt8()
    if valueType == 0 then
        return nil
    end
    local enumIndex
    if valueType == 0x07 then
        enumIndex = reader:readUInt16LE()
    end
    return readValue(reader, valueType, enumIndex, context)
end

readValue = function(reader, valueType, enumIndex, context)
    if valueType == 0x02 or valueType == 0x08 then -- String / BinaryString
        return reader:readString()
    elseif valueType == 0x03 then -- Void
        return nil
    elseif valueType == 0x06 or valueType == 0x2E or valueType == 0x2F then -- SharedString / ProtectedString hash
        local hash = buffer.tostring(reader:readBytes(16))
        if context.sharedStrings[hash] == nil and not context.joinData then
            context.deferred[hash] = true
        end
        return {m_sharedHash = hash}
    elseif valueType == 0x07 then -- Enum
        return {enumIndex = enumIndex, value = reader:readVarUInt()}
    elseif valueType == 0x09 then -- Bool
        return reader:readUInt8() ~= 0
    elseif valueType == 0x0A then -- Int32
        return reader:readVarInt()
    elseif valueType == 0x0B then -- Float
        return reader:readFloat32LE()
    elseif valueType == 0x0C then -- Double
        return reader:readFloat64LE()
    elseif valueType == 0x0D then -- UDim
        return {scale = reader:readFloat32LE(), offset = reader:readInt32LE()}
    elseif valueType == 0x0E then -- UDim2
        return {x = readValue(reader, 0x0D, nil, context), y = readValue(reader, 0x0D, nil, context)}
    elseif valueType == 0x0F then -- Ray
        return {origin = readValue(reader, 0x16, nil, context), direction = readValue(reader, 0x16, nil, context)}
    elseif valueType == 0x10 or valueType == 0x11 then -- Faces / Axes
        return reader:readInt32LE()
    elseif valueType == 0x12 then -- BrickColor
        return reader:readUInt16LE()
    elseif valueType == 0x13 then -- Color3
        return {r = reader:readFloat32LE(), g = reader:readFloat32LE(), b = reader:readFloat32LE()}
    elseif valueType == 0x14 then -- Color3uint8
        return {r = reader:readUInt8(), g = reader:readUInt8(), b = reader:readUInt8()}
    elseif valueType == 0x15 then -- Vector2
        return {x = reader:readFloat32LE(), y = reader:readFloat32LE()}
    elseif valueType == 0x16 then -- Vector3
        return Vector3.new(reader:readFloat32LE(), reader:readFloat32LE(), reader:readFloat32LE())
    elseif valueType == 0x18 then -- Vector2int16
        return {x = reader:readInt16LE(), y = reader:readInt16LE()}
    elseif valueType == 0x19 then -- Vector3int16
        return {x = reader:readInt16LE(), y = reader:readInt16LE(), z = reader:readInt16LE()}
    elseif valueType == 0x1A or valueType == 0x1B then -- Exact / compressed CFrame
        return CFrame.Read(reader, valueType == 0x1B, false)
    elseif valueType == 0x1C or valueType == 0x45 then -- Object reference / InstanceRef: same wire GUID
        return readReference(reader)
    elseif valueType == 0x1D or valueType == 0x1E then -- Tuple / ValueArray
        local value = {m_valueType = valueType, count = reader:readVarUInt(), values = {}}
        for index = 1, value.count do
            value.values[index] = readVariant(reader, context)
        end
        return value
    elseif valueType == 0x1F or valueType == 0x20 then -- ValueTable / ValueMap
        local value = {m_valueType = valueType, count = reader:readVarUInt(), entries = {}}
        for index = 1, value.count do
            local key = reader:readString()
            value.entries[index] = {key = key, value = readVariant(reader, context)}
        end
        return value
    elseif valueType == 0x21 then -- ContentId
        return readContentId(reader, context)
    elseif valueType == 0x22 then -- SystemAddress value
        return reader:readVarUInt()
    elseif valueType == 0x23 then -- NumberSequence
        local value = {count = reader:readUInt32LE(), keypoints = {}}
        if value.count > sequenceMaxKeypoints then
            error("[Client] NumberSequence has too many keypoints")
        end
        for index = 1, value.count do
            value.keypoints[index] = readValue(reader, 0x24, nil, context)
        end
        return value
    elseif valueType == 0x24 then -- NumberSequenceKeypoint
        return {time = reader:readFloat32LE(), value = reader:readFloat32LE(), envelope = reader:readFloat32LE()}
    elseif valueType == 0x25 then -- NumberRange
        return {min = reader:readFloat32LE(), max = reader:readFloat32LE()}
    elseif valueType == 0x26 then -- ColorSequence
        local value = {count = reader:readUInt32LE(), keypoints = {}}
        if value.count > sequenceMaxKeypoints then
            error("[Client] ColorSequence has too many keypoints")
        end
        for index = 1, value.count do
            value.keypoints[index] = readValue(reader, 0x27, nil, context)
        end
        return value
    elseif valueType == 0x27 then -- ColorSequenceKeypoint
        local value = {}
        value.time = reader:readFloat32LE()
        value.color = readValue(reader, 0x13, nil, context)
        value.envelope = reader:readFloat32LE()
        return value
    elseif valueType == 0x28 then -- Rect2D: two Vector2 values
        local value = {}
        value.min = readValue(reader, 0x15, nil, context)
        value.max = readValue(reader, 0x15, nil, context)
        return value
    elseif valueType == 0x29 then -- PhysicalProperties
        local value = {flags = reader:readUInt8()}
        if bit32.band(value.flags, 1) ~= 0 then
            value.density = reader:readFloat32LE()
            value.friction = reader:readFloat32LE()
            value.elasticity = reader:readFloat32LE()
            value.frictionWeight = reader:readFloat32LE()
            value.elasticityWeight = reader:readFloat32LE()
            value.acousticAbsorption = 1
            if value.flags >= 2 then
                value.acousticAbsorption = reader:readFloat32LE()
            end
        end
        return value
    elseif valueType == 0x2C then -- Int64
        return readInt64VarInt(reader)
    elseif valueType == 0x31 then -- FixedDictionaryString
        local marker = reader:readUInt8()
        if bit32.band(marker, 0x80) ~= 0 then
            local index = bit32.band(marker, 0x7F)
            if index == 0x7F then
                index += reader:readVarUInt()
            end
            readDictionaries(context)
            local value = context.fixedStrings[index]
            if value == nil then
                error(string.format("[Client] unknown fixed string %d", index))
            end
            return value
        elseif marker == 0x7F then
            return reader:readString()
        end
        return buffer.tostring(reader:readBytes(marker))
    elseif valueType == 0x32 or valueType == 0x33 then -- Optional exact / compressed CFrame
        return CFrame.Read(reader, valueType == 0x33, true)
    elseif valueType == 0x36 then -- FontInfo
        local value = {}
        value.weight = reader:readUInt16LE()
        value.style = reader:readUInt8()
        -- FontInfo uses NetworkStream::readString: u32 lengths, not VarUInt lengths.
        value.family = buffer.tostring(reader:readBytes(reader:readUInt32LE()))
        value.cachedFaceId = buffer.tostring(reader:readBytes(reader:readUInt32LE()))
        return value
    elseif valueType == 0x37 then -- Security::Capabilities, fixed UInt64
        return {low = reader:readUInt32LE(), high = reader:readUInt32LE()}
    elseif valueType == 0x39 then -- ReplicationPV in the ordinary property stream uses full precision.
        return PhysicsCodec.Decode(reader, 0)
    elseif valueType == 0x3A then -- FacsReplicationData
        return FacsCodec.Decode(reader)
    elseif valueType == 0x3B then -- Standalone NetAssetHandle
        return readNetAssetHandle(reader)
    elseif valueType == 0x3C then -- NetAssetRef; retain the wire type ID without constructing an asset
        return readNetAssetHandle(reader, context.schema)
    elseif valueType == 0x3D then -- Content
        local value = {sourceType = reader:readVarUInt()}
        if value.sourceType == 1 or value.sourceType == 3 then
            value.contentId = readContentId(reader, context)
        elseif value.sourceType == 2 then
            value.instance = readReference(reader)
        elseif value.sourceType ~= 0 then
            error(string.format("[Client] unknown Content source type %d", value.sourceType))
        end
        return value
    elseif valueType == 0x44 then -- User
        local value = {}
        value.id = readInt64VarInt(reader)
        value.domainType = reader:readVarUInt()
        value.domainId = readInt64VarInt(reader)
        value.robloxUserId = readInt64VarInt(reader)
        return value
    end
    error(string.format("[Client] unsupported value type 0x%02X at offset %d", valueType, reader:getPosition()))
end

local function readPropertyGroup(reader, schema, class, context, prefixed)
    context.prefixed = prefixed
    local values = {}
    local propertyIndex = reader:readUInt8()
    while propertyIndex ~= 0xFF do
        local propertyId = class.firstPropertyId + propertyIndex
        local property = schema.properties[propertyId]
        if property == nil or property.classId ~= class.id then
            error(string.format("[Client] unknown property 0x%04X in class %s", propertyId, class.name))
        end
        values[propertyId] = readValue(reader, property.type, property.enumIndex, context)
        propertyIndex = reader:readUInt8()
    end
    return values
end

function client.Handle(data)
    local reader = BinaryStreamReader.new(buffer.fromstring(data))
    if reader:readUInt8() ~= 0x83 then
        error("[Client] expected packet 0x83")
    end
    -- Resolve the cached module here, after distribute has finished loading.
    local schema = require("distribute").schema
    local capabilities = GetServerCapabilities()
    local context = {schema = schema, sharedStrings = game.m_sharedStrings, deferred = {}}

    while true do
        local offset = reader:getPosition()
        local itemType = reader:readUInt8()
        if itemType == 0 then
            -- 0735 ends the Item stream here, including any remaining packet padding.
            return
        end
        local item = {type = itemType}
        context.prefixed = true
        context.joinData = false
        if itemType == 0x02 or itemType == 0x03 or itemType == 0x07 then
            if schema == nil then
                error(string.format("[Client] Item 0x%02X requires the 0x97 Schema", itemType))
            end
        end
        if itemType == 0x02 or itemType == 0x05 or itemType == 0x06 or itemType == 0x14
            or itemType == 0x0B or itemType == 0x0D or itemType == 0x25 or itemType == 0x1A then
            if capabilities == nil then
                error(string.format("[Client] Item 0x%02X requires server capabilities", itemType))
            end
        end

        if itemType == 0x01 then -- DeleteInstance
            item.instance = readReference(reader)
            local object = game:FindByReference(item.instance)
            if object then
                object:Destroy()
            end
        elseif itemType == 0x02 then -- NewObject
            item.instance = readReference(reader)
            item.classId = reader:readUInt16LE()
            local class = schema.classes[item.classId]
            if class == nil then
                error(string.format("[Client] unknown class 0x%04X", item.classId))
            end
            if bit32.band(capabilities.low, removeDeprecatedBool) == 0 then
                item.deprecatedFlag = reader:readUInt8() ~= 0
            end
            item.properties = readPropertyGroup(reader, schema, class, context, true)
            item.nonCacheableProperties = readPropertyGroup(reader, schema, class, context, false)
            readSharedStringTrailer(reader, context)
            item.parent = readReference(reader)
            item.intent = readIntent(reader, class, capabilities)
            game:ApplyInstance(item)
        elseif itemType == 0x03 then -- ChangeProperty, S2C version info is one bool
            item.instance = readReference(reader)
            item.propertyId = reader:readUInt16LE()
            local property = schema.properties[item.propertyId]
            if property == nil then
                error(string.format("[Client] unknown property 0x%04X (Parent=0x%04X) at offset %d",
                    item.propertyId, schema.parentPropertyId, reader:getPosition() - 2))
            end
            item.versionFlag = reader:readUInt8() ~= 0
            item.value = readValue(reader, property.type, property.enumIndex, context)
            readSharedStringTrailer(reader, context)
            local object = game:FindByReference(item.instance)
            if object then
                game:ApplyProperty(object, item.propertyId, item.value)
            end
        elseif itemType == 0x04 then -- Marker
            item.markerId = reader:readInt32LE()
        elseif itemType == 0x05 or itemType == 0x06 then -- Ping, server to client
            item.flags = reader:readUInt8()
            if bit32.band(item.flags, 0xE0) ~= 0 then
                error(string.format("[Client] unsupported Ping flags 0x%02X", item.flags))
            end
            item.timestamp = {low = reader:readUInt32LE(), high = reader:readUInt32LE()}
            item.sendTime = reader:readUInt32LE()
            item.receivedTime = GetNetworkTimeMS()
            if bit32.band(item.flags, 1) ~= 0 then
                item.statistics = {
                    reader:readUInt32LE(), reader:readUInt32LE(), reader:readUInt32LE(),
                    reader:readInt32LE(), reader:readInt32LE(), reader:readInt32LE(),
                }
            end
            -- The three floats with flags & 1 == 0 exist only in the C2S direction.
            item.counter1 = reader:readUInt32LE()
            item.counter2 = reader:readUInt32LE()
            item.sendMode = reader:readUInt8()
            if item.sendMode > 1 then
                error(string.format("[Client] unknown Ping send mode %d", item.sendMode))
            end
            if bit32.band(item.flags, 4) ~= 0 and bit32.band(capabilities.high, pingWithLuauSecurity) ~= 0 then
                item.luauSecurity = bit32.bxor(reader:readUInt32LE(), item.timestamp.low)
            end
            if bit32.band(item.flags, 0x10) ~= 0 and bit32.band(capabilities.high, pingWithClientMemory) ~= 0 then
                item.clientMemory = reader:readFloat32LE()
            end
            if bit32.band(item.flags, 8) ~= 0 then
                if reader:readUInt8() == 1 then
                    local length = reader:readUInt32LE()
                    if length < 4 then
                        error("[Client] invalid Ping tracer length")
                    end
                    reader:skip(length - 4)
                end
            end
            DataPing.Handle(item)
        elseif itemType == 0x07 then -- EventRpc: argument count/types come from Schema
            item.instance = readReference(reader)
            item.eventId = reader:readUInt16LE()
            local event = schema.events[item.eventId]
            --print(event.name)
            if event == nil then
                error(string.format("[Client] unknown event 0x%04X", item.eventId))
            end
            item.argumentCount = event.argumentCount
            item.arguments = {}
            for index = 1, event.argumentCount do
                local argument = event.arguments[index]
                item.arguments[index] = readValue(reader, argument.type, argument.enumIndex, context)
            end
            readSharedStringTrailer(reader, context)
            game:ReceiveEvent(item)
        elseif itemType == 0x0B or itemType == 0x0D or itemType == 0x25 then
            if schema == nil then
                error("[Client] JoinData requires the 0x97 Schema")
            end
            local count = reader:readUInt32LE()
            if count > 0 then
                local compressedSize = reader:readUInt32LE()
                local rawSize = reader:readUInt32LE()
                local decoded, message = DefaultZsdtDecompress(buffer.tostring(reader:readBytes(compressedSize)))
                if decoded == nil or #decoded ~= rawSize then
                    error("[Client] JoinData decompress failed or size mismatch: " .. tostring(message))
                end
                local blob = BinaryStreamReader.new(buffer.fromstring(decoded))
                local records = {}
                for index = 1, count do
                    local record = {}
                    record.reference = readReference(blob)
                    if record.reference and record.reference.wireScope == 4
                        and bit32.band(capabilities.high, streamOutToDisk) ~= 0
                        and (game.m_globals == nil or game.m_globals.peerId ~= 4) then
                        error("[Client] JoinData fingerprint requires a persistent disk cache")
                    end
                    record.classId = blob:readUInt16LE()
                    local class = schema.classes[record.classId]
                    if class == nil then
                        error("[Client] unknown JoinData class " .. record.classId)
                    end
                    if bit32.band(capabilities.low, removeDeprecatedBool) == 0 then
                        record.deprecatedFlag = blob:readUInt8() ~= 0
                    end
                    record.properties = readPropertyGroup(blob, schema, class, context, false)
                    record.parent = readReference(blob)
                    record.intent = readIntent(blob, class, capabilities)
                    records[index] = record
                end
                readSharedStringTrailer(blob, context)
                if blob:getRemaining() ~= 0 then
                    error("[Client] unexpected bytes after JoinData instances")
                end
                for _, record in ipairs(records) do
                    game:ApplyInstance(record)
                end
            end
            if itemType ~= 0x0B then
                local control
                repeat
                    control = reader:readUInt8()
                    local successor = bit32.band(control, 0xF7)
                    if successor == 0 then
                        game.m_lastRegion = readRegion(reader)
                    elseif successor <= 3 and game.m_lastRegion then
                        local region = table.clone(game.m_lastRegion)
                        if successor == 1 then
                            region.y += 1
                        elseif successor == 2 then
                            region.z += 1
                        else
                            region.x += 1
                        end
                        game.m_lastRegion = region
                    elseif successor > 4 then
                        error("[Client] unknown StreamData region control " .. control)
                    end
                until bit32.band(control, 8) == 0
                if itemType == 0x25 then
                    item.pinInstance = readReference(reader)
                    item.pinInteger = reader:readInt32LE()
                    item.pinFlag = reader:readUInt8() ~= 0
                end
            end
        elseif itemType == 0x10 then -- Tag
            item.tag = reader:readInt32LE()
            if item.tag == 13 then
                game.m_initialDataReceived = true
            end
        elseif itemType == 0x13 then -- ResolveNewInstanceAtomicTree
            item.instance = readReference(reader)
            item.parent = readReference(reader)
            local object = game:FindByReference(item.instance)
            if object then
                game:SetNetworkParent(object, item.parent)
            end
        elseif itemType == 0x14 then -- StreamDataInfo
            item.region = readRegion(reader)
            item.streamingRadius = reader:readInt32LE()
            if bit32.band(capabilities.low, garbageCollectionVersion) ~= 0 then
                item.garbageCollectionVersion = reader:readUInt32LE()
            end
        elseif itemType == 0x15 then -- ChangeAttribute, server to a Play client
            item.instance = readReference(reader)
            item.name = reader:readString()
            -- This length-delimited field uses VariantSerializer, not Schema value type IDs.
            item.serializedValue = reader:readString()
            -- Attribute version suffixes are used in Team Create, not in Play sessions.
        elseif itemType == 0x16 then -- JoinDataV2
            item.subtype = reader:readUInt8()
            if item.subtype < 1 or item.subtype > 5 then
                error(string.format("[Client] unknown JoinDataV2 subtype %d", item.subtype))
            end
            local compressedSize = reader:readUInt32LE()
            local rawSize = reader:readUInt32LE()
            local decoded, message = DefaultZsdtDecompress(buffer.tostring(reader:readBytes(compressedSize)))
            if decoded == nil then
                error("[Client] JoinDataV2 decompress failed: " .. tostring(message))
            end
            if #decoded ~= rawSize then
                error("[Client] JoinDataV2 decompressed size does not match header")
            end
            local blob = BinaryStreamReader.new(buffer.fromstring(decoded))
            if item.subtype == 1 then -- Shared string dictionary
                while blob:getRemaining() > 0 do
                    readSharedStringRecord(blob, context)
                end
            elseif item.subtype == 5 then -- Batched NetAssets, each body has its own length
                while blob:getRemaining() > 0 do
                    local asset = readNetAssetHandle(blob)
                    asset.data = blob:readBytes(blob:readVarUInt())
                end
            else -- Instance blobs (subtypes 2, 3, 4)
                if schema == nil then
                    error("[Client] JoinDataV2 instances require the 0x97 Schema")
                end
                -- Count and invalid cache ranges follow the compressed block in the OUTER stream.
                item.instanceCount = reader:readUInt32LE()
                local invalidCount = reader:readVarUInt()
                local invalidRanges = {}
                for index = 1, invalidCount do
                    local range = {offset = reader:readVarUInt(), length = reader:readVarUInt()}
                    if range.offset + range.length > blob:getSize() then
                        error("[Client] JoinDataV2 invalid cache range exceeds blob size")
                    end
                    invalidRanges[index] = range
                end
                table.sort(invalidRanges, function(left, right)
                    return left.offset < right.offset
                end)
                local invalidIndex = 1
                local instanceCount = 0
                context.joinData = true
                while blob:getRemaining() > 0 do
                    local range = invalidRanges[invalidIndex]
                    if range ~= nil and range.offset < blob:getPosition() then
                        error("[Client] JoinDataV2 invalid cache range overlaps an instance")
                    end
                    if range ~= nil and range.offset == blob:getPosition() then
                        -- Explicit server-supplied ranges, not guessed Item boundaries.
                        blob:skip(range.length)
                        invalidIndex += 1
                    else
                        if instanceCount == item.instanceCount then
                            error("[Client] unexpected bytes after JoinDataV2 instances")
                        end
                        local instance = {}
                        instance.reference = readReference(blob)
                        instance.classId = blob:readUInt16LE()
                        local class = schema.classes[instance.classId]
                        if class == nil then
                            error(string.format("[Client] unknown JoinDataV2 class 0x%04X", instance.classId))
                        end
                        -- JoinData has ONE property group and no deprecated bool / shared string trailer.
                        instance.properties = readPropertyGroup(blob, schema, class, context, false)
                        instance.parent = readReference(blob)
                        game:ApplyInstance(instance)
                        instanceCount += 1
                    end
                end
                if instanceCount ~= item.instanceCount then
                    error("[Client] JoinDataV2 instance count does not match header")
                end
            end
        elseif itemType == 0x18 then -- StreamPrefetchDataInfo
            item.region = readRegion(reader)
            item.radius = reader:readInt32LE()
            item.prefetchId = reader:readInt32LE()
        elseif itemType == 0x19 then -- StreamPrefetchRequest
            item.position = Vector3.new(reader:readFloat32LE(), reader:readFloat32LE(), reader:readFloat32LE())
            item.timeout = reader:readFloat64LE()
            item.requestId = reader:readInt32LE()
        elseif itemType == 0x1A then -- StreamReplicationFocus
            item.focusId = reader:readUInt32LE()
            item.region = readRegion(reader)
            item.focusInteger = reader:readInt32LE()
            item.radius = reader:readFloat32LE()
            item.flag1 = reader:readUInt8() ~= 0
            item.flag2 = reader:readUInt8() ~= 0
            if bit32.band(capabilities.high, focusTargetRadius) ~= 0 then
                item.targetRadius = reader:readUInt32LE()
            end
        elseif itemType == 0x1B then -- SharedDestroyInstance
            item.count = reader:readUInt32LE()
            for _ = 1, item.count do
                local instance = readReference(reader)
                local object = game:FindByReference(instance)
                if object then
                    object:Destroy()
                end
            end
        elseif itemType == 0x1D or itemType == 0x1E then -- Model persistence metadata
            item.model = readReference(reader)
        elseif itemType == 0x1F then -- ClientQoS
            item.qosType = reader:readUInt8()
            item.qosSubtype = reader:readUInt8()
            item.payload = reader:readBytes(reader:readUInt32LE())
        elseif itemType == 0x20 then -- AndroidACChallenge envelope
            item.header = reader:readUInt32LE()
            item.payload = reader:readBytes(reader:readUInt32LE())
        elseif itemType == 0x23 then -- ISRTimestamp
            item.timestamp = reader:readInt32LE()
        elseif itemType == 0x24 or itemType == 0x28 then -- Focus / frustum removal
            item.focusId = reader:readUInt32LE()
        elseif itemType == 0x26 then -- InitialServerTime
            item.serverTime = readInt64VarInt(reader)
        elseif itemType == 0x27 then -- Focus frustum
            item.focusId = reader:readUInt32LE()
            reader:skip(60)
        elseif itemType == 0x29 then -- Instance intent metadata
            local count = reader:readUInt32LE()
            for _ = 1, count do
                local reference = readReference(reader)
                local intent = reader:readUInt8()
                local object = game:FindByReference(reference)
                if object then
                    object.m_intent = intent
                end
            end
        else
            error(string.format("[Client] unsupported Item 0x%02X at offset %d", itemType, offset))
        end
    end
end

function client.HandleState(data)
    local reader = BinaryStreamReader.new(buffer.fromstring(data))
    local schema = game.m_schema
    if reader:readUInt8() ~= 0xA1 or schema == nil then
        error("[ISR] state replication requires packet 0xA1 and the 0x97 Schema")
    end
    local capabilities = GetServerCapabilities()
    local timestamp = reader:readUInt32LE()
    local groupCount = reader:readUInt32LE()
    local timestampOffset
    if bit32.band(capabilities.low, isrTimestampOffset) ~= 0 then
        timestampOffset = reader:readInt32LE()
    end
    local improvedBitset = bit32.band(capabilities.low, isrImprovedBitset) ~= 0
    local hasPayloadSize = bit32.band(capabilities.high, isrPayloadSize) ~= 0
    local compressedPV = bit32.band(capabilities.high, isrCompressedPV) ~= 0
        or bit32.band(schema.engineNetConfiguration.low, 8) ~= 0
    local context = {schema = schema, sharedStrings = game.m_sharedStrings, deferred = {}}
    local records = {}
    for _ = 1, groupCount do
        local objectCount = reader:readUInt16LE()
        local level = reader:readUInt8()
        reader:readUInt8() -- DeltaTimestampId: state age for native interpolation, not packet ordering.
        if level > 3 then
            error("[ISR] invalid serialization level " .. level)
        end
        for _ = 1, objectCount do
            local reference = readReference(reader)
            local classId = reader:readUInt16LE()
            local class = schema.classes[classId]
            local bitCount = reader:readUInt16LE()
            if bitCount > 256 then
                error("[ISR] property bitmap exceeds 256 bits")
            end
            local bitmapSize = if improvedBitset then math.ceil(bitCount / 64) * 8 else math.ceil(bitCount / 8)
            local bitmap = reader:readBytes(bitmapSize)
            local payload = reader
            if hasPayloadSize then
                payload = BinaryStreamReader.new(reader:readBytes(reader:readUInt16LE()))
            end
            local object = game:FindByReference(reference)
            -- Unreliable state can arrive after deletion or before the reliable create.
            -- A negotiated length lets us discard exactly that object's state.
            if object == nil and hasPayloadSize then
                continue
            end
            if class == nil or class.isrProperties == nil then
                error("[ISR] missing class property table for " .. classId)
            end
            if object and object.m_classId ~= classId then
                error("[ISR] instance class does not match its state record")
            end
            local record = {
                object = object,
                timestamp = timestamp,
                properties = {},
            }
            for index = 0, bitCount - 1 do
                if bit32.band(buffer.readu8(bitmap, math.floor(index / 8)), bit32.lshift(1, index % 8)) == 0 then
                    continue
                end
                local property = class.isrProperties[index + 1]
                if property == nil then
                    error(string.format("[ISR] unsupported attribute bit %d in %s", index, class.name))
                end
                local valueType = property.type
                local value
                if valueType == 0x39 then
                    if compressedPV then
                        error("[ISR] adaptive/server-authority PV encoding is not implemented")
                    end
                    value = PhysicsCodec.Decode(payload, level)
                elseif valueType == 0x07 or (valueType >= 0x09 and valueType <= 0x1C)
                    or (valueType >= 0x23 and valueType <= 0x2C)
                    or valueType == 0x32 or valueType == 0x33 or valueType == 0x37
                    or valueType == 0x3A or valueType == 0x45 then
                    value = readValue(payload, valueType, property.enumIndex, context)
                else
                    error(string.format("[ISR] unsupported %s.%s type 0x%02X", class.name, property.name, valueType))
                end
                record.properties[#record.properties + 1] = {property = property, value = value}
            end
            if hasPayloadSize and payload:getRemaining() ~= 0 then
                error("[ISR] property payload length does not match " .. class.name)
            end
            records[#records + 1] = record
        end
    end
    if reader:getRemaining() ~= 0 then
        error("[ISR] unexpected bytes after instance states")
    end
    -- Commit only after all records were decoded; keep ordering per property,
    -- because separate unreliable packets may update different bitmap bits.
    for _, record in ipairs(records) do
        local object = record.object
        if object then
            if object.m_isrTimestamps == nil then
                object.m_isrTimestamps = {}
            end
            for _, entry in ipairs(record.properties) do
                local property = entry.property
                local previous = object.m_isrTimestamps[property.id]
                if previous == nil or (record.timestamp - previous) % uint32Modulus < 0x80000000 then
                    game:ApplyProperty(object, property.id, entry.value)
                    object.m_isrTimestamps[property.id] = record.timestamp
                end
            end
        end
    end
    game.m_isrTimestamp = timestamp
    game.m_isrTimestampOffset = timestampOffset
end

function client.HandleGlobals(data)
    local reader = BinaryStreamReader.new(buffer.fromstring(data))
    if reader:readUInt8() ~= 0x81 or game.m_schema == nil then
        error("[Client] replication globals require packet 0x81 and the 0x97 Schema")
    end
    local capabilities = GetServerCapabilities()
    if capabilities == nil then
        error("[Client] replication globals require server capabilities")
    end
    local globals = {}
    globals.streamingEnabled = reader:readUInt8() ~= 0
    globals.filteringEnabled = reader:readUInt8() ~= 0
    globals.thirdPartyAssets = reader:readUInt8() ~= 0
    globals.thirdPartyPurchases = reader:readUInt8() ~= 0
    globals.thirdPartyTeleports = reader:readUInt8() ~= 0
    if bit32.band(capabilities.low, onDemandAdsCapability) ~= 0 then
        globals.onDemandAds = reader:readUInt8() ~= 0
    end
    globals.characterAutoSpawn = reader:readUInt8() ~= 0
    globals.peerId = reader:readVarUInt()
    local count = reader:readVarUInt()
    for _ = 1, count do
        local reference = readReference(reader)
        local classId = reader:readUInt16LE()
        reader:readUInt8() -- replicate properties
        reader:readUInt8() -- replicate children
        local service = game:Bind(reference, classId)
        service.Parent = game
    end
    if reader:getRemaining() ~= 0 then
        error("[Client] unexpected bytes after replication globals")
    end
    game.m_globals = globals
end

return client
