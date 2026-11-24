local Instance = require("instance")
local Enum = require("enum")

local defaultFadeTime = 0.1
local defaultWeight = 1
local defaultSpeed = 1
local playStateMask = 0x01
local weightMask = 0x02
local speedMask = 0x04
local priorityMask = 0x10
local loopingMask = 0x40
local AnimationTrack = {}
AnimationTrack.__tostring = Instance.__tostring

local function numberArgument(value, defaultValue)
    if value == nil then
        value = defaultValue
    end
    if type(value) ~= "number" then
        error("AnimationTrack expects numeric playback arguments", 3)
    end
    -- Native Play/Stop ignore non-finite parameters.
    if value ~= value or math.abs(value) > 3.4028234663852886e38 then
        return nil
    end
    return value
end

function AnimationTrack.new(animator, animation)
    local self = setmetatable(Instance.create("AnimationTrack", animator.m_game), AnimationTrack)
    self.m_animator = animator
    self.m_properties.Name = animation.Name
    self.m_properties.Animation = animation
    self.m_isPlaying = false
    self.m_speed = defaultSpeed
    self.m_weight = 0
    self.m_fadeTime = 0
    -- 0735 getters before a clip is loaded: Action, false, Length=0.
    self.m_priority = Enum.AnimationPriority.Action
    self.m_looped = false
    self.m_priorityOverridden = false
    self.m_loopedOverridden = false
    return self
end

function AnimationTrack.__index(self, key)
    if key == "IsPlaying" then
        return self.m_isPlaying and not self.m_destroyed and not self.m_animator.m_destroyed
            and self.m_generation == self.m_game.m_generation
    elseif key == "Speed" then
        return self.m_speed
    elseif key == "WeightTarget" then
        return self.m_weight
    elseif key == "Priority" then
        return self.m_priority
    elseif key == "Looped" then
        return self.m_looped
    elseif key == "Length" then
        return 0 -- No animation clip loader is installed in this client.
    end
    return AnimationTrack[key] or Instance.__index(self, key)
end

function AnimationTrack.__newindex(self, key, value)
    if key == "Looped" then
        if type(value) ~= "boolean" then
            error("AnimationTrack.Looped expects a boolean", 2)
        end
        if not self.m_loopedOverridden or self.m_looped ~= value then
            self:_Replicate(loopingMask, {looped = value})
        end
        self.m_looped = value
        self.m_loopedOverridden = true
    elseif key == "Priority" then
        if type(value) ~= "table" or value.EnumType ~= Enum.AnimationPriority
            or Enum.AnimationPriority[value.Name] ~= value then
            error("AnimationTrack.Priority expects Enum.AnimationPriority", 2)
        end
        if not self.m_priorityOverridden or self.m_priority ~= value then
            self:_Replicate(priorityMask, {priority = value})
        end
        self.m_priority = value
        self.m_priorityOverridden = true
    elseif key == "IsPlaying" or key == "Speed" or key == "WeightTarget"
        or key == "Length" or key == "Animation" then
        error("AnimationTrack." .. key .. " is read-only", 2)
    elseif key == "TimePosition" then
        error("AnimationTrack.TimePosition requires the animation clip timeline, which is not implemented", 2)
    else
        Instance.__newindex(self, key, value)
    end
end

function AnimationTrack:_Replicate(valuesUpdated, changes)
    local animator = self.m_animator
    local owner = self.m_game
    if self.m_destroyed or self.m_generation ~= owner.m_generation then
        error("AnimationTrack belongs to an inactive session", 2)
    end
    local class = owner.m_schema and owner.m_schema.classes[animator.m_classId]
    local event = class and class.eventsByName.OnCombinedUpdate
    if event == nil or event.argumentCount ~= 9
        or event.arguments[1].type ~= 0x21 or event.arguments[2].type ~= 0x09
        or event.arguments[3].type ~= 0x0B or event.arguments[4].type ~= 0x0B
        or event.arguments[5].type ~= 0x0B or event.arguments[6].type ~= 0x0B
        or event.arguments[7].type ~= 0x07 or event.arguments[8].type ~= 0x09
        or event.arguments[9].type ~= 0x0A then
        error("[Animation] unsupported Animator.OnCombinedUpdate Schema", 2)
    end
    local animationId = self.Animation.AnimationId
    if type(animationId) ~= "string" or animationId == "" then
        error("AnimationTrack requires a nonempty AnimationId", 2)
    end
    local arguments = table.pack(
        animationId,
        if changes.playState == nil then self.IsPlaying else changes.playState,
        changes.fadeTime or self.m_fadeTime,
        changes.weight or self.m_weight,
        changes.speed or self.m_speed,
        0, -- Play resets time locally; no explicit time-position update bit.
        (changes.priority or self.m_priority).Value,
        if changes.looped == nil then self.m_looped else changes.looped,
        valuesUpdated)
    if not owner:FireServer(animator, event, arguments) then
        error("[Animation] SendPacket rejected OnCombinedUpdate", 2)
    end
end

function AnimationTrack:Play(fadeTime, weight, speed)
    fadeTime = numberArgument(fadeTime, defaultFadeTime)
    weight = numberArgument(weight, defaultWeight)
    speed = numberArgument(speed, defaultSpeed)
    if fadeTime == nil or weight == nil or speed == nil then
        return
    end
    local mask = playStateMask
    if self.m_priorityOverridden then
        mask = bit32.bor(mask, priorityMask)
    end
    if self.m_loopedOverridden then
        mask = bit32.bor(mask, loopingMask)
    end
    -- onPlay consumes fadeTime/weight/speed; separate weight/speed bits are unnecessary.
    self:_Replicate(mask, {playState = true, fadeTime = fadeTime, weight = weight, speed = speed})
    self.m_fadeTime = fadeTime
    self.m_weight = weight
    self.m_speed = speed
    self.m_isPlaying = true
end

function AnimationTrack:Stop(fadeTime)
    fadeTime = numberArgument(fadeTime, defaultFadeTime)
    if fadeTime == nil or not self.IsPlaying then
        return
    end
    self:_Replicate(playStateMask, {playState = false, fadeTime = fadeTime})
    self.m_fadeTime = fadeTime
    self.m_weight = 0
    self.m_isPlaying = false
end

function AnimationTrack:AdjustWeight(weight, fadeTime)
    weight = numberArgument(weight, defaultWeight)
    fadeTime = numberArgument(fadeTime, defaultFadeTime)
    if weight == nil or fadeTime == nil or not self.IsPlaying then
        return
    end
    if weight ~= self.m_weight then
        self:_Replicate(weightMask, {weight = weight, fadeTime = fadeTime})
    end
    self.m_weight = weight
    self.m_fadeTime = fadeTime
end

function AnimationTrack:AdjustSpeed(speed)
    speed = numberArgument(speed, defaultSpeed)
    if speed == nil then
        return
    end
    if speed ~= self.m_speed then
        self:_Replicate(speedMask, {speed = speed})
    end
    self.m_speed = speed
end

function AnimationTrack:Destroy()
    if self.m_destroyed then
        return
    end
    if self.IsPlaying then
        self:Stop(0)
    end
    self.m_isPlaying = false
    self.m_animator.m_tracks[self] = nil
    Instance.Destroy(self)
end

return AnimationTrack
