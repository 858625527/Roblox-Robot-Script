local BinaryStreamReader = require("binary_stream_reader")
local Vector3 = require("vector3")
local FacsCodec = {}

-- RBX::symbolsFreqs: libroblox.so file offset 0x841BF8, 257 int64 values.
-- jpeg_gen_optimal_table produces these counts for lengths 1..15;
-- its canonical symbol order is exactly 0..255 (the dummy symbol is removed).
local codeCounts = {1, 0, 0, 1, 5, 5, 7, 10, 19, 16, 50, 123, 17, 1, 1}
local orientationScale = 90 / 32767

function FacsCodec.Decode(reader)
    local flags = reader:readUInt8()
    local orientation = {}
    for index = 1, 3 do
        local component = reader:readUInt8() * 256 + reader:readUInt8() -- Int16 BE
        if component >= 0x8000 then
            component -= 0x10000
        end
        orientation[index] = component * orientationScale
    end
    -- FACS has its own LOD flag: full = 50 controls, reduced = 6 controls.
    local lod = bit32.band(bit32.rshift(flags, 4), 1)
    local controlCount = if lod == 0 then 50 else 6
    local payload = reader:readBytes(reader:readUInt8())
    local controls = {}
    if bit32.band(flags, 1) == 0 then
        if buffer.len(payload) ~= controlCount then
            error("[FACS] payload length does not match the control count")
        end
        for index = 1, controlCount do
            controls[index] = buffer.readu8(payload, index - 1) / 255
        end
    else
        local packed = BinaryStreamReader.new(payload)
        local currentByte = 0
        local remainingBits = 0
        for index = 1, controlCount do
            local code = 0
            local firstCode = 0
            local firstSymbol = 0
            local value
            for length = 1, #codeCounts do
                if remainingBits == 0 then
                    currentByte = packed:readUInt8()
                    if currentByte == 0xFF and packed:readUInt8() ~= 0 then
                        error("[FACS] invalid Huffman byte escape")
                    end
                    remainingBits = 8
                end
                remainingBits -= 1
                code = code * 2 + bit32.band(bit32.rshift(currentByte, remainingBits), 1)
                local count = codeCounts[length]
                if code < firstCode + count then
                    value = firstSymbol + code - firstCode
                    break
                end
                firstSymbol += count
                firstCode = (firstCode + count) * 2
            end
            if value == nil then
                error("[FACS] invalid Huffman code")
            end
            controls[index] = value / 255
        end
        -- Native FACS consumes the requested controls; JPEG padding is not a control.
    end
    return {
        trackerMode = bit32.band(bit32.rshift(flags, 2), 3),
        headOrientation = Vector3.new(orientation[1], orientation[2], orientation[3]),
        lod = lod,
        controls = controls,
    }
end

return FacsCodec
