-- epg_ui/ui.lua —— ASS 绘制小工具：矩形、文字、宽度估算与截断
local mp = require 'mp'

local M = {}

function M.round(x) return math.floor(x + 0.5) end

function M.osd_size()
    local d = mp.get_property_native("osd-dimensions")
    local w = d and d.w or mp.get_property_number("osd-width")
    local h = d and d.h or mp.get_property_number("osd-height")
    if not w or not h or w < 2 or h < 2 then
        w = mp.get_property_number("window-width") or 1920
        h = mp.get_property_number("window-height") or 1080
    end
    return w, h
end

-- ASS 颜色是 BGR，入参统一用 RRGGBB
local function bgr(hex)
    return "&H" .. hex:sub(5, 6) .. hex:sub(3, 4) .. hex:sub(1, 2) .. "&"
end

-- 纯色矩形，坐标即 OSD 像素（\p1 缩放系数为 1）
function M.rect(x, y, w, h, hex, alpha)
    return string.format(
        "{\\an7\\pos(%d,%d)\\p1\\bord0\\shad0\\1c%s\\1a&H%02X&}m 0 0 l %d 0 %d %d 0 %d",
        M.round(x), M.round(y), bgr(hex), alpha or 0,
        M.round(w), M.round(w), M.round(h), M.round(h))
end

-- o: an 对齐(默认7左上)、a 透明度、bold、tags 追加标签
-- 必须显式 \p0：同一个 event 里 \N 之后的 \p1 状态会延续，不重置会把文字画成图形
-- 面板是半透明的，文字加一圈深色描边才能在亮画面上看清
function M.text(x, y, s, size, hex, o)
    o = o or {}
    return string.format(
        "{\\an%d\\pos(%d,%d)\\p0\\fs%d\\b%d\\bord%s\\shad1\\3c&H000000&\\3a&H20&\\1c%s\\1a&H%02X&%s}%s",
        o.an or 7, M.round(x), M.round(y), M.round(size),
        o.bold and 1 or 0, o.bord or "1", bgr(hex or "FFFFFF"), o.a or 0, o.tags or "", s)
end

-- 文本剥离 ASS 控制符
function M.esc(s)
    s = (s or ""):gsub("[{}\\]", "")
    return (s:gsub("[\r\n\t]", " "))
end

-- 粗略宽度：全角 1em、半角 0.55em
function M.width(s, size)
    local w, i, n = 0, 1, #s
    while i <= n do
        local c = s:byte(i)
        if c < 0x80 then
            w = w + 0.55 * size; i = i + 1
        elseif c < 0xC0 then
            i = i + 1                       -- 非法/续字节，忽略
        elseif c < 0xE0 then
            w = w + 0.62 * size; i = i + 2
        elseif c < 0xF0 then
            w = w + 1.0 * size; i = i + 3
        else
            w = w + 1.0 * size; i = i + 4
        end
    end
    return w
end

-- 按像素宽度截断，超出补省略号
function M.fit(s, size, maxw)
    if maxw <= 0 then return "" end
    if M.width(s, size) <= maxw then return s end
    local out, i, n, w = {}, 1, #s, 0
    local limit = maxw - size
    while i <= n do
        local c = s:byte(i)
        local step, adv
        if c < 0x80 then step, adv = 1, 0.55 * size
        elseif c < 0xC0 then step, adv = 1, 0
        elseif c < 0xE0 then step, adv = 2, 0.62 * size
        elseif c < 0xF0 then step, adv = 3, 1.0 * size
        else step, adv = 4, 1.0 * size end
        if w + adv > limit then break end
        out[#out + 1] = s:sub(i, i + step - 1)
        w = w + adv
        i = i + step
    end
    return table.concat(out) .. "…"
end

return M
