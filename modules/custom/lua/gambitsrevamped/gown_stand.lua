-----------------------------------
-- Gambits Revamped: STAND geometry ("positioning is a row like any other"). The exact facing math of the server
-- (u2 catalog DATA_FORMAT.md section 8; src/common/utils.cpp worldAngle, facingAngle, infront, behind, beside, nearPosition):
--   * rotation is a uint8, 256 units a full turn (1.40625 degrees a unit); getPos() returns { x, y, z, rot }; rotation 0 faces +x
--   * worldAngle(A to B) = (-atan2(Bz - Az, Bx - Ax) * 128 / pi) mod 256; within 0.1 yalm it is A's own rotation
--   * facingAngle of B seen from A = worldAngle - A.rot folded to -128..128; positive = B is to A's RIGHT
--   * cones in units: infront |d| < cone/2, behind |d| > 128 - cone/2, beside | |d| - 64 | < cone/2 (strict). A condition's `tolerance` is the
--     FULL cone width in degrees (cone units = tolerance * 256 / 360; the server default cone of 64 units is 90 degrees: the DATA_FORMAT.md
--     test table is_behind(90) reads exactly that). A stand's `tolerance` is the half width in degrees it may be off its angle.
--   * goal point T + X * (cos t, -sin t) with t = (rotRef + alpha units) mod 256; alpha 0 is in front, 128 behind, 64 the target's right
-- Angles in rows are DEGREES from the target's facing (0 front, 180 behind, 90 its right side, 270 its left side) or a name:
--   front 0, behind 180, flank_right 90, flank_left 270, rear_right 135, rear_left 225, any_side (the nearer of 90 and 270 to where the mate stands).
-- The pure functions take plain tables {x, z, rot} so the geometry is a table test (tests/engine/test_stand.py).
--
-- The human player is never a subject: ST.run refuses a PC (no pathTo, no var write), like every other movement helper.
-----------------------------------
-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local ST = keep('stand.ST')

local pi, abs = math.pi, math.abs
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

ST.UNITS = 256
ST.DEFAULT_CONE = 64          -- server default, units (90 degrees)

ST.ANGLES = { front = 0, behind = 180, flank_right = 90, flank_left = 270, rear_right = 135, rear_left = 225 }

-- an angle in degrees from a number or a name; 'any_side' is returned as the string (resolved against where the mate stands)
function ST.angleOf(a)
    if type(a) == 'number' then return a % 360 end
    if a == 'any_side' then return a end
    local v = ST.ANGLES[a]
    return v
end

function ST.toUnits(deg) return deg * ST.UNITS / 360 end
function ST.toDegrees(units) return units * 360 / ST.UNITS end
function ST.coneUnits(widthDeg) return widthDeg * ST.UNITS / 360 end

local function fold(d)
    d = d % 256
    if d > 128 then d = d - 256 end
    return d
end

-- A, B are { x, z } (A also { rot }); returns units 0..256
function ST.worldAngle(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    if dx * dx + dz * dz < 0.01 then return (a.rot or 0) % 256 end
    return (-atan2(dz, dx) * 128 / pi) % 256
end

-- units in -128..128; positive = b is to a's right
function ST.facingAngle(a, b)
    return fold(ST.worldAngle(a, b) - (a.rot or 0))
end

function ST.infront(d, cone) cone = cone or ST.DEFAULT_CONE return abs(d) < cone / 2 end
function ST.behind(d, cone) cone = cone or ST.DEFAULT_CONE return abs(d) > 128 - cone / 2 end
function ST.beside(d, cone) cone = cone or ST.DEFAULT_CONE return abs(abs(d) - 64) < cone / 2 end

-- the point `yalms` from T at `alphaDeg` degrees from the reference rotation (units)
function ST.goalPoint(t, rotRef, alphaDeg, yalms)
    local u = (rotRef + ST.toUnits(alphaDeg)) % 256
    local r = 2 * pi * u / 256
    return { x = t.x + yalms * math.cos(r), z = t.z - yalms * math.sin(r) }
end

-- the reference rotation of a frame: 'rotation' (the target's own), 'from_foe' (the target faces the foe: worldAngle(T to foe)),
-- 'toward_target' (the target faces what it is fighting; `tt` = that entity's position, else its own rotation). nil when the frame has no source.
function ST.rotRef(frame, t, foe, tt)
    if frame == 'from_foe' then
        if foe == nil then return nil end
        return ST.worldAngle(t, foe)
    elseif frame == 'toward_target' then
        if tt ~= nil then return ST.worldAngle(t, tt) end
        return t.rot
    end

    return t.rot
end

-- the spot of a melee mate is a BEARING from the target, not an angle that is measured again every time: the
-- bearing is a world direction in units (0..256, as goalPoint's t), picked once from the target's facing and kept until the target turns more than
-- `turn` degrees. The pure helpers below are what the stand uses (tests/engine/test_stand.py).
function ST.pointOn(t, bear, yalms)
    local r = 2 * pi * (bear % 256) / 256
    return { x = t.x + yalms * math.cos(r), z = t.z - yalms * math.sin(r) }
end

-- the bearing (units) of the point `p` seen from `t`
function ST.bearingTo(t, p)
    return (-atan2(p.z - t.z, p.x - t.x) * 128 / pi) % 256
end

-- degrees between two bearings (0..180)
function ST.bearingGap(a, b)
    return abs(ST.toDegrees(fold(a - b)))
end

-- A mate never takes the point of another mate (the bard and the samurai stacked on one spot). `others` = list of { x, z } (the other mates' positions and
-- their spots); `sep` = the least distance between two mates (default 1.5). Returns the bearing nearest to `bear` (steps of `step` degrees, up to
-- `maxDeg` either side, the side with more room first) whose point is free; `ok(point)` may veto a point (a wall); `shape(point)` maps the point to the one
-- she really stands on before it is tested; an entry of `others` may carry its own `sep`; `prefer` (+1 / -1) is the side taken when both are free. When nothing is free the
-- wanted bearing comes back unchanged (never a refusal).
function ST.freeBearing(t, bear, yalms, others, sep, step, maxDeg, ok, shape, prefer)
    sep, step, maxDeg = sep or 1.5, step or 15, maxDeg or 90
    local function room(b)
        local p = ST.pointOn(t, b, yalms)
        if shape ~= nil then p = shape(p) end          -- the point she would really stand on (pulled in to weapon reach, say)
        if ok ~= nil and not ok(p) then return nil end
        local least = 1e9
        for _, o in ipairs(others or {}) do
            local d = math.sqrt((p.x - o.x) ^ 2 + (p.z - o.z) ^ 2) - ((o.sep or sep) - sep)      -- o.sep: this one needs less (or more) room than `sep`
            if d < least then least = d end
        end

        if least < sep then return nil end
        return least
    end

    if room(bear) ~= nil then return bear end
    local k = 1
    while k * step <= maxDeg do
        local up, down = bear + ST.toUnits(k * step), bear - ST.toUnits(k * step)
        local ru, rd = room(up), room(down)
        if ru ~= nil and rd ~= nil and prefer ~= nil then return (prefer >= 0 and up or down) % 256 end       -- both free: the side she is on (no crossing over)
        if ru ~= nil and (rd == nil or ru >= rd) then return up % 256 end
        if rd ~= nil then return down % 256 end
        k = k + 1
    end

    return bear
end

-- (live 12/14) the least distance r along the line from `f` in the unit direction `u` past which every point is at least `gap` from `t`
-- (|f + u r - t| >= gap for every r beyond it); 0 when the whole line already keeps that distance. Pure.
function ST.gapOnRay(f, u, t, gap)
    if f == nil or u == nil or t == nil or gap == nil or gap <= 0 then return 0 end
    local wx, wz = f.x - t.x, f.z - t.z
    local b = u.x * wx + u.z * wz
    local disc = b * b - (wx * wx + wz * wz) + gap * gap
    if disc <= 0 then return 0 end
    return math.max(0, -b + math.sqrt(disc))
end

-- which angle name/number is meant for a mate standing at `me` (any_side: the nearer side)
function ST.resolveAngle(angle, t, rotRef, me)
    local a = ST.angleOf(angle)
    if a ~= 'any_side' then return a end
    local d = fold(ST.worldAngle(t, me) - rotRef)       -- positive = me is to the target's right
    return d >= 0 and 90 or 270
end

-----------------------------------
-- reading entities (pcall-guarded; a PC proxy resolves to the real entity through `real`)
-----------------------------------
local function pose(e)
    if e == nil then return nil end
    local ok, p = pcall(function() return e:getPos() end)
    if not ok or type(p) ~= 'table' or p.x == nil then return nil end
    return p
end
ST.pose = pose

-- the facing used for a target: its rot when the server gives one; else the line to the foe (documented fallback)
function ST.frameFor(frame, t, foe)
    if frame == 'rotation' and t.rot == nil then return 'from_foe' end
    return frame
end

-- Goal for a `stand`: spec = { angle, yalms, tolerance, facing }. T = target entity, foe = the party's foe (may be nil), me = the mate.
-- Returns { x, z } or nil (nothing to do: already in place within the tolerance, or the geometry has no source). Second value is why.
function ST.goal(me, T, foe, spec, tt)
    local mp, tp = pose(me), pose(T)
    if mp == nil or tp == nil then return nil, 'no position' end
    local fp = foe ~= nil and pose(foe) or nil
    local frame = ST.frameFor(spec.facing or 'rotation', tp, fp)
    local rot = ST.rotRef(frame, tp, fp, tt)
    if rot == nil then return nil, 'no facing source' end
    local deg = spec._deg or ST.resolveAngle(spec.angle, tp, rot, mp)      -- _deg: a side picked before (any_side stays on that side)
    if deg == nil then return nil, 'unknown angle' end
    local yalms = spec.yalms or 3
    local g = ST.goalPoint(tp, rot, deg, yalms)
    -- already in place: inside the angular tolerance at about the right distance
    local tol = spec.tolerance or 15
    local dist = math.sqrt((mp.x - tp.x) ^ 2 + (mp.z - tp.z) ^ 2)
    if dist >= 0.1 then
        local seen = ST.toDegrees(fold(ST.worldAngle(tp, mp) - rot))        -- -180..180, positive = right
        local want = deg > 180 and deg - 360 or deg
        local diff = abs(((seen - want) + 180) % 360 - 180)
        if diff <= tol and abs(dist - yalms) <= 1.5 then return nil, 'in place', deg end
    end

    return g, nil, deg
end

-----------------------------------
-- the BACKLINE LINE ("have them possibly be aligned next to each other"). The non-melee mates (WHM, SCH, BLM, RDM, BRD, RNG)
-- stand side by side on ONE line, perpendicular to the foe -> tank axis, `depth` yalms from the foe's centre along that axis extended past the
-- tank (default 9), `spacing` yalms between neighbours (default 2.5). Left and right are as the backline sees it, facing the foe.
-- Slot order (stable, from the jobs of the party, never from where anyone stands):
--   healers (WHM, then SCH) in the centre; BLM, RDM, SMN to the left; BRD, RNG, COR to the right; ties by squad slot, then entity id.
--   3 in the line: left, centre, right. 2: centre-left, centre-right. When one side has 2 or more members more than the other, its innermost
--   member crosses to the other side so the healer stays in the centre (WHM + BLM + RDM: BLM left, WHM centre, RDM right).
-----------------------------------
ST.BACKLINE_SIDE = { [3] = 'center', [20] = 'center', [4] = 'left', [5] = 'left', [15] = 'left', [10] = 'right', [11] = 'right', [17] = 'right' }   -- WHM SCH | BLM RDM SMN | BRD RNG COR
ST.BACKLINE_RANK = { [3] = 1, [20] = 2, [4] = 1, [5] = 2, [15] = 3, [10] = 1, [11] = 2, [17] = 3 }
ST.BACKLINE_DEPTH, ST.BACKLINE_SPACING = 9, 2.5
-- THE HEALERS' SPOT (WHM and BLM), defined once so the two cannot drift apart. They stand BEHIND THE DAMAGE DEALERS (so the foe's conal and frontal attacks do not
-- reach them): on the foe -> tank axis, HEALER_BEHIND_FOE yalms behind the foe (the SAM stands 1.5 and the THF 3 behind it), both on the SAME side of the axis
-- (HEALER_SIDE_SIGN), NEXT TO EACH OTHER: the same distance along the axis, HEALER_APART yalms apart sideways, and the pair shifted HEALER_SIDE_OFF yalms to the
-- side so they are not in a straight line through the damage dealers. Slot 0 is the WHM, slot 1 the BLM.
-- (Bard range) 12 yalms: far enough that the 10 yalm Minuet at the melee misses them and the Ballad at the back misses the melee, near enough
-- to cure the tank (18). Under 11 the mages lose Ballad to the melee's songs.
ST.HEALER_BEHIND_FOE, ST.HEALER_APART, ST.HEALER_SIDE_OFF, ST.HEALER_SIDE_SIGN = 12, 2, 2, 1
-- (cramped areas) the spot of `slot`, or when `ok(p)` refuses it (not reachable) the first reachable point of a ring of 8 directions at 2, 4 and 6 yalms
-- around it, ranked: within 18 yalms of the tank and of every damage dealer (hard), out of the foe's front cone, behind the damage dealers (farther from the foe
-- than 3 along the axis away from the tank), then the nearest to the ideal spot. nil + why when nothing is reachable. `dds` = list of { x, z }.
ST.HEALER_RANGE = 18
-- (walls) ONE shared candidate generator for the other side of the foe: used when every spot behind the foe is blocked (a wall, a cave). `f` the foe, `t` the tank, `r` the distance
-- from the foe the ideal spot had, `ok(p)` reachable, `me` her position (nearest reachable first). First the lateral sides (90 degrees off the foe -> tank axis, well out of the
-- front cone), then the tank's side of the foe at 75, 60 and 52 degrees: never inside the front cone (the cone edge is ST.CONE_EDGE_DEG + 3) and never between the tank and the
-- foe. Each direction is tried at r, 0.8 r and 0.6 r. Returns the point and 'lateral side' | 'tank side', or nil.
function ST.otherSide(f, t, r, ok, me)
    if f == nil or t == nil then return nil end
    local dx, dz = t.x - f.x, t.z - f.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.5 then return nil end
    local ux, uz = dx / d, dz / d
    local list = {}
    for gi, deg in ipairs({ 90, 75, 60, 52 }) do
        for _, sgn in ipairs({ 1, -1 }) do
            local a = math.rad(deg) * sgn
            local vx, vz = ux * math.cos(a) - uz * math.sin(a), ux * math.sin(a) + uz * math.cos(a)
            for _, k in ipairs({ 1, 0.8, 0.6 }) do
                local p = { x = f.x + vx * r * k, z = f.z + vz * r * k }
                local near = me ~= nil and math.sqrt((p.x - me.x) ^ 2 + (p.z - me.z) ^ 2) or (1 - k)
                list[#list + 1] = { p = p, group = deg == 90 and 1 or 2, near = near }
            end
        end
    end
    table.sort(list, function(x, y)
        if x.group ~= y.group then return x.group < y.group end
        return x.near < y.near
    end)
    for _, c in ipairs(list) do
        if ok == nil or ok(c.p) then return c.p, c.group == 1 and 'lateral side' or 'tank side' end
    end
    return nil
end

function ST.healerSpotFor(f, t, slot, dds, ok, behind, apart, off, sign)
    local g, why = ST.healerSpot(f, t, slot, behind, apart, off, sign)
    if g == nil then return nil, why end
    if ok == nil or ok(g) then return g end
    local dx, dz = t.x - f.x, t.z - f.z
    local d = math.sqrt(dx * dx + dz * dz)
    local ux, uz = dx / d, dz / d
    local list = {}
    for _, r in ipairs({ 2, 4, 6 }) do
        for k = 0, 7 do
            local a = k * math.pi / 4
            local p = { x = g.x + r * math.cos(a), z = g.z + r * math.sin(a) }
            local inRange = math.sqrt((p.x - t.x) ^ 2 + (p.z - t.z) ^ 2) <= ST.HEALER_RANGE
            for _, q in ipairs(dds or {}) do
                if math.sqrt((p.x - q.x) ^ 2 + (p.z - q.z) ^ 2) > ST.HEALER_RANGE then inRange = false end
            end
            if inRange then
                local axis = (p.x - f.x) * ux + (p.z - f.z) * uz
                local cone = (f.rot ~= nil) and (ST.coneExposure(f, p) > 0) or (axis > 0 and math.abs(-(p.x - f.x) * uz + (p.z - f.z) * ux) < axis)
                list[#list + 1] = { p = p, cone = cone and 0 or 1, behind = axis <= -3 and 1 or 0, r = r }
            end
        end
    end
    table.sort(list, function(x, y)
        if x.cone ~= y.cone then return x.cone > y.cone end
        if x.behind ~= y.behind then return x.behind > y.behind end
        return x.r < y.r
    end)
    for _, c in ipairs(list) do
        if ok(c.p) then return c.p, 'fallback' end
    end
    -- (walls) nothing behind the damage dealers is reachable: the other side of the foe, the slots one `apart` farther out each
    local p, side = ST.otherSide(f, t, (behind or ST.HEALER_BEHIND_FOE) + (slot or 0) * (apart or ST.HEALER_APART), ok, nil)
    if p ~= nil then return p, side end
    return nil, 'none reachable'
end

-- f = the foe, t = the tank ({ x, z }): the spot of `slot` (0 or 1), nil + why when the tank is on the foe. Pure.
function ST.healerSpot(f, t, slot, behind, apart, off, sign)
    behind, apart, off, sign = behind or ST.HEALER_BEHIND_FOE, apart or ST.HEALER_APART, off or ST.HEALER_SIDE_OFF, sign or ST.HEALER_SIDE_SIGN
    local dx, dz = t.x - f.x, t.z - f.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.5 then return nil, 'tank on the foe' end
    local ux, uz = dx / d, dz / d
    local lat = sign * (off + (slot or 0) * apart)
    return { x = f.x - ux * behind + (-uz) * lat, z = f.z - uz * behind + ux * lat }
end

-- (tunnels) a replacement for a spot that cannot be stood on. First the same direction from `anchor` (the foe), closer and closer (never under 2 yalms, or the wanted
-- distance when that is smaller); then `trail`, points the party has really stood on, the one whose distance from the anchor is nearest the wanted one first. Pure.
ST.SHRINK = { 0.85, 0.7, 0.55, 0.4, 0.25 }
function ST.tunnelSpot(want, anchor, trail, ok)
    if want == nil or anchor == nil then return nil end
    local function from(p) return math.sqrt((p.x - anchor.x) ^ 2 + (p.z - anchor.z) ^ 2) end
    local r = from(want)
    local least = math.min(r, 2)
    for _, k in ipairs(ST.SHRINK) do
        if r * k >= least then
            local p = { x = anchor.x + (want.x - anchor.x) * k, z = anchor.z + (want.z - anchor.z) * k }
            if ok(p) then return p, 'closer' end
        end
    end
    local list = {}
    for _, p in ipairs(trail or {}) do
        local d = from(p)
        if d >= least and d <= r + 2 then list[#list + 1] = { p = p, off = math.abs(d - r) } end
    end
    table.sort(list, function(a, b) return a.off < b.off end)
    for _, c in ipairs(list) do
        if ok(c.p) then return { x = c.p.x, z = c.p.z }, 'back along the way' end
    end
    return nil
end

-- members: { { key, job, slot } }; returns the keys left to right (members whose job is not in the backline are left out)
function ST.backlineOrder(members)
    local groups = { left = {}, center = {}, right = {} }
    for _, m in ipairs(members) do
        local side = ST.BACKLINE_SIDE[m.job]
        if side ~= nil then table.insert(groups[side], m) end
    end

    local function less(a, b)
        local ra, rb = ST.BACKLINE_RANK[a.job] or 9, ST.BACKLINE_RANK[b.job] or 9
        if ra ~= rb then return ra < rb end
        local sa, sb = a.slot or 999, b.slot or 999
        if sa ~= sb then return sa < sb end
        return tostring(a.key) < tostring(b.key)
    end

    for _, g in pairs(groups) do table.sort(g, less) end
    local L, C, Rt = groups.left, groups.center, groups.right
    -- the healer stays in the centre: move the innermost member of the heavier side across (left's innermost is its last, right's its first)
    if #C > 0 then
        while #L - #Rt > 1 do table.insert(Rt, 1, table.remove(L)) end
        while #Rt - #L > 1 do table.insert(L, table.remove(Rt, 1)) end
    end

    local out = {}
    for _, m in ipairs(L) do out[#out + 1] = m.key end
    for _, m in ipairs(C) do out[#out + 1] = m.key end
    for _, m in ipairs(Rt) do out[#out + 1] = m.key end
    return out
end

-- the spot of slot i of n: f = the foe, t = the tank ({ x, z }). nil + why when the tank is not between the foe and the line (the foe is not on
-- the tank yet, or the tank stands at or past the line: the line would be in the foe's face)
-- `side` (degrees, signed; nil or 0 = straight behind the tank): the whole line is turned about the foe by that angle, so the casters stand BESIDE the foe's
-- front cone and not in it (the foe faces the tank; its front cone is +-45 degrees of the foe -> tank axis). The distance to the foe is unchanged.
ST.BACKLINE_SIDE_DEG = 60           -- the rows' `side`: at least this many degrees off the foe -> tank axis (a longer line turns further, see below)
ST.CONE_EDGE_DEG = 45               -- the foe's front cone is +-45 degrees (conf_brd_move FRONT_CONE 32 units)
function ST.backlinePoint(f, t, i, n, depth, spacing, side, exact)
    depth, spacing = depth or ST.BACKLINE_DEPTH, spacing or ST.BACKLINE_SPACING
    local dx, dz = t.x - f.x, t.z - f.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.5 then return nil, 'tank on the foe' end
    if d > depth - 1 then return nil, 'tank not between' end
    local ux, uz = dx / d, dz / d
    if side ~= nil and side ~= 0 then
        -- the outermost slot must still be outside the cone: the turn is at least the cone edge + a margin + the half width of the line seen from the foe
        local half = (n - 1) / 2 * spacing
        local need = ST.CONE_EDGE_DEG + 3 + math.deg(math.atan(half / depth))
        local mag = exact and math.abs(side) or math.max(math.abs(side), need)      -- exact: the side is the row's own (a healer on her own side, not a line)
        side = side < 0 and -mag or mag
        local r = math.rad(side)
        ux, uz = ux * math.cos(r) - uz * math.sin(r), ux * math.sin(r) + uz * math.cos(r)
    end
    local cx, cz = f.x + ux * depth, f.z + uz * depth
    -- facing the foe (direction -u) her right is (dz', -dx') of that direction = (-uz, ux)
    local off = (i - (n + 1) / 2) * spacing
    return { x = cx + (-uz) * off, z = cz + ux * off }
end

-----------------------------------
-- PLACEMENT ("Folding movements into gambits SHOULD tell us where people should be standing when things are supposed to happen"):
-- one stand line says WHERE in full: an ANCHOR (the foe, the tank, the healer, the mages' group, the SAM, the foe's target), a SIDE (behind, in front, a
-- flank, a rear corner, the mages' line, between the fighters), a DISTANCE in yalms and optionally NEXT TO <role or job> with the spacing between the
-- two. The condition on the left says WHEN. The numbers are numeric dropdowns: yalms 0.5 to 20 in 0.5 steps (a melee spot never beyond the weapon
-- reach of the job, a song spot never beyond song reach), spacing 1 to 5 in 0.5 steps. Pure functions, tables in and out (tests/engine/test_stand.py).
-----------------------------------
ST.YALMS_MIN, ST.YALMS_MAX, ST.YALMS_STEP = 0.5, 20, 0.5
ST.APART_MIN, ST.APART_MAX, ST.APART_STEP = 1, 5, 0.5
ST.SONG_REACH = 10                  -- a song spot is never farther than the Bard's song reach (10 yalms: the casters stand at 9)

-- BEHIND THE MAGES ("she needs to be behind the mages for more range"): the Bard's song spot. On the line from the foe through the middle of
-- the mages, a little PAST the rearmost mage (`past` yalms), so the mages stand between her and the foe and every one of them is inside her song radius
-- (`reach`, retail 10 yalms, 9 here with a margin). When the mages are spread so wide that the rearmost mage's spot leaves one out of reach she steps
-- forward along the line, never to or in front of the middle of the mages. Pure: fp = { x, z } of the foe, mages = list of { x, z }. Returns { x, z },
-- the farthest mage's distance from the spot (or nil, why).
ST.BEHIND_PAST, ST.BEHIND_REACH = 1.5, 7.5      -- 7.5: the song starts within 7.5 of every mage (gown_common SONG_TIGHT), the 9 yalm reach is the fallback
function ST.behindMagesPoint(fp, mages, past, reach)
    if fp == nil or mages == nil or #mages == 0 then return nil, 'no mages' end
    past, reach = past or ST.BEHIND_PAST, reach or ST.BEHIND_REACH
    local cx, cz = 0, 0
    for _, m in ipairs(mages) do cx, cz = cx + m.x, cz + m.z end
    cx, cz = cx / #mages, cz / #mages
    local dx, dz = cx - fp.x, cz - fp.z
    local pc = math.sqrt(dx * dx + dz * dz)
    if pc < 0.5 then return nil, 'mages on the foe' end
    local ux, uz = dx / pc, dz / pc
    local pmax = pc
    for _, m in ipairs(mages) do
        local p = (m.x - fp.x) * ux + (m.z - fp.z) * uz
        if p > pmax then pmax = p end
    end

    local function at(axis)
        local g = { x = fp.x + ux * axis, z = fp.z + uz * axis }
        local w = 0
        for _, m in ipairs(mages) do
            local d = math.sqrt((g.x - m.x) ^ 2 + (g.z - m.z) ^ 2)
            if d > w then w = d end
        end

        return g, w
    end

    local axis = pmax + past
    local g, w = at(axis)
    while w > reach and axis > pc + 0.5 do
        axis = axis - 0.5
        g, w = at(axis)
    end

    return g, w
end

-- THE BARD'S SPOT (round 3: the healers stand behind the damage dealers, the tank in front of the foe, so "beyond the healers" no longer reaches the tank).
-- u = the unit vector foe -> tank. She stands where the MOST members are inside her song reach (`reach`, 9.5: the retail song radius is 10), found by a search of a
-- half yard grid around the foe. Order of what counts: the tank covered first, then the number of members covered, then out of the foe's front cone, then on the
-- side of the axis OPPOSITE the healers, then the least worst distance. Never closer than 2 yalms to anyone, nor than 4 to the foe (relaxed only when nothing is left).
-- Pure: fp, tp = { x, z } of the foe and the tank (fp.rot, when present, gives the real front cone); fighters, casters = lists of { x, z }; me = { x, z } or nil.
-- Returns g ({ x, z }; nil when `me` already stands as well) and a table { spot, worst, out = the members not covered, u }.
ST.BARD_REACH, ST.BARD_APART, ST.BARD_FOE_MIN, ST.BARD_PAST = 9, 2, 4, 2      -- (the retail song radius 10 less a margin: gown_common H.SONG_RADIUS)
ST.BARD_SPLIT = 15      -- a reach under this keeps each group's songs apart: one spot per song, clear of the other group
function ST.bardBack(fp, tp, fighters, casters, me, reach, ok, cover)
    reach = reach or ST.BARD_REACH
    if fp == nil or tp == nil then return nil, { why = 'no tank' } end
    local dx, dz = tp.x - fp.x, tp.z - fp.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.5 then return nil, { why = 'tank on the foe' } end
    local ux, uz = dx / d, dz / d
    local lsum = 0
    for _, c in ipairs(casters or {}) do lsum = lsum + (-(c.x - fp.x) * uz + (c.z - fp.z) * ux) end
    local wantSide = (casters ~= nil and #casters > 0 and math.abs(lsum) > 0.5) and (lsum > 0 and -1 or 1) or 0       -- the side opposite the healers (0 = no preference)
    local others = {}
    for _, p in ipairs(fighters or {}) do others[#others + 1] = p end
    for _, p in ipairs(casters or {}) do others[#others + 1] = p end
    local function dist(p, q) return math.sqrt((p.x - q.x) ^ 2 + (p.z - q.z) ^ 2) end
    local function inCone(p)
        if fp.rot ~= nil then return ST.coneExposure(fp, p) > 0 end
        local px, pz = p.x - fp.x, p.z - fp.z
        local pd = math.sqrt(px * px + pz * pz)
        return pd > 0.01 and (px * ux + pz * uz) / pd > math.cos(math.rad(ST.CONE_EDGE_DEG + 3))
    end
    local rear = math.max(0, -((tp.x - fp.x) * ux + (tp.z - fp.z) * uz))
    for _, q in ipairs(others) do rear = math.max(rear, -((q.x - fp.x) * ux + (q.z - fp.z) * uz)) end
    local idealAxis = -(rear + ST.BARD_PAST)      -- the spot 2 yd behind the rearmost member
    -- the score of a point: a list compared in order (higher is better)
    local function score(p)
        local tankIn = dist(p, tp) <= reach and 1 or 0
        local n, w, near = tankIn, dist(p, tp), false
        for _, q in ipairs(others) do
            local e = dist(p, q)
            if e <= reach then n = n + 1 end
            if e > w then w = e end
            if e < ST.BARD_APART then near = true end
        end
        if dist(p, tp) < ST.BARD_APART then near = true end
        local lat = -(p.x - fp.x) * uz + (p.z - fp.z) * ux
        local sideOk = (wantSide == 0 or lat * wantSide > 0) and 1 or 0
        -- (round 11, the owner's live log: a party stuck near the tank pulled her spot to the tank's side of the foe, 4 yalms from the tank) the foe's back half comes first: a spot on the
        -- tank's side of the foe is taken only when nothing behind it is reachable, whatever the others' positions (a stuck party skews coverage, not the axis)
        local behind = ((p.x - fp.x) * ux + (p.z - fp.z) * uz) <= -1 and 1 or 0
        -- (round 16: she sang from 5 yd beside the tank) with a song radius of 22 a spot can reach everyone, so among the spots that do (allIn) the one 2 yalms behind the
        -- REARMOST member of the party along the foe -> tank axis wins (never nearer the tank than that); only when no spot reaches everyone do the per-song covers rank:
        -- Ballad the casters first, March and Minuet the tank and the melee first
        local axisP = (p.x - fp.x) * ux + (p.z - fp.z) * uz
        local err = math.abs(axisP - idealAxis)
        local cin, fin = 0, 0
        for _, q in ipairs(casters or {}) do if dist(p, q) <= reach then cin = cin + 1 end end
        for _, q in ipairs(fighters or {}) do if dist(p, q) <= reach then fin = fin + 1 end end
        local allIn = n == 1 + #others and 1 or 0
        local coneOk = inCone(p) and 0 or 1
        if reach < ST.BARD_SPLIT then
            -- March (no cover): everyone, from the middle. Minuet ('fighters') and Ballad ('casters'): all of that group, then nobody of the other group
            -- within the radius (reach + 1 = 10 yalms, and a yalm of slack)
            local clear = reach + 2
            if cover == 'casters' or cover == 'fighters' then
                local want, avoid = fighters or {}, casters or {}
                if cover == 'casters' then want, avoid = avoid, want end
                local got, heard, far = 0, 0, 0
                local function wanted(q) local e = dist(p, q) if e <= reach then got = got + 1 end far = math.max(far, e) end
                local function other(q) if dist(p, q) <= clear then heard = heard + 1 end end
                for _, q in ipairs(want) do wanted(q) end
                for _, q in ipairs(avoid) do other(q) end
                if cover == 'fighters' then wanted(tp) else other(tp) end
                return { got, -heard, coneOk, -far, sideOk }, near or dist(p, fp) < ST.BARD_FOE_MIN, w, n
            end
            return { allIn, n, coneOk, -w, sideOk }, near or dist(p, fp) < ST.BARD_FOE_MIN, w, n
        end
        if cover == 'casters' then
            return { allIn, cin, tankIn, behind, n, coneOk, sideOk, -err, -w }, near or dist(p, fp) < ST.BARD_FOE_MIN, w, n
        end
        return { allIn, tankIn, behind, fin, n, coneOk, sideOk, -err, -w }, near or dist(p, fp) < ST.BARD_FOE_MIN, w, n
    end
    local function better(a, b)
        for i = 1, #a do
            if math.abs(a[i] - b[i]) > 1e-6 then return a[i] > b[i] end
        end
        return false
    end
    -- every point is scored; the best are tried in order against `ok` (reachable on the navmesh: a cave or a camp may have no room at the ideal spot), at most 400 tries (a wall behind the foe blocks the first hundreds: the sides of the foe come next)
    local cands = {}
    for ia = -36, 10 do
        for il = -20, 20 do
            local a, l = ia * 1.0, il * 1.0
            local p = { x = fp.x + ux * a - uz * l, z = fp.z + uz * a + ux * l }
            local sc, bad, w, n = score(p)
            cands[#cands + 1] = { p = p, sc = sc, bad = bad, w = w, n = n }
        end
    end
    table.sort(cands, function(x, y)
        if x.bad ~= y.bad then return not x.bad end
        return better(x.sc, y.sc)
    end)
    local best, bestS, bestW, bestN, tries = nil, nil, nil, nil, 0
    for _, c in ipairs(cands) do
        if tries >= 400 then break end
        tries = tries + 1
        if ok == nil or ok(c.p) then best, bestS, bestW, bestN = c.p, c.sc, c.w, c.n break end
    end
    if best == nil then return nil, { why = 'none reachable', tried = tries } end
    local total = 1 + #others
    local info = { spot = best, worst = bestW, covered = bestN, out = total - (bestN or 0), u = { x = ux, z = uz }, allIn = bestS[1] == 1 and reach >= ST.BARD_SPLIT }
    if me ~= nil then
        local sc, bad = score(me)
        local k = reach < ST.BARD_SPLIT and 3 or 4
        local asGood = not bad
        for i = 1, k do asGood = asGood and sc[i] >= bestS[i] end
        if asGood then info.inplace = true return nil, info end
    end
    return best, info
end

-- CONE-AWARE SPOT. The foe's front cone is +-45 degrees of its facing (+ a 3 degree margin here). Given a wanted spot `g`, the foe pose (`rot` in units) and
-- the members she must reach, return the point nearest to g that is inside `reach` of every member and has the least cone exposure: g itself when it is
-- outside the cone; a point outside the cone when one exists inside reach; else the point at the cone edge (the exposure is the units short of the
-- edge, 0 outside). Pure: tables in, table out. Returns the point and its exposure.
ST.CONE_HALF_UNITS = 34         -- 48 degrees: the 45 degree cone of the engine and conf_brd_move + 3 degrees of margin
function ST.coneExposure(fp, p)
    if fp == nil or fp.rot == nil then return 0 end
    local d = math.abs(ST.facingAngle(fp, p))
    return d < ST.CONE_HALF_UNITS and (ST.CONE_HALF_UNITS - d) or 0
end

function ST.conePick(fp, g, members, reach)
    local ex0 = ST.coneExposure(fp, g)
    if ex0 == 0 or #members == 0 then return g, ex0 end
    local function worst(p)
        local w = 0
        for _, m in ipairs(members) do
            local d = math.sqrt((p.x - m.x) ^ 2 + (p.z - m.z) ^ 2)
            if d > w then w = d end
        end
        return w
    end

    local best, bestEx, bestD = nil, nil, nil
    for _, r in ipairs({ 0, 1.5, 3, 4.5, 6, 7.5, 9 }) do
        for k = 0, (r == 0 and 0 or 23) do
            local a = k * math.pi / 12
            local p = { x = g.x + r * math.cos(a), z = g.z + r * math.sin(a) }
            local dfoe = math.sqrt((p.x - fp.x) ^ 2 + (p.z - fp.z) ^ 2)
            if dfoe >= 4 and worst(p) <= reach then
                local ex = ST.coneExposure(fp, p)
                if best == nil or ex < bestEx - 1e-6 or (math.abs(ex - bestEx) <= 1e-6 and r < bestD) then best, bestEx, bestD = p, ex, r end
            end
        end
    end

    if best == nil or bestEx >= ex0 then return g, ex0 end
    return best, bestEx
end

-- the anchors a stand line may name -> the row target rule that finds the entity (the row's own target is only the condition's subject then)
ST.ANCHORS = { foe = 'foe', tank = 'ally_tank', healer = 'ally_healer', caster = 'ally_caster', foe_target = 'ally_foe_target', sam = 'ally_sam' }
ST.ANCHOR_ORDER = { 'foe', 'tank', 'healer', 'caster', 'sam', 'foe_target' }
-- who a stand may be NEXT TO: a role or a job (never a name: one list for every party)
ST.NEXT_ROLES = { tank = true, healer = true, caster = true, melee = true, WHM = 3, SCH = 20, BLM = 4, RDM = 5, BRD = 10, RNG = 11, THF = 6, SAM = 12, NIN = 13, PLD = 7, WAR = 1, MNK = 2, DRK = 8, DRG = 14 }
ST.NEXT_ORDER = { 'tank', 'healer', 'caster', 'melee', 'WHM', 'SCH', 'BLM', 'RDM', 'BRD', 'RNG', 'THF', 'SAM', 'NIN', 'PLD', 'WAR', 'MNK', 'DRK', 'DRG' }
-- the sides, in the order the dropdown lists them (the stand angle names; 'backline' and 'fighters' are group spots)
ST.SIDE_ORDER = { 'behind', 'front', 'rear_right', 'rear_left', 'flank_right', 'flank_left', 'any_side', 'backline', 'fighters' }
ST.SIDE_WORDS = { behind = 'behind', front = 'in front of', rear_right = 'at the rear right of', rear_left = 'at the rear left of', flank_right = 'at the right side of',
                  flank_left = 'at the left side of', any_side = 'beside', backline = 'behind', fighters = 'behind' }
ST.ANCHOR_WORDS = { foe = 'the foe', tank = 'the tank', healer = 'the healer', caster = 'the mages', sam = 'the SAM', foe_target = "the foe's target" }
ST.RULE_ANCHOR = { foe = 'foe', ally_tank = 'tank', ally_healer = 'healer', ally_caster = 'caster', ally_foe_target = 'foe_target', ally_sam = 'sam' }

-- v is on the grid lo, lo + step ... hi (floating point safe)
function ST.stepOk(v, lo, hi, step)
    if type(v) ~= 'number' or v ~= v then return false end
    if v < lo - 1e-9 or v > hi + 1e-9 then return false end
    local k = (v - lo) / step
    return abs(k - math.floor(k + 0.5)) < 1e-9
end

-- the farthest a spot may be: a melee spot (`reach`) the weapon reach of the job, a song spot the song reach, else the dropdown's maximum
function ST.yalmsCap(args)
    local cap = ST.YALMS_MAX
    if type(args) == 'table' then
        if type(args.reach) == 'number' and args.reach < cap then cap = args.reach end
        if args.spot == 'song' and ST.SONG_REACH < cap then cap = ST.SONG_REACH end
    end

    return cap
end

-- the yalms a dropdown offers (0.5 steps up to the cap)
function ST.yalmsChoices(cap)
    cap = math.min(cap or ST.YALMS_MAX, ST.YALMS_MAX)
    local out, v = {}, ST.YALMS_MIN
    while v <= cap + 1e-9 do out[#out + 1] = v v = v + ST.YALMS_STEP end
    return out
end

function ST.apartChoices()
    local out, v = {}, ST.APART_MIN
    while v <= ST.APART_MAX + 1e-9 do out[#out + 1] = v v = v + ST.APART_STEP end
    return out
end

-- the whole check of a stand's numbers and names: nil, or field + why
function ST.checkNumbers(a)
    local cap = ST.yalmsCap(a)
    for _, k in ipairs({ 'yalms', 'depth' }) do
        local v = a[k]
        if type(v) == 'number' then
            if not ST.stepOk(v, ST.YALMS_MIN, ST.YALMS_MAX, ST.YALMS_STEP) then return k, k .. ' must be 0.5 to 20 yalms in steps of 0.5' end
            if v > cap + 1e-9 then return k, string.format('%s may not be more than %s yalms here (weapon or song reach)', k, tostring(cap)) end
        end
    end

    for _, k in ipairs({ 'apart', 'spacing' }) do
        local v = a[k]
        if v ~= nil and not ST.stepOk(v, ST.APART_MIN, ST.APART_MAX, ST.APART_STEP) then return k, k .. ' must be 1 to 5 yalms in steps of 0.5' end
    end

    if a.anchor ~= nil and ST.ANCHORS[a.anchor] == nil then return 'anchor', 'anchor must be foe, tank, healer, caster, sam or foe_target' end
    if a.next_to ~= nil and ST.NEXT_ROLES[a.next_to] == nil then return 'next_to', 'next_to must be a role (tank, healer, caster, melee) or a job (WHM, BLM, ...)' end
    return nil
end

-- the point on the circle of radius `r` around `t` that is `d` yalms from `n`: of the two such points the one nearest `near` ({ x, z }).
-- No such point: the circle point nearest the neighbour when it is too far, else `near` unchanged.
function ST.circleNear(t, r, n, d, near)
    local dx, dz = n.x - t.x, n.z - t.z
    local L = math.sqrt(dx * dx + dz * dz)
    if L < 1e-6 then return near end
    local ux, uz = dx / L, dz / L
    if L > r + d then return { x = t.x + ux * r, z = t.z + uz * r } end
    if L < abs(r - d) then return near end
    local a = (r * r - d * d + L * L) / (2 * L)
    local h2 = r * r - a * a
    local h = h2 > 0 and math.sqrt(h2) or 0
    local mx, mz = t.x + ux * a, t.z + uz * a
    local p1, p2 = { x = mx - uz * h, z = mz + ux * h }, { x = mx + uz * h, z = mz - ux * h }
    local d1 = (p1.x - near.x) ^ 2 + (p1.z - near.z) ^ 2
    local d2 = (p2.x - near.x) ^ 2 + (p2.z - near.z) ^ 2
    if d1 <= d2 then return p1 end
    return p2
end

local function fmtn(v)
    if v == math.floor(v) then return string.format('%d', v) end
    return (string.format('%.2f', v):gsub('0+$', ''):gsub('%.$', ''))
end

-- the sentence of a stand line (the right half of the bar): 'Stand 12 yalms behind the tank, next to the WHM, 2 yalms apart'
-- rule = the row's target rule (the anchor when args.anchor is absent), a = the action args
function ST.describe(rule, a)
    a = a or {}
    local anchor = a.anchor or ST.RULE_ANCHOR[rule] or 'foe'
    local who = ST.ANCHOR_WORDS[anchor] or 'the foe'
    local side = a.angle
    if side == 'behind_dds' then
        return string.format("Stand %s yalms behind the foe, behind the damage dealers, beside the other healer", fmtn(a.yalms or ST.HEALER_BEHIND_FOE))
    end
    if side == 'backline' then
        local y = a.yalms or a.depth or ST.BACKLINE_DEPTH
        local ap = a.apart or a.spacing or ST.BACKLINE_SPACING
        return string.format("Stand %s yalms behind %s, in the mages' line, %s yalms apart", fmtn(y), who, fmtn(ap))
    elseif side == 'behind_mages' then
        return "Stand behind the mages, on the line from the foe, so Ballad reaches every one of them"
    elseif side == 'fighters' then
        return string.format('Stand between the fighters, beside %s', who)
    elseif side == 'band' then
        return "Stand in the casters' band, at the healer"
    end

    local name = type(side) == 'string' and side or nil
    if name == nil and type(side) == 'number' then
        name = ({ [0] = 'front', [180] = 'behind', [90] = 'flank_right', [270] = 'flank_left', [135] = 'rear_right', [225] = 'rear_left' })[side % 360]
    end

    local words = name ~= nil and ST.SIDE_WORDS[name] or string.format('at %s degrees from', fmtn(tonumber(side) or 0))
    local out
    if a.yalms ~= nil then out = string.format('Stand %s yalms %s %s', fmtn(a.yalms), words, who) else out = string.format('Stand %s %s', words, who) end
    if a.next_to ~= nil then
        out = out .. ', next to the ' .. tostring(a.next_to)
        if a.apart ~= nil then out = out .. ', ' .. fmtn(a.apart) .. ' yalms apart' end
    end

    return out
end

-----------------------------------
-- conditions: facing tests
-----------------------------------
-- `who` is behind / in front of / beside `of` (frame: the facing of `of`; tolerance = the full cone width in degrees, default 90)
function ST.test(kind, who, of, foe, frame, tolerance)
    local wp, op = pose(who), pose(of)
    if wp == nil or op == nil then return false end
    local fp = foe ~= nil and pose(foe) or nil
    frame = ST.frameFor(frame or 'rotation', op, fp)
    local rot = ST.rotRef(frame, op, fp)
    if rot == nil then return false end
    local d = fold(ST.worldAngle(op, wp) - rot)
    local cone = ST.coneUnits(tolerance or 90)
    if kind == 'behind' then return ST.behind(d, cone) end
    if kind == 'front' then return ST.infront(d, cone) end
    if kind == 'side' then return ST.beside(d, cone) end
    return false
end

-- `of` is turned toward `who` (tolerance = the full cone width in degrees around the line to `who`, default 90)
function ST.facing(of, who, tolerance)
    local op, wp = pose(of), pose(who)
    if op == nil or wp == nil or op.rot == nil then return false end
    return abs(ST.facingAngle(op, wp)) < ST.coneUnits(tolerance or 90) / 2
end

-----------------------------------
-- execution: SQUAD_FLANK through the host where it fits, else pathTo (never the human)
-----------------------------------
ST.FLANK_NEAR = 0.3         -- the controller's fixed distances: behind the foe 1.2, behind the tank 0.7; a row asking for these gets the var

-- which controller mode a stand request equals, or nil. mode 1: behind the foe (X 1.2), mode 2: behind the tank (X 0.7, foe on the tank)
function ST.flankMode(targetRule, angleDeg, yalms, facing)
    if angleDeg ~= 180 then return nil end
    if targetRule == 'foe' and abs((yalms or 3) - 1.2) <= ST.FLANK_NEAR then return 1 end
    if targetRule == 'ally_tank' and facing == 'from_foe' and abs((yalms or 3) - 0.7) <= ST.FLANK_NEAR then return 2 end
    return nil
end

return ST
