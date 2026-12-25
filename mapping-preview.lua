-- Dry Hammerspoon preview. The hs.midi API exposes names, not CoreMIDI UIDs.
local folder = assert(debug.getinfo(1, "S").source:match("^@(.*/)"))
local contract = dofile(folder .. "mapping-json.lua")
local preview = {}
local session

local function close(device)
    local input = device.input
    device.input = nil
    device.match = nil
    if input then input:callback(nil) end
end

function preview.stop()
    local current = session
    session = nil
    if not current then return end
    current.timer:stop()
    for _, device in pairs(current.devices) do close(device) end
end

local function bytes(kind, metadata)
    local channel = metadata and metadata.channel
    if type(channel) ~= "number" or channel % 1 ~= 0 or channel < 0 or channel > 15 then return end
    if kind == "noteOn" or kind == "noteOff" then
        return {(kind == "noteOn" and 144 or 128) + channel, metadata.note, metadata.velocity or 0}
    elseif kind == "controlChange" then
        return {176 + channel, metadata.controllerNumber, metadata.controllerValue}
    elseif kind == "pitchWheelChange" and type(metadata.pitchChange) == "number" then
        return {224 + channel, metadata.pitchChange % 128, metadata.pitchChange // 128}
    end
end

local function counts(names)
    local result = {}
    for _, name in ipairs(names) do result[name] = (result[name] or 0) + 1 end
    return result
end

local function refresh(current)
    if current ~= session then return end
    local physical, virtual = counts(hs.midi.devices()), counts(hs.midi.virtualSources())
    for name, device in pairs(current.devices) do
        local unique = physical[name] == 1 and not virtual[name]
        if device.input and (not unique or not device.input:isOnline()) then close(device) end
        if unique and not device.input then
            local ok, input = pcall(hs.midi.new, name)
            if ok and input then
                device.match = contract.compile(device.config)
                device.input = input
                local subscribed = pcall(input.callback, input, function(_, _, kind, _, metadata)
                    if session ~= current or device.input ~= input then return end
                    local event = bytes(kind, metadata)
                    if not event then return end
                    local control, phase, repeats = device.match(event)
                    if control then print(control.displayLabel or control.label, phase, control.shortcut.key, repeats) end
                end)
                if not subscribed then close(device) end
            end
        end
    end
end

function preview.start(directory)
    local devices, files = {}, {}
    for filename in hs.fs.dir(directory) do
        local uid = filename:match("^device%-(%-?%d+)%.v2%.json$")
        if uid then
            files[uid] = {filename = filename, version = 2}
        else
            uid = filename:match("^device%-(%-?%d+)%.json$")
            if uid and not files[uid] then files[uid] = {filename = filename, version = 1} end
        end
    end
    for uid, file in pairs(files) do
        local config = assert(hs.json.read(directory .. "/" .. file.filename), "Invalid mapping JSON")
        assert(config.version == file.version, "Mapping filename does not match version")
        contract.compile(config)
        assert(uid == tostring(config.uid), "Mapping filename does not match UID")
        assert(not devices[config.device], "Ambiguous device name")
        devices[config.device] = {config = config}
    end
    preview.stop()
    local current = {devices = devices}
    current.timer = hs.timer.doEvery(1, function() refresh(current) end)
    session = current
    refresh(current)
end

return preview
