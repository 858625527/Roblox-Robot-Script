local BinaryStream = require("binary_stream")

local pingIntervalMs = 500
local pendingLifetimeMs = 30000
local uint32Modulus = 4294967296
local reliableOptions = {priority = 2, reliability = 3, channel = 0, joinData = false}
local unreliableOptions = {priority = 2, reliability = 0, channel = 0, joinData = false}

if type(GetNetworkTimeMS) ~= "function" then
    error("[DataPing] GetNetworkTimeMS is missing; rebuild Program and update RobloxPlayerBeta.exe")
end

local DataPing = {}

function DataPing.Reset(connected)
    DataPing.m_connected = connected
    DataPing.m_active = false
    DataPing.m_lastSendTime = nil
    DataPing.m_lastReceiveTime = nil
    DataPing.m_lastPongTime = nil
    DataPing.m_roundTripMs = nil
    DataPing.m_pending = {}
    DataPing.m_sampleTime = nil
    DataPing.m_frames = 0
    DataPing.m_heartbeatFps = 0
    DataPing.m_sentPings = 0
    DataPing.m_sentPongs = 0
    DataPing.m_receivedPings = 0
    DataPing.m_receivedPongs = 0
    DataPing.m_sendFailures = 0
end

function DataPing.Start()
    if not DataPing.m_connected or DataPing.m_active then
        return
    end
    local now = GetNetworkTimeMS()
    DataPing.m_active = true
    DataPing.m_lastSendTime = now
    DataPing.m_sampleTime = now
    DataPing.m_frames = 0
end

function DataPing.Update()
    if not DataPing.m_active then
        return
    end
    local now = GetNetworkTimeMS()
    DataPing.m_frames += 1
    local sampleElapsed = (now - DataPing.m_sampleTime) % uint32Modulus
    if sampleElapsed >= pingIntervalMs then
        DataPing.m_heartbeatFps = DataPing.m_frames * 1000 / sampleElapsed
        DataPing.m_frames = 0
        DataPing.m_sampleTime = now
    end
    if (now - DataPing.m_lastSendTime) % uint32Modulus < pingIntervalMs then
        return
    end
    -- One send per interval, including after a long frame or queue failure.
    DataPing.m_lastSendTime = now
    for timestamp in pairs(DataPing.m_pending) do
        if (now - timestamp) % uint32Modulus >= pendingLifetimeMs then
            DataPing.m_pending[timestamp] = nil
        end
    end

    local stream = BinaryStream.new(37)
    stream:writeUInt8(0x83)
    stream:writeUInt8(0x05)
    stream:writeUInt8(0x02) -- C2S Ping; no optional security/memory/tracer fields
    stream:writeUInt32_le(now) -- timestamp low: native sendDataPing uses GetTimeMS
    stream:writeUInt32_le(0) -- timestamp high
    stream:writeUInt32_le(GetNetworkTimeMS()) -- serialization time
    stream:writeFloat32(0) -- no renderer
    stream:writeFloat32(0) -- no physics simulation
    stream:writeFloat32(DataPing.m_heartbeatFps)
    stream:writeUInt32_le(0) -- reportFlags
    stream:writeUInt32_le(0) -- native sendDataPing counter argument
    stream:writeUInt8(0) -- reliable sendMode
    stream:writeUInt8(0) -- end of Items
    if SendPacket(buffer.tostring(stream:getBuffer()), reliableOptions) then
        DataPing.m_pending[now] = true
        DataPing.m_sentPings += 1
    else
        DataPing.m_sendFailures += 1
    end
end

function DataPing.Handle(item)
    if not DataPing.m_connected then
        return
    end
    DataPing.m_lastReceiveTime = item.receivedTime
    if bit32.band(item.flags, 1) ~= 0 then
        DataPing.m_receivedPongs += 1
        DataPing.m_lastPongTime = item.receivedTime
        if item.timestamp.high == 0 and DataPing.m_pending[item.timestamp.low] then
            DataPing.m_roundTripMs = (item.receivedTime - item.timestamp.low) % uint32Modulus
            DataPing.m_pending[item.timestamp.low] = nil
        end
        return -- PingBack is a response, never acknowledge it with another PingBack.
    end

    DataPing.m_receivedPings += 1
    -- An incoming business Ping also establishes that the replication path is active.
    DataPing.Start()
    local queuedTime = GetNetworkTimeMS()
    local stream = BinaryStream.new(49)
    stream:writeUInt8(0x83)
    stream:writeUInt8(0x06)
    stream:writeUInt8(0x01) -- PingBack, with the six statistics fields
    stream:writeUInt32_le(item.timestamp.low)
    stream:writeUInt32_le(item.timestamp.high)
    stream:writeUInt32_le(item.sendTime) -- original sender's serialization time
    stream:writeUInt32_le(item.receivedTime)
    stream:writeUInt32_le(queuedTime)
    stream:writeUInt32_le(GetNetworkTimeMS()) -- local serialization time
    stream:writeInt32_le(0) -- RakNet BCS queue time unavailable
    stream:writeInt32_le(0) -- transport receive-to-application receive time unavailable
    stream:writeInt32_le(0) -- application receive-to-deserialization time unavailable
    stream:writeUInt32_le(0) -- local reportFlags, not copied from the remote
    stream:writeUInt32_le(0) -- native processDataPing counter argument
    stream:writeUInt8(item.sendMode)
    stream:writeUInt8(0) -- end of Items
    local options = reliableOptions
    if item.sendMode == 1 then
        options = unreliableOptions
    end
    if SendPacket(buffer.tostring(stream:getBuffer()), options) then
        DataPing.m_sentPongs += 1
    else
        DataPing.m_sendFailures += 1
    end
end

DataPing.Reset(false)
return DataPing
