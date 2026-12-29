# Where bin/install puts things, and bin/uninstall finds them.
program=$HOME/.local/bin/skyfall
dictate=$HOME/.local/bin/skyfall-dictate
data=${XDG_DATA_HOME:-$HOME/.local/share}/skyfall
# What it did, for the person to look up: action-log.jsonl.
history=${XDG_DATA_HOME:-$HOME/.local/share}/Skyfall
service=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/skyfall.service
plugin_id=gatewayweb.skyfall
plugin=$HOME/.config/omarchy/plugins/$plugin_id
bindings=$HOME/.config/hypr/bindings.lua
mark="-- Skyfall: added by its bin/install, removed by its bin/uninstall"
mark_end="-- end of Skyfall"
browser_flag=--force-renderer-accessibility
browser_flags=("$HOME"/.config/{chrome,chromium,brave,brave-origin-beta,microsoft-edge-stable,vivaldi-stable}-flags.conf)
