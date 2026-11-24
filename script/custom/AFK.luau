print(game:GetService("ReplicatedStorage"):WaitForChild("Events"):WaitForChild("spawn"):FireServer(unpack({[1]="4"})))

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local localPlayer = Players.LocalPlayer

while localPlayer == nil do
    RunService.Heartbeat:Wait()
    localPlayer = Players.LocalPlayer
end

local function onCharacterAdded(character)
    local animationId = "rbxassetid://180435571" -- idle1
    local animationId2 = "rbxassetid://180435792" -- idle2

    local humanoid = character:WaitForChild("Humanoid")
    local animator = humanoid:WaitForChild("Animator")

    local animation = Instance.new("Animation")
    animation.AnimationId = animationId

    local animation2 = Instance.new("Animation")
    animation2.AnimationId = animationId2

    local track = animator:LoadAnimation(animation)
    local track2 = animator:LoadAnimation(animation2)

    track:Play()

    local elapsed = 0

    RunService:BindToSimulation(function(dtSim)
        elapsed = elapsed + dtSim

        if elapsed >= 3 then
            elapsed = elapsed - 3

            if math.random(1, 2) == 1 then
                track:Stop()
                track2:Play()
            end
        end
    end)
end

local connection = localPlayer.CharacterAdded:Connect(onCharacterAdded)

if localPlayer.Character then
    onCharacterAdded(localPlayer.Character)
end