local BinaryStream = require("binary_stream")
local BinaryStreamReader = require("binary_stream_reader")

local band = bit32.band
local bor = bit32.bor
local bxor = bit32.bxor
local bnot = bit32.bnot
local lshift = bit32.lshift
local rshift = bit32.rshift
local lrotate = bit32.lrotate

local MESSAGE_REQUEST = 72
local MESSAGE_ACK = 98
local MESSAGE_ID_A2 = 0xA2
local SECURITY_PRIORITY = 0
local SECURITY_RELIABILITY = 3
local SECURITY_CHANNEL = 1

local SecurityChannel = {}
SecurityChannel.__index = SecurityChannel

local function rotateLeft(value, shift)
    return lrotate(value, shift % 32)
end

local function rotateRight(value, shift)
    local amount = shift % 32
    if amount == 0 then
        return band(value, 0xFFFFFFFF)
    end

    return lrotate(value, 32 - amount)
end

local function rotateByteLeft(value, shift)
    local amount = shift % 8
    value = band(value, 0xFF)
    if amount == 0 then
        return value
    end

    return band(bor(lshift(value, amount), rshift(value, 8 - amount)), 0xFF)
end

local function rotateByteRight(value, shift)
    local amount = shift % 8
    value = band(value, 0xFF)
    if amount == 0 then
        return value
    end

    return band(bor(rshift(value, amount), lshift(value, 8 - amount)), 0xFF)
end

local function randomWord()
    local high = math.random(0, 65535)
    local low = math.random(0, 65535)
    return high * 65536 + low
end

local function makeSeed()
    local random1 = randomWord() % 0x85
    local random2 = randomWord() % 0x85
    local random3 = randomWord() % 0x85
    local random4 = randomWord() % 0x85
    local highWord = 0x7A00 + random1 * 256
    local middleByte = random2 + 122
    local lowWord = 0x7A00 + random3 * 256
    local lowByte = random4 + 122
    local seed = bor(lshift(bor(highWord, middleByte), 16), lowByte)
    seed = bor(seed, lowWord)
    return seed, lowByte
end

local function copyPayload(payload)
    if payload == nil then
        return buffer.create(0)
    end

    if type(payload) == "buffer" then
        return payload
    end

    assert(type(payload) == "string", "SecurityChannel payload must be a string or buffer")
    local result = buffer.create(#payload)
    if #payload > 0 then
        buffer.writestring(result, 0, payload)
    end
    return result
end

function SecurityChannel.new()
    local self = setmetatable({}, SecurityChannel)
    self.m_sequence = 1
    self.m_sequenceOffset = 7
    self.m_stats0 = 0
    self.m_stats1 = 0
    self.m_stats2 = 0
    self.m_stats3 = 0
    self.m_stats4 = 0
    self.m_stats5 = 0
    self.m_stats6 = 0
    self.m_lastMessageType = nil
    self.m_lastSequence = nil
    self.m_lastPayload = nil
    return self
end

function SecurityChannel:getSendOptions()
    return {
        priority = SECURITY_PRIORITY,
        reliability = SECURITY_RELIABILITY,
        channel = SECURITY_CHANNEL,
    }
end

function SecurityChannel:reset()
    self.m_sequence = 1
    self.m_stats0 = 0
    self.m_stats1 = 0
    self.m_stats2 = 0
    self.m_stats3 = 0
    self.m_stats4 = 0
    self.m_stats5 = 0
    self.m_stats6 = 0
    self.m_lastMessageType = nil
    self.m_lastSequence = nil
    self.m_lastPayload = nil
end

function SecurityChannel:_buildMessage(messageType, sequence, payload)
    local messageId = MESSAGE_ID_A2
    local seed, markerSeed = makeSeed()
    local rotatedSequence = rotateLeft(sequence, messageId + 21)
    local encodedFirst = bnot(rotateLeft(bxor(rotateLeft(seed, 21), 1), 23))
    local encodedSecond = bnot(rotateLeft(seed, messageId + 11))
    local encodedType = bnot(rotateByteLeft(messageType, messageId + 1))
    local encodedSequence = bnot(rotateRight(sequence, messageId + 9))

    local stats0 = self.m_stats0
    local stats1 = self.m_stats1
    local stats2 = self.m_stats2
    local stats3 = self.m_stats3
    local stats4 = self.m_stats4
    local stats5 = self.m_stats5
    local stats6 = self.m_stats6

    local encodedStats0 = rotateRight(bxor(stats0, rotateLeft(seed, messageId + 20)), messageId + 8)
    local encodedStats1 = rotateRight(bxor(rotateLeft(seed, messageId + 21), stats1), messageId + 9)
    local encodedStats2 = rotateRight(bxor(stats2, rotateLeft(seed, messageId + 22)), messageId + 10)
    local encodedStats3 = rotateRight(bxor(stats3, rotateLeft(seed, messageId + 23)), messageId + 11)
    local encodedStats4 = rotateRight(bxor(stats4, rotateLeft(seed, messageId + 24)), messageId + 12)
    local encodedStats5 = rotateRight(bxor(stats5, rotateLeft(seed, messageId + 25)), messageId + 13)
    local encodedStats6 = rotateRight(bxor(stats6, rotateLeft(seed, messageId + 26)), messageId + 14)

    local stream = BinaryStream.new()
    stream:writeUInt8(messageId)
    stream:writeUInt32_le(encodedFirst)
    stream:writeUInt32_le(encodedSecond)
    stream:writeUInt8(encodedType)
    stream:writeUInt32_le(encodedSequence)

    if messageType == MESSAGE_REQUEST then
        local marker = (markerSeed + 122 * math.floor(seed / 0x86) + 121) % 256
        local payloadBuffer = copyPayload(payload)
        local payloadLength = buffer.len(payloadBuffer)
        local encodedLength1 = bnot(rotateLeft(bxor(payloadLength, seed), messageId + 101))
        local encodedLength2 = bnot(rotateRight(bxor(payloadLength, rotatedSequence), messageId + 101))

        stream:writeUInt8(marker)
        stream:writeUInt32_le(bnot(encodedStats0))
        stream:writeUInt32_le(bnot(encodedStats1))
        stream:writeUInt32_le(bnot(encodedStats2))
        stream:writeUInt32_le(bnot(encodedStats3))
        stream:writeUInt32_le(bnot(encodedStats4))
        stream:writeUInt32_le(bnot(encodedStats5))
        stream:writeUInt32_le(bnot(encodedStats6))
        stream:writeUInt32_le(encodedLength1)
        stream:writeUInt32_le(encodedLength2)
        stream:writeBytes(payloadBuffer)
    end

    return buffer.tostring(stream:getBuffer())
end

function SecurityChannel:buildRequest(payload)
    local sequence = self.m_sequence
    local result = self:_buildMessage(MESSAGE_REQUEST, sequence, payload)
    self.m_sequence = (self.m_sequence + 1) % 4294967296
    return result
end

function SecurityChannel:buildAck(sequence)
    return self:_buildMessage(MESSAGE_ACK, sequence, nil)
end

function SecurityChannel:deserialize(data)
    assert(type(data) == "string", "SecurityChannel data must be a string")
    assert(#data > 0, "SecurityChannel data is empty")

    local source = buffer.create(#data)
    buffer.writestring(source, 0, data)
    local reader = BinaryStreamReader.new(source)
    local messageId = reader:readUInt8()
    local ignored = 0
    local encodedSeed = 0
    local encodedType = 0
    local encodedSequence = 0

    if messageId == 0xA3 then
        encodedType = reader:readUInt8()
        ignored = reader:readUInt32()
        encodedSeed = reader:readUInt32()
        encodedSequence = reader:readUInt32()
    elseif messageId == 0xA2 then
        ignored = reader:readUInt32()
        encodedSeed = reader:readUInt32()
        encodedType = reader:readUInt8()
        encodedSequence = reader:readUInt32()
    elseif messageId == 0xA4 then
        encodedType = reader:readUInt8()
        encodedSequence = reader:readUInt32()
        ignored = reader:readUInt32()
        encodedSeed = reader:readUInt32()
    else
        error(string.format("unsupported SecurityChannel message id 0x%02X", messageId))
    end

    local seed = rotateRight(bnot(encodedSeed), messageId + 11)
    local messageType = rotateByteRight(bnot(encodedType), messageId + 1)
    local sequence = rotateLeft(bnot(encodedSequence), messageId + 9)
    local result = {}
    result.messageId = messageId
    result.messageType = messageType
    result.sequence = sequence
    result.valid = true
    result.payload = ""
    result.stats = nil
    result.ignored = ignored

    if messageType == MESSAGE_ACK then
        self.m_lastMessageType = messageType
        self.m_lastSequence = sequence
        self.m_lastPayload = ""
        return result
    end

    if messageType ~= MESSAGE_REQUEST then
        error(string.format("unsupported SecurityChannel message type %d", messageType))
    end

    local marker = reader:readUInt8()
    local expectedMarker = (seed % 0x86) + 121
    if marker ~= expectedMarker then
        error(string.format("SecurityChannel marker mismatch (got=%d expected=%d)", marker, expectedMarker))
    end

    local encodedStats0 = reader:readUInt32()
    local encodedStats1 = reader:readUInt32()
    local encodedStats2 = reader:readUInt32()
    local encodedStats3 = reader:readUInt32()
    local encodedStats4 = reader:readUInt32()
    local encodedStats5 = reader:readUInt32()
    local encodedStats6 = reader:readUInt32()
    local stats0 = bxor(rotateLeft(bnot(encodedStats0), messageId + 8), rotateLeft(seed, messageId + 20))
    local stats1 = bxor(rotateLeft(bnot(encodedStats1), messageId + 9), rotateLeft(seed, messageId + 21))
    local stats2 = bxor(rotateLeft(bnot(encodedStats2), messageId + 10), rotateLeft(seed, messageId + 22))
    local stats3 = bxor(rotateLeft(bnot(encodedStats3), messageId + 11), rotateLeft(seed, messageId + 23))
    local stats4 = bxor(rotateLeft(bnot(encodedStats4), messageId + 12), rotateLeft(seed, messageId + 24))
    local stats5 = bxor(rotateLeft(bnot(encodedStats5), messageId + 13), rotateLeft(seed, messageId + 25))
    local stats6 = bxor(rotateLeft(bnot(encodedStats6), messageId + 14), rotateLeft(seed, messageId + 26))
    local encodedLength1 = reader:readUInt32()
    local encodedLength2 = reader:readUInt32()
    local firstLength = rotateRight(bnot(encodedLength1), messageId + 101)
    local payloadLength = bxor(seed, firstLength)
    local secondLength = bxor(rotateLeft(bnot(encodedLength2), messageId + 101), rotateLeft(seed, messageId + 21))
    if payloadLength ~= secondLength then
        error("SecurityChannel payload checksum mismatch")
    end
    if payloadLength >= 0x1000001 then
        error("SecurityChannel payload is too large")
    end
    if reader:getRemaining() < payloadLength then
        error("SecurityChannel payload is truncated")
    end

    local payloadBuffer = reader:readBytes(payloadLength)
    local payload = buffer.tostring(payloadBuffer)
    self.m_stats0 = stats0
    self.m_stats1 = stats1
    self.m_stats2 = stats2
    self.m_stats3 = stats3
    self.m_stats4 = stats4
    self.m_stats5 = stats5
    self.m_stats6 = stats6
    self.m_lastMessageType = messageType
    self.m_lastSequence = sequence
    self.m_lastPayload = payload
    result.payload = payload
    result.stats = {
        stats0 = stats0,
        stats1 = stats1,
        stats2 = stats2,
        stats3 = stats3,
        stats4 = stats4,
        stats5 = stats5,
        stats6 = stats6,
    }
    return result
end

return SecurityChannel
