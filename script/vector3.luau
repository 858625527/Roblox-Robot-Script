local Vector3 = {}

function Vector3.new(x, y, z)
    return table.freeze(setmetatable({X = x or 0, Y = y or 0, Z = z or 0}, Vector3))
end

function Vector3.is(value)
    return type(value) == "table" and getmetatable(value) == Vector3
end

function Vector3:Dot(other)
    return self.X * other.X + self.Y * other.Y + self.Z * other.Z
end

function Vector3:Cross(other)
    return Vector3.new(self.Y * other.Z - self.Z * other.Y,
        self.Z * other.X - self.X * other.Z, self.X * other.Y - self.Y * other.X)
end

function Vector3.__index(self, key)
    if key == "x" then
        return self.X
    elseif key == "y" then
        return self.Y
    elseif key == "z" then
        return self.Z
    elseif key == "Magnitude" then
        return math.sqrt(self:Dot(self))
    end
    return Vector3[key]
end

function Vector3.__add(a, b)
    return Vector3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end

function Vector3.__sub(a, b)
    return Vector3.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end

function Vector3.__mul(a, b)
    if type(a) == "number" then
        return Vector3.new(a * b.X, a * b.Y, a * b.Z)
    end
    return Vector3.new(a.X * b, a.Y * b, a.Z * b)
end

function Vector3.__tostring(self)
    return string.format("%g, %g, %g", self.X, self.Y, self.Z)
end

return Vector3
