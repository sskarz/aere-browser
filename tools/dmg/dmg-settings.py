# dmgbuild settings for the Aere Browser disk image (tools/make-aere-browser-dmg.sh runs it with
# -D stage=<staging folder> -D art=<this folder>). Lays out the window Finder shows when the disk image opens:
# 660×400, the paper background (background.png + background@2x.png, combined into one Retina TIFF), Aere on the
# left and Applications on the right where the drawn arrow points (positions are icon centres), names in 13 pt.
# The licence files sit below the visible area (still on the disk; scroll to see them) so the window shows only the
# drag. Finder can't animate the window or tell when the drag happened: Aere's own install card does that part.
import os.path

stage = defines["stage"]  # noqa: F821 (dmgbuild provides `defines`)
art = defines["art"]  # noqa: F821

app = "Aere Browser.app"
licence = "LICENSE.txt"
notices = "Third-Party Notices.txt"

format = "UDZO"
filesystem = "APFS"
files = [os.path.join(stage, name) for name in (app, licence, notices)]
symlinks = {"Applications": "/Applications"}
# No hide_extensions: it writes Finder information onto the signed app, and `codesign --verify --strict` then refuses it,
# here and once it is copied out. Finder hides ".app" by itself.

background = os.path.join(art, "background.png")
_volume_icon = os.path.join(stage, app, "Contents", "Resources", "AppIcon.icns")
if os.path.isfile(_volume_icon):
    icon = _volume_icon

# Window bounds include the ~28 pt title bar (no toolbar, sidebar, path or status bar).
window_rect = ((200, 140), (660, 428))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
label_pos = "bottom"
icon_locations = {
    app: (165, 200),
    "Applications": (495, 200),
    licence: (165, 560),
    notices: (495, 560),
}
