-- Kanagawa Plum: kanagawa wave text/accents on plum backgrounds.
-- Same keys as mocha.lua (catppuccin names), so it is a drop-in swap.
-- Source of truth: vault note "kanagawa plum color scheme".
local M = {}

local palette = {
	rosewater = "C8C093",
	flamingo = "D9A594",
	pink = "D27E99",
	mauve = "957FB8",
	red = "E46876",
	maroon = "C34043",
	peach = "FFA066",
	yellow = "E6C384",
	green = "98BB6C",
	teal = "7AA89F",
	sky = "A3D4D5",
	sapphire = "7FB4CA",
	blue = "7E9CD8",
	lavender = "9CABCA",
	text = "DCD7BA",
	subtext1 = "C8C093",
	subtext0 = "C8C093",
	overlay2 = "727169",
	overlay1 = "727169",
	overlay0 = "625E5A",
	surface2 = "615869",
	surface1 = "4d4554",
	surface0 = "38303f",
	base = "1c1721",
	mantle = "141018",
	crust = "0d0a10",
}

for name, hex in pairs(palette) do
	M[name] = "rgb(" .. hex .. ")"
	M[name .. "Alpha"] = hex
end

return M
