
local BinaryStreamReader = {}
BinaryStreamReader.__index = BinaryStreamReader

function BinaryStreamReader.new(data)
    local self = setmetatable({}, BinaryStreamReader)

    self._buffer = data
    self._size = buffer.len(data)
    self._position = 0

    return self
end

function BinaryStreamReader:getPosition()
    return self._position
end

function BinaryStreamReader:getSize()
    return self._size
end

function BinaryStreamReader:getRemaining()
    return self._size - self._position
end

function BinaryStreamReader:seek(position)
    if position < 0 or position > self._size then
        error("BinaryStreamReader: invalid position")
    end

    self._position = position
end

function BinaryStreamReader:skip(size)
    self:seek(self._position + size)
end

function BinaryStreamReader:_check(size)
    if size < 0 or self._position + size > self._size then
        error(string.format(
            "BinaryStreamReader: buffer out of bounds (position=%d, size=%d, total=%d)",
            self._position,
            size,
            self._size
        ))
    end
end

-- VarUInt

function BinaryStreamReader:readVarUInt()
    local result = 0
    local shift = 0

    while true do
        self:_check(1)

        local byte = buffer.readu8(self._buffer, self._position)
        self._position += 1

        result += bit32.band(byte, 0x7F) * (2 ^ shift)

        if bit32.band(byte, 0x80) == 0 then
            break
        end

        shift += 7

        if shift >= 53 then
            error("BinaryStreamReader: VarUInt too large")
        end
    end

    return result
end

-- VarInt (ZigZag)

function BinaryStreamReader:readVarInt()
    local value = self:readVarUInt()

    if value % 2 == 0 then
        return value / 2
    end

    return -(value + 1) / 2
end

-- Int8 / UInt8

function BinaryStreamReader:readInt8()
    self:_check(1)

    local value = buffer.readi8(self._buffer, self._position)
    self._position += 1

    return value
end

function BinaryStreamReader:readUInt8()
    self:_check(1)

    local value = buffer.readu8(self._buffer, self._position)
    self._position += 1

    return value
end

-- Int16 / UInt16

function BinaryStreamReader:readInt16()
    self:_check(2)

    local value = buffer.readi16(self._buffer, self._position)
    self._position += 2

    return value
end

function BinaryStreamReader:readUInt16()
    self:_check(2)

    local value = buffer.readu16(self._buffer, self._position)
    self._position += 2

    return value
end

-- Int32 / UInt32

function BinaryStreamReader:readInt32()
    self:_check(4)

    local value = buffer.readi32(self._buffer, self._position)
    self._position += 4

    return value
end

function BinaryStreamReader:readUInt32()
    self:_check(4)

    local value = buffer.readu32(self._buffer, self._position)
    self._position += 4

    return value
end
-- Int16 / UInt16 LE

function BinaryStreamReader:readInt16LE()
    self:_check(2)

    local value = buffer.readi16(self._buffer, self._position)
    self._position += 2

    return value
end

function BinaryStreamReader:readUInt16LE()
    self:_check(2)

    local value = buffer.readu16(self._buffer, self._position)
    self._position += 2

    return value
end

-- Int32 / UInt32 LE

function BinaryStreamReader:readInt32LE()
    self:_check(4)

    local value = buffer.readi32(self._buffer, self._position)
    self._position += 4

    return value
end

function BinaryStreamReader:readUInt32LE()
    self:_check(4)

    local value = buffer.readu32(self._buffer, self._position)
    self._position += 4

    return value
end

-- Float LE

function BinaryStreamReader:readFloat32LE()
    self:_check(4)

    local value = buffer.readf32(self._buffer, self._position)
    self._position += 4

    return value
end

function BinaryStreamReader:readFloat64LE()
    self:_check(8)

    local value = buffer.readf64(self._buffer, self._position)
    self._position += 8

    return value
end
-- Float

function BinaryStreamReader:readFloat32()
    self:_check(4)

    local value = buffer.readf32(self._buffer, self._position)
    self._position += 4

    return value
end

function BinaryStreamReader:readFloat64()
    self:_check(8)

    local value = buffer.readf64(self._buffer, self._position)
    self._position += 8

    return value
end

-- String

function BinaryStreamReader:readString()
    local length = self:readVarUInt()

    if length == 0 then
        return ""
    end

    self:_check(length)

    local value = buffer.readstring(
        self._buffer,
        self._position,
        length
    )

    self._position += length

    return value
end

-- Raw Bytes

function BinaryStreamReader:readBytes(length)
    self:_check(length)

    local result = buffer.create(length)

    buffer.copy(
        result,
        0,
        self._buffer,
        self._position,
        length
    )

    self._position += length

    return result
end

-- Remaining Buffer

function BinaryStreamReader:readRemaining()
    return self:readBytes(self:getRemaining())
end

return BinaryStreamReader
