-- JSON validation and gesture matching. A new matcher starts a new session.
local json = {}

local function integer(value, low, high)
    return type(value) == "number" and value % 1 == 0 and value >= low and value <= high
end

local function array(value)
    assert(type(value) == "table", "Expected an array")
    for key in pairs(value) do assert(integer(key, 1, #value), "Invalid array index") end
    return value
end

local function nonempty(value)
    return type(value) == "string" and value:find("%S") ~= nil
end

local function input(bytes, exact)
    array(bytes)
    local status = bytes[1]
    assert(integer(status, 128, 239), "Invalid MIDI status")
    local kind = status // 16
    assert(kind == 8 or kind == 9 or kind == 11 or kind == 14, "Unsupported MIDI status")
    local width = kind == 14 and 1 or 2
    assert(#bytes == width + (exact and (kind == 14 and 2 or 1) or 0), "Invalid MIDI width")
    for i = 2, #bytes do assert(integer(bytes[i], 0, 127), "Invalid MIDI data") end
    if exact and (kind == 8 or (kind == 9 and bytes[3] == 0)) then
        return string.char(128 + status % 16, bytes[2]), 0
    end
    return string.char(table.unpack(bytes, 1, width)),
        exact and (kind == 14 and bytes[2] + bytes[3] * 128 or bytes[3]) or nil
end

local function shortcut(item)
    assert(type(item) == "table" and nonempty(item.key), "Missing shortcut")
    local seen = {}
    local allowed = {cmd = true, alt = true, ctrl = true, shift = true}
    for _, mod in ipairs(array(item.mods)) do
        assert(allowed[mod] and not seen[mod], "Invalid shortcut modifier")
        seen[mod] = true
    end
    assert(item.label == nil or type(item.label) == "string", "Invalid shortcut label")
    local mods = {}
    for mod in pairs(seen) do mods[#mods + 1] = mod end
    table.sort(mods)
    return table.concat(mods, "+") .. ":" .. item.key:lower()
end

local function checkFields(value, allowed)
    assert(type(value) == "table", "Invalid mapping object")
    for field in pairs(value) do
        assert(field ~= "condition", "Composite gesture conditions are unsupported in this release")
        assert(allowed[field], "Unsupported mapping field: " .. tostring(field))
    end
end

local function adaptV2(config)
    checkFields(config, {version = true, deviceType = true, device = true, uid = true,
        physicalControls = true, gestures = true, bindings = true})
    assert(config.deviceType == nil or config.deviceType == "midi", "Unsupported mapping device type")
    local hardware, names, ids, controls = {}, {}, {}, {}
    local types = {["Note On/Off"] = true, ["Control Change"] = true, ["Control Change Absolute"] = true,
        ["Control Change Relative"] = true, ["Pitch Bend"] = true}
    for _, item in ipairs(array(config.physicalControls)) do
        checkFields(item, {id = true, label = true, type = true})
        assert(item.type == nil or types[item.type], "Unknown MIDI control type")
        assert(nonempty(item.id) and nonempty(item.label) and not hardware[item.id] and not names[item.label],
            "Invalid or duplicate physical control")
        hardware[item.id], names[item.label] = false, true
    end
    assert(type(config.bindings) == "table", "Invalid gesture bindings")
    for _, gesture in ipairs(array(config.gestures)) do
        checkFields(gesture, {id = true, controlID = true, label = true, midi = true, legacyWhileHeld = true})
        assert(nonempty(gesture.id) and nonempty(gesture.label) and not ids[gesture.id]
            and hardware[gesture.controlID] ~= nil, "Invalid gesture reference")
        ids[gesture.id], hardware[gesture.controlID] = true, true
        local midi = gesture.midi
        checkFields(midi, {bytes = true, release = true, wrap = true, anyNoteVelocity = true})
        assert(midi.anyNoteVelocity == nil or type(midi.anyNoteVelocity) == "boolean", "Invalid note velocity mode")
        if midi.wrap then checkFields(midi.wrap, {direction = true, modulus = true, maxDelta = true}) end
        local action = config.bindings[gesture.id]
        if action ~= nil then checkFields(action, {key = true, mods = true, label = true, keyCode = true}) end
        controls[#controls + 1] = {label = gesture.id, displayLabel = gesture.label, bytes = midi.bytes,
            release = midi.release, wrap = midi.wrap, anyNoteVelocity = midi.anyNoteVelocity, whileHeld = gesture.legacyWhileHeld, shortcut = action}
    end
    for id in pairs(config.bindings) do assert(ids[id], "Binding references an unknown gesture") end
    for _, used in pairs(hardware) do assert(used, "Physical control has no gestures") end
    return {version = 1, uid = config.uid, device = config.device, controls = controls}
end

function json.compile(config)
    assert(type(config) == "table", "Invalid mapping")
    if config.version == 2 then config = adaptV2(config) end
    assert(config.version == 1, "Unsupported mapping version")
    assert(nonempty(config.device) and integer(config.uid, -2147483648, 2147483647)
        and config.uid ~= 0, "Invalid device identity")
    local exact, wraps, touch, previous, held = {}, {}, {}, {}, {}
    local labels = {}
    local function add(address, value, action)
        exact[address] = exact[address] or {}
        local existing = exact[address][value]
        assert(not existing or existing.signature == action.signature, "Conflicting MIDI input")
        exact[address][value] = existing or action
    end
    for _, control in ipairs(array(config.controls)) do
        assert(type(control) == "table" and nonempty(control.label), "Missing control label")
        assert(control.condition == nil, "Composite gesture conditions are unsupported in this release")
        assert(not labels[control.label], "Duplicate control name")
        labels[control.label] = true
        assert(control.whileHeld == nil or nonempty(control.whileHeld), "Invalid touch condition")
        if control.wrap then
            assert(not control.release and not control.whileHeld and not control.anyNoteVelocity, "Unsupported wrapped jog condition")
            local address = input(control.bytes, false)
            local wrap = control.wrap
            local max = control.bytes[1] // 16 == 14 and 16384 or 128
            assert(control.bytes[1] // 16 >= 11 and integer(wrap.modulus, 3, max)
                and integer(wrap.maxDelta, 1, (wrap.modulus - 1) // 2)
                and (wrap.direction == -1 or wrap.direction == 1), "Invalid wrapped jog")
            local signature = control.shortcut and shortcut(control.shortcut)
            local group = wraps[address] or {}
            wraps[address] = group
            local existing = group[wrap.direction]
            local other = group[-wrap.direction]
            assert(not existing or (existing.signature == signature
                and existing.wrap.modulus == wrap.modulus and existing.wrap.maxDelta == wrap.maxDelta),
                "Conflicting wrapped jog")
            assert(not other or (other.wrap.modulus == wrap.modulus
                and other.wrap.maxDelta == wrap.maxDelta), "Inconsistent wrapped jog")
            group[wrap.direction] = {signature = signature, wrap = wrap, control = control}
        else
            local address, value = input(control.bytes, true)
            assert(not control.anyNoteVelocity or address:byte() // 16 == 9, "Variable velocity requires a note press")
            local function addPress(action)
                if control.anyNoteVelocity then
                    for velocity = 1, 127 do add(address, velocity, action) end
                else
                    add(address, value, action)
                end
            end
            if control.release then
                assert(not control.whileHeld, "Invalid touch condition")
                local up, zero = input(control.release, true)
                assert(address:byte() // 16 == 9 and up:byte() + 16 == address:byte()
                    and up:byte(2) == address:byte(2), "Invalid touch release")
                assert(not touch[control.label] and control.shortcut, "Invalid touch control")
                shortcut(control.shortcut)
                touch[control.label] = true
                addPress({signature = {}, down = control.label, control = control})
                add(up, zero, {signature = {}, up = control.label, control = control})
            elseif control.shortcut then
                local signature = shortcut(control.shortcut)
                addPress({signature = signature .. "\0" .. (control.whileHeld or ""),
                    gate = control.whileHeld, control = control})
            end
        end
    end
    for address, values in pairs(exact) do
        assert(not wraps[address], "Wrapped jog overlaps exact input")
        for _, action in pairs(values) do
            assert(not action.gate or touch[action.gate], "Unknown touch control")
        end
    end

    local function reset()
        previous, held = {}, {}
    end
    return function(bytes)
        local ok, address, value = pcall(input, bytes, true)
        if not ok then return end
        local group = wraps[address]
        if group then
            local settings = (group[1] or group[-1]).wrap
            if value >= settings.modulus then return end
            local last = previous[address]
            previous[address] = value
            if last == nil then return end
            local delta = (value - last) % settings.modulus
            if delta > settings.modulus / 2 then delta = delta - settings.modulus end
            if delta == 0 or math.abs(delta) > settings.maxDelta then return end
            local control = group[delta > 0 and 1 or -1]
            if control and control.signature then return control.control, "stroke", math.abs(delta) end
            return
        end
        local action = exact[address] and exact[address][value]
        if not action then return end
        if action.down then
            if held[action.down] then return end
            held[action.down] = true
            return action.control, "down", 1
        end
        if action.up then
            if not held[action.up] then return end
            held[action.up] = nil
            return action.control, "up", 1
        end
        if not action.gate or held[action.gate] then return action.control, "stroke", 1 end
    end, reset
end

return json
