
local BinaryStream = {}
BinaryStream.__index = BinaryStream

function BinaryStream.new(initialCapacity)
    local self = setmetatable({}, BinaryStream)

    self._buffer = buffer.create(initialCapacity or 256)
    self._size = 0
    self._position = 0

    return self
end

function BinaryStream:_ensure(size)
    local required = self._size + size
    local capacity = buffer.len(self._buffer)

    if required <= capacity then
        return
    end

    local newCapacity = math.max(capacity * 2, required)
    local newBuffer = buffer.create(newCapacity)

    buffer.copy(newBuffer, 0, self._buffer, 0, self._size)

    self._buffer = newBuffer
end

function BinaryStream:_write(size, writer, value)
    self:_ensure(size)
    writer(self._buffer, self._size, value)
    self._size = self._size + size
end

-- VarUInt

function BinaryStream:writeVarUInt(value)
    repeat
        local byte = value % 128
        value = math.floor(value / 128)

        if value > 0 then
            byte = byte + 128
        end

        self:_write(1, buffer.writeu8, byte)
    until value == 0
end

-- VarInt (ZigZag)

-- Exact 64-bit integers represented by low/high uint32 limbs.
-- A combined Lua number cannot hold the random 0x92 control word exactly.
function BinaryStream:writeVarUInt64(low, high)
    assert(low >= 0 and low < 4294967296 and low == math.floor(low), "invalid uint64 low limb")
    assert(high >= 0 and high < 4294967296 and high == math.floor(high), "invalid uint64 high limb")
    repeat
        local byte = bit32.band(low, 127)
        low = bit32.bor(bit32.rshift(low, 7), bit32.lshift(high, 25))
        high = bit32.rshift(high, 7)
        if low ~= 0 or high ~= 0 then
            byte += 128
        end
        self:writeUInt8(byte)
    until low == 0 and high == 0
end

function BinaryStream:writeVarInt64(low, high)
    local sign = if bit32.band(high, 0x80000000) ~= 0 then 0xFFFFFFFF else 0
    self:writeVarUInt64(
        bit32.bxor(bit32.lshift(low, 1), sign),
        bit32.bxor(bit32.bor(bit32.lshift(high, 1), bit32.rshift(low, 31)), sign))
end

function BinaryStream:writeVarInt(value)
    local encoded

    if value >= 0 then
        encoded = value * 2
    else
        encoded = -value * 2 - 1
    end

    self:writeVarUInt(encoded)
end

-- Int8 / UInt8

function BinaryStream:writeInt8(value)
    self:_write(1, buffer.writei8, value)
end

function BinaryStream:writeUInt8(value)
    self:_write(1, buffer.writeu8, value)
end

-- Little Endian

function BinaryStream:writeInt8_le(value)
    self:writeInt8(value)
end

function BinaryStream:writeUInt8_le(value)
    self:writeUInt8(value)
end

-- Int16 / UInt16

function BinaryStream:writeInt16(value)
    self:_write(2, buffer.writei16, value)
end

function BinaryStream:writeUInt16(value)
    self:_write(2, buffer.writeu16, value)
end

function BinaryStream:writeInt16_le(value)
    self:_ensure(2)
    buffer.writei16(self._buffer, self._size, value)
    self._size = self._size + 2
end

function BinaryStream:writeUInt16_le(value)
    self:_ensure(2)
    buffer.writeu16(self._buffer, self._size, value)
    self._size = self._size + 2
end

-- Int32 / UInt32

function BinaryStream:writeInt32(value)
    self:_write(4, buffer.writei32, value)
end

function BinaryStream:writeUInt32(value)
    self:_write(4, buffer.writeu32, value)
end

function BinaryStream:writeInt32_le(value)
    self:_ensure(4)
    buffer.writei32(self._buffer, self._size, value)
    self._size = self._size + 4
end

function BinaryStream:writeUInt32_le(value)
    self:_ensure(4)
    buffer.writeu32(self._buffer, self._size, value)
    self._size = self._size + 4
end

-- Float

function BinaryStream:writeFloat32(value)
    self:_write(4, buffer.writef32, value)
end

function BinaryStream:writeFloat64(value)
    self:_write(8, buffer.writef64, value)
end

-- String: VarUInt length + UTF-8 bytes

function BinaryStream:writeString(value)
    local length = #value

    self:writeVarUInt(length)

    if length == 0 then
        return
    end

    self:_ensure(length)
    buffer.writestring(self._buffer, self._size, value)
    self._size = self._size + length
end

-- Raw buffer

function BinaryStream:writeBytes(value)
    local length = buffer.len(value)

    self:_ensure(length)
    buffer.copy(self._buffer, self._size, value, 0, length)
    self._size = self._size + length
end

-- Output

function BinaryStream:getBuffer()
    local result = buffer.create(self._size)

    buffer.copy(result, 0, self._buffer, 0, self._size)

    return result
end

function BinaryStream:getSize()
    return self._size
end

function BinaryStream:clear()
    self._size = 0
    self._position = 0
end

return BinaryStream
