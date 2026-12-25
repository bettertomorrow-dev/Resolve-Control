-- Convert an already-loaded trusted legacy table. The caller chooses where to save.
local folder = assert(debug.getinfo(1, "S").source:match("^@(.*/)"))
local contract = dofile(folder .. "mapping-json.lua")
local status = {noteOn = 144, controlChange = 176, pitchWheelChange = 224}

local function address(signal)
    local prefix = assert(status[signal.kind], "Unsupported legacy MIDI kind") + signal.channel
    if signal.kind == "pitchWheelChange" then return {prefix} end
    return {prefix, signal.number}
end

local function shortcut(pair)
    return {mods = pair[1], key = pair[2]}
end

return function(legacy, uid, name)
    local result = {version = 1, uid = uid, device = name, controls = {}}
    local function add(control)
        result.controls[#result.controls + 1] = control
    end
    local touchLabel = "Right jog touch"
    local touch = legacy.rightJogTouch
    if touch then
        add({label = touchLabel, bytes = {144 + touch.channel, touch.note, touch.velocity},
            release = {128 + touch.channel, touch.note, 0}, shortcut = {mods = {}, key = "k"}})
    end
    local names = {}
    for action in pairs(legacy.bindings) do names[#names + 1] = action end
    table.sort(names)
    for _, action in ipairs(names) do
        for index, signal in ipairs(legacy.bindings[action]) do
            local bytes = address(signal)
            bytes[#bytes + 1] = signal.value % 128
            if signal.kind == "pitchWheelChange" then bytes[#bytes + 1] = signal.value // 128 end
            local isRightJog = action == "right_jog_backward" or action == "right_jog_forward"
            assert(not isRightJog or touch, "Right jog rotation requires a touch signal")
            add({label = action .. " " .. index, bytes = bytes,
                shortcut = shortcut(legacy.shortcuts[action]), whileHeld = isRightJog and touchLabel or nil})
        end
    end
    local jog = legacy.absoluteJog
    if jog then
        for _, entry in ipairs({{"jog_left", -1}, {"jog_right", 1}}) do
            add({label = entry[1], bytes = address(jog), shortcut = shortcut(legacy.shortcuts[entry[1]]),
                wrap = {direction = jog.reverse and -entry[2] or entry[2],
                    modulus = jog.modulus, maxDelta = jog.maxDelta}})
        end
    end
    contract.compile(result)
    return result
end
