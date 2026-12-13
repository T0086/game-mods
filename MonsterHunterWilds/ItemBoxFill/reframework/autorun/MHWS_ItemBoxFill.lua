-- MHWS_ItemBoxFill.lua  v1.0.0
-- 把道具箱里的消耗品（药品/弹药/瓶/道具，含调和原料）补到 (9999 - 余量)；怪物素材(MATERIAL)不动
-- idea: T0086    实现: 空游
-- 用法：按 Insert → REFramework 菜单 → "道具箱填充" → 「试一项」→「执行填充」
--
-- 实测结论（2026-12-11，游戏版本 1.042）：
--   app.ItemDef.BOX_ITEM_MAX = 9999   箱子每格上限
--   app.ItemDef.MaxCount(id) = 身上携带上限（回复药10/火炎弹60），不是箱子
--   app.ItemUtil.getItemCapacity(id, BOX) 恒返回 0，不可用
--   app.ItemUtil.getItemNum(id, BOX) = 箱内现有数量（已验证：回复药184、火炎弹300）
--   app.ItemUtil.getSellItem(id, qty, STOCK_TYPE.BOX) 往箱子里加

local P = "[箱填] "
local function logi(s) log.info(P .. tostring(s)) end
local function safe(fn) local ok, v = pcall(fn) if ok then return v end return nil end

local M = {}
local inited, last_err = false, nil

-- 余量预设：目标 = 9999 - 余量
local PRESETS = { 99, 0, 999, 9000, 5000 }   -- 9900 / 9999 / 9000 / 999 / 4999
local margin_idx = 1
local function margin() return PRESETS[margin_idx] end

local function resolve_sig(td, sigs)
    if not td then return nil, nil end
    for _, s in ipairs(sigs) do
        local m = safe(function() return td:get_method(s) end)
        if m then return m, s end
    end
    return nil, nil
end

local function by_name(td, name)
    local out = {}
    if not td then return out end
    local ms = safe(function() return td:get_methods() end)
    if not ms then return out end
    local n = safe(function() return #ms end) or 0
    for i = 0, n - 1 do
        local m = safe(function() return ms[i] end)
        if m ~= nil then
            if safe(function() return m:get_name() end) == name then
                local pc = 0
                local pt = safe(function() return m:get_param_types() end)
                if pt then pc = safe(function() return #pt end) or 0 end
                out[#out + 1] = { m = m, pc = pc }
            end
        end
    end
    return out
end

local function enum_map(type_name)
    local out = {}
    local tt = sdk.find_type_definition(type_name)
    if not tt then return out end
    local fields = safe(function() return tt:get_fields() end)
    if not fields then return out end
    local n = safe(function() return #fields end) or 0
    for i = 0, n - 1 do
        local fld = safe(function() return fields[i] end)
        if fld ~= nil then
            local nm = safe(function() return fld:get_name() end)
            local v = safe(function() return fld:get_data() end)
            if nm ~= nil and nm ~= "value__" and v ~= nil then out[nm] = v end
        end
    end
    return out
end

local function init()
    local U = sdk.find_type_definition("app.ItemUtil")
    local D = sdk.find_type_definition("app.ItemDef")

    M.sell, M.sigSell = resolve_sig(U, {
        "getSellItem(app.ItemDef.ID, System.Int16, app.ItemUtil.STOCK_TYPE)",
        "getSellItem(app.ItemDef.ID, System.Int16)",
    })
    M.num, M.sigNum = resolve_sig(U, { "getItemNum(app.ItemDef.ID)" })
    M.itype, M.sigType = resolve_sig(D, { "Type(app.ItemDef.ID)" })
    M.rawName = resolve_sig(D, { "RawName(app.ItemDef.ID)" })
    local msgTD = sdk.find_type_definition("via.gui.message")
    M.msg = resolve_sig(msgTD, { "get(System.Guid)", "get(System.Guid, via.Language)" })

    local BOX = nil
    local st = sdk.find_type_definition("app.ItemUtil.STOCK_TYPE")
    if st then BOX = safe(function() return st:get_field("BOX") end) end
    M.BOX = BOX

    local f = safe(function() return D:get_field("BOX_ITEM_MAX") end)
    local boxMax = f and tonumber(tostring(safe(function() return f:get_data() end)))
    M.boxMax = boxMax or 9999

    M.TYPES = enum_map("app.ItemDef.TYPE")
    M.IDS = enum_map("app.ItemDef.ID")
    M.num_over = by_name(U, "getItemNum")

    logi(string.format("初始化 v1.0.0 sell=%s num=%s boxMax=%s", tostring(M.sigSell), tostring(M.sigNum), tostring(M.boxMax)))
end

local function ensure()
    if inited then return last_err == nil end
    local ok, err = pcall(init)
    inited = true
    if not ok then
        last_err = tostring(err)
        logi("初始化失败: " .. last_err)
        return false
    end
    return true
end

local function id_list()
    local ids = {}
    for name, v in pairs(M.IDS) do
        local n = tonumber(tostring(v))
        if n and n > 0 and name ~= "INVALID" and name ~= "NONE" then
            ids[#ids + 1] = { name = name, id = n }
        end
    end
    table.sort(ids, function(a, b) return a.id < b.id end)
    return ids
end

local function tname(v)
    if v == nil then return "nil" end
    local num = tonumber(tostring(v))
    for k, val in pairs(M.TYPES) do
        if num ~= nil and tonumber(tostring(val)) == num then return k end
    end
    return "T?" .. tostring(v)
end

local function item_name(id)
    if not (M.rawName and M.msg) then return nil end
    local guid = safe(function() return M.rawName:call(nil, id) end)
    if not guid then return nil end
    local s = safe(function() return M.msg:call(nil, guid) end)
    if s == nil then return nil end
    return tostring(s)
end

local function cur_num(id)
    if M.num then
        local r = safe(function() return M.num:call(nil, id) end)
        if r ~= nil then return tonumber(tostring(r)) end
    end
    for _, o in ipairs(M.num_over) do
        local r
        if o.pc == 1 then r = safe(function() return o.m:call(nil, id) end)
        elseif o.pc == 2 and M.BOX then r = safe(function() return o.m:call(nil, id, M.BOX) end) end
        if r ~= nil then return tonumber(tostring(r)) end
    end
    return nil
end

local function add_to_box(id, qty)
    if not M.sell then return false end
    if M.sigSell and M.sigSell:find("STOCK_TYPE") and M.BOX then
        local ok = pcall(function() return M.sell:call(nil, id, qty, M.BOX) end)
        if ok then return true end
    end
    return (pcall(function() return M.sell:call(nil, id, qty) end))
end

local WANT = { EXPENDABLE = true, TOOL = true, SHELL = true, BOTTLE = true }

local function usable_name(n)
    return n ~= nil and n ~= "" and not n:find("Rejected")
end

local function scan()
    local out = {}
    for _, e in ipairs(id_list()) do
        local t = tname(safe(function() return M.itype:call(nil, e.id) end))
        if WANT[t] then
            local name = item_name(e.id)
            if usable_name(name) then
                out[#out + 1] = { id = e.id, type = t, name = name, num = cur_num(e.id) }
            end
        end
    end
    return out
end

-- 试一项：只处理回复药，验证加数真的生效
local function test_one()
    if not ensure() then logi("中止") return end
    local id = 1
    local name = item_name(id)
    local before = cur_num(id)
    local target = M.boxMax - margin()
    logi(string.format("==== 试一项：%s id=%d 现在=%s 目标=%s ====",
        tostring(name), id, tostring(before), tostring(target)))
    if not before then logi("读不到现有数量，中止") return end
    local delta = target - before
    if delta <= 0 then
        logi("已经够了，不加")
    else
        if add_to_box(id, delta) then
            local after = cur_num(id)
            logi(string.format("加了 %d，加完读回 = %s", delta, tostring(after)))
        else
            logi("getSellItem 调用失败")
        end
    end
    logi("==== 试一项结束 ====")
end

local function apply()
    if not ensure() then logi("执行中止") return end
    local m = margin()
    local target = M.boxMax - m
    logi("==== 开始填充 上限=" .. M.boxMax .. " 余量=" .. m .. " 目标=" .. target .. " ====")
    local rows = scan()
    local filled, full, nonum, failed, total = 0, 0, 0, 0, 0
    for _, r in ipairs(rows) do
        if r.num == nil then
            nonum = nonum + 1
        else
            local delta = target - r.num
            if delta <= 0 then
                full = full + 1
            else
                if delta > 9999 then delta = 9999 end
                if add_to_box(r.id, delta) then
                    filled, total = filled + 1, total + delta
                    if filled <= 20 then
                        logi(string.format("  + %-20s id=%-4s %s -> %s", r.name, tostring(r.id), tostring(r.num), tostring(target)))
                    end
                else
                    failed = failed + 1
                    if failed <= 8 then logi("  加不进去 " .. r.name) end
                end
            end
        end
    end
    logi(string.format("==== 完成：填 %d / 已够 %d / 读不到数量 %d / 失败 %d / 共 +%d ====",
        filled, full, nonum, failed, total))
end

local function preview()
    if not ensure() then logi("中止") return end
    local target = M.boxMax - margin()
    logi("==== 预览 v1.0.0 目标=" .. target .. " ====")
    local rows = scan()
    local stat = {}
    for _, r in ipairs(rows) do stat[r.type] = (stat[r.type] or 0) + 1 end
    for k, v in pairs(stat) do logi(string.format("分类 %-10s = %d", k, v)) end
    local shown = 0
    for _, r in ipairs(rows) do
        if shown < 40 then
            shown = shown + 1
            logi(string.format("  %-20s id=%-4s %-10s num=%s -> %d", r.name, tostring(r.id), r.type,
                tostring(r.num), target))
        end
    end
    logi("候选合计 = " .. #rows)
    logi("==== 预览结束 ====")
end

re.on_frame(function() if not inited then ensure() end end)

re.on_draw_ui(function()
    if not imgui.tree_node("道具箱填充 (Item Box Fill)") then return end
    if last_err then
        imgui.text("初始化失败，看日志: " .. last_err)
        imgui.tree_pop()
        return
    end
    imgui.text("药品/弹药/瓶/道具（含调和原料）→ " .. tostring(M.boxMax or 9999) .. " - 余量")
    imgui.text("当前余量 = " .. margin() .. "  目标 = " .. tostring((M.boxMax or 9999) - margin()))
    imgui.text("怪物素材(MATERIAL) 不动")
    if imgui.button("换个余量") then margin_idx = margin_idx % #PRESETS + 1 end
    imgui.same_line()
    if imgui.button("预览") then pcall(preview) end
    if imgui.button("试一项(回复药)") then pcall(test_one) end
    imgui.same_line()
    if imgui.button("执行填充") then pcall(apply) end
    imgui.tree_pop()
end)

logi("已加载 v1.0.0")
