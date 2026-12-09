# Kinetic 安装 DMG 的窗口样式（dmgbuild 设置文件，由 build_release.sh 调用）。
# 左边 Kinetic.app，右边「应用程序」快捷方式，中间是背景图里的箭头；隐藏工具栏、侧边栏、路径栏和状态栏。
# 图标中心坐标与 background.svg 里的箭头对齐：改图标位置或窗口大小时要一起改背景图。
# build_release.sh 传入：-D app=<Kinetic.app 路径> -D background=<background.png 路径>（同目录的 @2x 自动合成 Retina 背景）。

app = defines["app"]
background = defines["background"]

format = "UDZO"
filesystem = "HFS+"  # 背景图用经典别名记录，HFS+ 在 macOS 13 到 26 上都能显示。

files = [(app, "Kinetic.app")]
symlinks = {"Applications": "/Applications"}

# 窗口高度含标题栏：388 让 macOS 13–15（标题栏 28 pt）的内容区正好 660×360，macOS 26 标题栏高一些，只裁掉背景底边几 pt，不露白。
# 不给 Kinetic.app 设「隐藏扩展名」：那个 Finder 属性会跟着拷进「应用程序」，让 codesign --strict 校验失败；Finder 默认本来就不显示 .app。
window_rect = ((200, 160), (660, 388))
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_pathbar = False
show_status_bar = False
show_tab_view = False
show_icon_preview = False
include_list_view_settings = False

arrange_by = None
icon_size = 144
text_size = 13
label_pos = "bottom"
icon_locations = {
    "Kinetic.app": (170, 165),
    "Applications": (490, 165),
}
