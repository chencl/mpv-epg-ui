-- epg_ui/panel.lua —— 快捷面板：右上角显示当前 / 下一档
local mp   = require 'mp'
local core = require 'core'
local ui   = require 'ui'

local M = {}
local o = core.o

local ov = mp.create_osd_overlay("ass-events")
local visible, hide_timer, pinned = false, nil, false

local function render()
    if not visible then return end
    local title = core.channel_title(mp.get_property_number("playlist-pos", -1)) or "未知频道"
    local id    = core.resolve(title)
    local cur, nxt
    if id then cur, nxt = core.now_next(core.programs(id)) end

    local w, h = ui.osd_size()
    -- 字号跟窗口高度走，否则 4K 下浮层只有相对尺寸的一半
    local fs = ui.round(o.font_size * math.max(0.85, math.min(2.2, h / 1080)))
    local base = string.format(
        "{\\an9\\pos(%d,%d)\\bord10\\shad0\\3c&H000000&\\3a&H70&}", w - o.margin, o.margin)

    local lines = { base .. string.format("{\\fs%d\\b1\\1c&HFFFFFF&}%s", fs + 2, ui.esc(title)) }

    if not core.db() then
        lines[#lines + 1] = base .. string.format("{\\fs%d\\b0\\1c&H9E9E9E&}%s",
            fs - 4, core.err() or "节目单加载中…")
    elseif not id then
        lines[#lines + 1] = base .. string.format("{\\fs%d\\b0\\1c&H9E9E9E&}EPG 无此频道", fs - 4)
    elseif not cur and not nxt then
        lines[#lines + 1] = base .. string.format("{\\fs%d\\b0\\1c&H9E9E9E&}该时段无节目数据", fs - 4)
    else
        if cur then
            local pct = math.max(0, math.min(100,
                math.floor((os.time() - cur.s) / math.max(cur.e - cur.s, 1) * 100)))
            lines[#lines + 1] = base .. string.format("{\\fs%d\\b0\\1c&HFFFFFF&}%s", fs - 2, ui.esc(cur.t))
            lines[#lines + 1] = base .. string.format("{\\fs%d\\1c&H9FE8FF&}%s-%s  已播 %d%%",
                fs - 6, os.date("%H:%M", cur.s), os.date("%H:%M", cur.e), pct)
        end
        if nxt then
            lines[#lines + 1] = base .. string.format("{\\fs%d\\1c&HC8C8C8&}下一档 %s  %s",
                fs - 6, os.date("%H:%M", nxt.s), ui.esc(nxt.t))
        else
            lines[#lines + 1] = base .. string.format("{\\fs%d\\1c&HC8C8C8&}后续暂无数据", fs - 6)
        end
    end

    ov.data, ov.res_x, ov.res_y = table.concat(lines, "\\N"), w, h
    ov:update()
    core.log(string.format("面板 %s | id=%s", title, tostring(id)))
end

function M.hide()
    visible = false
    pinned = false        -- 隐藏就取消常驻，否则 TAB 收起后换台又会自己弹回来
    if hide_timer then hide_timer:kill(); hide_timer = nil end
    ov:remove()
end

function M.show(sec)
    visible = true
    render()
    if hide_timer then hide_timer:kill(); hide_timer = nil end
    if sec and sec > 0 then hide_timer = mp.add_timeout(sec, M.hide) end
end

function M.toggle()
    if visible then
        pinned = false
        M.hide()
    else
        pinned = true                     -- 手动按开后常驻，换台也不自动收
        M.show(nil)
    end
end

function M.is_visible() return visible end
function M.is_pinned() return pinned end

function M.refresh() if visible then render() end end

return M
