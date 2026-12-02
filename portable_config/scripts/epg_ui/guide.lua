-- epg_ui/guide.lua —— 全屏节目单：左侧频道列表，右侧该频道节目单
-- 交互：↑↓ 选频道 / ←→ 选节目 / Enter 切台 / Home 回到现在 / Esc 关闭
--       鼠标：单击频道只选中，双击切台，滚轮翻列表，点面板外关闭

local mp   = require 'mp'
local core = require 'core'
local ui   = require 'ui'

local M = {}

local ov = mp.create_osd_overlay("ass-events")

-- 配色（RRGGBB，内部转 BGR）
local C = {
    shade  = "000000",
    panel  = "12121A",
    bar    = "1B1B24",
    rule   = "3A3A4A",
    text   = "F4F4F8",
    dim    = "B4B4C0",
    faint  = "80808E",
    accent = "48B8F8",
    live   = "7BE08E",
    warm   = "F0C05A",
}

-- 半透明值：0 = 不透明，255 = 全透明。节目单要能透出直播画面
-- panel 由 script-opt epg_ui-bg_alpha 控制，其余按它微调
local BG = tonumber(core.o.bg_alpha) or 138
local A = {
    shadow = 0xB4,   -- 面板投影
    panel  = BG,     -- 面板底
    bar    = math.min(255, BG + 8),   -- 顶栏 / 底栏
    row    = 0x5C,   -- 选中行
    scroll = 0x60,
}

local st = {
    open     = false,
    db_ref   = nil,     -- 上次构建频道索引时的 core.db()，用于判断要不要重建
    chans    = {},
    ch_sel   = 1,
    ch_top   = 1,
    progs    = nil,
    id       = nil,
    pg_sel   = 1,
    pg_top   = 1,
    keys     = {},
}

---------------------------------------------------------------------------
-- 布局
---------------------------------------------------------------------------

local function layout()
    local w, h = ui.osd_size()
    local S = math.max(0.85, math.min(3.2, h / 720))   -- 4K 也要按比例放大，不能截断
    local fs = function(n) return ui.round(n * S) end

    -- 只占屏幕中间一块，左右留出画面
    local W = math.max(fs(500), ui.round(w * 0.60))
    local H = math.max(fs(350), ui.round(h * 0.82))
    W = math.min(W, w - fs(20))
    H = math.min(H, h - fs(20))
    local x = ui.round((w - W) / 2)
    local y = ui.round((h - H) / 2)

    local hdr, ftr = fs(44), fs(28)
    -- 小窗口（<620px 高）去掉序号列、压紧行高，把宽度让给台名
    local compact = (h < 620)
    local lw = math.min(fs(290), math.max(fs(170), ui.round(W * 0.26)))
    local body_y = y + hdr
    local body_h = H - hdr - ftr
    local ch_row = compact and fs(26) or fs(30)
    local pg_row = compact and fs(30) or fs(34)
    local pg_head = compact and fs(28) or fs(32)

    return {
        w = w, h = h, S = S, fs = fs,
        x = x, y = y, W = W, H = H,
        hdr = hdr, ftr = ftr, lw = lw, compact = compact, show_num = not compact,
        rx = x + lw, rw = W - lw,
        body_y = body_y, body_h = body_h,
        ch_row = ch_row, pg_row = pg_row, pg_head = pg_head,
        ch_n = math.max(1, math.floor((body_h - fs(4)) / ch_row)),
        pg_n = math.max(1, math.floor((body_h - pg_head - fs(6)) / pg_row)),
        pad = compact and fs(8) or fs(12),
    }
end

-- 让 sel 落在 [top, top+n-1] 内
local function scroll_to(top, sel, n, total)
    if sel < top then top = sel end
    if sel > top + n - 1 then top = sel - n + 1 end
    if top < 1 then top = 1 end
    local max_top = math.max(1, total - n + 1)
    if top > max_top then top = max_top end
    return top
end

-- ASS 的 \an7 定位的是文字包围盒左上角，行内居中要自己算
local function row_y(ry, rowh, size)
    return ry + (rowh - size * 1.22) / 2
end

local function row_text(x, ry, rowh, s, size, hex, extra)
    return ui.text(x, row_y(ry, rowh, size), s, size, hex, extra)
end

---------------------------------------------------------------------------
-- 数据
---------------------------------------------------------------------------

local function reload_channels()
    local list = core.channels()
    for _, ch in ipairs(list) do
        if ch.id == nil then ch.id = core.resolve(ch.title) or false end
    end
    st.chans = list
end

local function channel_index(pos)
    for i, ch in ipairs(st.chans) do
        for _, p in ipairs(ch.pos_list) do
            if p == pos then return i end
        end
    end
    return 1
end

-- 当前播放地址可能只是该台的备播地址，按 pos_list 判断"是否正在播"
local function is_playing(ch, pos)
    for _, p in ipairs(ch.pos_list) do
        if p == pos then return true end
    end
    return false
end

local function select_channel(i, keep_pg)
    if #st.chans == 0 then return end
    st.ch_sel = math.max(1, math.min(#st.chans, i))
    local ch = st.chans[st.ch_sel]
    st.id = (ch and ch.id) or nil
    st.progs = st.id and core.programs(st.id) or nil
    if not keep_pg then
        local _, _, at = core.now_next(st.progs)
        st.pg_sel = at or 1
        st.pg_top = st.pg_sel           -- 换台时让"正在播"落在第一行
    end
    if st.progs then
        st.pg_sel = math.max(1, math.min(#st.progs, st.pg_sel))
    else
        st.pg_sel = 1
    end
end

-- 切到当前选中的台
local function switch_to_selected()
    local ch = st.chans[st.ch_sel]
    M.close()
    if ch then
        mp.commandv("playlist-play-index", tostring(ch.pos))
        mp.osd_message("切换到 " .. ch.title, 3)
    end
end

---------------------------------------------------------------------------
-- 绘制
---------------------------------------------------------------------------

local function pct_of(p)
    local now = os.time()
    local dur = math.max(p.e - p.s, 1)
    return math.max(0, math.min(100, math.floor((now - p.s) / dur * 100)))
end

local function render()
    if not st.open then return end
    local L = layout()
    local fs = L.fs
    local out = {}
    -- mpv 的 ass-events 是"每行即一个 Dialogue 的 Text 字段"，
    -- 行首不能再写 "Dialogue: 0,..."，否则那串字面量会被当文字画出来
    local function add(s) out[#out + 1] = s end
    local now = os.time()

    -- 投影 + 面板（半透明，不糊住直播画面）
    add(ui.rect(L.x + fs(3), L.y + fs(3), L.W, L.H, C.shade, A.shadow))
    add(ui.rect(L.x, L.y, L.W, L.H, C.panel, A.panel))
    add(ui.rect(L.x, L.y, L.W, L.hdr, C.bar, A.bar))
    add(ui.rect(L.x, L.y + L.H - L.ftr, L.W, L.ftr, C.bar, A.bar))
    add(ui.rect(L.x + L.lw, L.body_y, 1, L.body_h, C.rule, 0x90))
    add(ui.rect(L.x, L.y + L.hdr - 1, L.W, 1, C.rule, 0x80))

    -- 表头
    local ty = L.y + (L.hdr - fs(20) * 1.22) / 2
    local WDAY = { "日", "一", "二", "三", "四", "五", "六" }
    local hdr_w = ui.width("电视节目单", fs(20))
    add(ui.text(L.x + L.pad, ty, "电视节目单", fs(20), C.text, { bold = true }))
    add(ui.text(L.x + L.pad + hdr_w + fs(14), ty + fs(4),
        os.date("%m-%d", now) .. " 周" .. WDAY[tonumber(os.date("%w", now)) + 1],
        fs(13), C.faint, {}))
    add(ui.text(L.x + L.W - L.pad, ty + fs(2),
        os.date("现在 %H:%M", now), fs(14), C.dim, { an = 9 }))

    -- 左：频道列表
    local total = #st.chans
    st.ch_top = scroll_to(st.ch_top, st.ch_sel, L.ch_n, total)
    local cur_pos = mp.get_property_number("playlist-pos", -1)
    local nx = L.x + L.pad

    for r = 0, L.ch_n - 1 do
        local i = st.ch_top + r
        local ch = st.chans[i]
        if not ch then break end
        local ry = L.body_y + r * L.ch_row
        local sel = (i == st.ch_sel)
        if sel then
            add(ui.rect(L.x, ry, L.lw, L.ch_row, C.accent, A.row))
            add(ui.rect(L.x, ry, fs(3), L.ch_row, C.accent, 0x00))
        end
        local playing = is_playing(ch, cur_pos)
        local name_x = nx
        if L.show_num then
            add(row_text(nx, ry, L.ch_row, string.format("%3d", i), fs(13),
                sel and C.text or C.faint, {}))
            name_x = nx + fs(34)
        end
        local name_c = sel and C.text or (playing and C.live or C.dim)
        add(row_text(name_x, ry, L.ch_row,
            ui.fit(ui.esc(ch.title), fs(15), L.lw - fs(L.show_num and 76 or 44)),
            fs(15), name_c, { bold = sel }))
        if playing then
            add(row_text(L.x + L.lw - L.pad - fs(10), ry, L.ch_row, "▶", fs(11), C.live, {}))
        elseif ch.id == false then
            add(row_text(L.x + L.lw - L.pad - fs(10), ry, L.ch_row, "·", fs(16), C.faint, {}))
        end
    end

    -- 左滚动条
    if total > L.ch_n then
        local track = L.body_y + fs(4)
        local track_h = L.body_h - fs(8)
        local bar_h = math.max(fs(24), math.floor(track_h * L.ch_n / total))
        local max_top = total - L.ch_n
        local bar_y = track + (max_top > 0 and math.floor((track_h - bar_h) * (st.ch_top - 1) / max_top) or 0)
        add(ui.rect(L.x + L.lw - fs(4), bar_y, fs(2), bar_h, C.accent, A.scroll))
    end

    -- 右：节目单
    local ch = st.chans[st.ch_sel]
    local rx = L.rx + L.pad
    local rw = L.rw - L.pad * 2
    local head_y = L.body_y
    local list_y = head_y + L.pg_head

    if ch then
        add(ui.text(rx, head_y + fs(5), ui.fit(ui.esc(ch.title), fs(16), rw - fs(170)), fs(16),
            C.text, { bold = true }))
    end

    local progs = st.progs
    if progs and #progs > 0 then
        add(ui.text(L.rx + L.rw - L.pad, head_y + fs(7),
            string.format("共 %d 档", #progs), fs(12), C.faint, { an = 9 }))
    end

    if not progs or #progs == 0 then
        local hint
        if not core.db() then
            -- 下载失败/数据过期时别一律显示"加载中"，否则用户以为一直在转
            hint = core.err() or "节目单加载中…"
        elseif st.id then
            hint = "该频道暂无节目数据（源可能未更新）"
        else
            hint = "EPG 里没有这个频道"
        end
        add(ui.text(rx, list_y + fs(8), hint, fs(14), C.faint, {}))
    else
        local total_pg = #progs
        st.pg_sel = math.max(1, math.min(total_pg, st.pg_sel))
        st.pg_top = scroll_to(st.pg_top, st.pg_sel, L.pg_n, total_pg)
        local row_h = L.pg_row

        for r = 0, L.pg_n - 1 do
            local i = st.pg_top + r
            local p = progs[i]
            if not p then break end
            local ry = list_y + r * row_h
            local live = (p.s <= now and p.e > now)
            local past = (p.e <= now)
            local sel  = (i == st.pg_sel)

            if sel then
                add(ui.rect(L.rx, ry, L.rw, row_h, C.accent, A.row))
                add(ui.rect(L.rx, ry, fs(3), row_h, C.accent, 0x00))
            elseif live then
                add(ui.rect(L.rx, ry, fs(3), row_h, C.live, 0x00))
            end

            local tcol = live and C.live or (sel and C.text or (past and C.faint or C.dim))
            add(row_text(rx, ry, row_h, os.date("%H:%M", p.s), fs(13), tcol, {}))

            local tcol2 = sel and C.text or (live and C.text or (past and C.faint or C.dim))
            local title_x = rx + fs(64)
            local title_w = rw - fs(64) - fs(92)
            add(row_text(title_x, ry, row_h, ui.fit(ui.esc(p.t), fs(14), title_w), fs(14),
                tcol2, { bold = sel or live }))

            -- 右侧状态列
            local stat_x = L.rx + L.rw - L.pad
            local prev = progs[i - 1]
            local new_day = (not prev) or os.date("%j", prev.s) ~= os.date("%j", p.s)
            if new_day then
                -- 跨天处用日期代替时长，省掉一整行分隔符
                add(ui.text(stat_x, row_y(ry, row_h, fs(12)),
                    os.date("%m-%d", p.s) .. " 周" .. WDAY[tonumber(os.date("%w", p.s)) + 1],
                    fs(12), sel and C.text or C.warm, { an = 9 }))
            elseif live then
                add(ui.text(stat_x, row_y(ry, row_h, fs(12)), "正在播 " .. pct_of(p) .. "%",
                    fs(12), C.live, { an = 9 }))
            else
                add(ui.text(stat_x, row_y(ry, row_h, fs(12)),
                    string.format("%d 分钟", math.floor((p.e - p.s) / 60 + 0.5)),
                    fs(12), sel and C.text or C.faint, { an = 9 }))
            end

            if live then
                local bw = L.rw
                local fw = math.max(2, math.floor(bw * pct_of(p) / 100))
                local bh = math.max(1, ui.round(2 * L.S))
                add(ui.rect(L.rx, ry + row_h - bh, fw, bh, C.live, 0x30))
            end
        end
    end

    -- 页脚
    local f_y = L.y + L.H - L.ftr + (L.ftr - fs(12) * 1.22) / 2
    local with_epg = 0
    for _, c in ipairs(st.chans) do if c.id then with_epg = with_epg + 1 end end
    add(ui.text(L.x + L.pad, f_y,
        string.format("%d 个频道 · %d 个有节目单", #st.chans, with_epg), fs(12), C.faint, {}))
    add(ui.text(L.x + L.W - L.pad, f_y,
        "↑↓ 选台  ←→ 选节目  双击/Enter 切台  Esc 关闭", fs(12), C.dim, { an = 9 }))

    ov.data, ov.res_x, ov.res_y = table.concat(out, "\n"), L.w, L.h
    ov:update()
    core.dump_ass(L.w, L.h, ov.data)
    core.log(string.format("节目单 #%d %s | id=%s | 节目 %d/%s | 画布 %dx%d S=%.2f 行 %d/%d%s",
        st.ch_sel, ch and ch.title or "-", tostring(st.id), st.pg_sel,
        (progs and progs[st.pg_sel]) and progs[st.pg_sel].t or "-",
        L.w, L.h, L.S, L.ch_n, L.pg_n, L.compact and " 紧凑" or ""))
end

---------------------------------------------------------------------------
-- 鼠标
---------------------------------------------------------------------------

local function mouse_xy()
    local p = mp.get_property_native("mouse-pos")
    if not p then return nil end
    -- mouse-pos 与 osd-dimensions 同为窗口像素；正常窗口下 1:1
    return p.x, p.y
end

local function hit_test(mx, my)
    local L = layout()
    if mx < L.x or mx > L.x + L.W or my < L.y or my > L.y + L.H then return "outside" end
    if mx < L.x + L.lw and my >= L.body_y and my < L.body_y + L.ch_n * L.ch_row then
        local i = st.ch_top + math.floor((my - L.body_y) / L.ch_row)
        if i >= 1 and i <= #st.chans then return "channel", i end
    end
    if mx >= L.rx and my >= L.body_y + L.pg_head
        and my < L.body_y + L.pg_head + L.pg_n * L.pg_row then
        local i = st.pg_top + math.floor((my - L.body_y - L.pg_head) / L.pg_row)
        if st.progs and i >= 1 and i <= #st.progs then return "program", i end
    end
    return "inside"
end

---------------------------------------------------------------------------
-- 键位（仅在面板打开时抢占，关闭即释放）
---------------------------------------------------------------------------

local ACTIONS = {
    { "UP",        "up" },
    { "DOWN",      "down" },
    { "LEFT",      "left" },
    { "RIGHT",     "right" },
    { "PGUP",      "pgup" },
    { "PGDWN",     "pgdn" },
    { "ENTER",     "enter" },
    { "HOME",      "home" },
    { "ESC",       "close" },
    { "BACKSPACE", "close" },
}

local function unbind()
    for _, name in ipairs(st.keys) do mp.remove_key_binding(name) end
    st.keys = {}
end

function M.close()
    if not st.open then return end
    st.open = false
    unbind()
    ov:remove()
end

function M.open(at)
    if st.open then M.close() return end
    core.ensure()
    reload_channels()
    if #st.chans == 0 then
        mp.osd_message("播放列表为空", 2)
        return
    end
    st.open = true
    st.ch_sel = at and math.max(1, math.min(#st.chans, at))
        or channel_index(mp.get_property_number("playlist-pos", 0))
    st.ch_top = st.ch_sel
    st.db_ref = core.db()
    select_channel(st.ch_sel)

    local function nav(fn)
        return function()
            fn()
            render()
        end
    end

    local function page()
        return layout().ch_n - 1
    end

    local handlers = {
        up = function() select_channel(st.ch_sel - 1) end,
        down = function() select_channel(st.ch_sel + 1) end,
        pgup = function() select_channel(st.ch_sel - page()) end,
        pgdn = function() select_channel(st.ch_sel + page()) end,
        left = function()
            if st.progs then st.pg_sel = st.pg_sel - 1 end
        end,
        right = function()
            if st.progs then st.pg_sel = st.pg_sel + 1 end
        end,
        home = function() select_channel(st.ch_sel, false) end,
        enter = switch_to_selected,
        close = function() M.close() end,
    }

    for _, k in ipairs(ACTIONS) do
        -- 名字要带键名：ESC 和 BACKSPACE 都用 close，同名会被后一个覆盖掉
        local name = "epg_guide_" .. k[2] .. "_" .. k[1]
        local fn = handlers[k[2]]
        if fn then
            mp.add_forced_key_binding(k[1], name, nav(fn), { repeatable = true })
            st.keys[#st.keys + 1] = name
        end
    end

    -- 鼠标：单击只选中（不打断当前观看），双击切台，点面板外关闭，滚轮翻列表
    local function bind_mouse(key, name, fn)
        mp.add_forced_key_binding(key, name, fn, { repeatable = true })
        st.keys[#st.keys + 1] = name
    end
    bind_mouse("MBTN_LEFT", "epg_guide_click", function()
        local mx, my = mouse_xy()
        if not mx then return end
        local what, i = hit_test(mx, my)
        if what == "outside" then
            M.close()
        elseif what == "channel" then
            select_channel(i)
            render()
        elseif what == "program" then
            st.pg_sel = i
            render()
        end
    end)
    -- 双击必须自己接管，否则会落到 mpv 默认的"切全屏"
    bind_mouse("MBTN_LEFT_DBL", "epg_guide_dblclick", function()
        local mx, my = mouse_xy()
        if not mx then return end
        local what, i = hit_test(mx, my)
        if what == "channel" then
            select_channel(i)
            switch_to_selected()
        end
    end)
    bind_mouse("WHEEL_UP", "epg_guide_wheel_up", function()
        local mx, my = mouse_xy()
        if not mx then return end
        local L = layout()
        -- 只看 x 会让鼠标停在画面上也翻列表，必须先判断在不在面板里
        if mx < L.x or mx > L.x + L.W or my < L.y or my > L.y + L.H then return end
        if mx > L.x + L.lw then
            if st.progs then st.pg_sel = math.max(1, st.pg_sel - 1) end
        else
            select_channel(st.ch_sel - 1)
        end
        render()
    end)
    bind_mouse("WHEEL_DOWN", "epg_guide_wheel_down", function()
        local mx, my = mouse_xy()
        if not mx then return end
        local L = layout()
        if mx < L.x or mx > L.x + L.W or my < L.y or my > L.y + L.H then return end
        if mx > L.x + L.lw then
            if st.progs then st.pg_sel = st.pg_sel + 1 end
        else
            select_channel(st.ch_sel + 1)
        end
        render()
    end)

    render()
end

function M.toggle(at) M.open(at) end
function M.is_open() return st.open end

-- db 变化（首次加载完成 / 换源 / 换 m3u）时要重建频道与节目缓存，
-- 否则冷启动先开节目单会一直停在"加载中"
function M.refresh()
    if not st.open then return end
    if st.db_ref ~= core.db() then
        local had = st.progs ~= nil
        st.db_ref = core.db()
        reload_channels()
        select_channel(st.ch_sel, had)
    end
    render()
end

return M
