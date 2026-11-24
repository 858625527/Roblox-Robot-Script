BinaryStream = require("binary_stream")
BinaryStreamReader = require("binary_stream_reader")
Encoding = require("encode_util")
Json = require("json")
local Crypto = require("crypto")
local DynLua = require("dynlua")
local SecurityChannel = require("security_channel")
local client = require("client")
local DataPing = require("data_ping")
local markerId = 0
-- Keep the version/channel profile together when changing client builds.
local protocolVersion = 36
local clientVersion = "2.746.1266"
local clientChannel = "production"
local platformName = "Android"
local platformPart = 0xB0E4F77A
local minBytecodeVersion = 3
local maxBytecodeVersion = 14
local synchronizedFlagCount = 51
local preferredSpawnName = ""
local ticketPlatformDetail = "?"
local analyticsJoinData = ""
local encodedVersionPrefix = "2e427f51c4dab762fe9e3471c6cfa1650841723b!"
local versionPart1 = 0x20BB2D69
local versionPart2 = 0x92A2742E
local versionEnd = 0xC58D7B58
local ticketEnd = 0xC001CAFE
local sendOptions = {priority = 2, reliability = 3, channel = 0, joinData = false}
local supportedSchemaVersion = 3
local schemaVerbose = false
local schemaMaxEntries = 0xFFFE
local dynLuaMagic = "RSB1"
local dynLuaPlainPrefix = string.char(0x52, 0x7A, 0x10, 0x4A, 0x5B, 0x32, 0x09, 0xE0)
local dynLuaXorStep = 41
local dynLuaHashSeed = 42

local band, bxor, bor = bit32.band, bit32.bxor, bit32.bor
local shr, rol = bit32.rshift, bit32.lrotate
local platformKey = Crypto.versionHash(Crypto.mul32(-654768683, platformPart))
local checksumKey1 = Crypto.versionHash(Crypto.mul32(-795181341, platformPart))
local checksumKey2 = Crypto.versionHash(Crypto.mul32(-1321341085, platformPart))
local versionKey2 = bxor(checksumKey2, bor(band(platformKey, 65535), 0x2D690000))

local Distribute = {}
local joinAttempted = false
local securityChannel = SecurityChannel.new()
local securityOptions = securityChannel:getSendOptions()

-- Used by multiple Player fields and PlaceId. Never round decimal-string IDs.
local function jsonInteger(value, name)
    if value == nil then
        return nil
    end
    if type(value) == "string" then
        assert(string.match(value, "^%d+$"), name .. " must be a decimal integer")
        local decimal = string.gsub(value, "^0+", "")
        if decimal == "" then
            decimal = "0"
        end
        assert(#decimal < 16 or (#decimal == 16 and decimal <= "9007199254740991"),
            name .. " exceeds Json numeric precision")
        value = tonumber(decimal)
    end
    assert(type(value) == "number" and value >= 0 and value <= 9007199254740991
        and value == math.floor(value), name .. " must be an exact unsigned integer")
    return value
end

local handler = {
    [0xff] = function() -- 90 -> 92 -> 8A -> 8F
        if joinAttempted then
            return
        end
        joinAttempted = true
        local info = GetJoinGameInfo()
        local caps = GetServerCapabilities()
        assert(type(info) == "table", "join-game info not ready")
        assert(type(caps) == "table" and type(caps.low) == "number", "server capabilities unavailable")
        assert(type(info.UserName) == "string" and #info.UserName > 0, "joinScript missing UserName")
        assert(type(info.ClientTicket) == "string" and #info.ClientTicket > 0, "joinScript missing ClientTicket")
        assert(type(info.SessionId) == "string" and #info.SessionId > 0, "joinScript missing SessionId")
        local userId = jsonInteger(info.UserId, "UserId")
        local placeId = jsonInteger(info.PlaceId, "PlaceId")
        assert(userId ~= nil and userId > 0, "UserId must be positive")
        assert(placeId ~= nil, "joinScript missing PlaceId")
        game.m_localUserId = {low = userId % 4294967296, high = math.floor(userId / 4294967296)}

        -- 0x90: PlayerConfigurer fields, written explicitly for easy editing.
        local player = {}
        player.UserId = userId
        player.UserName = info.UserName
        player.DisplayName = info.DisplayName
        player.DomainUserId = jsonInteger(info.DomainUserId, "DomainUserId")
        player.UserIdMode = info.UserIdMode
        player.AccountAge = info.AccountAge
        player.AgeChecked = info.AgeChecked
        player.HasVerifiedBadge = info.HasVerifiedBadge
        player.VerifiedAMP = info.VerifiedAMP
        player.MembershipType = info.MembershipType
        player.HasRobloxSubscription = info.HasRobloxSubscription
        player.SuperSafeChat = info.SuperSafeChat
        player.PrivateServerID = info.PrivateServerID
        player.PrivateServerOwnerID = jsonInteger(info.PrivateServerOwnerID, "PrivateServerOwnerID")
        player.PartyId = info.PartyId
        player.MatchmakingAttributes = info.MatchmakingAttributes
        player.ServerClaimedTime = info.ServerClaimedTime
        player.APIsecurityToken = info.APIsecurityToken
        player.RandomSeed1 = info.RandomSeed1
        player.CharacterAppearance = info.CharacterAppearance
        player.CharacterAppearanceId = jsonInteger(info.characterAppearanceId or info.CharacterAppearanceId, "CharacterAppearanceId")
        player.FollowUserId = jsonInteger(info.FollowUserId, "FollowUserId")
        player.IsTeleportedIn = if info.IsTeleportedIn == nil then false else info.IsTeleportedIn
        player.PreviousUniverseId = jsonInteger(info.PreviousUniverseId or 0, "PreviousUniverseId")
        player.GameChatType = info.GameChatType
        player.WhoCanWhisperChatWithMeInExperiences = info.WhoCanWhisperChatWithMeInExperiences
        player.TextChatRestrictionStatus = info.TextChatRestrictionStatus
        player.VoiceMutingPlatformType = info.VoiceMutingPlatformType
        player.Locale2IdRef = info.Locale2IdRef or "RBX46AB6C96EDD74AF8A8CBE0619945AACB"
        player.Locale2Info = info.Locale2Info or "32"
        player.LocaleId = info.LocaleId or info.RobloxLocale
        player.LocaleIdInternal = info.LocaleIdInternal or player.LocaleId
        player.GameJoinContext = info.GameJoinContext or "{}"
        player.RawJoinData = info.RawJoinData or ""
        player.ClientJoinData = info.ClientJoinData
        player.Rm3Tier0CadenceSeconds = info.Rm3Tier0CadenceSeconds or 0
        player.UdmuxToken = jsonInteger(info.UdmuxToken, "UdmuxToken")
        player.AgeBracket = info.AgeBracket
        player.OriginalAccountCreationTimestampMs = jsonInteger(info.OriginalAccountCreationTimestampMs, "OriginalAccountCreationTimestampMs")
        player.IsUnder13 = if info.IsUnder13 == nil then info.IsUnknownOrUnder13 else info.IsUnder13
        player.UserAgentStr = info.UserAgentStr
        player.ClientDeviceRamMegabytes = info.ClientDeviceRamMegabytes
        player.VrDevice = info.VrDevice or ""
        player.Gender = info.Gender
        player.Platform = info.Platform
        player.Os = info.Os
        player.IsOriginalUser = info.IsOriginalUser
        player.ClientRobloxVersion = info.ClientRobloxVersion or clientVersion
        player.ClientRobloxChannel = info.ClientRobloxChannel or info.ChannelName or clientChannel
        player.CountryRegionCode = info.CountryRegionCode or info.CountryCode
        player.OsPlatform = platformName
        player.OsPlatformName = platformName
        player.__joinTicket = GetJoinTicketJson()

        player.AgeBracket = "AgeUnchecked"
        player.UserAgentStr = "Mozilla/5.0 (3939MB; 1920x1080; 280x280; 1097x617; Xiaomi 2206123SC; 12) AppleWebKit/537.36 (KHTML, like Gecko)  ROBLOX Android App 2.746.1266 Tablet Hybrid()  GooglePlayStore RobloxApp/2.746.1266 (GlobalDist; GooglePlayStore)"
        player.ClientDeviceRamMegabytes = 3939
        player.TextChatRestrictionStatus = "NotRestricted"
        player.UdmuxToken = 0
        player.Locale2IdRef = player.Locale2IdRef or "RBX46AB6C96EDD74AF8A8CBE0619945AACB"
        player.Locale2Info = player.Locale2Info or "32"
        player.ClientJoinData = player.ClientJoinData or "{\"LaunchData\":\"\",\"ReferredByPlayerId\":0}"
        player.Gender = player.Gender or "Unknown"
        player.Platform = player.Platform or "Tablet"
        player.Os = player.Os or "Android"
        player.IsOriginalUser = if player.IsOriginalUser == nil then true else player.IsOriginalUser

        -- mars.txt captured these PlayerConfigurer fields when join-game did not provide them.
        -- Values from join-game remain authoritative because the dynamic rbx fields below
        -- overwrite these fallbacks whenever the response contains a matching key.
        --player.OriginalAccountCreationTimestampMs = jsonInteger(info.OriginalAccountCreationTimestampMs or 1783711530612,"OriginalAccountCreationTimestampMs")
        player["rbx16ed56c0d4e71ac58"] = info["rbx16ed56c0d4e71ac58"] or "PD7o2nxPFor27pjN+72E2GUwldVhHk4BptYnUxcBPii5znYnj+g22vd/X71r1J88HmNYNBDcrwy58GW0bYaWVuyMax6C9VRqtgEqLEQracopSROOaAQKakve/ROenTyNUxBSfyi/DNr57BBTjDwQU40pAkhVHU//myKi2bNtujiS2io9zVYgtrMRRTwkWDIDj+dE3HKKCwiwqygd1B2ssSnwh2l9mtmbJzZ3fdyRCP98owHo6MiK59w3ELH5RGbK3feiMEbQDMZUZy91OnM+Tz1Ae7vrl2HPyQ37QLbgSbEhE19fd9L/LHiqqpmpVlScBAiFQeY7jljKxUBjEqsH2VhqHGg8/NjKHYikQdPGIufPYezuPnoJ6+FeQFeUGaU2eqxQG5s="
        player["rbx1d78e46c28c578a43"] = info["rbx1d78e46c28c578a43"] or "Nyq3XERQ3ZQRlF6w3PkeFRJAjhnpoNpXhHXDXpLeY9xe5WJDfKv0cV6gbVC6KxfK1WGXPVcms8XLKP3YoMIPS6CTT2VpvHatzXc3ZkWuq+JsPJdQ3eI2oIKE24bUZGLFf71jCQXUhtqE1IbbgAMwbBwO+W1fiDnW392Eoe5vW+ZvAXVRIDHL36B6eAx/STtG6l6T8wYJmD0QSP/fWE9XPjRwePwLMhnSt6xKbQBEJa8="
        player["rbx1cc38e67897926b8c"] = info["rbx1cc38e67897926b8c"] or "ODXTdyx+dhDOPvIdHLCxg+KKY6sZope8OhlAAC8BFBJPNOq1Q/Cd8sTQRdlGiHXlNf/TUpFJc0buOod0KLgRtUGtvWwrXYg1pgMds8rHHT2S3a7ldZTM2FBowVlW0tKSe8Ff56ud0lZYwdJWWdTv+8D/Xkr9tGZcVfFL/+IBZTtyifSxZtL7mVg8906FOhEUiupi4T2jPiUSw5icHrO0c72eDeMz3GFBEqKmgpGMzynV+//Dm08leJaHARU1k5whSQ6PtRXPusGdVyD7aK6/Y5SofHB2ySVVn1iqC1/1PJQJG/8oAF35YN/CfXGisbkc6Hr7Fc8XB+RaEN/bY8+J036ggY3+KzD+yBX6k1d0HePoqO766yhLt+htztzLvs59yKcubCO/NxiD2Vy8LpTaUa82kkR+RngCoufe0LWijSM="
        player["rbx18ddca5c1204be444"] = info["rbx18ddca5c1204be444"] or "ND2U7GIsMImY95uxeNQy+SqDGe6RWQGpPfvFLw+f6bvTnmoEXeyhPdcZCW27aK/Ob5jHqs5uGvn8O2W7Dv40KYoekswcXmSmm8Py8CMN13vZ9KrO1Lpbs14w+ZVAeIdVbDcwXrJbMF6zTaIi0vJJe7u8lD/cZYDs8i99aAPz0C/tIb4Z735YqDL9rps6XVcmh0rL8V3/dnrM6eeiQZFES611+qf7ZabWV8lS9Wf6Xl7lZeNMuueeWFlqAVtIMEF3q6x92wj2xrbR+qRnWLT3Uo8tRRvSu61RWba9ZCZCIfA="

        assert(type(player.__joinTicket) == "string" and #player.__joinTicket > 0, "join-game root joinTicket missing")
        if type(player.AgeChecked) == "number" then
            assert(player.AgeChecked == math.floor(player.AgeChecked), "AgeChecked must be an integer")
            player.AgeChecked = string.format("%.0f", player.AgeChecked)
        end

        -- These names vary per session, so they cannot be fixed field assignments.
        -- Only preserve rbx + 16 hex digits supplied by this join response.
        for name, value in pairs(info) do
            if type(name) == "string" and #name == 19 and string.match(name, "^rbx%x+$") then
                assert(type(value) == "string", "generated Player field must be a string")
                player[name] = value
            end
        end

        local stream = BinaryStream.new()
        stream:writeUInt8(1)
        stream:writeUInt32_le(protocolVersion)
        if band(caps.low, 0x100000) ~= 0 then
            stream:writeUInt8(minBytecodeVersion)
            stream:writeUInt8(maxBytecodeVersion)
        elseif band(caps.low, 0x800) ~= 0 then
            stream:writeUInt8(minBytecodeVersion)
        end
        stream:writeUInt16_le(synchronizedFlagCount)
        stream:writeString("UserPlayerScriptsSAuthDirectAPIs2")
        stream:writeString("UserAbilitiesUserInterfaceH")
        stream:writeString("AnimGraphServerAuthorityPhaseSyncSkip")
        stream:writeString("RCCChannelName")
        stream:writeString("UserPlayerScriptsPlayerControlState")
        stream:writeString("CLI198718SyncVer")
        stream:writeString("UserAbilitiesUserInterfaceG")
        stream:writeString("UserPlayerScriptsImprovementA")
        stream:writeString("UserServerAuthorityDontSetAutoRotate")
        stream:writeString("CLI198718Ver")
        stream:writeString("DebugAdaptivePVCompressor")
        stream:writeString("StudioOpenWithStreaming")
        stream:writeString("UserPlayerScriptsCCLIntegrationDGA")
        stream:writeString("UserPlayerScriptsDynamicThumbstickUsesIAS")
        stream:writeString("PlayerUserStoresEffectiveId")
        stream:writeString("UserPlayerScriptsCCLIntegrationA")
        stream:writeString("UserPlayerScriptsRefactor2")
        stream:writeString("UserPlayerScriptsImprovementB")
        stream:writeString("AnimGraphServerAuthorityNodeIndices")
        stream:writeString("DebugTextChatWindowPhase3Defer")
        stream:writeString("UserPlayerScriptsRefactor3")
        stream:writeString("TextChatWindowEnabledPhase3")
        stream:writeString("AuroraDeterministicGuidNonNegativeIndex")
        stream:writeString("TerrainUndoUseCompressedChunks")
        stream:writeString("UserPlayerScriptsSAuthDirectAPIs")
        stream:writeString("UserPlayerScriptsThumbstickContext")
        stream:writeString("UserPlayerScriptsUseScriptableBindings")
        stream:writeString("UserPlayerScriptsPlayerControlState2GA")
        stream:writeString("UserPlayerScriptsImprovementD")
        stream:writeString("UserPlayerScriptsImprovementC")
        stream:writeString("UserAbilitiesUserInterfaceC")
        stream:writeString("UserPlayerScriptsCCLIntegrationG")
        stream:writeString("UserPlayerScriptsCCLIntegrationE")
        stream:writeString("UserPlayerScriptsCCLIntegrationC")
        stream:writeString("UserPlayerScriptsRefactor4")
        stream:writeString("UserPlayerScriptsClassicThumbstickUsesIAS")
        stream:writeString("UserPlayerScriptsCameraTouchUsesIAS")
        stream:writeString("UserPlayerScriptsTapToMoveUsesIAS2")
        stream:writeString("AnimGraphServerAuthorityFloatAttributes")
        stream:writeString("UserPlayerScriptsSupportTVRemoteKeycodes")
        stream:writeString("EnableTextChatHistoryReplay2")
        stream:writeString("UserPlayerScriptsCCLIntegrationF")
        stream:writeString("UserAbilitiesUserInterfaceE")
        stream:writeString("UserPlayerScriptsCCLIntegrationH")
        stream:writeString("AnimGraphValueNodes2")
        stream:writeString("TextChatWindowEnabledPhase2")
        stream:writeString("UserPlayerScriptsCCLIntegrationB")
        stream:writeString("UserPlayerScriptsRefactor1")
        stream:writeString("UserAbilitiesUserInterfaceD")
        stream:writeString("AnimGraphFixLoopedClipDoubleAdvance")
        stream:writeString("UserAbilitiesUserInterfaceF")
        
        stream:writeString(Json.encode(player))
        stream:writeUInt32_le(versionPart1)
        stream:writeUInt32_le(versionPart2)
        stream:writeUInt32_le(platformKey)
        stream:writeUInt32_le(checksumKey2)
        stream:writeUInt32_le(versionEnd)
        -- Captured runtime has the optional 9-byte extension disabled.
        local source90 = buffer.tostring(stream:getBuffer())
        --print(Encoding.str2hex(source90))
        local data90 = Crypto.encryptVersionInfo(source90)
        --print("ID_APPLICATION_CONNECTION_REQUEST")
        --print(Encoding.str2hex(data90))
        --SendPacket(#data90 <= 2000 and data90 or data90:sub(1,2000), sendOptions)
        --SendPacket(string.sub(data90, 1, #data90 - 3), sendOptions)
        --SendPacket(Encoding.hex2str(""), sendOptions)
        SendPacket(data90, sendOptions)
        
        -- 0x92: signed 64-bit control word encoded without double rounding.
        local control = math.random(0, 65535) * 65536 + math.random(0, 65535)
        stream = BinaryStream.new()
        stream:writeUInt8(0x92)
        stream:writeVarInt64(bxor(control, versionKey2), control)
        local data92 = buffer.tostring(stream:getBuffer())
        --print(Encoding.str2hex(data92))
        --SendPacket(#data92 <= 2000 and data92 or data92:sub(1,2000), sendOptions)
        --SendPacket(string.sub(data92, 1, #data92 - 3), sendOptions)
        --SendPacket(Encoding.hex2str("92eaeafd8bccca949f75"))
        SendPacket(data92, sendOptions)

        -- 0x8A: version text and ticket hash from the same runtime profile as 0x90.
        local encodedVersion = encodedVersionPrefix
        for shift = 0, 24, 8 do
            encodedVersion ..= string.format("%02x%02x%02x%02x",
                band(shr(versionPart1, shift), 255), band(shr(versionPart2, shift), 254),
                band(shr(platformKey, shift), 255), band(shr(checksumKey1, shift), 255))
        end
        encodedVersion ..= "."

        local p = platformPart
        local k = 1434170839
        local mask = band(Crypto.mul32(-17492, p), 65535)
        local hash = Crypto.mul32(if band(mask, 8) ~= 0 then p else k,
            (rol((Crypto.xxh32(info.ClientTicket) + k) % 4294967296, 25)
                - (if band(mask, 4) ~= 0 then p else k)) % 4294967296)
        hash = rol(hash, if band(mask, 16) ~= 0 then 13 else 19)
        hash = rol(bxor(if band(mask, 64) ~= 0 then p else k,
            ((if band(mask, 32) ~= 0 then p else k) - hash) % 4294967296),
            if band(mask, 128) ~= 0 then 17 else 15)
        local add = if band(mask, 256) ~= 0 then p else -p
        add += if band(mask, 512) ~= 0 then k else -k
        hash = rol((hash + add) % 4294967296, if band(mask, 1024) ~= 0 then 23 else 9)
        if band(mask, 2048) ~= 0 then
            hash = (-hash) % 4294967296
        end
        hash = (p + hash) % 4294967296
        if band(mask, 4096) ~= 0 then
            hash = (-hash) % 4294967296
        end
        hash = bxor(if band(mask, 16384) ~= 0 then p else k,
            rol((hash + k) % 4294967296, if band(mask, 8192) ~= 0 then 29 else 3))
        local v8 = Crypto.mul32(-17492, p) % 4294967296

        if v8 < 0x80000000 then
            hash = (-hash) % 4294967296
        end

        stream = BinaryStream.new()
        stream:writeVarInt64(userId % 4294967296, math.floor(userId / 4294967296))
        stream:writeString(info.ClientTicket)
        stream:writeUInt32_le(protocolVersion)
        stream:writeString(encodedVersion)
        stream:writeString(platformName)
        stream:writeString(ticketPlatformDetail)
        stream:writeVarUInt(hash)
        stream:writeVarUInt((hash - 195948557) % 4294967296)
        stream:writeString(analyticsJoinData)
        stream:writeString(info.SessionId)
        stream:writeUInt32_le(ticketEnd)

        -- Native sprintf("%d%d%d%d"): signed low32 PlaceId, then truncate/pad to 16.
        local signedPlace = placeId % 4294967296
        if signedPlace >= 2147483648 then
            signedPlace -= 4294967296
        end
        local signedPlatform = platformKey
        if signedPlatform >= 2147483648 then
            signedPlatform -= 4294967296
        end
        local signedPart1 = if versionPart1 >= 2147483648 then versionPart1 - 4294967296 else versionPart1
        local signedPart2 = if versionPart2 >= 2147483648 then versionPart2 - 4294967296 else versionPart2
        local ticketKey = string.format("%d%d%d%d", signedPlace, signedPart1, signedPlatform, signedPart2)
        ticketKey = string.sub(ticketKey .. string.rep("\0", 16), 1, 16)
        local source8A = buffer.tostring(stream:getBuffer())
        --print(Encoding.str2hex(source8A))
        local data8A = Crypto.encryptPacket(0x8A, source8A, ticketKey)
        --print(Encoding.str2hex(data8A))
        --SendPacket(#data8A <= 2000 and data8A or data8A:sub(1,2000), sendOptions)
        --SendPacket(string.sub(data8A, 1, #data8A - 3), sendOptions)
        --SendPacket(Encoding.hex2str("8a8a8a8a8a"))
        SendPacket(data8A, sendOptions)

        -- 0x8F: preferred spawn name, empty by default.
        stream = BinaryStream.new()
        stream:writeUInt8(0x8F)
        stream:writeString(preferredSpawnName)
        local data8F = buffer.tostring(stream:getBuffer())
        --print(Encoding.str2hex(data8F))
        --SendPacket(#data8F <= 2000 and data8F or data8F:sub(1,2000), sendOptions)
        --SendPacket(string.sub(data8F, 1, #data8F - 3), sendOptions)
        --SendPacket(Encoding.hex2str("8f8f8f8f8f"))
        --SendPacket(data8F, sendOptions)

        -- SecurityChannel request (0735 sendMessageReqV2, message type 72).
        -- The RakNet layer owns the reliability header; this payload starts at 0xA2.
        local dataA2 = securityChannel:buildRequest()
        --print(Encoding.str2hex(dataA2))
        SendPacket(dataA2, securityOptions)
    end,
    [0x84] = function(data)
        --print(Encoding.str2hex(data))
        local reader = BinaryStreamReader.new(buffer.fromstring(data))
        reader:skip(1)
        markerId = reader:readUInt32()

        -- 83 | MarkerItem 04 | received markerId (LE32) | end-of-items 00.
        
        
        --print(string.format("[Marker] reply queued: id=%u hex=%s", markerId, Encoding.str2hex(reply)))
    end,
    [0x97] = function(data)
        --print(Encoding.str2hex(data))
        Distribute.schema = nil
        game.m_schema = nil
        local reader = BinaryStreamReader.new(buffer.fromstring(data))
        reader:skip(1)
        local compressedSize = reader:readUInt32LE()
        local rawSize = reader:readUInt32LE()
        assert(compressedSize == reader:getRemaining(), "[Schema] compressed length does not match packet size")
        local decoded, message = DefaultZsdtDecompress(buffer.tostring(reader:readBytes(compressedSize)))
        assert(decoded ~= nil, "[Schema] decompress failed: " .. tostring(message))
        assert(#decoded == rawSize, "[Schema] decompressed length does not match header")
        reader = BinaryStreamReader.new(buffer.fromstring(decoded))

        local schema = {}
        schema.version = reader:readVarUInt()
        assert(schema.version == supportedSchemaVersion, "[Schema] unsupported version: " .. schema.version)
        schema.engineNetConfiguration = {}
        schema.engineNetConfiguration.low = reader:readUInt32LE()
        schema.engineNetConfiguration.high = reader:readUInt32LE()
        schema.enumCount = reader:readVarUInt()
        assert(schema.enumCount <= schemaMaxEntries, "[Schema] too many enum types")

        -- ID tables use the actual zero-based wire IDs; use counts, not # or ipairs.
        schema.enums = {}
        schema.classes = {}
        schema.classesByName = {}
        schema.properties = {}
        schema.events = {}
        for enumId = 0, schema.enumCount - 1 do
            local enum = {}
            enum.id = enumId
            enum.name = reader:readString()
            enum.type = reader:readUInt8()
            schema.enums[enumId] = enum
            if schemaVerbose then
                print(string.format("[Schema] enum=%d name=%s type=0x%02X", enumId, enum.name, enum.type))
            end
        end

        schema.classCount = reader:readVarUInt()
        schema.propertyCount = reader:readVarUInt()
        schema.eventCount = reader:readVarUInt()
        assert(schema.classCount <= schemaMaxEntries, "[Schema] too many classes")
        assert(schema.propertyCount <= schemaMaxEntries, "[Schema] too many properties")
        assert(schema.eventCount <= schemaMaxEntries, "[Schema] too many events")

        local propertyId = 0
        local eventId = 0
        for classId = 0, schema.classCount - 1 do
            local class = {}
            class.id = classId
            class.name = reader:readString()
            class.firstPropertyId = propertyId
            class.propertyCount = reader:readVarUInt()
            class.propertiesByName = {}
            class.eventsByName = {}
            assert(propertyId + class.propertyCount <= schema.propertyCount,
                "[Schema] property count overflow in " .. class.name)

            for _ = 1, class.propertyCount do
                local property = {}
                property.id = propertyId
                property.classId = classId
                property.name = reader:readString()
                property.type = reader:readUInt8()
                if property.type == 0x07 then
                    property.enumIndex = reader:readUInt16LE()
                    assert(property.enumIndex == 0xFFFF or property.enumIndex < schema.enumCount,
                        "[Schema] invalid enum index in " .. class.name .. "." .. property.name)
                elseif property.type == 0x3C then
                    property.netAssetTypeIndex = reader:readVarUInt()
                end
                schema.properties[propertyId] = property
                class.propertiesByName[property.name] = property
                propertyId += 1
                if schemaVerbose then
                    print(string.format("[Schema] property=0x%04X %s.%s type=0x%02X",
                        property.id, class.name, property.name, property.type))
                end
            end

            -- One field per class, after ALL properties, including classes with none.
            class.cframePropertyId = reader:readUInt16LE()
            assert(class.cframePropertyId == 0xFFFF or class.cframePropertyId < schema.propertyCount,
                "[Schema] invalid CFrame property ID in " .. class.name)
            class.firstEventId = eventId
            class.eventCount = reader:readVarUInt()
            assert(eventId + class.eventCount <= schema.eventCount,
                "[Schema] event count overflow in " .. class.name)
            for _ = 1, class.eventCount do
                local event = {}
                event.id = eventId
                event.classId = classId
                event.name = reader:readString()
                event.argumentCount = reader:readVarUInt()
                event.arguments = {}
                assert(event.argumentCount <= math.floor(reader:getRemaining() / 3),
                    "[Schema] truncated argument definitions in " .. class.name .. "." .. event.name)
                -- Argument lists are one-based. EVERY signature entry has u8 + u16LE.
                for argumentIndex = 1, event.argumentCount do
                    local argument = {}
                    argument.type = reader:readUInt8()
                    argument.enumIndex = reader:readUInt16LE()
                    assert(argument.enumIndex == 0xFFFF or argument.enumIndex < schema.enumCount,
                        "[Schema] invalid argument enum index in " .. class.name .. "." .. event.name)
                    event.arguments[argumentIndex] = argument
                    if schemaVerbose then
                        --print(string.format("[Schema] event=0x%04X argument=%d type=0x%02X enumIndex=0x%04X",
                        --    event.id, argumentIndex, argument.type, argument.enumIndex))
                    end
                end
                schema.events[eventId] = event
                class.eventsByName[event.name] = event
                eventId += 1
                if schemaVerbose then
                    --print(string.format("[Schema] event=0x%04X %s.%s arguments=%d",
                    --    event.id, class.name, event.name, event.argumentCount))
                end
            end
            schema.classes[classId] = class
            schema.classesByName[class.name] = class
            if schemaVerbose then
                --print(string.format("[Schema] class=%d %s properties=%d events=%d cframePropertyId=0x%04X",
                --    classId, class.name, class.propertyCount, class.eventCount, class.cframePropertyId))
            end
        end

        assert(propertyId == schema.propertyCount, "[Schema] total property count mismatch")
        assert(eventId == schema.eventCount, "[Schema] total event count mismatch")
        -- 0735 appends Parent after the advertised properties; it has no definition on the wire.
        local parentProperty = {}
        parentProperty.id = propertyId
        parentProperty.name = "Parent"
        parentProperty.type = 0x1C
        parentProperty.enumIndex = 0xFFFF
        schema.parentPropertyId = propertyId
        schema.properties[propertyId] = parentProperty
        schema.definitionsEndOffset = reader:getPosition()
        -- Preserve extension dictionaries for later decoding; the core tables end here.
        schema.extensionData = buffer.tostring(reader:readRemaining())
        reader = BinaryStreamReader.new(buffer.fromstring(schema.extensionData))
        -- Prefix dictionary, then fixed-string dictionary, precede the ISR table.
        for _ = 1, 2 do
            if reader:getRemaining() > 0 then
                local count = reader:readVarUInt()
                if count > reader:getRemaining() then
                    error("[Schema] truncated extension dictionary")
                end
                for _ = 1, count do
                    reader:readString()
                end
            end
        end
        if reader:getRemaining() > 0 then
            local count = reader:readUInt32LE()
            if count > schema.classCount then
                error("[Schema] too many ISR classes")
            end
            for _ = 1, count do
                local class = schema.classes[reader:readUInt32LE()]
                local propertyCount = reader:readUInt32LE()
                if class == nil or class.isrProperties ~= nil
                    or propertyCount > 0xFFFF or propertyCount > reader:getRemaining() / 4 then
                    error("[Schema] invalid ISR class definition")
                end
                class.isrProperties = {}
                class.isrPropertyIndices = {}
                for index = 1, propertyCount do
                    local property = schema.properties[reader:readUInt32LE()]
                    if property == nil then
                        error("[Schema] unknown ISR property")
                    end
                    class.isrProperties[index] = property
                    class.isrPropertyIndices[property.name] = index - 1
                end
            end
        end
        Distribute.schema = schema
        game.m_schema = schema
        --print(string.format("[Schema] tables ready: version=%d enums=%d classes=%d properties=%d events=%d unparsedExtensionBytes=%d",
        --    schema.version, schema.enumCount, schema.classCount, schema.propertyCount, schema.eventCount, #schema.extensionData))
    end,

    [0xfe] = function(data)--旧版副误删
        local reader = BinaryStreamReader.new(buffer.fromstring(data))
        reader:skip(9)
        local data = DefaultZsdtDecompress(buffer.tostring(reader:readBytes(#data-9)))
        reader = BinaryStreamReader.new(buffer.fromstring(data))
        local schemaVersion = reader:readVarUInt()
        print("schemaVersion:"..schemaVersion)

        if schemaVersion == 3 then
            reader:skip(8)
            length = reader:readVarUInt()
            print("length:"..length)

            print("=========================FUNCTIONS=========================")
            for _ = 1, length do
                print("Name:"..reader:readString())
                local Typ = reader:readUInt8()
                --print("Type:"..)
            end

            local classCount = reader:readVarUInt()
            local totalPropertyCount = reader:readVarUInt()
            local totalEventCount = reader:readVarUInt()

            print("classCount:"..classCount)
            print("totalPropertyCount:"..totalPropertyCount)
            print("totalEventCount:"..totalEventCount)

            print("=========================CLASSES=========================")
            for _ = 1, classCount do
                local className = reader:readString()
                print("className:"..className)

                local propertyCount = reader:readVarUInt()
                print("propertyCount:"..propertyCount)

                for _ = 1, propertyCount do
                    local propertyName = reader:readString()
                    print("propertyName:"..propertyName)

                    local propertyType = reader:readUInt8()
                    print("propertyType:"..propertyType)

                    if propertyType == 0x07 then
                        local enumIndex = reader:readUInt16LE()
                        print("enumIndex:"..enumIndex)
                    elseif propertyType == 0x3C then
                        local netAssetTypeIndex = reader:readVarUInt()
                        print("netAssetTypeIndex:"..netAssetTypeIndex)
                    end

                end

                local cframePropertyId = reader:readUInt16LE()
                print("cframePropertyId:"..cframePropertyId)
                eventCount = reader:readVarUInt()
                print("eventCount:"..eventCount)

                for _ = 1, eventCount do
                    local eventName = reader:readString()
                    print("eventName:"..eventName)

                    argumentCount = reader:readVarUInt()
                    print("argumentCount:"..argumentCount)

                    for _ = 1, argumentCount do
                        argumentType = reader:readUInt8()
                        print("argumentType:"..argumentType)

                        enumIndex = reader:readUInt16LE()
                        print("enumIndex:"..enumIndex)
                    end
                end
            end
        else
        end
    end,
    [0x81] = function(data)
        client.HandleGlobals(data)
        DataPing.Start()
    end,
    [0x83] = function(data)
        client.Handle(data)
        if game.m_initialDataReceived then
            local stream = BinaryStream.new()
            stream:writeUInt8(0x83)
            stream:writeUInt8(0x04)
            stream:writeUInt32_le(markerId)
            stream:writeUInt8(0x00)
            local reply = buffer.tostring(stream:getBuffer())
            SendPacket(reply, sendOptions)
        end
    end,
    [0xA1] = function(data)
        client.HandleState(data)
    end,
    [0x9b] = function(data)
        local reader = BinaryStreamReader.new(buffer.fromstring(data))
        reader:skip(1)
        local firstInput = reader:readUInt32LE()
        local challenge = reader:readUInt32LE()
        local protectedLength = reader:readUInt32LE()
        if protectedLength <= 8 or protectedLength ~= reader:getRemaining() then
            error("[DynLua] invalid protectedBytecode length")
        end
        local payload = reader:readBytes(protectedLength)
        local bytecode
        if buffer.readstring(payload, 0, 8) == dynLuaPlainPrefix then
            bytecode = buffer.readstring(payload, 8, protectedLength - 8)
        else
            local key = buffer.create(4)
            for i = 0, 3 do
                buffer.writeu8(key, i, band(bxor(buffer.readu8(payload, i), string.byte(dynLuaMagic, i + 1)) - dynLuaXorStep * i, 255))
            end
            for i = 0, protectedLength - 1 do
                local mask = band(buffer.readu8(key, band(i, 3)) + dynLuaXorStep * i, 255)
                buffer.writeu8(payload, i, bxor(buffer.readu8(payload, i), mask))
            end
            local envelope = buffer.tostring(payload)
            local expectedHash = buffer.readu32(key, 0)
            local actualHash = Crypto.xxh32(envelope, dynLuaHashSeed)
            if actualHash ~= expectedHash then
                error(string.format("[DynLua] XXH32 mismatch: expected=%08x actual=%08x", expectedHash, actualHash))
            end
            local rawSize = buffer.readu32(payload, 4)
            bytecode = string.sub(envelope, 9)
            if rawSize > 0 then
                if protectedLength < 12 or buffer.readu32(payload, 8) ~= 0xFD2FB528 then
                    error("[DynLua] missing Zstd frame header")
                end
                local message
                bytecode, message = DefaultZsdtDecompress(bytecode)
                if bytecode == nil then
                    error("[DynLua] decompress failed: " .. tostring(message))
                end
                if #bytecode ~= rawSize then
                    error(string.format("[DynLua] decompressed length mismatch: expected=%d actual=%d", rawSize, #bytecode))
                end
            end
        end
        local result = DynLua.Execute(bytecode, firstInput, challenge)
        local reply = buffer.create(9)
        buffer.writeu8(reply, 0, 0x9B)
        buffer.writeu32(reply, 1, challenge)
        buffer.writeu32(reply, 5, result)
        
        if not SendPacket(buffer.tostring(reply), sendOptions) then
            error("[DynLua] failed to queue challenge reply")
        end
        print(string.format("[DynLua] replied challenge=%08x result=%08x", challenge % 4294967296, result))
    end,
    [0x10] = function(data)
        --print(Encoding.str2hex(data))
    end,
    [0xa2] = function(data)
        --print(Encoding.str2hex(data))
    end,
    [3] = function(data)
        print("case 3")
    end,
    [0x15] = function()
        DataPing.Reset(false)
        game:Reset()
        joinAttempted = false
        Distribute.schema = nil
        securityChannel:reset()
    end,
    [0x16] = function()
        DataPing.Reset(false)
        game:Reset()
        joinAttempted = false
        Distribute.schema = nil
        securityChannel:reset()
    end,
    [0xA2] = function(data)
        local message = securityChannel:deserialize(data)
        print(string.format(
            "[SecurityChannel] received 0x%02X type=%d sequence=%u payload=%d",
            message.messageId,
            message.messageType,
            message.sequence,
            #message.payload
        ))
        if message.messageType == 72 then
            local acknowledgement = securityChannel:buildAck(message.sequence)
            SendPacket(acknowledgement, securityOptions)
        end
    end,
    [0xA3] = function(data)
        local message = securityChannel:deserialize(data)
        print(string.format(
            "[SecurityChannel] received 0x%02X type=%d sequence=%u payload=%d",
            message.messageId,
            message.messageType,
            message.sequence,
            #message.payload
        ))
        if message.messageType == 72 then
            local acknowledgement = securityChannel:buildAck(message.sequence)
            SendPacket(acknowledgement, securityOptions)
        end
    end,
    [0xA4] = function(data)
        local message = securityChannel:deserialize(data)
        print(string.format(
            "[SecurityChannel] received 0x%02X type=%d sequence=%u payload=%d",
            message.messageId,
            message.messageType,
            message.sequence,
            #message.payload
        ))
        if message.messageType == 72 then
            local acknowledgement = securityChannel:buildAck(message.sequence)
            SendPacket(acknowledgement, securityOptions)
        end
    end,
}

function Distribute.Connect()
    DataPing.Reset(true)
    game:Reset()
    Distribute.schema = nil
    --print("ID_APPLICATION_CONNECTION_REQUEST")
    pcall(handler[0xff], "")
end

function Distribute.onPacket(data)
    --print(Encoding.str2hex(data))
    if #data > 0 then
        local fn = handler[string.byte(data, 1)]
        if fn then
            local ok, message = pcall(fn, data)
            if not ok then
                print("[Join] handler failed: " .. tostring(message))
            end
        end
    end
end

return Distribute
