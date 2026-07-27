local function combine(...)
    local paths = { ... }
    for index, path in ipairs(paths) do
        if type(path) ~= "string" then
            error(("bad argument #%d (string expected, got %s)"):format(index, type(path)))
        end
    end
    return table.concat(paths, "/"):gsub("//+", "/")
end

fs = {
    combine = combine,
}

local installer = assert(loadfile("install.lua"))
installer("--self-test")

print("installer_spec.lua: all tests passed")
