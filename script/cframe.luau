local Vector3 = require("vector3")
local CFrame = {}
CFrame.__index = CFrame

local normals = {
    Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, 1),
    Vector3.new(-1, 0, 0), Vector3.new(0, -1, 0), Vector3.new(0, 0, -1),
}
local rotationAxes = {{2, 3, 4}, {1, 3, 4}, {1, 2, 4}, {1, 2, 3}}
local rotationScale = math.sqrt(0.5) / 16383
local rotationWriteScale = 16383 / math.sqrt(0.5)
local gimbalThreshold = 0.99999958

function CFrame.new(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    local position
    if Vector3.is(x) then
        position = x
    else
        position = Vector3.new(x, y, z)
    end
    local rotation
    if r00 == nil then
        rotation = {1, 0, 0, 0, 1, 0, 0, 0, 1}
    else
        rotation = {r00, r01, r02, r10, r11, r12, r20, r21, r22}
    end
    return table.freeze(setmetatable({Position = position, Rotation = table.freeze(rotation)}, CFrame))
end

function CFrame.is(value)
    return type(value) == "table" and getmetatable(value) == CFrame
end

function CFrame:WithPosition(position)
    return CFrame.new(position.X, position.Y, position.Z, table.unpack(self.Rotation, 1, 9))
end

function CFrame.__mul(a, b)
    local ar = a.Rotation
    local br = b.Rotation
    local ap = a.Position
    local bp = b.Position
    return CFrame.new(
        ap.X + ar[1] * bp.X + ar[2] * bp.Y + ar[3] * bp.Z,
        ap.Y + ar[4] * bp.X + ar[5] * bp.Y + ar[6] * bp.Z,
        ap.Z + ar[7] * bp.X + ar[8] * bp.Y + ar[9] * bp.Z,
        ar[1] * br[1] + ar[2] * br[4] + ar[3] * br[7],
        ar[1] * br[2] + ar[2] * br[5] + ar[3] * br[8],
        ar[1] * br[3] + ar[2] * br[6] + ar[3] * br[9],
        ar[4] * br[1] + ar[5] * br[4] + ar[6] * br[7],
        ar[4] * br[2] + ar[5] * br[5] + ar[6] * br[8],
        ar[4] * br[3] + ar[5] * br[6] + ar[6] * br[9],
        ar[7] * br[1] + ar[8] * br[4] + ar[9] * br[7],
        ar[7] * br[2] + ar[8] * br[5] + ar[9] * br[8],
        ar[7] * br[3] + ar[8] * br[6] + ar[9] * br[9])
end

function CFrame.Angles(x, y, z)
    -- Roblox Angles uses Rx * Ry * Rz; arguments are radians.
    local sx, cx = math.sin(x), math.cos(x)
    local sy, cy = math.sin(y), math.cos(y)
    local sz, cz = math.sin(z), math.cos(z)
    return CFrame.new(0, 0, 0,
        cy * cz, -cy * sz, sy,
        cx * sz + sx * sy * cz, cx * cz - sx * sy * sz, -sx * cy,
        sx * sz - cx * sy * cz, sx * cz + cx * sy * sz, cx * cy)
end

CFrame.fromEulerAnglesXYZ = CFrame.Angles

function CFrame.fromOrientation(x, y, z)
    -- Roblox Orientation uses YXZ, with arguments in X, Y, Z order (radians).
    local sx, cx = math.sin(x), math.cos(x)
    local sy, cy = math.sin(y), math.cos(y)
    local sz, cz = math.sin(z), math.cos(z)
    return CFrame.new(0, 0, 0,
        cy * cz + sy * sx * sz, -cy * sz + sy * sx * cz, sy * cx,
        cx * sz, cx * cz, -sx,
        -sy * cz + cy * sx * sz, sy * sz + cy * sx * cz, cy * cx)
end

function CFrame:ToOrientation()
    local r = self.Rotation
    if r[6] >= gimbalThreshold then
        return -math.pi / 2, math.atan2(-r[2], r[1]), 0
    elseif r[6] <= -gimbalThreshold then
        return math.pi / 2, math.atan2(r[2], r[1]), 0
    end
    return math.asin(math.clamp(-r[6], -1, 1)), math.atan2(r[3], r[9]), math.atan2(r[4], r[5])
end

-- Compressor::writeRotation: omit the largest quaternion component, encode three signed 15-bit values.
function CFrame.WriteRotation(stream, r)
    local x, y, z, w
    local trace = r[1] + r[5] + r[9]
    if trace > 0 then
        local s = math.sqrt(trace + 1) * 2
        x = (r[8] - r[6]) / s
        y = (r[3] - r[7]) / s
        z = (r[4] - r[2]) / s
        w = s / 4
    elseif r[1] > r[5] and r[1] > r[9] then
        local s = math.sqrt(1 + r[1] - r[5] - r[9]) * 2
        x = s / 4
        y = (r[2] + r[4]) / s
        z = (r[3] + r[7]) / s
        w = (r[8] - r[6]) / s
    elseif r[5] > r[9] then
        local s = math.sqrt(1 + r[5] - r[1] - r[9]) * 2
        x = (r[2] + r[4]) / s
        y = s / 4
        z = (r[6] + r[8]) / s
        w = (r[3] - r[7]) / s
    else
        local s = math.sqrt(1 + r[9] - r[1] - r[5]) * 2
        x = (r[3] + r[7]) / s
        y = (r[6] + r[8]) / s
        z = s / 4
        w = (r[4] - r[2]) / s
    end
    local length = math.sqrt(x * x + y * y + z * z + w * w)
    if not (length > 0 and length < math.huge) then
        error("[CFrame] invalid rotation")
    end
    local q = {x / length, y / length, z / length, w / length}
    local omitted = 1
    for index = 2, 4 do
        if math.abs(q[index]) > math.abs(q[omitted]) then
            omitted = index
        end
    end
    local scale = if q[omitted] < 0 then -rotationWriteScale else rotationWriteScale
    local axes = rotationAxes[omitted]
    local a = bit32.band(math.round(q[axes[1]] * scale), 0x7FFF)
    local b = bit32.band(math.round(q[axes[2]] * scale), 0x7FFF)
    local c = bit32.band(math.round(q[axes[3]] * scale), 0x7FFF)
    stream:writeUInt16(a)
    stream:writeUInt32(bit32.bor(bit32.lshift(omitted - 1, 30), bit32.lshift(b, 15), c))
end

function CFrame.Write(stream, transform, compressed)
    local position = transform.Position
    local r = transform.Rotation
    stream:writeFloat32(position.X)
    stream:writeFloat32(position.Y)
    stream:writeFloat32(position.Z)
    for rightId, right in ipairs(normals) do
        for upId, up in ipairs(normals) do
            if right:Dot(up) ~= 0 then
                continue
            end
            local back = right:Cross(up)
            if r[1] == right.X and r[4] == right.Y and r[7] == right.Z
                and r[2] == up.X and r[5] == up.Y and r[8] == up.Z
                and r[3] == back.X and r[6] == back.Y and r[9] == back.Z then
                stream:writeUInt8((rightId - 1) * 6 + upId)
                return
            end
        end
    end
    stream:writeUInt8(0)
    if compressed then
        CFrame.WriteRotation(stream, r)
    else
        for index = 1, 9 do
            stream:writeFloat32(r[index])
        end
    end
end

function CFrame.ReadRotation(reader, orientationId, compressed, compact)
    local rotation
    if orientationId ~= 0 then
        local id = orientationId - 1
        local right = normals[math.floor(id / 6) + 1]
        local up = normals[id % 6 + 1]
        if right == nil or up == nil or right:Dot(up) ~= 0 then
            error("[CFrame] invalid orientation ID " .. orientationId)
        end
        local back = right:Cross(up)
        rotation = {right.X, up.X, back.X, right.Y, up.Y, back.Y, right.Z, up.Z, back.Z}
    elseif compressed then
        -- Full: three signed 15-bit components; compact: three signed 10-bit components.
        local a, b, c, omitted, scale, signBit, modulus
        if compact then
            local packed = reader:readUInt32LE()
            a = bit32.band(bit32.rshift(packed, 20), 0x3FF)
            b = bit32.band(bit32.rshift(packed, 10), 0x3FF)
            c = bit32.band(packed, 0x3FF)
            omitted = bit32.rshift(packed, 30) + 1
            scale = math.sqrt(0.5) / 511
            signBit = 0x200
            modulus = 0x400
        else
            local low = reader:readUInt16LE()
            local high = reader:readUInt32LE()
            a = bit32.band(low, 0x7FFF)
            b = bit32.band(bit32.rshift(high, 15), 0x7FFF)
            c = bit32.band(high, 0x7FFF)
            omitted = bit32.rshift(high, 30) + 1
            scale = rotationScale
            signBit = 0x4000
            modulus = 0x8000
        end
        if a >= signBit then
            a -= modulus
        end
        if b >= signBit then
            b -= modulus
        end
        if c >= signBit then
            c -= modulus
        end
        a *= scale
        b *= scale
        c *= scale
        local axes = rotationAxes[omitted]
        local q = {}
        q[axes[1]] = a
        q[axes[2]] = b
        q[axes[3]] = c
        q[omitted] = math.sqrt(math.max(0, 1 - a * a - b * b - c * c))
        local length = math.sqrt(q[1] * q[1] + q[2] * q[2] + q[3] * q[3] + q[4] * q[4])
        local x, y, z, w = q[1] / length, q[2] / length, q[3] / length, q[4] / length
        rotation = {
            1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w),
            2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w),
            2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y),
        }
    else
        rotation = {}
        for index = 1, 9 do
            rotation[index] = reader:readFloat32LE()
        end
    end
    return rotation
end

function CFrame.Read(reader, compressed, optional)
    local position
    local orientationId
    if optional then
        local flags = reader:readUInt8()
        if bit32.band(flags, 0x80) == 0 then
            return nil
        end
        orientationId = bit32.band(flags, 0x7F)
    else
        position = Vector3.new(reader:readFloat32LE(), reader:readFloat32LE(), reader:readFloat32LE())
        orientationId = reader:readUInt8()
    end
    local rotation = CFrame.ReadRotation(reader, orientationId, compressed, false)
    if optional then
        position = Vector3.new(reader:readFloat32LE(), reader:readFloat32LE(), reader:readFloat32LE())
    end
    return CFrame.new(position.X, position.Y, position.Z, table.unpack(rotation, 1, 9))
end

return CFrame
