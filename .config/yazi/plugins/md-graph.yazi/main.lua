--- @since 26.9.1
local M = {}

local function original(job)
	return require("code"):peek(job)
end

-- Yazi передаёт размеры панели в знакоместах, WebKit нужен размер в пикселях.
local function geometry(job)
	local cw, ch = rt.term.cell_size()
	cw, ch = cw or 10, ch or 20
	local w = math.floor(math.min(rt.preview.max_width, job.area.w * cw, 4096))
	local h = math.floor(math.min(rt.preview.max_height, job.area.h * ch, 4096))
	local scale = math.max(1, math.min(3, math.floor(ch / 10 + 0.5) / 2))
	return w, h, scale
end

local function as_text(job)
	return os.getenv("TERM_PROGRAM") == "Apple_Terminal" or job.file.cha.len > 2097152
		or job.file.cha.len == 0 or job.area.w < 18 or job.area.h < 8
end

function M:peek(job)
	if as_text(job) then return original(job) end
	local cache = ya.file_cache({ file = job.file, skip = 0 })
	if not cache then return original(job) end

	local w, h, scale = geometry(job)
	local prefix = tostring(cache) .. string.format("-md1-%dx%d-%s", w, h, scale)
	local page = prefix .. "-" .. job.skip
	if job.skip > 0 and fs.cha(Url(page .. ".end")) then
		return ya.emit("peek", { job.skip - 1, only_if = job.file.url, upper_bound = true })
	end
	local png = Url(page .. ".png")
	if not fs.cha(png) then
		-- Не запускать WebKit для каждого файла при быстром движении курсора.
		ya.sleep(0.08)
		local renderer = tostring(rt.path.config_dir) .. "/plugins/md-graph.yazi/render"
		local result = Command(renderer):arg({
			tostring(job.file.path), prefix, tostring(w), tostring(h), tostring(scale), tostring(job.skip),
		}):output()
		if not result or not result.status.success then return original(job) end
		local pages = tonumber(result.stdout)
		if pages and job.skip >= pages then
			return ya.emit("peek", { pages - 1, only_if = job.file.url, upper_bound = true })
		end
	else
		ya.sleep(rt.preview.image_delay / 1000)
	end

	local _, err = ya.image_show(png, job.area)
	if err then return original(job) end
	ya.preview_widget(job, nil)
end

function M:seek(job)
	if as_text(job) then return require("code"):seek(job) end
	return require("pdf"):seek(job)
end

return M
