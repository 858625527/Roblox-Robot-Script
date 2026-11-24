-- Roblox business DataBlockEncryptor (AES-128), not UDP session AES-GCM.
-- Ported from init.luau.bak; includes checksum, random padding and reverse chaining.
local Crypto = {}
local band, bxor, bor = bit32.band, bit32.bxor, bit32.bor
local shr, shl = bit32.rshift, bit32.lshift
local function le32(n)
    n = n % 4294967296
    return string.char(band(n,255), band(shr(n,8),255), band(shr(n,16),255), shr(n,24))
end

local function gfMul(a,b)
    local result = 0
    for _=1,8 do
        if band(b,1) ~= 0 then result = bxor(result,a) end
        a = bxor(band(a*2,255),if a >= 128 then 0x1B else 0)
        b = shr(b,1)
    end
    return result
end
local sbox = {}
for value=0,255 do
    local inv = 0
    if value ~= 0 then
        inv = 1
        local base,exponent = value,254
        while exponent > 0 do
            if exponent%2 == 1 then inv = gfMul(inv,base) end
            base,exponent = gfMul(base,base),math.floor(exponent/2)
        end
    end
    local function rot8(n) return band(bor(shl(inv,n),shr(inv,8-n)),255) end
    sbox[value] = bxor(inv,rot8(1),rot8(2),rot8(3),rot8(4),0x63)
end
local function aesKey(key)
    assert(#key == 16,"AES key must have 16 bytes")
    local expanded = {string.byte(key,1,16)}
    local rc = 1
    while #expanded < 176 do
        local count = #expanded
        local a,b,c,d = expanded[count-3],expanded[count-2],expanded[count-1],expanded[count]
        if count%16 == 0 then
            a,b,c,d = bxor(sbox[b],rc),sbox[c],sbox[d],sbox[a]
            rc = gfMul(rc,2)
        end
        for i,v in ipairs({a,b,c,d}) do expanded[count+i] = bxor(expanded[count+i-16],v) end
    end
    return expanded
end
local function aesBlock(input,key)
    local state = {string.byte(input,1,16)}
    local function addKey(round)
        for i=1,16 do state[i] = bxor(state[i],key[round*16+i]) end
    end
    addKey(0)
    for round=1,10 do
        local shifted = {}
        for column=0,3 do
            for row=0,3 do shifted[4*column+row+1] = sbox[state[4*((column+row)%4)+row+1]] end
        end
        state = shifted
        if round ~= 10 then
            for column=0,3 do
                local i = 4*column+1
                local a,b,c,d = state[i],state[i+1],state[i+2],state[i+3]
                local all = bxor(a,b,c,d)
                state[i] = bxor(a,all,gfMul(bxor(a,b),2))
                state[i+1] = bxor(b,all,gfMul(bxor(b,c),2))
                state[i+2] = bxor(c,all,gfMul(bxor(c,d),2))
                state[i+3] = bxor(d,all,gfMul(bxor(d,a),2))
            end
        end
        addKey(round)
    end
    return string.char(table.unpack(state))
end
function Crypto.encryptPacket(id,payload,keyBytes)
    assert(type(id) == "number" and id >= 0 and id <= 255 and id == math.floor(id), "invalid packet ID")
    assert(type(payload) == "string", "payload must be a binary string")
    assert(type(keyBytes) == "string" and #keyBytes == 16, "AES key must have 16 bytes")
    local pad = band(bit32.bnot(#payload+5),15)
    local prefix = {string.char(math.random(0,255),math.random(0,15)*16+pad)}
    for _=1,pad do table.insert(prefix,string.char(math.random(0,255))) end
    local body = table.concat(prefix)..payload
    local checksum,seed = 0,55665
    for i=1,#body do
        local x = bxor(string.byte(body,i),shr(seed,8))
        seed = (52845*(x+seed)+22719)%65536
        checksum += x
    end
    body = le32(checksum)..body
    local key,blocks = aesKey(keyBytes),{}
    local previous = aesBlock(string.sub(body,1,16),key)
    blocks[1] = previous
    for offset=#body-15,17,-16 do
        local mixed = {}
        for i=1,16 do mixed[i] = string.char(bxor(string.byte(body,offset+i-1),string.byte(previous,i))) end
        previous = aesBlock(table.concat(mixed),key)
        blocks[(offset-1)/16+1] = previous
    end
    return string.char(id)..table.concat(blocks)
end
local peerKeyParts = {}
for i=0,15 do peerKeyParts[i+1] = string.char(bxor(7*i,254)) end
local peerKey = table.concat(peerKeyParts)

--Encoding = require("encode_util")
--print(Encoding.str2hex(peerKey))
-- Returns the complete business packet, including the unencrypted 0x90 ID.
function Crypto.encryptVersionInfo(payload)
    return Crypto.encryptPacket(0x90, payload, peerKey)
end

-- Shared uint32 arithmetic and version/ticket hash primitives from init.luau.bak.
local rol = bit32.lrotate
local function u32(n)
    return n % 4294967296
end
local function read32(s, offset)
    local a, b, c, d = string.byte(s, offset, offset + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

function Crypto.mul32(a, b)
    a, b = a % 4294967296, b % 4294967296
    local lo = band(a, 65535) * band(b, 65535)
    local hi = (shr(a, 16) * band(b, 65535) + band(a, 65535) * shr(b, 16)) % 65536
    return (lo + hi * 65536) % 4294967296
end
local HASH_BITS = {
    0x455F4314,0xB108F6D2,0x3C297366,0x76EFD2BB,0xBE165929,0xDC284CB4,0x69A0FE16,0xCE19BDD9,
    0xFD1E6044,0x0B2BD610,0xC0BFA0AE,0xB1004FD3,0x79D6A004,0x78925BB3,0x0E320F15,0xDB56E1D6,
    0x685E2DC1,0xFB5F13E1,0x8B1571F0,0x1E83936A,0xDB2AAE2A,0xA49F0A74,0xD0F8ADB7,0x53D0B56E,
    0xE69C8A79,0xD6FCEEF9,0x80AC6B77,0x68A47CCF,0x92CA6C6D,0x7170E034,0x4CE64F7D,0xDB8CBB83,
}
function Crypto.versionHash(n)
    local result = 0
    for i=0,31 do
        if band(n,shl(1,i)) ~= 0 then result = bxor(result,HASH_BITS[i+1]) end
    end
    return result
end
function Crypto.xxh32(s, seed)
    seed = seed or 1
    local p1,p2,p3,p4,p5 = 2654435761,2246822519,3266489917,668265263,374761393
    local function round(v,n) return Crypto.mul32(rol(u32(v+Crypto.mul32(n,p2)),13),p1) end
    local at,h = 1,0
    if #s >= 16 then
        local a,b,c,d = u32(seed+p1+p2),u32(seed+p2),seed,u32(seed-p1)
        while at+15 <= #s do
            a,b,c,d = round(a,read32(s,at)),round(b,read32(s,at+4)),round(c,read32(s,at+8)),round(d,read32(s,at+12))
            at += 16
        end
        h = u32(rol(a,1)+rol(b,7)+rol(c,12)+rol(d,18))
    else h = u32(seed+p5) end
    h = u32(h+#s)
    while at+3 <= #s do
        h = Crypto.mul32(rol(u32(h+Crypto.mul32(read32(s,at),p3)),17),p4)
        at += 4
    end
    while at <= #s do
        h = Crypto.mul32(rol(u32(h+string.byte(s,at)*p5),11),p1)
        at += 1
    end
    h = Crypto.mul32(bxor(h,shr(h,15)),p2)
    h = Crypto.mul32(bxor(h,shr(h,13)),p3)
    return bxor(h,shr(h,16))
end

return Crypto
