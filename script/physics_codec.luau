local BinaryStream = require("binary_stream")
local CFrame = require("cframe")
local Vector3 = require("vector3")
local PhysicsCodec = {}

-- PVHeader::kExpandOrientId; also present at file offset 0xB9B85E in libroblox.so.
local orientationIds = {1, 2, 4, 5, 6, 8, 9, 11, 12, 13, 15, 16, 19, 20, 22, 23, 24, 26, 27, 29, 30, 31, 33, 34}

local function signed(value, bits)
    local sign = 2 ^ (bits - 1)
    return if value >= sign then value - sign * 2 else value
end

local function readTranslation(reader)
    local header = reader:readUInt8()
    local exponent = bit32.rshift(header, 3)
    local x, y, z, denominator
    if exponent <= 4 then
        local packed = reader:readUInt32LE()
        x = bit32.band(bit32.rshift(packed, 20), 0x3FF)
        y = bit32.band(bit32.rshift(packed, 10), 0x3FF)
        z = bit32.band(packed, 0x3FF)
        denominator = 1023
    elseif exponent <= 10 then
        x = reader:readUInt16LE()
        y = reader:readUInt16LE()
        z = reader:readUInt16LE()
        denominator = 65535
    else
        local first = reader:readUInt32LE()
        local second = reader:readUInt32LE()
        x = bit32.rshift(first, 11)
        y = bit32.bor(bit32.lshift(bit32.band(first, 0x7FF), 10), bit32.rshift(second, 21))
        z = bit32.band(second, 0x1FFFFF)
        denominator = 2097151
    end
    if bit32.band(header, 4) ~= 0 then
        x -= denominator + 1
    end
    if bit32.band(header, 2) ~= 0 then
        y -= denominator + 1
    end
    if bit32.band(header, 1) ~= 0 then
        z -= denominator + 1
    end
    local scale = 2 ^ exponent / denominator
    return Vector3.new(x * scale, y * scale, z * scale)
end

local function readVelocity(reader, compact)
    local header = reader:readUInt8()
    if header == 0 then
        return Vector3.new()
    end
    local x, y, z, scale
    if compact then
        local second = reader:readUInt8()
        local third = reader:readUInt8()
        local exponent = signed(bit32.band(bit32.rshift(header, 2), 0x1F), 5)
        x = signed(bit32.bor(bit32.lshift(bit32.band(header, 3), 4), bit32.rshift(second, 4)), 6)
        y = signed(bit32.bor(bit32.lshift(bit32.band(second, 0xF), 2), bit32.rshift(third, 6)), 6)
        z = signed(bit32.band(third, 0x3F), 6)
        scale = 2 ^ exponent / 31
    else
        local packed = reader:readUInt32LE()
        x = signed(bit32.rshift(packed, 20), 12)
        y = signed(bit32.band(bit32.rshift(packed, 8), 0xFFF), 12)
        z = signed(bit32.bor(bit32.lshift(bit32.band(packed, 0xFF), 4), bit32.band(header, 0xF)), 12)
        scale = 2 ^ (bit32.rshift(header, 4) - 1) / 2047
    end
    return Vector3.new(x * scale, y * scale, z * scale)
end

function PhysicsCodec.Decode(reader, level)
    local header = reader:readUInt8()
    local position = if bit32.band(header, 0x80) == 0 then readTranslation(reader) else Vector3.new()
    local orientationId = bit32.band(header, 0x1F)
    local rotation
    if orientationId == 31 then
        -- Matrix3Partial: first two columns, then the first element of column three.
        local r00 = reader:readFloat32LE()
        local r10 = reader:readFloat32LE()
        local r20 = reader:readFloat32LE()
        local r01 = reader:readFloat32LE()
        local r11 = reader:readFloat32LE()
        local r21 = reader:readFloat32LE()
        local r02 = reader:readFloat32LE()
        rotation = {r00, r01, r02, r10, r11, r20 * r01 - r21 * r00, r20, r21, r11 * r00 - r10 * r01}
    elseif orientationId > 24 then
        -- Reserved compact orientation IDs use identity in 0735.
        rotation = {1, 0, 0, 0, 1, 0, 0, 0, 1}
    else
        local expanded = if orientationId == 0 then 0 else orientationIds[orientationId] + 1
        rotation = CFrame.ReadRotation(reader, expanded, true, level >= 2)
    end
    local linear = if bit32.band(header, 0x40) == 0 then readVelocity(reader, level >= 1) else Vector3.new()
    local angular = if bit32.band(header, 0x20) == 0 then readVelocity(reader, level >= 1) else Vector3.new()
    return {
        CFrame = CFrame.new(position.X, position.Y, position.Z, table.unpack(rotation, 1, 9)),
        AssemblyLinearVelocity = linear,
        AssemblyAngularVelocity = angular,
    }
end

local function vectorMaximum(value)
    if not Vector3.is(value) then
        error("[Physics] position and velocities must be Vector3")
    end
    local x, y, z = value.X, value.Y, value.Z
    if x ~= x or y ~= y or z ~= z then
        error("[Physics] vector contains NaN")
    end
    local maximum = math.max(math.abs(x), math.abs(y), math.abs(z))
    if maximum == math.huge then
        error("[Physics] vector contains infinity")
    end
    return maximum
end

-- 0735 Compressor::writeTranslation: shared exponent and signed components.
local function writeTranslation(stream, value, maximum)
    local _, exponent = math.frexp(maximum)
    exponent = math.clamp(exponent, 0, 31)
    local scale = 2 ^ exponent
    local denominator
    if exponent <= 4 then
        denominator = 1023
    elseif exponent <= 10 then
        denominator = 65535
    else
        denominator = 2097151
    end
    local x = math.round(math.clamp(value.X / scale, -1, 1) * denominator)
    local y = math.round(math.clamp(value.Y / scale, -1, 1) * denominator)
    local z = math.round(math.clamp(value.Z / scale, -1, 1) * denominator)
    local signs = (if x < 0 then 4 else 0) + (if y < 0 then 2 else 0) + (if z < 0 then 1 else 0)
    stream:writeUInt8(exponent * 8 + signs)
    if exponent <= 4 then
        stream:writeUInt32(bit32.bor(bit32.lshift(bit32.band(x, 0x3FF), 20),
            bit32.lshift(bit32.band(y, 0x3FF), 10), bit32.band(z, 0x3FF)))
    elseif exponent <= 10 then
        stream:writeUInt16(bit32.band(x, 0xFFFF))
        stream:writeUInt16(bit32.band(y, 0xFFFF))
        stream:writeUInt16(bit32.band(z, 0xFFFF))
    else
        stream:writeUInt32(bit32.bor(bit32.lshift(x, 11), bit32.band(bit32.rshift(y, 10), 0x7FF)))
        stream:writeUInt32(bit32.bor(bit32.band(bit32.lshift(y, 21), 0x7FE00000), bit32.band(z, 0x1FFFFF)))
    end
end

local function writeVelocity(stream, value, maximum)
    if maximum < 0.001 then
        stream:writeUInt8(0)
        return
    end
    local _, exponent = math.frexp(maximum)
    exponent = math.clamp(exponent, 0, 14)
    local scale = 2 ^ exponent
    local x = math.round(math.clamp(value.X / scale, -1, 1) * 2047)
    local y = math.round(math.clamp(value.Y / scale, -1, 1) * 2047)
    local z = math.round(math.clamp(value.Z / scale, -1, 1) * 2047)
    stream:writeUInt8((exponent + 1) * 16 + bit32.band(z, 0xF))
    stream:writeUInt32(bit32.bor(bit32.lshift(x, 20),
        bit32.lshift(bit32.band(y, 0xFFF), 8), bit32.band(bit32.rshift(z, 4), 0xFF)))
end

function PhysicsCodec.Encode(part)
    local transform = part.CFrame
    if not CFrame.is(transform) then
        error("[Physics] Part.CFrame must be CFrame")
    end
    local position = transform.Position
    local linear = part.AssemblyLinearVelocity
    local angular = part.AssemblyAngularVelocity
    local positionMaximum = vectorMaximum(position)
    local linearMaximum = vectorMaximum(linear)
    local angularMaximum = vectorMaximum(angular)
    -- Orientation mode 0 always uses a six-byte quaternion. Omitted vectors are zero.
    local header = (if positionMaximum == 0 then 0x80 else 0)
        + (if linearMaximum == 0 then 0x40 else 0)
        + (if angularMaximum == 0 then 0x20 else 0)
    local stream = BinaryStream.new(26)
    stream:writeUInt8(header)
    if positionMaximum ~= 0 then
        writeTranslation(stream, position, positionMaximum)
    end
    CFrame.WriteRotation(stream, transform.Rotation)
    if linearMaximum ~= 0 then
        writeVelocity(stream, linear, linearMaximum)
    end
    if angularMaximum ~= 0 then
        writeVelocity(stream, angular, angularMaximum)
    end
    return stream:getBuffer()
end

return PhysicsCodec
