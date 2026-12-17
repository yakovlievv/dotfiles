-- Per-directory sort: ~/Downloads shows newest-added first (birth time = Finder's "Date Added").
local downloads = os.getenv("HOME") .. "/Downloads"

ps.sub("cd", function()
	if tostring(cx.active.current.cwd) == downloads then
		ya.emit("sort", { "btime", reverse = true, dir_first = false })
		ya.emit("linemode", { "btime" })
	else
		ya.emit("sort", { "natural", reverse = false, dir_first = true })
		ya.emit("linemode", { "none" })
	end
end)
