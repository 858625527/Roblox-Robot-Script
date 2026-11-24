local Instance = require("instance")
local AnimationTrack = require("animation_track")
local Animator = {}
Animator.__newindex = Instance.__newindex
Animator.__tostring = Instance.__tostring

function Animator.__index(self, key)
    if key == "FireServer" then
        return nil
    end
    return Animator[key] or Instance.__index(self, key)
end

function Animator.new(owner)
    local self = setmetatable(Instance.create("Animator", owner), Animator)
    self.m_tracks = {}
    return self
end

function Animator:LoadAnimation(animation)
    if not Instance.is(animation) or animation.ClassName ~= "Animation" or animation.m_destroyed then
        error("LoadAnimation requires an Animation object", 2)
    end
    if animation.AnimationId == "" then
        error("LoadAnimation requires the asset id to not be empty", 2)
    end
    if self.m_destroyed or self.m_game == nil or self.m_reference == nil
        or self.m_generation ~= self.m_game.m_generation
        or self.m_game:FindByReference(self.m_reference) ~= self then
        error("Animator is not bound to a live session", 2)
    end
    local track = AnimationTrack.new(self, animation)
    self.m_tracks[track] = true
    return track
end

function Animator:GetPlayingAnimationTracks()
    local tracks = {}
    for track in pairs(self.m_tracks) do
        if track.IsPlaying then
            table.insert(tracks, track)
        end
    end
    return tracks
end

function Animator:Destroy()
    for track in pairs(self.m_tracks) do
        -- Session teardown must not send Stop RPCs using revoked references.
        track.m_isPlaying = false
        Instance.Destroy(track)
    end
    table.clear(self.m_tracks)
    Instance.Destroy(self)
end

return Animator
