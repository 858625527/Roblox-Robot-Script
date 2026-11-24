
local Encoding = {}

function Encoding.buffer2hex(data: buffer): string
    local out = ""

    for i = 0, buffer.len(data) - 1 do
        out ..= ("%02x"):format(buffer.readu8(data, i))
    end

    return out
end

function Encoding.str2hex(s: string): string
    local out = table.create(#s)

    for i = 1, #s do
        out[i] = ("%02x"):format(string.byte(s, i))
    end

    return table.concat(out)
end

function Encoding.hex2buffer(hex: string): buffer
    local result = buffer.create(#hex / 2)

    for i = 1, #hex, 2 do
        buffer.writeu8(result, (i - 1) / 2, tonumber(hex:sub(i, i + 1), 16))
    end

    return result
end

function Encoding.hex2str(hex: string): string
    local out = {}

    for i = 1, #hex, 2 do
        out[#out + 1] = string.char(tonumber(hex:sub(i, i + 1), 16))
    end

    return table.concat(out)
end

return Encoding
