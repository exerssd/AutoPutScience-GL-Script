-- Skrip ini mengatur portal, mengisi area dengan Science Station, dan mengambil drop saat stok habis.

if os and os.time then
    math.randomseed(os.time())
elseif getTime then
    math.randomseed(getTime())
end

-- ID item dan ukuran world bawaan; nilai item dapat diubah lewat UI.
local STATION_ID     = 928
local PATH_MARKER_ID = 1684
local PORTAL_ID      = 546
local BEDROCK_ID     = 8

local WORLD_WIDTH    = 99
local WORLD_HEIGHT   = 53

-- Area pojok kiri bawah yang dikosongkan sebagai ruang.
local ROOM_ENABLED   = true
local ROOM_WIDTH     = 10
local ROOM_HEIGHT    = 5

-- Jeda acak untuk pemasangan, reaksi, pengaturan portal, dan pergantian baris (ms).
local PLACE_MIN      = 55
local PLACE_MAX      = 105
local REACTION_MIN   = 35
local REACTION_MAX   = 80
local WRENCH_MIN     = 180
local WRENCH_MAX     = 320
local ROW_DELAY_MIN  = 110
local ROW_DELAY_MAX  = 240

-- Jeda istirahat singkat berkala selama aksi pemasangan.
local BREAK_EVERY_MIN = 90
local BREAK_EVERY_MAX = 140
local MICRO_BREAK_MIN = 350
local MICRO_BREAK_MAX = 650

-- Batas jangkauan, waktu tunggu, percobaan ulang, dan jumlah pemeriksaan.
local REACH            = 1
local PLACE_WAIT       = 450
local PLACE_TRY        = 3
local MOVE_WAIT        = 1500
local MOVE_PER_TILE    = 45
local STUCK_RETRY      = 600
local DIALOG_WAIT      = 1800
local VERIFY_TRIES     = 3
local ROW_RECHECK      = 3
local FINAL_PASSES     = 6
local MAX_FAIL         = 4

local COLLECT_FLOATING = true
local RESTOCK_TRIES    = 5
local PICKUP_WAIT      = 500
local RUN_PORTAL_SETUP = true

-- Status bersama untuk menghentikan proses, menangani dialog, dan mencatat kegagalan.
local running       = false
local token         = 0
local pendingConfig = nil
local dialogDone    = false
local loggedKinds   = {}
local portalAbort   = false
local verifyDest    = nil
local portalRow     = {}

local failCount     = {}
local attempts      = {}
local OUT_OF_STOCK  = false

local actionCounter = 0
local nextBreakAt   = math.random(BREAK_EVERY_MIN, BREAK_EVERY_MAX)

-- Adapter API aman dan fungsi bantu untuk membaca world, inventory, posisi, serta jeda.

local function try(f, ...) local ok, r = pcall(f, ...) if ok then return r end end
local function log(s) try(LogToConsole, s) end
local function key(x, y) return y * 1000 + x end
local function me() return try(GetLocal) or try(getLocal) end
local function tile(x, y) return try(GetTile, x, y) or try(getTile, x, y) end

local PASSABLE_FG = {
    [0] = true, [6] = true, [12] = true, [546] = true, [548] = true,
    [1422] = true, [1684] = true
}

local function isWalkable(x, y)
    local t = tile(x, y)
    if not t then return false end
    if t.fg == BEDROCK_ID then return false end
    if PASSABLE_FG[t.fg] then return true end
    local info = try(GetItemInfo, t.fg) or try(getItemInfo, t.fg)
    if info and info.collisionType then
        return info.collisionType == 0 or info.collisionType == 2 or info.collisionType == 3
    end
    return false
end

local function randSleep(minMs, maxMs)
    if maxMs < minMs then maxMs = minMs end
    Sleep(math.random(minMs, maxMs))
end

local function tickHumanAction()
    actionCounter = actionCounter + 1
    if actionCounter >= nextBreakAt then
        randSleep(MICRO_BREAK_MIN, MICRO_BREAK_MAX)
        actionCounter = 0
        nextBreakAt = math.random(BREAK_EVERY_MIN, BREAK_EVERY_MAX)
    end
end

local function sendRaw(pkt)
    if SendPacketRaw then
        SendPacketRaw(false, pkt)
    elseif sendPacketRaw then
        sendPacketRaw(false, pkt)
    end
end

local function worldSize()
    local w, h = WORLD_WIDTH, WORLD_HEIGHT
    local ok, map = pcall(getWorldTileMap)
    if ok and map and map.size and map.size.x and map.size.y
       and map.size.x > 0 and map.size.y > 0 then
        w, h = map.size.x - 1, map.size.y - 1
    end
    for y = 0, 59 do
        local t = tile(0, y)
        if t and t.fg == BEDROCK_ID then
            h = math.max(1, y - 1)
            break
        end
    end
    return w, h
end

local function myPos()
    local p = me()
    if not p then return -1, -1 end
    return math.floor((p.posX + 10) / 32), math.floor((p.posY + 15) / 32)
end

local function invCount(targetId)
    local inv = try(GetInventory) or try(getInventory) or {}
    for _, it in pairs(inv) do
        if it.id == targetId then return it.amount or 0 end
    end
    return 0
end

local function dumpInventory()
    local inv = try(GetInventory) or try(getInventory) or {}
    for _, it in pairs(inv) do
        log("`6   ID " .. tostring(it.id) .. " x" .. tostring(it.amount or 0))
    end
end

local function inReach(x, y, r)
    local reachDist = r or REACH
    local px, py = myPos()
    return px >= 0 and math.abs(px - x) <= reachDist and math.abs(py - y) <= reachDist
end

-- Tentukan dan cache baris portal agar tidak mengganggu ruang yang dikosongkan.

local function computePortalY(x, W, H)
    if ROOM_ENABLED and x < ROOM_WIDTH then
        local roomTopY = H - ROOM_HEIGHT + 1
        for checkY = roomTopY - 1, 1, -1 do
            local t = tile(x, checkY)
            if t and t.fg ~= 0 and t.fg ~= PORTAL_ID and t.fg ~= STATION_ID then
                return math.max(1, checkY - 1)
            end
        end
        return math.max(1, roomTopY - 2)
    end
    return H
end

local function buildPortalRows(W, H)
    portalRow = {}
    for x = 0, W do
        portalRow[x] = computePortalY(x, W, H)
    end
end

local function getPortalY(x, W, H)
    return portalRow[x] or computePortalY(x, W, H)
end

local function isRestrictedZone(x, y, W, H)
    return y >= getPortalY(x, W, H)
end

local function isValidStationTarget(x, y, W, H)
    if x < 0 or y < 0 or x > W or y > H then return false end
    if isRestrictedZone(x, y, W, H) then return false end
    local t = tile(x, y)
    return t ~= nil and t.fg == 0
end

-- Navigasi ke titik berdiri yang aman dan pemilihan posisi yang dapat dijangkau.

local function moveTo(sx, sy, tk)
    if not running or token ~= tk then return false end
    local px, py = myPos()
    if px == sx and py == sy then return true end

    local dist    = math.abs(px - sx) + math.abs(py - sy)
    local maxWait = MOVE_WAIT + dist * MOVE_PER_TILE

    try(FindPath, sx, sy)

    local t, lastX, lastY, still = 0, px, py, 0
    while t < maxWait do
        if not running or token ~= tk then return false end
        px, py = myPos()
        if px == sx and py == sy then
            Sleep(45)
            randSleep(REACTION_MIN, REACTION_MAX)
            return true
        end

        local step = math.random(16, 24)
        Sleep(step)
        t = t + step

        if px == lastX and py == lastY then
            still = still + step
            if still >= STUCK_RETRY then
                try(FindPath, sx, sy)
                still = 0
            end
        else
            lastX, lastY, still = px, py, 0
        end
    end
    return false
end

local STAND_OFFSETS = {
    {0, 1}, {-1, 1}, {1, 1},
    {-1, 0}, {1, 0},
    {0, -1}, {-1, -1}, {1, -1}
}

local function standList(x, y, W, H)
    local list = {}
    for _, o in ipairs(STAND_OFFSETS) do
        local cx, cy = x + o[1], y + o[2]
        if cx >= 0 and cy >= 0 and cx <= W and cy <= H then
            if not (cx == x and cy == y) and not isRestrictedZone(cx, cy, W, H) then
                if isWalkable(cx, cy) then
                    list[#list + 1] = {cx, cy}
                end
            end
        end
    end
    return list
end

-- Sistem portal: periksa stok, pasang marker dan portal, lalu verifikasi tujuan portal.

local COMMON_PORTALS = {546, 548, 1226, 1422, 12}

local function resolvePortalId()
    if invCount(PORTAL_ID) > 0 then return PORTAL_ID end
    for _, pid in ipairs(COMMON_PORTALS) do
        if invCount(pid) > 0 then
            log("`6[INFO] Auto-deteksi Portal ID di tas: " .. pid)
            PORTAL_ID = pid
            return pid
        end
    end
    return nil
end

local function wrenchTile(x, y)
    local p = me()
    if not p or not inReach(x, y, 2) then return false end
    sendRaw({
        type  = 3,
        value = 32,
        state = 32,
        px    = x,
        py    = y,
        x     = p.posX,
        y     = p.posY
    })
    return true
end

local function waitForTile(x, y, itemId, maxMs, tk)
    local t = 0
    while t < maxMs do
        if not running or token ~= tk then return false end
        local c = tile(x, y)
        if c and c.fg == itemId then return true end
        local step = math.random(16, 25)
        Sleep(step)
        t = t + step
    end
    return false
end

local function normDest(v)
    return (tostring(v or ""):gsub("%s", ""):upper())
end

local function waitDialog(tk)
    local waited = 0
    while waited < DIALOG_WAIT do
        if dialogDone or not running or token ~= tk then break end
        Sleep(40)
        waited = waited + 40
    end
    return dialogDone
end

local function verifyPortal(cfg, tk)
    local want        = normDest(cfg.dest)
    local wantNoColon = (want:gsub("^:", ""))

    for attempt = 1, VERIFY_TRIES do
        if not running or token ~= tk then return false end
        randSleep(120, 220)

        verifyDest    = nil
        dialogDone    = false
        pendingConfig = { x = cfg.x, y = cfg.y, kind = cfg.kind, id = cfg.id, dest = cfg.dest, mode = "verify" }
        wrenchTile(cfg.x, cfg.y)
        waitDialog(tk)
        pendingConfig = nil

        local got = normDest(verifyDest)
        if dialogDone and verifyDest ~= nil and (got == want or got == wantNoColon) then
            return true
        end

        log("`6[VERIFY] " .. cfg.x .. "," .. cfg.y .. " dest terbaca '" .. tostring(verifyDest) ..
            "' (harus '" .. cfg.dest .. "') percobaan " .. attempt)

        dialogDone    = false
        pendingConfig = cfg
        wrenchTile(cfg.x, cfg.y)
        waitDialog(tk)
        pendingConfig = nil
    end

    log("`4[PORTAL GAGAL] Destination " .. cfg.dest .. " tidak masuk di " .. cfg.x .. "," .. cfg.y)
    return false
end

local function placePortalNode(x, y, itemId, cfgType, idVal, destVal, preferBelow, tk)
    if not running or token ~= tk then return false end

    local t = tile(x, y)
    if not t then
        log("`4[SKIP] Tile " .. x .. "," .. y .. " tidak terbaca")
        return false
    end
    if t.fg == 6 or t.fg == BEDROCK_ID then return true end

    if t.fg ~= 0 and t.fg ~= itemId then
        log("`4[BLOCKED] " .. x .. "," .. y .. " sudah terisi fg=" .. tostring(t.fg))
        return false
    end

    local needPlace = (t.fg ~= itemId)

    if needPlace and invCount(itemId) <= 0 then
        log("`4[STOP] Stok item ID " .. itemId .. " = 0. Cek ID item di inventory.")
        portalAbort = true
        return false
    end

    local cfg = {
        x    = x,
        y    = y,
        kind = cfgType,
        id   = tostring(idVal or ""),
        dest = tostring(destVal or "")
    }

    local px, py = myPos()
    if (px == x and py == y) or not inReach(x, y, 2) then
        local dirOffsets = preferBelow
            and {{0,1}, {-1,1}, {1,1}, {0,2}}
            or  {{0,-1}, {-1,-1}, {1,-1}, {0,-2}}

        local moved = false
        for _, o in ipairs(dirOffsets) do
            if not running or token ~= tk then return false end
            local sx, sy = x + o[1], y + o[2]
            if isWalkable(sx, sy) then
                if moveTo(sx, sy, tk) then
                    px, py = myPos()
                    if not (px == x and py == y) and inReach(x, y, 2) then
                        moved = true
                        break
                    end
                end
            end
        end

        if not moved then
            log("`4[SKIP] Tidak ada titik berdiri valid dekat " .. x .. "," .. y)
            return false
        end
    end

    if needPlace then
        dialogDone    = false
        pendingConfig = cfg

        local placed = false
        for _ = 1, PLACE_TRY do
            if not running or token ~= tk then pendingConfig = nil return false end
            if invCount(itemId) <= 0 then
                pendingConfig = nil
                portalAbort = true
                log("`4[STOP] Stok item ID " .. itemId .. " habis di tengah jalan.")
                return false
            end

            local p = me()
            if not p then pendingConfig = nil return false end
            sendRaw({
                type  = 3,
                value = itemId,
                state = 32,
                px    = x,
                py    = y,
                x     = p.posX,
                y     = p.posY
            })

            if waitForTile(x, y, itemId, PLACE_WAIT, tk) then
                placed = true
                break
            end
        end

        if not placed then
            pendingConfig = nil
            local c = tile(x, y)
            log("`4[GAGAL PUT] " .. x .. "," .. y .. " tetap fg=" .. tostring(c and c.fg))
            return false
        end

        tickHumanAction()

        for _ = 1, 12 do
            if dialogDone or not running or token ~= tk then break end
            Sleep(40)
        end
    end

    if not dialogDone then
        for _ = 1, 3 do
            if not running or token ~= tk then pendingConfig = nil return false end
            dialogDone    = false
            pendingConfig = cfg

            wrenchTile(x, y)

            local waited = 0
            while waited < DIALOG_WAIT do
                if dialogDone or not running or token ~= tk then break end
                Sleep(40)
                waited = waited + 40
            end

            if dialogDone then break end
        end
    end

    local done = dialogDone
    pendingConfig = nil

    if not done then
        log("`6[WARN] Dialog tidak merespon di " .. x .. "," .. y)
        return false
    end

    randSleep(WRENCH_MIN, WRENCH_MAX)

    if cfgType == "portal" and cfg.dest ~= "" then
        return verifyPortal(cfg, tk)
    end
    return true
end

local function preflightPortals(W)
    local need = W + 1

    local mk = invCount(PATH_MARKER_ID)
    if mk <= 0 then
        log("`4[PREFLIGHT] Path Marker ID " .. PATH_MARKER_ID .. " tidak ada di tas. Isi tas:")
        dumpInventory()
        return false
    end

    local pid = resolvePortalId()
    if not pid then
        log("`4[PREFLIGHT] Portal ID " .. PORTAL_ID .. " tidak ada di tas. Isi Portal Item ID lewat UI. Isi tas:")
        dumpInventory()
        return false
    end

    local pc = invCount(pid)
    log("`2[PREFLIGHT] Marker " .. mk .. "/" .. need .. " | Portal(" .. pid .. ") " .. pc .. "/" .. need)
    if mk < need or pc < need then
        log("`6[PREFLIGHT] Stok kurang dari " .. need .. ", proses akan berhenti saat stok habis.")
    end
    return true
end

local function runPortalPhase(W, H, tk)
    portalAbort = false

    log("`2[FASE 1] Pasang Path Marker (Kiri -> Kanan, y=0)...")
    local okM, failM = 0, 0
    for x = 0, W do
        if not running or token ~= tk then return false end
        if placePortalNode(x, 0, PATH_MARKER_ID, "marker", tostring(x + 1), "", true, tk) then
            okM = okM + 1
        else
            failM = failM + 1
        end
        if portalAbort then return false end
    end
    log("`2[FASE 1] Selesai: ok=" .. okM .. " gagal=" .. failM)

    if not running or token ~= tk then return false end
    randSleep(ROW_DELAY_MIN, ROW_DELAY_MAX)

    local activePortalId = resolvePortalId()
    if not activePortalId then
        log("`4[FASE 2] Portal ID tidak ditemukan di tas. Isi tas:")
        dumpInventory()
        return false
    end

    log("`2[FASE 2] Pasang Portal ID " .. activePortalId .. " (Kiri -> Kanan, Dest :2 .. :" .. (W + 1) .. ")...")
    local okP, failP, failList = 0, 0, {}
    for x = 0, W do
        if not running or token ~= tk then return false end
        local portalY  = getPortalY(x, W, H)
        local nextDest = (x < W) and (":" .. tostring(x + 2)) or ""

        if placePortalNode(x, portalY, activePortalId, "portal", "", nextDest, false, tk) then
            okP = okP + 1
        else
            failP = failP + 1
            if #failList < 20 then failList[#failList + 1] = x .. "," .. portalY end
        end
        if portalAbort then return false end
    end

    log("`2[FASE 2] Selesai: ok=" .. okP .. " gagal=" .. failP)
    if failP > 0 then
        log("`6[FASE 2] Gagal @ " .. table.concat(failList, " | "))
    end
    return true
end

-- Sistem Science Station: kumpulkan drop, isi area dalam cluster, dan ulangi tile yang gagal.

local function findFloating(targetId)
    local list = {}
    local objs = try(GetObjectList) or try(getObjectList) or {}
    local px, py = myPos()

    for _, o in pairs(objs) do
        local oid = tonumber(o.itemid or o.id) or 0
        if oid == targetId then
            local ox = o.pos and o.pos.x or o.posX or o.x
            local oy = o.pos and o.pos.y or o.posY or o.y
            if ox and oy then
                local tx = math.floor(ox / 32)
                local ty = math.floor(oy / 32)
                local dist = math.abs(px - tx) + math.abs(py - ty)
                list[#list + 1] = {
                    tx     = tx,
                    ty     = ty,
                    amount = o.amount or 1,
                    dist   = dist
                }
            end
        end
    end

    table.sort(list, function(a, b) return a.dist < b.dist end)
    return list
end

local function collectFloating(tk)
    local drops = findFloating(STATION_ID)
    if #drops == 0 then return false end

    for _, d in ipairs(drops) do
        if not running or token ~= tk then return false end
        log("`6[RESTOCK] Menuju drop Science Station @ " .. d.tx .. "," .. d.ty .. " (x" .. d.amount .. ")")

        moveTo(d.tx, d.ty, tk)
        randSleep(PICKUP_WAIT, PICKUP_WAIT + 200)

        if invCount(STATION_ID) <= 0 then
            for _, o in ipairs({{0,0}, {-1,0}, {1,0}, {0,-1}, {0,1}}) do
                if not running or token ~= tk then return false end
                local nx, ny = d.tx + o[1], d.ty + o[2]
                if isWalkable(nx, ny) then
                    moveTo(nx, ny, tk)
                    randSleep(200, 350)
                    if invCount(STATION_ID) > 0 then break end
                end
            end
        end

        if invCount(STATION_ID) > 0 then
            log("`2[RESTOCK] Berhasil ambil! Stok sekarang: " .. invCount(STATION_ID))
            return true
        end
    end

    return invCount(STATION_ID) > 0
end

local function ensureStock(tk)
    if invCount(STATION_ID) > 0 then return true end
    if not COLLECT_FLOATING then return false end

    for i = 1, RESTOCK_TRIES do
        if not running or token ~= tk then return false end
        local drops = findFloating(STATION_ID)
        if #drops == 0 then
            log("`6[RESTOCK] Tidak ada floating Science Station tersisa di world.")
            return false
        end
        log("`6[RESTOCK] Percobaan #" .. i .. " | Ditemukan " .. #drops .. " tumpukan drop di world")
        if collectFloating(tk) then return true end
        randSleep(350, 650)
    end
    return invCount(STATION_ID) > 0
end

local function placeStationAt(x, y, W, H, tk)
    if not isValidStationTarget(x, y, W, H) then return false end

    local px, py = myPos()
    if (px == x and py == y) or not inReach(x, y, REACH) then
        return false
    end

    for _ = 1, PLACE_TRY do
        if not running or token ~= tk then return false end
        if invCount(STATION_ID) <= 0 then return false end

        local p = me()
        if not p then return false end

        sendRaw({
            type  = 3,
            value = STATION_ID,
            state = 32,
            px    = x,
            py    = y,
            x     = p.posX,
            y     = p.posY
        })

        local t = 0
        while t < PLACE_WAIT do
            local check = tile(x, y)
            if check and check.fg == STATION_ID then
                randSleep(PLACE_MIN, PLACE_MAX)
                tickHumanAction()
                return true
            end
            local step = math.random(14, 22)
            Sleep(step)
            t = t + step
        end
    end
    return false
end

-- Isi hingga lima tile yang dapat dijangkau dari satu titik berdiri.
local function fill5FromHere(W, H, dirStep, allowSides, tk)
    if invCount(STATION_ID) <= 0 then return 0 end

    local px, py = myPos()
    local placed = 0

    local offsets = (dirStep == -1)
        and { {1, -1}, {0, -1}, {-1, -1}, {1, 0}, {-1, 0} }
        or  { {-1, -1}, {0, -1}, {1, -1}, {-1, 0}, {1, 0} }

    for _, o in ipairs(offsets) do
        if not running or token ~= tk then break end
        if o[2] ~= 0 or allowSides then
            local tx, ty = px + o[1], py + o[2]
            if isValidStationTarget(tx, ty, W, H) and (failCount[key(tx, ty)] or 0) < MAX_FAIL then
                if invCount(STATION_ID) <= 0 then break end
                if placeStationAt(tx, ty, W, H, tk) then
                    placed = placed + 1
                end
            end
        end
    end

    return placed
end

local function fillTile(x, y, W, H, dirStep, allowSides, tk)
    if not running or token ~= tk then return false end
    if not isValidStationTarget(x, y, W, H) then return true end
    if OUT_OF_STOCK then return false end

    if not ensureStock(tk) then
        OUT_OF_STOCK = true
        return false
    end

    local k = key(x, y)
    if (failCount[k] or 0) >= MAX_FAIL then return false end

    local px, py = myPos()
    local onTile = (px == x and py == y)
    local n = attempts[k] or 0

    -- Gunakan posisi saat ini terlebih dahulu bila target dapat dijangkau.
    if inReach(x, y, REACH) and not onTile then
        if placeStationAt(x, y, W, H, tk) then
            fill5FromHere(W, H, dirStep, allowSides, tk)
            return true
        end
    end

    -- Jika perlu, cari titik berdiri aman di sekitar target.
    local list = standList(x, y, W, H)
    if #list > 0 then
        local startIdx = (n % #list) + 1
        for i = 0, #list - 1 do
            if not running or token ~= tk then return false end
            local pick = list[((startIdx + i - 1) % #list) + 1]
            if moveTo(pick[1], pick[2], tk) then
                Sleep(45)
                px, py = myPos()
                if not (px == x and py == y) and inReach(x, y, REACH) then
                    if placeStationAt(x, y, W, H, tk) then
                        fill5FromHere(W, H, dirStep, allowSides, tk)
                        return true
                    end
                end
            end
        end
    end

    if invCount(STATION_ID) <= 0 then return false end

    attempts[k]  = n + 1
    failCount[k] = (failCount[k] or 0) + 1
    return false
end

local function rowPass(y, W, H, tk)
    local from, to, step = 0, W, 1
    if y % 2 == 1 then from, to, step = W, 0, -1 end

    for x = from, to, step do
        if not running or token ~= tk or OUT_OF_STOCK then return end
        if isValidStationTarget(x, y, W, H) then
            local nearBottom = isRestrictedZone(x, y + 2, W, H) or not isValidStationTarget(x, y + 2, W, H)
            fillTile(x, y, W, H, step, nearBottom, tk)
        end
    end
end

local function countRow(y, W, H)
    local n = 0
    for x = 0, W do
        if isValidStationTarget(x, y, W, H) and (failCount[key(x, y)] or 0) < MAX_FAIL then
            n = n + 1
        end
    end
    return n
end

-- Pengendali utama: jalankan tahap-tahap otomatisasi dan hentikan proses dengan status akhir.

local function stop(msg)
    running, pendingConfig, token = false, nil, token + 1
    try(editToggle, "ass_run", false)
    if msg then
        log(msg)
        local plain = msg:gsub("`%w", "")
        try(sendNotification, plain)
    end
end

local function main(tk)
    if STATION_ID == 0 then
        log("`4STATION_ID belum diisi! Isi inventory kamu:")
        dumpInventory()
        return stop("Isi Science Station ID terlebih dahulu!")
    end

    local W, H = worldSize()
    failCount     = {}
    attempts      = {}
    OUT_OF_STOCK  = false
    loggedKinds   = {}
    portalAbort   = false
    actionCounter = 0
    nextBreakAt   = math.random(BREAK_EVERY_MIN, BREAK_EVERY_MAX)

    buildPortalRows(W, H)
    log("`6World " .. (W + 1) .. "x" .. (H + 1) .. " | portal row x=0: " .. tostring(portalRow[0]) ..
        " | x=" .. ROOM_WIDTH .. ": " .. tostring(portalRow[math.min(ROOM_WIDTH, W)]))

    if RUN_PORTAL_SETUP then
        if not preflightPortals(W) then
            return stop("`4Setup portal dibatalkan: item tidak ada di tas (lihat log).")
        end

        local done = runPortalPhase(W, H, tk)
        if not running or token ~= tk then return end
        if not done then
            return stop("`4Setup portal dihentikan (lihat log).")
        end
        randSleep(ROW_DELAY_MIN, ROW_DELAY_MAX)
    end

    if invCount(STATION_ID) <= 0 then
        if not ensureStock(tk) then
            return stop("`4Stok Science Station di tas = 0 & tidak ada drop di world!")
        end
    end

    log("`2[FASE 3] Fast 5-Tile Auto Put Science Station | Stock: " .. invCount(STATION_ID))

    for y = 0, H do
        if not running or token ~= tk or OUT_OF_STOCK then break end
        rowPass(y, W, H, tk)
        randSleep(ROW_DELAY_MIN, ROW_DELAY_MAX)

        for r = 1, ROW_RECHECK do
            local left = countRow(y, W, H)
            if left == 0 or not running or token ~= tk or OUT_OF_STOCK then break end
            log("`6RECHECK ROW " .. y .. " (" .. left .. " left) #" .. r)
            rowPass(y, W, H, tk)
            randSleep(ROW_DELAY_MIN, ROW_DELAY_MAX)
        end
    end

    for pass = 1, FINAL_PASSES do
        if not running or token ~= tk or OUT_OF_STOCK then break end
        failCount = {}

        local total = 0
        for y = 0, H do total = total + countRow(y, W, H) end
        if total == 0 then break end

        log("`6FINAL PASS " .. pass .. " (" .. total .. " left)")
        for y = 0, H do
            if not running or token ~= tk or OUT_OF_STOCK then break end
            if countRow(y, W, H) > 0 then
                rowPass(y, W, H, tk)
                randSleep(ROW_DELAY_MIN, ROW_DELAY_MAX)
            end
        end
    end

    if not running or token ~= tk then return end

    local missed = 0
    for y = 0, H do
        for x = 0, W do
            if isValidStationTarget(x, y, W, H) then
                missed = missed + 1
            end
        end
    end

    if OUT_OF_STOCK then
        return stop("Stok habis & tidak ada floating item (sisa tile kosong: " .. missed .. ")")
    else
        return stop("Auto Station & Portal selesai (missed: " .. missed .. ")")
    end
end

local function start()
    if running then return end
    if not me() then return stop("Enter the world first") end
    running, token = true, token + 1
    try(editToggle, "ModFly", true)
    try(editToggle, "Antibounce", true)
    local tk = token
    runThread(function()
        local ok, e = pcall(main, tk)
        if not ok then stop(tostring(e)) end
    end)
end

-- UI untuk memulai proses dan mengubah konfigurasi selama sesi.

local ui = UserInterface.new("Auto Science Lite", "CleaningServices")
ui:addLabelApp("Auto Science Lite", "CleaningServices")
ui:addToggleButton("Start / Stop", false, "ass_run")
ui:addTooltip("Setup Portal", "Pasang Path Marker (y=0) & Portal (bawah) dari kiri ke kanan sebelum put station.", "Settings", false)
ui:addToggle("Auto Setup Portal", true, "ass_portal", false)
ui:addTooltip("Room Guard", "Sisakan ruang kosong 10x5 di pojok bawah kiri dan pasang portal di atas pembatasnya.", "Settings", false)
ui:addToggle("Room Guard (Pojok Kiri)", true, "ass_room", false)
ui:addTooltip("Auto Restock", "Ambil floating Science Station secara otomatis di seluruh world jika stok di tas habis.", "Inventory", false)
ui:addToggle("Auto Restock Floating", true, "ass_restock", false)
ui:addInputInt("Station Item ID", tostring(STATION_ID), "Item ID", "e.g. 928", "Inventory", "ass_sid")
ui:addInputInt("Portal Item ID", tostring(PORTAL_ID), "Item ID", "e.g. 546", "Inventory", "ass_pid")
ui:addInputInt("Path Marker Item ID", tostring(PATH_MARKER_ID), "Item ID", "e.g. 1684", "Inventory", "ass_mid")
ui:addInputInt("Min Place Delay (ms)", tostring(PLACE_MIN), "Delay", "e.g. 55", "Schedule", "ass_pmin")
ui:addInputInt("Max Place Delay (ms)", tostring(PLACE_MAX), "Delay", "e.g. 105", "Schedule", "ass_pmax")

function OnValue(vtype, name, value)
    local on = value == true or value == 1 or value == "1" or value == "true"
    if name == "ass_run" then if on then start() else stop() end
    elseif name == "ass_portal" then RUN_PORTAL_SETUP = on
    elseif name == "ass_room" then ROOM_ENABLED = on
    elseif name == "ass_restock" then COLLECT_FLOATING = on
    elseif name == "ass_sid" then STATION_ID = math.max(0, math.floor(tonumber(value) or STATION_ID))
    elseif name == "ass_pid" then PORTAL_ID = math.max(1, math.floor(tonumber(value) or PORTAL_ID))
    elseif name == "ass_mid" then PATH_MARKER_ID = math.max(1, math.floor(tonumber(value) or PATH_MARKER_ID))
    elseif name == "ass_pmin" then
        PLACE_MIN = math.max(30, math.floor(tonumber(value) or PLACE_MIN))
        if PLACE_MAX < PLACE_MIN then PLACE_MAX = PLACE_MIN end
    elseif name == "ass_pmax" then
        PLACE_MAX = math.max(PLACE_MIN, math.floor(tonumber(value) or PLACE_MAX))
    end
end

function OnDraw()
    removeHook("ondraw")
    runCoroutine(function()
        Sleep(6000)
        addCategory("Auto Science Lite", "CleaningServices")
        addIntoModule(ui:generateJSON(), "Auto Science Lite")
    end)
end

-- Hook dialog untuk mengisi konfigurasi marker/portal dan membaca tujuan saat verifikasi.

local function hook(f, name)
    addHook(function(...) local ok, r = pcall(f, ...) return ok and r or false end, name)
end

local function splitPipe(line)
    local parts = {}
    for p in (line .. "|"):gmatch("([^|]*)|") do parts[#parts + 1] = p end
    return parts
end

local function parseDialog(text)
    local d = { inputs = {}, checks = {} }
    for line in text:gmatch("[^\n]+") do
        local p = splitPipe(line)
        if p[1] == "add_text_input" then
            d.inputs[#d.inputs + 1] = { name = p[2] or "", label = p[3] or "", value = p[4] or "" }
        elseif p[1] == "add_checkbox" then
            d.checks[#d.checks + 1] = { name = p[2] or "", value = p[4] or "0" }
        end
    end
    return d
end

local function findDestInput(inputs)
    for _, f in ipairs(inputs) do
        local n, l = f.name:lower(), f.label:lower()
        if n:find("target", 1, true) or n:find("dest", 1, true)
           or l:find("destination", 1, true) or l:find("target", 1, true) then
            return f
        end
    end
end

local function findIdInput(inputs, destField)
    for _, f in ipairs(inputs) do
        if f ~= destField and (f.name:lower() == "door_id" or f.label:lower() == "id") then
            return f
        end
    end
    for _, f in ipairs(inputs) do
        if f ~= destField and f.name:lower():match("id$") then return f end
    end
end

hook(function(v)
    if not running or not pendingConfig then return false end

    local v1 = v.v1 or v[1]
    local v2 = v.v2 or v[2]
    if v1 ~= "OnDialogRequest" then return false end

    local text = tostring(v2 or "")
    local cfg  = pendingConfig

    local dx = text:match("embed_data|tilex|(%-?%d+)")
    local dy = text:match("embed_data|tiley|(%-?%d+)")
    if dx and dy and (tonumber(dx) ~= cfg.x or tonumber(dy) ~= cfg.y) then
        return false
    end

    if not loggedKinds[cfg.kind] then
        loggedKinds[cfg.kind] = true
        local flat = text:gsub("\n", " | ")
        log("`6[DEBUG DIALOG " .. cfg.kind .. "] " .. flat)
    end

    local dialogName = text:match("dialog_name|([^\n|]+)") or text:match("end_dialog|([^\n|]+)")
    if not dialogName then return false end

    local pkt = "action|dialog_return\ndialog_name|" .. dialogName ..
                "\ntilex|" .. cfg.x .. "|\ntiley|" .. cfg.y .. "|\n"

    if cfg.kind == "marker" then
        local inputs = {}
        for fieldName in text:gmatch("add_text_input|([^|\n]+)|") do
            inputs[#inputs + 1] = fieldName
        end
        local field = inputs[1] or "sign_text"
        pkt = pkt .. field .. "|" .. cfg.id .. "\n"
    else
        local d     = parseDialog(text)
        local destF = findDestInput(d.inputs)
        local idF   = findIdInput(d.inputs, destF)

        if cfg.mode == "verify" then
            if destF then
                verifyDest = destF.value
            else
                verifyDest = nil
                local names = {}
                for _, f in ipairs(d.inputs) do names[#names + 1] = f.name .. "(" .. f.label .. ")" end
                log("`4[VERIFY] Field destination tidak ditemukan. Input dialog: " .. table.concat(names, ", "))
            end
            dialogDone = true
            return true
        end

        local hasDest, hasId = false, false
        for _, f in ipairs(d.inputs) do
            local val = f.value
            if f == destF then
                val, hasDest = cfg.dest, true
            elseif f == idF then
                val, hasId = cfg.id, true
            end
            pkt = pkt .. f.name .. "|" .. val .. "\n"
        end
        if not hasDest then pkt = pkt .. "door_target|" .. cfg.dest .. "\n" end
        if not hasId   then pkt = pkt .. "door_id|" .. cfg.id .. "\n" end
        for _, c in ipairs(d.checks) do
            pkt = pkt .. c.name .. "|" .. c.value .. "\n"
        end
    end

    if not loggedKinds.pkt_sent then
        loggedKinds.pkt_sent = true
        local flat = pkt:gsub("\n", " ; ")
        log("`6[PACKET " .. cfg.kind .. "] " .. flat)
    end

    if SendPacket then
        SendPacket(2, pkt)
    elseif sendPacket then
        sendPacket(2, pkt)
    end

    dialogDone = true
    return true
end, "onVariant")

applyHook()
try(sendNotification, "Loaded Auto Science Lite")