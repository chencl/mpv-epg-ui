--[[
epg_ui —— 给 mpv 的 IPTV 直播补上节目单

直播 TS 里没有 EIT，m3u 的 x-tvg-url / tvg-* 又会被 mpv 丢弃，
所以这里自己下载外部 XMLTV、按频道名匹配，再用 osd-overlay 画出来。

  e    右上角浮层：当前节目 / 下一档（常驻，20 秒刷新进度）
  TAB  全屏节目单：左频道列表，右选中频道的节目单（Enter 切台）

配置：script-opts=epg_ui-xxx=yyy，或在 script-opts.conf 里 script-opts-append
]]

local mp   = require 'mp'
local opts = require 'mp.options'

-- 同目录模块要能 require。本构建的 mp.utils 没有 get_script_directory，
-- 只能用 debug 信息从脚本路径反推
local src = debug.getinfo(1, "S").source
local dir = src and src:match("^@(.*[/\\])")
if dir then package.path = dir .. "?.lua;" .. package.path end

local o = {
    key         = "e",     -- 浮层开关键
    guide_key   = "TAB",   -- 节目单开关键
    show_on_load = true,   -- 换台时自动弹浮层
    duration    = 8,       -- 浮层自动隐藏秒数
    refresh_sec = 20,      -- 进度刷新间隔
}
opts.read_options(o, "epg_ui")

local core  = require 'core'
local panel = require 'panel'
local guide = require 'guide'

mp.add_key_binding(o.key, "epg_panel", function()
    guide.close()
    panel.toggle()
end)
mp.add_key_binding(o.guide_key, "epg_guide", function()
    panel.hide()
    guide.toggle()
end)

-- 也开成 script-message：想换键位就在 input.conf 里绑 script-message epg_guide
-- 可选参数 <序号> 直接定位到第几个频道，方便绑数字键跳转
mp.register_script_message("epg_panel", function()
    guide.close()
    panel.toggle()
end)
mp.register_script_message("epg_guide", function(arg)
    panel.hide()
    guide.toggle(tonumber(arg))
end)

-- 数据就绪/刷新后，已经显示的内容立即更新，不用等下一次 tick
core.on_update(function()
    panel.refresh()
    guide.refresh()
end)

mp.register_event("file-loaded", function()
    core.ensure()
    if guide.is_open() then
        guide.refresh()
    elseif o.show_on_load then
        panel.show(panel.is_pinned() and nil or o.duration)
    end
end)

-- 面板常驻时自己走时间，换台时也要跟着换
mp.observe_property("playlist-pos", "number", function()
    panel.refresh()
    guide.refresh()
end)

mp.add_periodic_timer(o.refresh_sec, function()
    core.tick()          -- 只做一次 mtime 判断，过期才去下载
    panel.refresh()
    guide.refresh()
end)
