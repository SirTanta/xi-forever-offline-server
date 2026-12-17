-----------------------------------
-- Gambits Revamped: the skillchain vocabulary ("Complete a Skillchain THF", "Close with this Skillchain").
-- Registered into the row interpreter (gown_rows.lua loads this file at its end). The state is the server's own (gown_sc.lua reads the SKILLCHAIN
-- effect on the foe), so the window is the retail one: it opens 3 s after the last weapon skill landed and shuts when the effect runs out.
--
-- Conditions (each value is its own selectable line, the Gambits way; every id starts with `sc_`)
--   sc_window_open                    Foe: skillchain window open (any opener)
--   sc_window_open_by_<JOB>           Foe: skillchain window open, opened by an ally of that job
--   sc_window_open_ws_<ws>            Foe: skillchain window open, opened by that weapon skill
--   sc_window { by = 'SAM', ws = 'raging_axe' }   the same three as one id for text rows (both args optional)
--   sc_ally_ready_<tp>                Self: TP >= <tp> and an ally is ready to close (an ally has the TP and a weapon skill that chains with mine)
--   sc_closed                         Foe: a skillchain just closed (formed and still on the foe: the burst window)
--   sc_closed_<property>              Foe: a skillchain just closed, property <property> (liquefaction ... darkness_ii)
-- Actions
--   ws_close_chain                    WS: close the skillchain (the weapon skill that makes the best chain with the opener's property)
--   ws_open_for_any / ws_open_for_<JOB>   WS: open for <ally> (my weapon skill that chains best with a ready ally's)
--   ws_use_<ws>                       WS: <specific weapon skill> (a weapon skill the mate cannot use now is refused by the core)
--   burst element = 'chain' (gown_rows.lua)   cast the burst of the chain that just closed
-- Each weapon skill is asked of the core by NAME (H.weaponSkill); the trust AI fires it at TP. Nothing here moves or targets the human player.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local SC = require('modules/custom/lua/gambitsrevamped/gown_sc')

return function(R)
    local function try(f, ...)
        local ok, v = pcall(f, ...)
        if ok then return v end
        return nil
    end

    local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' must be a string' end end
    local function foeOf(mob, ctx) return R.foeOf(mob, ctx) end

    -- the jobs that open or close a chain (the melee and ranged damage dealers, the Blue Mage, the automaton master, the Rune Fencer and the Paladin)
    local JOBS = { WAR = 1, MNK = 2, THF = 6, PLD = 7, DRK = 8, BST = 9, RNG = 11, SAM = 12, NIN = 13, DRG = 14, BLU = 16, COR = 17, PUP = 18, DNC = 19, RUN = 22 }
    local JOB_ORDER = { 'WAR', 'MNK', 'THF', 'PLD', 'DRK', 'BST', 'RNG', 'SAM', 'NIN', 'DRG', 'BLU', 'COR', 'PUP', 'DNC', 'RUN' }
    R.SC = { jobs = JOB_ORDER, tps = { 1000, 1500, 2000, 3000 }, conditions = {}, actions = {} }

    -----------------------------------
    -- the window, with the old marks as the fallback when the effect cannot be read
    -----------------------------------
    local function legacyAge(mob, ctx, foe)
        local age = SC.marks(mob, ctx, foe)
        if age ~= nil and age >= SC.OPEN_AFTER and age <= 8 then return age end
        return nil
    end

    -- the open window on the party's foe: state (readable) | 'marks' (not readable, the old marks say open) | nil
    local function windowOf(mob, ctx)
        local foe = foeOf(mob, ctx)
        if foe == nil then return nil end
        local st = SC.read(foe)
        if st == nil then
            if legacyAge(mob, ctx, foe) ~= nil then return 'marks' end
            return nil
        end

        if st.open then return st end
        return nil
    end

    local function windowOpen(mob, ctx, a)
        a = a or {}
        local w = windowOf(mob, ctx)
        if w == nil then return false end
        if a.by == nil and a.ws == nil then return true end
        if w == 'marks' then return false end          -- the old marks do not say who opened
        local who = SC.openedBy(mob, ctx, w)
        if who == nil then return false end
        if a.by ~= nil then
            local jid = JOBS[tostring(a.by):upper()]
            if jid == nil or who.by == nil or try(function() return who.by:getMainJob() end) ~= jid then return false end
        end

        if a.ws ~= nil then
            local entry = SC.wsEntry(a.ws)
            if entry == nil or who.ws == nil then return false end
            local mine = SC.wsEntry(who.ws)
            if mine == nil or mine.name ~= entry.name then return false end
        end

        return true
    end

    local function reg(kind, id, def)
        R[kind][id] = def
        R.SC[kind][#R.SC[kind] + 1] = id
    end

    reg('conditions', 'sc_window', {
        valid = function(a)
            local k, why = optStr(a, 'by')
            if k then return k, why end
            if a.by ~= nil and JOBS[tostring(a.by):upper()] == nil then return 'by', 'by must be a job like SAM' end
            k, why = optStr(a, 'ws')
            if k then return k, why end
            if a.ws ~= nil and SC.have() and SC.wsEntry(a.ws) == nil then return 'ws', 'ws must be a weapon skill name' end
        end,
        fn = function(mob, ctx, a) return windowOpen(mob, ctx, a) end,
    })
    -- Shantotto II (shantotto_ii.lua:19): a free nuke needs a readable foe with no SKILLCHAIN effect.
    reg('conditions', 'sc_none', { fn = function(mob, ctx)
        local state = SC.read(ctx.foe)
        return state ~= nil and state.present == false
    end })
    reg('conditions', 'sc_window_open', { fn = function(mob, ctx) return windowOpen(mob, ctx) end })
    for _, job in ipairs(JOB_ORDER) do
        reg('conditions', 'sc_window_open_by_' .. job:lower(), { fn = function(mob, ctx) return windowOpen(mob, ctx, { by = job }) end })
    end

    if SC.have() then
        local ids = {}
        for id in pairs(SC.data.ws) do ids[#ids + 1] = id end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local name = SC.data.ws[id].name
            reg('conditions', 'sc_window_open_ws_' .. name, { fn = function(mob, ctx) return windowOpen(mob, ctx, { ws = name }) end })
        end
    end

    -- Self: TP >= <tp> and an ally is ready to close
    for _, tp in ipairs(R.SC.tps) do
        reg('conditions', 'sc_ally_ready_' .. tp, { fn = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            if H.tp(mob) < tp then return false end
            return SC.allyReadyToClose(mob, ctx) ~= nil
        end })
    end

    -- Foe: a skillchain just closed (formed, the burst window)
    local function closed(mob, ctx, prop)
        local foe = foeOf(mob, ctx)
        if foe == nil then return false end
        local st = SC.read(foe)
        if st == nil then return false end            -- the old marks never knew a formed chain
        if not st.present or not st.formed or st.left < 1.5 then return false end
        return prop == nil or st.chain == prop
    end

    reg('conditions', 'sc_closed', { fn = function(mob, ctx) return closed(mob, ctx) end })
    if SC.have() then
        for pid = 1, #SC.data.props do
            reg('conditions', 'sc_closed_' .. SC.data.props[pid], { fn = function(mob, ctx) return closed(mob, ctx, pid) end })
        end
    end

    -----------------------------------
    -- the marks the old lines read (GOWN_SC_T / BY / FOE on the master), kept so the burst and closer lines of every job still see a chain
    -----------------------------------
    local function mark(mob, ctx, foe, closing)
        local m = ctx.master
        if m == nil or ctx.isPlayer then return end
        if closing then
            m:setLocalVar('GOWN_SC_T', 0)
        else
            m:setLocalVar('GOWN_SC_T', ctx.now or os.time())
            m:setLocalVar('GOWN_SC_BY', mob:getID())
            m:setLocalVar('GOWN_SC_FOE', foe:getID())
        end
    end

    local function log(mob, row, what, name)
        H.dbg(string.format('%s %s %s (row %s)', tostring(try(function() return mob:getPacketName() end)), what, tostring(name), row.id))
    end

    -- a weapon skill a skillchain line chose must not be overwritten by the pick list's Auto / saved pick for the length of the window (gown_common
    -- H.wsAutoApply looks at GOWN_SC_HOLD): the explicit line wins for this chain, the pick list is back when it is over
    local function hold(mob) try(function() mob:setLocalVar('GOWN_SC_HOLD', os.time() + 8) end) end

    -----------------------------------
    -- actions
    -----------------------------------
    reg('actions', 'ws_close_chain', {
        targets = { foe = true },
        build = function(row)
            row.heavy = true
            row.run = function(mob, ctx)
                if ctx.isPlayer or H.isPC(mob) then return false end
                local foe = foeOf(mob, ctx)
                if foe == nil or H.tp(mob) < SC.READY_TP then return false end
                local st = SC.read(foe)
                if st == nil or not st.open then return false end
                local pick = SC.bestCloser(mob, st)
                if pick == nil then return false end
                if not H.weaponSkill(mob, pick.name, foe, { open = true }) then return false end
                hold(mob)
                mark(mob, ctx, foe, true)
                log(mob, row, string.format('closes the skillchain (%s) with', SC.propName(pick.result) or '?'), pick.name)
                return true
            end
        end,
    })

    local function openFor(mob, ctx, row, jobId)
        if ctx.isPlayer or H.isPC(mob) then return false end
        local foe = foeOf(mob, ctx)
        if foe == nil or H.tp(mob) < SC.READY_TP then return false end
        local st = SC.read(foe)
        if st ~= nil and st.present then return false end        -- a chain is already on the foe: closing is another line's job
        local mine = SC.listOf(mob)
        if mine == nil then return false end
        local best, bestAlly
        for _, e in ipairs(SC.readyAllies(mob, ctx, jobId)) do
            local theirs = SC.listOf(e)
            if theirs ~= nil then
                local pair = SC.bestPair(mine, theirs, { skipOpen = function(o) return H.noAoe(H.real(mob)) and H.wsIsAoe(o.id or o.name) end })
                if pair ~= nil and (best == nil or pair.tier > best.tier) then best, bestAlly = pair, e end
            end
        end

        if best == nil then return false end
        if not H.weaponSkill(mob, best.open.name, foe, { open = true }) then return false end
        hold(mob)
        mark(mob, ctx, foe, false)
        log(mob, row, string.format('opens for %s (%s) with', tostring(try(function() return bestAlly:getPacketName() end)), SC.propName(best.result) or '?'), best.open.name)
        return true
    end

    reg('actions', 'ws_open_for_any', { targets = { foe = true }, build = function(row)
        row.heavy = true
        row.run = function(mob, ctx) return openFor(mob, ctx, row, nil) end
    end })
    for _, job in ipairs(JOB_ORDER) do
        reg('actions', 'ws_open_for_' .. job:lower(), { targets = { foe = true }, build = function(row)
            row.heavy = true
            row.run = function(mob, ctx) return openFor(mob, ctx, row, JOBS[job]) end
        end })
    end

    if SC.have() then
        -- every weapon skill by name: the ones with skillchain properties (gown_sc_data.lua) and the rest (Spirits Within, Energy Steal ...:
        -- gown_ws_data.lua), in id order (tools/gen_sc_ui.py lists the same ids in the same order)
        local names = {}
        local okAll, all = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_ws_data')
        if okAll and type(all) == 'table' then
            for id, e in pairs(all.skills) do names[id] = e.name end
        end
        for id, e in pairs(SC.data.ws) do names[id] = e.name end
        local ids = {}
        for id in pairs(names) do ids[#ids + 1] = id end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local name = names[id]
            reg('actions', 'ws_use_' .. name, { targets = { foe = true }, build = function(row)
                row.heavy = true
                row.run = function(mob, ctx)
                    if ctx.isPlayer or H.isPC(mob) then return false end
                    local foe = foeOf(mob, ctx)
                    if foe == nil then return false end
                    -- chosen ahead of the TP, so the trust AI does not fire another one first
                    local ready = H.tp(mob) >= SC.READY_TP
                    local st = SC.read(foe)
                    local closing = st ~= nil and st.open
                    if ready and st ~= nil and st.present and not st.open then return false end     -- wait for the window: a weapon skill inside the 3 s joins nothing
                    -- exact: the line names this weapon skill, so a saved pick does not replace it
                    local set, why = H.weaponSkill(mob, name, foe, { open = true, exact = true })
                    -- ('selected' for another one: the pair line holds her half of a chain)
                    if not set and not (why == 'selected' and H.WSNARROW[mob:getID()] == H.wsIdOf(mob, name)) then return false end
                    hold(mob)
                    if ready then mark(mob, ctx, foe, closing) end
                    if not set then return false end
                    log(mob, row, closing and 'closes with' or 'opens with', name)
                    return true
                end
            end })
        end
    end
end
