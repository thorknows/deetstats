-- DeetStats: on item tooltips, shows what each "+X Stat" line actually gives you,
-- in pink. Default view: a bordered box of totals inside the tooltip. Shift: values under each stat line.
-- Talent / passive % bonuses and stat conversions (e.g. Mental Dexterity: Intellect -> Attack Power)
-- are read from your learned talents' and passive spells' tooltip text, so they follow the game's real numbers.

local DS = {}
_G.DeetStats = DS

local HEADER = "|cff33ff99DeetStats|r"
local PINK = { 1, 0.5, 0.78 }   -- our colour, so it can't be confused with the game's green item text

---------------------------------------------------------------------------
-- Class data (vanilla-style base formulas)
---------------------------------------------------------------------------
local AP_PER_STR = { WARRIOR = 2, PALADIN = 2, SHAMAN = 2, DRUID = 2,
                     ROGUE = 1, HUNTER = 1, MAGE = 1, PRIEST = 1, WARLOCK = 1 }
local AP_PER_AGI = { ROGUE = 1, HUNTER = 1 }
local RAP_PER_AGI = { HUNTER = 2, WARRIOR = 1, ROGUE = 1 }
local AGI_PER_CRIT = { ROGUE = 29, HUNTER = 53 }             -- default 20 (level 60)
local AGI_PER_DODGE = { ROGUE = 14.5, HUNTER = 26.5 }        -- default 20 (level 60)
local INT_PER_SPELLCRIT = { PALADIN = 54, SHAMAN = 59.5, MAGE = 59.5, PRIEST = 59.2,
                            WARLOCK = 60.6, DRUID = 60 }
local SHIELD_CLASSES = { WARRIOR = true, PALADIN = true, SHAMAN = true }
local MANA_CLASSES = { PALADIN = true, HUNTER = true, PRIEST = true, SHAMAN = true,
                       MAGE = true, WARLOCK = true, DRUID = true }
local MANA_TICK_PER_SPI = { PRIEST = 1/4, MAGE = 1/4 }       -- default 1/5, per 2 sec tick
local HP_TICK_PER_SPI = { WARRIOR = 0.8, ROGUE = 0.5, HUNTER = 0.25, PALADIN = 0.25,
                          SHAMAN = 0.11, DRUID = 0.09, PRIEST = 0.1, MAGE = 0.1, WARLOCK = 0.07 }

local STAT_INDEX = { strength = 1, agility = 2, stamina = 3, intellect = 4, spirit = 5 }
local STAT_LABEL = { "Strength", "Agility", "Stamina", "Intellect", "Spirit" }

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
local function fmt(n, dec)
    dec = dec or 0
    local s = string.format("%." .. dec .. "f", n)
    if dec > 0 then s = s:gsub("0+$", ""):gsub("%.$", "") end
    return s
end

local function signed(n, dec)
    local s = fmt(n, dec)
    if n >= 0 then s = "+" .. s end
    return s
end

-- whole numbers stay whole, otherwise one decimal
local function smart(n)
    if math.abs(n - math.floor(n + 0.5)) < 0.05 then return signed(math.floor(n + 0.5), 0) end
    return signed(n, 1)
end

local function StripCodes(s)
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

local function GetDruidForm()
    if select(2, UnitClass("player")) ~= "DRUID" then return nil end
    if GetShapeshiftFormID then
        local id = GetShapeshiftFormID()
        if id == 1 then return "cat" end
        if id == 5 or id == 8 then return "bear" end
    end
    return nil
end

---------------------------------------------------------------------------
-- Reading talent / passive tooltips to find % bonuses and conversions
---------------------------------------------------------------------------
local scan = CreateFrame("GameTooltip", "DeetStatsScanTip", nil, "GameTooltipTemplate")

local function ScanTooltip(method, ...)
    if not scan[method] then return nil end
    scan:SetOwner(WorldFrame, "ANCHOR_NONE")
    scan:ClearLines()
    if not pcall(scan[method], scan, ...) then return nil end
    local name, lines = nil, {}
    for i = 1, scan:NumLines() do
        local fs = _G["DeetStatsScanTipTextLeft" .. i]
        local t = fs and fs:GetText()
        if t then
            t = StripCodes(t)
            if i == 1 then name = t end
            table.insert(lines, t)
        end
    end
    scan:Hide()
    if not name then return nil end
    return name, table.concat(lines, "\n")
end

local ALLOWED_OBJ = { total = true, maximum = true, max = true, ["and"] = true, all = true,
                      stats = true, attributes = true, health = true, mana = true,
                      strength = true, agility = true, stamina = true, intellect = true, spirit = true }

-- objects: e.g. "total stamina", "strength and stamina", "maximum health"
local function ObjectsToKeys(objects)
    objects = objects:gsub("^your ", ""):gsub(",", " ")
    local keys = {}
    for word in objects:gmatch("%a+") do
        if not ALLOWED_OBJ[word] then return nil end
        if STAT_INDEX[word] then table.insert(keys, STAT_INDEX[word])
        elseif word == "health" then table.insert(keys, "health")
        elseif word == "mana" then table.insert(keys, "mana")
        elseif word == "stats" or word == "attributes" then
            for s = 1, 5 do table.insert(keys, s) end
        end
    end
    return #keys > 0 and keys or nil
end

local TARGET_LABEL = { ap = "Attack Power", rap = "Ranged Attack Power",
                       sp = "Magic Damage", armor = "Armor" }

-- Which stat-like things does this text name as the *receiving* side of a conversion?
local function ConversionTargets(before)
    local t = {}
    if before:find("melee and ranged attack power") then
        t[#t + 1] = "ap"; t[#t + 1] = "rap"
    elseif before:find("ranged attack power") then
        t[#t + 1] = "rap"
    elseif before:find("attack power") then
        t[#t + 1] = "ap"
    end
    if before:find("spell power") or before:find("spell damage") or before:find("healing") then
        t[#t + 1] = "sp"
    end
    if #t == 0 and before:find("armor") then t[#t + 1] = "armor" end
    return t
end

-- Parses one tooltip text; calls addMod(key, pct, source) / addConv(srcStat, target, pct, source)
local function ParseEffects(source, text, addMod, addConv)
    text = text:lower()
    local cut = text:find("next rank")
    if cut then text = text:sub(1, cut - 1) end

    for sentence in text:gmatch("[^%.\n]+") do
        local conditional = sentence:find("while ") or sentence:find(" form") or sentence:find("chance")
            or sentence:find("for %d+ sec") or sentence:find("party") or sentence:find("raid")
            or sentence:find(" pet") or sentence:find("nearby") or sentence:find("allies")
            or sentence:find("after ") or sentence:find("when ")
        if not conditional then
            -- conversions: "... attack power by 100% of your intellect",
            -- "attack power equal to 100% of your total intellect", "... 100% of intellect"
            local converted = false
            local pos = 1
            while true do
                local s, e, pct, rest = sentence:find("([%d%.]+)%%%s+of%s+([%a ]+)", pos)
                if not s then break end
                pos = e + 1
                rest = rest:gsub("^your ", ""):gsub("^total ", "")
                local idx = STAT_INDEX[rest:match("^(%a+)") or ""]
                if idx then
                    for _, tgt in ipairs(ConversionTargets(sentence:sub(1, s - 1))) do
                        addConv(idx, tgt, tonumber(pct), source)
                        converted = true
                    end
                end
            end

            if not converted and not sentence:find("of your") then
                for clause in (sentence .. " but "):gmatch("(.-) but ") do
                    -- active voice: "increases your total stamina by 3%"
                    local verb, objects, pct = clause:match("(%a+) your (.-) by ([%d%.]+)%%")
                    local sign
                    if verb then
                        if verb:find("^increas") or verb:find("^rais") then sign = 1
                        elseif verb:find("^reduc") or verb:find("^decreas") or verb:find("^lower") then sign = -1 end
                    else
                        -- passive voice: "total health increased by 5%"
                        objects, pct = clause:match("^%s*(.-) increased by ([%d%.]+)%%")
                        if objects then sign = 1 end
                        if not objects then
                            objects, pct = clause:match("^%s*(.-) reduced by ([%d%.]+)%%")
                            if objects then sign = -1 end
                        end
                    end
                    if sign and objects then
                        local keys = ObjectsToKeys(objects)
                        if keys then
                            for _, k in ipairs(keys) do addMod(k, sign * tonumber(pct), source) end
                        end
                    end
                end
            end
        end
    end
end

local function GetPassiveSpellIDs()
    local ids = {}
    pcall(function()
        if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and Enum and Enum.SpellBookSpellBank then
            for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
                local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
                if info then
                    for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                        local item = C_SpellBook.GetSpellBookItemInfo(i, Enum.SpellBookSpellBank.Player)
                        if item and item.spellID and item.isPassive then table.insert(ids, item.spellID) end
                    end
                end
            end
        elseif GetNumSpellTabs then
            for t = 1, GetNumSpellTabs() do
                local _, _, offset, num = GetSpellTabInfo(t)
                for i = offset + 1, offset + num do
                    local _, id = GetSpellBookItemInfo(i, BOOKTYPE_SPELL or "spell")
                    if id and IsPassiveSpell and IsPassiveSpell(i, BOOKTYPE_SPELL or "spell") then
                        table.insert(ids, id)
                    end
                end
            end
        end
    end)
    return ids
end

-- Returns name, rank for a talent, coping with different client API shapes
local function TalentNameRank(tab, i)
    local r = { pcall(GetTalentInfo, tab, i) }
    if not r[1] then return nil end
    local name, rank = r[2], r[6]
    if type(name) == "table" then
        rank = name.rank or name.currentRank
        name = name.name
    end
    return name, rank
end

-- Cached permanent modifiers (talents + passives). Rebuilt when talents/spells change.
local permanent
local function BuildPermanent()
    permanent = { mods = {}, convs = {}, log = {}, talents = 0, passives = 0 }
    local seen = {}
    local function addMod(key, pct, source)
        table.insert(permanent.mods, { key = key, pct = pct, source = source })
    end
    local function addConv(src, tgt, pct, source)
        table.insert(permanent.convs, { src = src, tgt = tgt, pct = pct, source = source })
    end
    local function handle(kind, name, text, key)
        key = key or name
        if name and text and not seen[key] then
            seen[key] = true
            seen[name] = true   -- so a talent that also shows up as a spellbook passive isn't counted twice
            table.insert(permanent.log, { kind = kind, name = name, text = text })
            ParseEffects(name, text, addMod, addConv)
        end
    end

    if GetNumTalentTabs and GetNumTalents then
        for tab = 1, (GetNumTalentTabs() or 0) do
            for i = 1, (GetNumTalents(tab) or 0) do
                local name, rank = TalentNameRank(tab, i)
                if name then
                    local _, text = ScanTooltip("SetTalent", tab, i)
                    if text and not rank then
                        -- rank unknown from the API: read "Rank x/y" from the tooltip
                        rank = tonumber(text:match("[Rr]ank (%d+)/%d+"))
                    end
                    if rank and rank > 0 then
                        permanent.talents = permanent.talents + 1
                        handle("talent", name, text)
                    end
                end
            end
        end
    end
    -- Modern talent system (C_ClassTalents / C_Traits), used by WoW Forever
    if C_Traits and C_ClassTalents and C_ClassTalents.GetActiveConfigID then
        pcall(function()
            local configID = C_ClassTalents.GetActiveConfigID()
            if not configID then return end
            local config = C_Traits.GetConfigInfo(configID)
            if not config or not config.treeIDs then return end
            for _, treeID in ipairs(config.treeIDs) do
                for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID) or {}) do
                    local node = C_Traits.GetNodeInfo(configID, nodeID)
                    local rank = node and (node.activeRank or node.currentRank or node.ranksPurchased) or 0
                    local entryID = node and node.activeEntry and node.activeEntry.entryID
                    if rank > 0 and entryID then
                        local entry = C_Traits.GetEntryInfo(configID, entryID)
                        local def = entry and entry.definitionID and C_Traits.GetDefinitionInfo(entry.definitionID)
                        local spellID = def and (def.overriddenSpellID or def.spellID)
                        local name, text
                        -- SetTraitEntry shows the tooltip for the rank you actually have
                        if scan.SetTraitEntry then
                            name, text = ScanTooltip("SetTraitEntry", entryID, rank)
                        end
                        if not text and spellID then
                            name, text = ScanTooltip("SetSpellByID", spellID)
                        end
                        if not text and spellID and C_Spell and C_Spell.GetSpellDescription then
                            text = C_Spell.GetSpellDescription(spellID)
                            name = C_Spell.GetSpellName and C_Spell.GetSpellName(spellID) or tostring(spellID)
                        end
                        -- the tooltip's first line is "Passive"/"Instant", not the name: ask the spell API
                        local spellName
                        if spellID then
                            if C_Spell and C_Spell.GetSpellName then spellName = C_Spell.GetSpellName(spellID)
                            elseif GetSpellInfo then spellName = GetSpellInfo(spellID) end
                        end
                        name = (def and def.overrideName) or spellName or ("Talent " .. tostring(entryID))
                        if text then
                            permanent.talents = permanent.talents + 1
                            handle("talent", name, text, "entry" .. tostring(entryID))
                        end
                    end
                end
            end
        end)
    end

    for _, id in ipairs(GetPassiveSpellIDs()) do
        local name, text = ScanTooltip("SetSpellByID", id)
        if name then permanent.passives = permanent.passives + 1 end
        handle("passive", name, text)
    end
end

local dirty = true
-- Returns mods[key] = multiplier, convs[srcStat][target] = percent, plus a list of sources
local function GetModifiers()
    if dirty or not permanent then BuildPermanent(); dirty = false end
    local mods, convs, sources = {}, {}, {}
    local function addMod(key, pct, source)
        mods[key] = (mods[key] or 1) * (1 + pct / 100)
        table.insert(sources, string.format("%s: %s %+g%%", source,
            type(key) == "number" and STAT_LABEL[key] or key, pct))
    end
    for _, m in ipairs(permanent.mods) do addMod(m.key, m.pct, m.source) end
    for _, c in ipairs(permanent.convs) do
        convs[c.src] = convs[c.src] or {}
        convs[c.src][c.tgt] = (convs[c.src][c.tgt] or 0) + c.pct
        table.insert(sources, string.format("%s: %g%% of %s -> %s", c.source, c.pct,
            STAT_LABEL[c.src], TARGET_LABEL[c.tgt]))
    end
    return mods, convs, sources
end

---------------------------------------------------------------------------
-- What does +amount of a stat give?  Returns a list of strings.
---------------------------------------------------------------------------
local function CritPerAgi(class)
    if GetCritChanceFromAgility then
        local ok, v = pcall(GetCritChanceFromAgility, "player")
        local _, agi = UnitStat("player", 2)
        if ok and v and v > 0 and agi and agi > 0 then return v / agi end
    end
    return 1 / (AGI_PER_CRIT[class] or 20)
end

local function SpellCritPerInt(class)
    if not INT_PER_SPELLCRIT[class] then return nil end
    if GetSpellCritChanceFromIntellect then
        local ok, v = pcall(GetSpellCritChanceFromIntellect, "player")
        local _, int = UnitStat("player", 4)
        if ok and v and v > 0 and int and int > 0 then return v / int end
    end
    return 1 / INT_PER_SPELLCRIT[class]
end


-- Returns a list of effect entries { label, value, style } for +amount of a stat,
-- plus the boosted stat amount and the talent multiplier.
-- style: "num" -> "+9.4 Attack Power", "pct" -> "+0.16% Crit", "dec1" -> "+3.5 Mana per 5 sec"
local function Effects(statIdx, amount)
    local _, class = UnitClass("player")
    local mods, convs = GetModifiers()
    local mult = mods[statIdx] or 1
    local e = amount * mult
    local out = {}
    local function add(label, value, style) table.insert(out, { label = label, value = value, style = style or "num" }) end
    -- totals that can come from several sources (base formula + talent conversions)
    local tot = { ap = 0, rap = 0, sp = 0, armor = 0 }

    if statIdx == 1 then
        local form = GetDruidForm()
        tot.ap = tot.ap + e * ((form == "cat" or form == "bear") and 2 or (AP_PER_STR[class] or 1))
        if SHIELD_CLASSES[class] then add("Block Value", e / 20) end

    elseif statIdx == 2 then
        add("Crit", e * CritPerAgi(class), "pct")
        add("Dodge", e / (AGI_PER_DODGE[class] or 20), "pct")
        tot.armor = tot.armor + e * 2
        tot.ap = tot.ap + e * (AP_PER_AGI[class] or ((GetDruidForm() == "cat") and 1 or 0))
        tot.rap = tot.rap + e * (RAP_PER_AGI[class] or 0)

    elseif statIdx == 3 then
        add("Health", e * 10 * (mods.health or 1))

    elseif statIdx == 4 then
        if MANA_CLASSES[class] then
            add("Mana", e * 15 * (mods.mana or 1))
            local sc = SpellCritPerInt(class)
            if sc then add("Spell Crit", e * sc, "pct") end
        end

    elseif statIdx == 5 then
        if MANA_CLASSES[class] then
            add("Mana per 5 sec (not casting)", e * (MANA_TICK_PER_SPI[class] or 1/5) * 2.5, "dec1")
        end
        local _, race = UnitRace("player")
        local hp = HP_TICK_PER_SPI[class] or 0.1
        if race == "Troll" then hp = hp * 1.1 end
        add("Health per 2 sec (out of combat)", e * hp, "dec1")
    end

    -- talent / passive conversions from this stat (e.g. Intellect -> Attack Power)
    for tgt, pct in pairs(convs[statIdx] or {}) do
        tot[tgt] = (tot[tgt] or 0) + e * pct / 100
    end
    for _, k in ipairs({ "ap", "rap", "sp", "armor" }) do
        if math.abs(tot[k]) >= 0.05 then add(TARGET_LABEL[k], tot[k]) end
    end
    return out, e, mult
end

local function RenderEntry(en)
    if en.style == "pct" then return signed(en.value, 2) .. "% " .. en.label end
    if en.style == "dec1" then return signed(en.value, 1) .. " " .. en.label end
    return smart(en.value) .. " " .. en.label
end

---------------------------------------------------------------------------
-- Item tooltip annotation
---------------------------------------------------------------------------
local function ParseStatLine(text)
    text = StripCodes(text):lower()
    local sign, num, stat = text:match("^([%+%-])(%d+) (%a+)$")
    if not sign then return nil end
    local idx = STAT_INDEX[stat]
    if not idx then return nil end
    local n = tonumber(num)
    if sign == "-" then n = -n end
    return idx, n
end

-- "Enchanted: +3 Stamina and +3 Agility" -> list of { idx = statIndex, amount } / { label, amount }, complete
-- complete = false when part of the enchant isn't a "+X something" bonus (e.g. "Enchanted: Crusader")
local function ParseEnchant(text)
    local body = StripCodes(text):match("^[Ee]nchanted: (.*)$")
    if not body then return nil end
    body = body:lower():gsub("%.$", ""):gsub(" and ", ","):gsub("&", ",")
    local parts, complete = {}, true
    for piece in body:gmatch("[^,]+") do
        -- "+2 Stamina" or "Stamina +2" (this client writes enchants the second way)
        local num, pct, what = piece:match("^%s*([%+%-][%d%.]+)(%%?) (.-)%s*$")
        if not num then
            what, num, pct = piece:match("^%s*(.-) ([%+%-][%d%.]+)(%%?)%s*$")
        end
        if pct == "%" and what then what = "%" .. what end
        local n = tonumber(num)
        if not (n and what) then complete = false end
        if n and what then
            if STAT_INDEX[what] then
                table.insert(parts, { idx = STAT_INDEX[what], amount = n })
            elseif what == "all stats" or what == "all attributes" or what == "to all stats" then
                for i = 1, 5 do table.insert(parts, { idx = i, amount = n }) end
            else
                -- other enchant bonuses ("+7 attack power", "+1% crit"): keep the label for merging
                table.insert(parts, { label = what, amount = n })
            end
        end
    end
    return parts, complete and #parts > 0
end

-- How it works: invisible lines (non-breaking spaces) are appended to the stat line itself, so the
-- tooltip makes room and pushes everything below down. Our pink text is drawn in that space.
local NBSP = "\194\160"
local MARK = "|cffff80c7 ("   -- start of the "(+11)" we append to boosted stat lines
local YELLOW = "|cffffd100"   -- colour for enchant lines
local INDENT = 12        -- pixels the pink lines are indented (detailed view)
local BOTTOM_MARGIN = 4  -- pixels of space under the last pink line (detailed view)
local SUMMARY_GAP = 6    -- pixels of space between the item's stats and the totals box
local BOX_PAD = 8        -- pixels between the box border and its text
local BOX_SIDE = 10      -- pixels between the tooltip edge and the box (lines up with the tooltip text)
local BOX_TITLE = "This item gives"
local BOX_MARGIN = 4     -- pixels of space under the totals box
local state = {}   -- [tooltip] = { fontstrings, used, minWidth, active }

local function Restore(tt)
    local st = state[tt]
    if not st or not st.active then return end
    for _, fs in ipairs(st.fontstrings) do fs:Hide(); fs:SetText("") end
    st.used = 0
    if st.box then st.box:Hide(); st.box.text:SetText("") end
    if st.minWidth and tt.SetMinimumWidth then tt:SetMinimumWidth(st.minWidth) end
    st.minWidth = nil
    for _, sp in ipairs(st.spacings) do sp.fs:SetSpacing(sp.spacing) end
    wipe(st.spacings)
    -- take out the invisible padding lines too, so no empty space is left where the box was
    for _, pd in ipairs(st.padded) do
        if pd.fs:GetText() == pd.padded then pd.fs:SetText(pd.original) end
    end
    wipe(st.padded)
    st.active = false
end

local function GetState(tt)
    local st = state[tt]
    if not st then
        st = { fontstrings = {}, used = 0, spacings = {}, replaced = {}, padded = {} }
        state[tt] = st
        -- Our box and lines belong to the tooltip, so they hide and show along with it. They are only
        -- removed when the tooltip is cleared for new content (hiding the tooltip used to remove them,
        -- and a tooltip shown again without being rebuilt then had empty space where the box was).
        local hasCleared = pcall(tt.HookScript, tt, "OnTooltipCleared", function()
            wipe(st.replaced)   -- the lines now hold new text, nothing of ours to undo
            Restore(tt)
        end)
        if not hasCleared then tt:HookScript("OnHide", function() Restore(tt) end) end
        tt:HookScript("OnShow", function()
            -- keep the box drawn above the tooltip's own background and border
            if st.box and st.active then st.box:SetFrameLevel(tt:GetFrameLevel() + 5) end
        end)
        -- keep the totals box as wide as the tooltip when the tooltip resizes
        tt:HookScript("OnSizeChanged", function()
            if st.box and st.box:IsShown() then st.box:SetWidth(math.max(tt:GetWidth() - 2 * BOX_SIDE, 10)) end
        end)
    end
    return st
end

-- "Equip: ..." lines: drop the "Equip:" prefix everywhere, and rewrite common stat effects
-- in the same "+X Stat" style as normal stats.  (pattern on the lower-cased text, label)
local EQUIP_PATTERNS = {
    { "^increases damage and healing done by magical spells and effects by up to (%d+)", "Magic Damage" },
    { "^increases healing done by magical spells and effects by up to (%d+)", "Healing Power" },
    { "^increases healing done by spells and effects by up to (%d+)", "Healing Power" },
    { "^restores (%d+) health per 5 sec", "Health per 5 sec" },
    { "^restores (%d+) health every 5 sec", "Health per 5 sec" },
    { "^restores (%d+) mana per 5 sec", "Mana per 5 sec" },
    { "^restores (%d+) mana every 5 sec", "Mana per 5 sec" },
    { "^improves your chance to get a critical strike with spells by ([%d%.]+)%%", "% Spell Crit" },
    { "^improves your chance to hit with spells by ([%d%.]+)%%", "% Spell Hit" },
    { "^improves your chance to get a critical strike by ([%d%.]+)%%", "% Crit" },
    { "^improves your chance to hit by ([%d%.]+)%%", "% Hit" },
    { "^increases your chance to dodge an attack by ([%d%.]+)%%", "% Dodge" },
    { "^increases your chance to parry an attack by ([%d%.]+)%%", "% Parry" },
    { "^increases your chance to block attacks with a shield by ([%d%.]+)%%", "% Block" },
    { "^increases the block value of your shield by (%d+)", "Block Value" },
    { "^increased defense %+(%d+)", "Defense" },
    { "^increases attack power by (%d+)", "Attack Power" },
    { "^increases ranged attack power by (%d+)", "Ranged Attack Power" },
}

-- Returns the replacement text for an "Equip:" line, or nil if the line isn't one.
local function ShortenEquipLine(text)
    local plainText = StripCodes(text)
    local body = plainText:match("^[Ee]quip: (.*)$")
    if not body then return nil end
    local t = body:lower()
    -- already-short lines like "Equip: +8 Attack Power." -> "+8 Attack Power"
    local plain = body:match("^([%+%-][%d%.]*%d%%? [^%.]*)%.?$")
    if plain then return plain end
    for _, pat in ipairs(EQUIP_PATTERNS) do
        local n = t:match(pat[1])
        if n then
            if pat[2]:sub(1, 1) == "%" then return "+" .. n .. pat[2] end
            return "+" .. n .. " " .. pat[2]
        end
    end
    local school, n = t:match("^increases damage done by (%a+) spells and effects by up to (%d+)")
    if school then return "+" .. n .. " " .. school:sub(1, 1):upper() .. school:sub(2) .. " Damage" end
    -- anything else (procs, special effects): keep the text, just without "Equip:"
    return body
end

-- Draws pink lines under `left`, reserving room by padding `left` with invisible lines.
-- small = true: one font size smaller (detailed view); otherwise same size as the stat lines.
local function PlaceBlock(tt, st, left, lines, indent, small, topGap, bottomMargin)
    topGap = topGap or 0
    bottomMargin = bottomMargin or BOTTOM_MARGIN
    local firstHeight = left:GetStringHeight()
    local spacing = (left.GetSpacing and left:GetSpacing()) or 0
    -- reserve one invisible line per pink line
    local original = left:GetText()
    left:SetText(original .. string.rep("\n" .. NBSP, #lines))
    table.insert(st.padded, { fs = left, original = original, padded = left:GetText() })
    -- stretch the reserved lines a bit so the pink block ends with a small margin
    if left.SetSpacing then
        table.insert(st.spacings, { fs = left, spacing = spacing })
        -- the extra room covers both the gap above the block and the margin below it
        left:SetSpacing(spacing + (topGap + bottomMargin) / #lines)
    end

    st.used = st.used + 1
    local fs = st.fontstrings[st.used]
    if not fs then
        fs = tt:CreateFontString(nil, "ARTWORK")
        fs:SetJustifyH("LEFT")
        st.fontstrings[st.used] = fs
    end
    local file, size, flags = left:GetFont()
    if small then
        fs:SetFont(file, math.max((size or 12) - 1, 6), flags or "")
        fs:SetSpacing(spacing + 1)   -- smaller font: add a little spacing so lines line up with the reserved space
    else
        fs:SetFont(file, size or 12, flags or "")
        fs:SetSpacing(spacing)
    end
    fs:SetTextColor(PINK[1], PINK[2], PINK[3])
    fs:SetText(table.concat(lines, "\n"))
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", left, "TOPLEFT", indent, -(firstHeight + spacing + 1 + topGap))
    fs:Show()
    return fs:GetStringWidth() + indent + 30   -- tooltip width needed
end

-- Draws the totals in a bordered pink box under `left`, with a small title set into the top border,
-- reserving room the same way as PlaceBlock. Returns the tooltip width the box needs.
local function PlaceBox(tt, st, left, lines)
    local firstHeight = left:GetStringHeight()
    local spacing = (left.GetSpacing and left:GetSpacing()) or 0
    local file, size, flags = left:GetFont()
    size = size or 12
    local titleSize = math.max(size - 2, 6)
    local titleHalf = math.ceil(titleSize / 2)   -- the title sticks out above the border by about this much

    -- room needed besides the text lines: gap, title, padding top and bottom, margin below
    local original = left:GetText()
    left:SetText(original .. string.rep("\n" .. NBSP, #lines))
    table.insert(st.padded, { fs = left, original = original, padded = left:GetText() })
    if left.SetSpacing then
        table.insert(st.spacings, { fs = left, spacing = spacing })
        left:SetSpacing(spacing + (SUMMARY_GAP + 2 * titleHalf + 2 * BOX_PAD + BOX_MARGIN) / #lines)
    end

    local box = st.box
    if not box then
        box = CreateFrame("Frame", nil, tt)
        local function tex(layer, alpha)
            local t = box:CreateTexture(nil, layer)
            t:SetColorTexture(PINK[1], PINK[2], PINK[3], alpha)
            return t
        end
        box.bg = tex("BACKGROUND", 0.08)
        box.bg:SetAllPoints()
        -- border: left, right, bottom, and the top in two pieces with a gap for the title
        box.l = tex("BORDER", 0.75); box.l:SetPoint("TOPLEFT"); box.l:SetPoint("BOTTOMLEFT"); box.l:SetWidth(1)
        box.r = tex("BORDER", 0.75); box.r:SetPoint("TOPRIGHT"); box.r:SetPoint("BOTTOMRIGHT"); box.r:SetWidth(1)
        box.b = tex("BORDER", 0.75); box.b:SetPoint("BOTTOMLEFT"); box.b:SetPoint("BOTTOMRIGHT"); box.b:SetHeight(1)
        box.t1 = tex("BORDER", 0.75); box.t1:SetPoint("TOPLEFT"); box.t1:SetSize(BOX_PAD - 3, 1)
        box.t2 = tex("BORDER", 0.75); box.t2:SetPoint("TOPRIGHT"); box.t2:SetHeight(1)
        box.title = box:CreateFontString(nil, "OVERLAY")
        box.title:SetJustifyH("LEFT")
        box.title:SetPoint("LEFT", box, "TOPLEFT", BOX_PAD, 0)
        box.text = box:CreateFontString(nil, "OVERLAY")
        box.text:SetJustifyH("LEFT")
        st.box = box
    end
    box:SetFrameLevel(tt:GetFrameLevel() + 5)

    box.title:SetFont(file, titleSize, flags or "")
    box.title:SetTextColor(PINK[1], PINK[2], PINK[3])
    box.title:SetText(BOX_TITLE)
    local titleWidth = box.title:GetStringWidth()
    box.t2:ClearAllPoints()
    box.t2:SetPoint("TOPRIGHT")
    box.t2:SetPoint("TOPLEFT", box, "TOPLEFT", BOX_PAD + titleWidth + 3, 0)

    box.text:SetFont(file, size, flags or "")
    box.text:SetSpacing(spacing)
    box.text:SetTextColor(PINK[1], PINK[2], PINK[3])
    box.text:SetText(table.concat(lines, "\n"))
    box.text:ClearAllPoints()
    box.text:SetPoint("TOPLEFT", box, "TOPLEFT", BOX_PAD, -(BOX_PAD + titleHalf))

    -- the box's left edge lines up with the tooltip text (BOX_SIDE from the tooltip's edge)
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", left, "TOPLEFT", BOX_SIDE - 10, -(firstHeight + spacing + 1 + SUMMARY_GAP + titleHalf))
    box:SetHeight(box.text:GetStringHeight() + 2 * BOX_PAD + titleHalf)
    local inner = math.max(box.text:GetStringWidth(), titleWidth + 6)
    box:SetWidth(math.max(tt:GetWidth() - 2 * BOX_SIDE, inner + 2 * BOX_PAD))
    box:Show()
    return inner + 2 * BOX_PAD + 2 * BOX_SIDE
end

local function TitleCase(s)
    return (s:gsub("(%a)(%a*)", function(a, b) return a:upper() .. b end))
end

-- Two views:
--   default (summary): the item's lines as they are, plus a bordered pink box of totals under the
--                      stat lines (item + stats + enchant added together).
--   Shift held       : the detailed view, sub-values under every stat line, enchant line in yellow.
local function Annotate(tt)
    if not tt or tt == scan or not tt.GetName or not tt:GetName() then return end
    local st = GetState(tt)
    if st.active then return end
    local name = tt:GetName()
    local detailed = IsShiftKeyDown and IsShiftKeyDown()
    local stats = {}         -- lines with effects: base stat lines and enchant lines
    local baseStat = {}      -- [statIdx] = { left, text, amount, mult } for the item's own "+X Stat" lines
    local itemLines = {}     -- [key] = other "+X Label" lines; key = lower-case label, "%" prefix for percent
    local itemOrder = {}     -- the itemLines entries in tooltip order
    local enchants = {}      -- { left, text, parts }
    local changed = false
    local lastStat           -- the last line with a stat, enchant or equip bonus: the box goes under it

    local function replace(left, original, newText)
        st.replaced[left] = st.replaced[left] or original
        left:SetText(newText)
        changed = true
    end

    for i = 1, tt:NumLines() do
        local left = _G[name .. "TextLeft" .. i]
        local text = left and left:GetText()
        if text then
            -- undo anything we changed earlier (tooltip re-processed without clearing)
            if st.replaced[left] then text = st.replaced[left]; left:SetText(text); st.replaced[left] = nil end
            local nl = text:find(MARK, 1, true) or text:find("\n" .. NBSP, 1, true)
            if nl then text = text:sub(1, nl - 1); left:SetText(text) end

            local enchant, complete = ParseEnchant(text)
            if enchant then lastStat = left end
            if enchant and not complete then
                -- an enchant we can't calculate with (e.g. "Crusader"): yellow in the detailed view
                if detailed then replace(left, text, YELLOW .. StripCodes(text) .. "|r") end
            elseif enchant then
                local entries = {}
                for _, part in ipairs(enchant) do
                    if part.idx then
                        for _, en in ipairs((Effects(part.idx, part.amount))) do table.insert(entries, en) end
                    end
                end
                table.insert(stats, { left = left, entries = entries, enchant = true })
                table.insert(enchants, { left = left, text = text, parts = enchant })
            else
                local short = ShortenEquipLine(text)
                if short then replace(left, text, short); text = short; lastStat = left end
                local idx, amount = ParseStatLine(text)
                if idx then
                    lastStat = left
                    local entries, eff, mult = Effects(idx, amount)
                    table.insert(stats, { left = left, entries = entries })
                    if not baseStat[idx] then
                        baseStat[idx] = { left = left, text = text, amount = amount, mult = mult }
                    end
                    -- stat boosted by a talent: show the real amount in parentheses, e.g. "+10 Stamina (+11)"
                    if math.abs(mult - 1) > 0.0001 then
                        replace(left, text, text .. MARK .. smart(eff) .. ")|r")
                    end
                else
                    -- other "+X Label" / "+X% Label" lines (attack power, crit, magic damage, ...) and the
                    -- item's base "115 Armor" line can be merged with values from stats and enchants
                    local plainText = StripCodes(text)
                    local num, pct, label = plainText:match("^([%+%-][%d%.]+)(%%?) (.+)$")
                    local noSign = false
                    if not num then
                        num, label = plainText:match("^(%d+) (Armor)$")
                        pct, noSign = "", true
                    end
                    if num and tonumber(num) then
                        lastStat = left
                        local key = (pct == "%" and "%" or "") .. label:lower()
                        if itemLines[key] then
                            itemLines[key].amount = itemLines[key].amount + tonumber(num)
                        else
                            itemLines[key] = { left = left, text = text, amount = tonumber(num),
                                               label = label, noSign = noSign, pct = pct == "%" }
                            table.insert(itemOrder, itemLines[key])
                        end
                    end
                end
            end
        end
    end

    local blocks = {}
    if detailed then
        -- enchant lines in yellow, sub-values under every stat line
        for _, ench in ipairs(enchants) do replace(ench.left, ench.text, YELLOW .. StripCodes(ench.text) .. "|r") end
        for _, s in ipairs(stats) do
            local lines = {}
            for _, en in ipairs(s.entries) do table.insert(lines, RenderEntry(en)) end
            if #lines > 0 then table.insert(blocks, { left = s.left, lines = lines, indent = INDENT, small = true }) end
        end
    elseif #stats > 0 or #itemOrder > 0 then
        -- the item's lines stay as they are; everything we calculate goes in one bordered box of totals.
        -- Values that also appear on the item or the enchant (attack power, crit, armor, ...) are added in,
        -- e.g. "+8 Attack Power" on the item + 9.4 from Intellect -> "+17.4 Attack Power" in the box.
        local extras = {}    -- enchant bonuses that aren't primary stats, by key ("armor", "%crit", ...)
        for _, ench in ipairs(enchants) do
            for _, part in ipairs(ench.parts) do
                if not part.idx then extras[part.label] = (extras[part.label] or 0) + part.amount end
            end
        end
        local agg, order = {}, {}
        for _, s in ipairs(stats) do
            for _, en in ipairs(s.entries) do
                local a = agg[en.label]
                if not a then
                    a = { label = en.label, value = 0, style = en.style }
                    agg[en.label] = a
                    table.insert(order, a)
                end
                a.value = a.value + en.value
            end
        end
        -- everything the item gives, as one list: values from its stats (with the item's own and the
        -- enchant's matching bonuses added in), then the item's other bonuses (mana per 5 sec, attack power
        -- against beasts, armor, ...), then enchant bonuses nothing else had
        local lines, used = {}, {}
        local function addLine(label, style, total)
            if math.abs(total) >= 0.005 then
                table.insert(lines, RenderEntry({ label = label, style = style, value = total }))
            end
        end
        for _, a in ipairs(order) do
            local key = (a.style == "pct" and "%" or "") .. a.label:lower()
            used[key] = true
            addLine(a.label, a.style, a.value + (itemLines[key] and itemLines[key].amount or 0) + (extras[key] or 0))
        end
        for _, line in ipairs(itemOrder) do
            local key = (line.pct and "%" or "") .. line.label:lower()
            if not used[key] then
                used[key] = true
                addLine(line.label, line.pct and "pct" or "num", line.amount + (extras[key] or 0))
            end
        end
        for key, value in pairs(extras) do
            if not used[key] then
                local isPct = key:sub(1, 1) == "%"
                addLine(TitleCase(isPct and key:sub(2) or key), isPct and "pct" or "num", value)
            end
        end
        if #lines > 0 then
            -- the box goes under the last stat, enchant or equip line
            table.insert(blocks, { left = lastStat, lines = lines, box = true })
        end
    end

    if #blocks == 0 then
        if changed and tt:IsShown() then tt:Show() end   -- resize to the changed lines
        return
    end
    st.active = true

    local widest = 0
    for _, b in ipairs(blocks) do
        if b.box then
            widest = math.max(widest, PlaceBox(tt, st, b.left, b.lines))
        else
            widest = math.max(widest, PlaceBlock(tt, st, b.left, b.lines, b.indent, b.small, b.topGap, b.bottomMargin))
        end
    end
    if tt.SetMinimumWidth and tt.GetMinimumWidth then
        st.minWidth = tt:GetMinimumWidth() or 0
        local need = widest
        if need > st.minWidth then tt:SetMinimumWidth(need) end
    end
    if tt:IsShown() then tt:Show() end
    if st.box and st.box:IsShown() then
        st.box:SetWidth(math.max(tt:GetWidth() - 2 * BOX_SIDE, 10))
    end
end

local errShown = false
local function SafeAnnotate(tt)
    local ok, err = pcall(Annotate, tt)
    if not ok and not errShown then
        errShown = true
        print(HEADER .. " error: " .. tostring(err))
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, SafeAnnotate)
else
    for _, n in ipairs({ "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1", "ShoppingTooltip2" }) do
        local tt = _G[n]
        if tt then pcall(tt.HookScript, tt, "OnTooltipSetItem", SafeAnnotate) end
    end
end

---------------------------------------------------------------------------
-- Events: rescan talents/passives when they change
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "CHARACTER_POINTS_CHANGED", "PLAYER_TALENT_UPDATE",
                     "SPELLS_CHANGED", "LEARNED_SPELL_IN_TAB", "PLAYER_LEVEL_UP",
                     "TRAIT_CONFIG_UPDATED", "TRAIT_NODE_CHANGED", "ACTIVE_PLAYER_SPECIALIZATION_CHANGED" }) do
    pcall(ev.RegisterEvent, ev, e)
end
pcall(ev.RegisterEvent, ev, "MODIFIER_STATE_CHANGED")
ev:SetScript("OnEvent", function(_, event, key)
    if event == "MODIFIER_STATE_CHANGED" then
        -- Shift swaps between the totals view and the detailed view: rebuild the visible item tooltip
        if key == "LSHIFT" or key == "RSHIFT" then
            local tt = GameTooltip
            if tt:IsShown() and state[tt] and tt.GetItem and select(2, tt:GetItem()) then
                if tt.RefreshData then
                    pcall(tt.RefreshData, tt)
                else
                    local owner = tt:GetOwner()
                    local onEnter = owner and owner.GetScript and owner:GetScript("OnEnter")
                    if onEnter then pcall(onEnter, owner) end
                end
            end
        end
        return
    end
    dirty = true
    if event == "PLAYER_LOGIN" then
        print(HEADER .. " loaded. Hover an item with stats. Type /deetstats to see detected talent bonuses.")
    end
end)

---------------------------------------------------------------------------
-- /deetstats : list detected modifiers
---------------------------------------------------------------------------
SLASH_DEETSTATS1 = "/deetstats"
SlashCmdList.DEETSTATS = function(msg)
    msg = (msg or ""):lower()
    dirty = true
    local ok, res, _, sources = pcall(GetModifiers)
    if not ok then print(HEADER .. " error: " .. tostring(res)); return end

    if msg:find("talent") then
        -- dump the text of every learned talent / passive that mentions a percentage
        print(string.format("%s: read %d learned talents and %d passive spells.", HEADER,
            permanent.talents, permanent.passives))
        for _, entry in ipairs(permanent.log) do
            if entry.text:find("%%") then
                local body = entry.text:gsub("\n", " | ")
                print("|cffffd200" .. entry.kind .. " " .. entry.name .. "|r: " .. body)
            end
        end
        return
    end

    print(string.format("%s: read %d learned talents and %d passive spells.", HEADER,
        permanent.talents, permanent.passives))
    if #sources == 0 then
        print(HEADER .. ": no talent/passive stat modifiers detected.")
    else
        print(HEADER .. ": detected modifiers:")
        for _, s in ipairs(sources) do print("   " .. s) end
    end
    print(HEADER .. ": type /deetstats talents to see the raw talent text if something is missing.")
end
