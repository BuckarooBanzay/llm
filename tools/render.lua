-- render_view: let the model look at a build.
-- Text projections work with every model; PNG images (flat side/top views and isometric views) need the
-- isogen mod for node colors and llm.vision = true. Images are sent to the model as a user message
-- after the tool results (see session.lua).
local util = llm.util
local S = llm.schema

local MAX_DIM = 64          -- nodes per axis
local MAX_TEXT_CELLS = 4096 -- columns * rows of a text view
local MAX_PX = 768          -- longest image side
local CHARSET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789#$%&*+=?@"
local BACKGROUND = {r = 205, g = 218, b = 232}

local has_isogen = core.get_modpath("isogen") ~= nil
-- kept before render_iso temporarily replaces isogen.get_color
local isogen_get_color = has_isogen and isogen.get_color

-- empty nodes are see-through for every view
local empty_cache = {}
local function is_empty(name)
	local e = empty_cache[name]
	if e == nil then
		local def = core.registered_nodes[name]
		e = name == "air" or name == "ignore" or not def or def.drawtype == "airlike"
		empty_cache[name] = e
	end
	return e
end

-- approximate colors for nodes isogen does not know
local FALLBACK = {
	{"lava", {r = 230, g = 90, b = 20}},
	{"water", {r = 40, g = 100, b = 210, a = 170}},
	{"glass", {r = 220, g = 235, b = 245, a = 120}},
	{"leaves", {r = 50, g = 110, b = 40}},
	{"grass", {r = 85, g = 140, b = 50}},
	{"dirt", {r = 110, g = 80, b = 50}},
	{"sand", {r = 220, g = 200, b = 150}},
	{"snow", {r = 240, g = 245, b = 250}},
	{"ice", {r = 170, g = 210, b = 240}},
	{"brick", {r = 150, g = 70, b = 60}},
	{"tree", {r = 100, g = 75, b = 45}},
	{"log", {r = 100, g = 75, b = 45}},
	{"wood", {r = 160, g = 120, b = 70}},
	{"plank", {r = 160, g = 120, b = 70}},
	{"cobble", {r = 110, g = 110, b = 110}},
	{"stone", {r = 130, g = 130, b = 130}},
	{"gravel", {r = 120, g = 115, b = 110}},
	{"clay", {r = 160, g = 160, b = 175}},
	{"wool", {r = 220, g = 220, b = 220}},
	{"gold", {r = 230, g = 190, b = 40}},
	{"steel", {r = 200, g = 200, b = 205}},
	{"iron", {r = 200, g = 200, b = 205}},
	{"copper", {r = 190, g = 110, b = 60}},
	{"torch", {r = 255, g = 200, b = 80}},
	{"lamp", {r = 255, g = 230, b = 150}},
	{"light", {r = 255, g = 230, b = 150}},
	{"flower", {r = 200, g = 60, b = 120}},
}

local color_cache = {}
local function fallback_color(name)
	local c = color_cache[name]
	if c then return c end
	local item = name:match(":(.*)$") or name
	for _, f in ipairs(FALLBACK) do
		if item:find(f[1], 1, true) then
			c = f[2]
			break
		end
	end
	if not c then
		-- stable muted color from the name
		local h = 0
		for i = 1, #name do h = (h * 31 + name:byte(i)) % 16777216 end
		c = {r = 80 + h % 120, g = 80 + math.floor(h / 256) % 120, b = 80 + math.floor(h / 65536) % 120}
	end
	color_cache[name] = c
	return c
end

local function node_color(name, param2)
	if is_empty(name) then return nil end
	local c = isogen_get_color({name = name, param2 = param2})
	if c then return c, true end
	return fallback_color(name), false
end

local function hex(c)
	return ("#%02x%02x%02x"):format(c.r, c.g, c.b)
end

local function shade(c, f)
	return {
		r = math.max(0, math.min(255, math.floor(c.r * f + 0.5))),
		g = math.max(0, math.min(255, math.floor(c.g * f + 0.5))),
		b = math.max(0, math.min(255, math.floor(c.b * f + 0.5))),
	}
end

local function blend(bg, fg)
	local a = (fg.a or 255) / 255
	return {
		r = fg.r * a + bg.r * (1 - a),
		g = fg.g * a + bg.g * (1 - a),
		b = fg.b * a + bg.b * (1 - a),
	}
end

local function argb(c)
	return 0xFF000000 + math.floor(c.r + 0.5) * 65536 + math.floor(c.g + 0.5) * 256 + math.floor(c.b + 0.5)
end

-- read the box once; get(x, y, z) -> name, param2
local function read_box(minp, maxp)
	local manip = core.get_voxel_manip()
	local e1, e2 = manip:read_from_map(minp, maxp)
	local area = VoxelArea:new({MinEdge = e1, MaxEdge = e2})
	local data, param2 = manip:get_data(), manip:get_param2_data()
	local names = {}
	return function(x, y, z)
		local i = area:index(x, y, z)
		local cid = data[i]
		local name = names[cid]
		if not name then
			name = core.get_name_from_content_id(cid)
			names[cid] = name
		end
		return name, param2[i]
	end
end

-- Orthographic views: cols/rows of the picture, the first ray position for a cell, the ray step,
-- and a description of the axes.
local function ortho_view(view, minp, maxp)
	local sx, sy, sz = maxp.x - minp.x + 1, maxp.y - minp.y + 1, maxp.z - minp.z + 1
	if view == "top" then
		return {
			cols = sx, rows = sz, depth = sy, step = {0, -1, 0},
			start = function(c, r) return minp.x + c, maxp.y, maxp.z - r end,
			axes = ("looking down, north up. columns: x=%d (left) .. x=%d (right); rows: z=%d (top) .. z=%d (bottom)")
				:format(minp.x, maxp.x, maxp.z, minp.z),
			row_label = function(r) return "z=" .. (maxp.z - r) end,
			col_axis = "x", col = function(c) return minp.x + c end,
		}
	end
	local rows = sy
	local function row_label(r) return "y=" .. (maxp.y - r) end
	if view == "south" then
		return {
			cols = sx, rows = rows, depth = sz, step = {0, 0, 1},
			start = function(c, r) return minp.x + c, maxp.y - r, minp.z end,
			axes = ("from the south looking north. columns: x=%d (left) .. x=%d (right); rows: y=%d (top) .. y=%d")
				:format(minp.x, maxp.x, maxp.y, minp.y),
			row_label = row_label,
			col_axis = "x", col = function(c) return minp.x + c end,
		}
	elseif view == "north" then
		return {
			cols = sx, rows = rows, depth = sz, step = {0, 0, -1},
			start = function(c, r) return maxp.x - c, maxp.y - r, maxp.z end,
			axes = ("from the north looking south. columns: x=%d (left) .. x=%d (right); rows: y=%d (top) .. y=%d")
				:format(maxp.x, minp.x, maxp.y, minp.y),
			row_label = row_label,
			col_axis = "x", col = function(c) return maxp.x - c end,
		}
	elseif view == "east" then
		return {
			cols = sz, rows = rows, depth = sx, step = {-1, 0, 0},
			start = function(c, r) return maxp.x, maxp.y - r, minp.z + c end,
			axes = ("from the east looking west. columns: z=%d (left) .. z=%d (right); rows: y=%d (top) .. y=%d")
				:format(minp.z, maxp.z, maxp.y, minp.y),
			row_label = row_label,
			col_axis = "z", col = function(c) return minp.z + c end,
		}
	elseif view == "west" then
		return {
			cols = sz, rows = rows, depth = sx, step = {1, 0, 0},
			start = function(c, r) return minp.x, maxp.y - r, maxp.z - c end,
			axes = ("from the west looking east. columns: z=%d (left) .. z=%d (right); rows: y=%d (top) .. y=%d")
				:format(maxp.z, minp.z, maxp.y, minp.y),
			row_label = row_label,
			col_axis = "z", col = function(c) return maxp.z - c end,
		}
	end
end

local function render_text(v, get)
	if v.cols * v.rows > MAX_TEXT_CELLS then
		util.fail("text view too large (%dx%d, max %d cells): use a smaller box", v.cols, v.rows, MAX_TEXT_CELLS)
	end
	local chars, legend, used, next_char = {}, {}, {}, 1
	local function char_for(name, param2)
		local l = llm.rotation.label(name, param2 or 0)
		local key = l and (name .. " " .. l) or name
		local ch = chars[key]
		if ch then return ch end
		-- prefer the first letter of the item name
		local first = (name:match(":(.)") or name:sub(1, 1))
		for _, cand in ipairs({first:upper(), first:lower()}) do
			if cand:match("%a") and not used[cand] then ch = cand break end
		end
		while not ch and next_char <= #CHARSET do
			local cand = CHARSET:sub(next_char, next_char)
			next_char = next_char + 1
			if not used[cand] then ch = cand end
		end
		ch = ch or "?"
		used[ch] = true
		chars[key] = ch
		legend[ch] = key
		return ch
	end

	-- columns in groups of 5 that start at coordinates divisible by 5 (counting up) or ending in 4/9
	-- (counting down), so a column's coordinate is its group's label plus or minus its place in the group
	local ascending = v.cols < 2 or v.col(1) > v.col(0)
	local group_start = {}
	for c = 0, v.cols - 1 do
		group_start[c] = c == 0 or v.col(c) % 5 == (ascending and 0 or 4)
	end

	local dx, dy, dz = v.step[1], v.step[2], v.step[3]
	local lines = {}
	local label_w = #v.col_axis + 1
	for r = 0, v.rows - 1 do label_w = math.max(label_w, #v.row_label(r)) end

	-- header: each group's first coordinate above it (left out where it does not fit a short first group)
	local header = {v.col_axis .. "=" .. (" "):rep(label_w - #v.col_axis - 1)}
	local c = 0
	while c < v.cols do
		local width = 1
		while c + width < v.cols and not group_start[c + width] do width = width + 1 end
		local text = tostring(v.col(c))
		local last = c + width >= v.cols
		if #text > width and not last then text = "" end
		header[#header + 1] = " " .. text .. (" "):rep(math.max(0, width - #text))
		c = c + width
	end
	lines[1] = table.concat(header):gsub("%s+$", "")

	for r = 0, v.rows - 1 do
		local row = {}
		for c = 0, v.cols - 1 do
			if c > 0 and group_start[c] then row[#row + 1] = " " end
			local x, y, z = v.start(c, r)
			local ch = "."
			for _ = 1, v.depth do
				local name, param2 = get(x, y, z)
				if not is_empty(name) then
					ch = char_for(name, param2)
					break
				end
				x, y, z = x + dx, y + dy, z + dz
			end
			row[#row + 1] = ch
		end
		local label = v.row_label(r)
		lines[#lines + 1] = label .. (" "):rep(label_w - #label) .. " " .. table.concat(row)
	end
	return {
		view = v.axes .. ". '.' = empty (air) all the way through, otherwise the nearest node. Oriented nodes "
			.. "get one character per orientation (see legend). Columns come in groups of up to 5 separated by "
			.. "spaces; the first line gives each group's first " .. v.col_axis .. " (the next columns count "
			.. (ascending and "up" or "down") .. " from it).",
		legend = legend,
		grid = table.concat(lines, "\n"),
	}
end

-- record which colors the image uses, for the legend
local function track(colors, name, c, known)
	if not colors[name] then
		colors[name] = {hex = hex(c), known = known, n = 0}
	end
	colors[name].n = colors[name].n + 1
end

local function color_legend(colors)
	local list = {}
	for name, e in pairs(colors) do list[#list + 1] = {name = name, e = e} end
	table.sort(list, function(a, b) return a.e.n > b.e.n end)
	local legend, approx = {}, {}
	for i = 1, math.min(#list, 24) do
		legend[list[i].name] = list[i].e.hex
		if not list[i].e.known then approx[#approx + 1] = list[i].name end
	end
	return legend, #approx > 0 and approx or nil
end

local function render_flat(v, get, max_px)
	local scale = math.max(1, math.min(16, math.floor(max_px / math.max(v.cols, v.rows))))
	local w, h = v.cols * scale, v.rows * scale
	local px = {}
	local colors = {}
	local dx, dy, dz = v.step[1], v.step[2], v.step[3]
	local bg = argb(BACKGROUND)
	for i = 1, w * h do px[i] = bg end

	for r = 0, v.rows - 1 do
		for c = 0, v.cols - 1 do
			local x, y, z = v.start(c, r)
			-- collect translucent layers until an opaque node
			local layers = {}
			for d = 0, v.depth - 1 do
				local name, p2 = get(x, y, z)
				local col, known = node_color(name, p2)
				if col then
					track(colors, name, col, known)
					-- nearer nodes are brighter
					local f = 1 - 0.35 * d / math.max(1, v.depth - 1)
					layers[#layers + 1] = {r = col.r * f, g = col.g * f, b = col.b * f, a = col.a}
					if not col.a or col.a >= 255 or #layers >= 4 then break end
				end
				x, y, z = x + dx, y + dy, z + dz
			end
			if #layers > 0 then
				local col = BACKGROUND
				for i = #layers, 1, -1 do col = blend(col, layers[i]) end
				local fill, edge = argb(col), argb(shade(col, 0.8))
				for py = 0, scale - 1 do
					local base = (r * scale + py) * w + c * scale
					for pxi = 0, scale - 1 do
						local is_edge = scale >= 4 and (pxi == scale - 1 or py == scale - 1)
						px[base + pxi + 1] = is_edge and edge or fill
					end
				end
			end
		end
	end
	local legend, approx = color_legend(colors)
	return core.encode_png(w, h, px, 6), {
		view = v.axes .. ". Each node is " .. scale .. "x" .. scale .. " px; nearer nodes are brighter.",
		width = w, height = h, colors = legend, approximate_colors = approx,
	}
end

-- isometric view from a corner; virtual box axes are mapped onto the real box so isogen's fixed
-- south-west camera can look from every corner
local CORNERS = {
	southwest = function(minp, maxp)
		return false, function(vx, vz) return minp.x + vx, minp.z + vz end
	end,
	southeast = function(minp, maxp)
		return true, function(vx, vz) return maxp.x - vz, minp.z + vx end
	end,
	northeast = function(minp, maxp)
		return false, function(vx, vz) return maxp.x - vx, maxp.z - vz end
	end,
	northwest = function(minp, maxp)
		return true, function(vx, vz) return minp.x + vz, maxp.z - vx end
	end,
}

local function render_iso(corner, minp, maxp, get, max_px)
	local swap, map = CORNERS[corner](minp, maxp)
	local size = vector.subtract(maxp, minp)
	size = vector.add(size, 1)
	if swap then size.x, size.z = size.z, size.x end

	local cube_len
	for cl = 24, 8, -4 do
		local w, h = isogen.calculate_image_size(size, cl)
		if math.max(w, h) <= max_px then
			cube_len = cl
			break
		end
	end
	if not cube_len then
		util.fail("box too large for an isometric image of %d px: use a smaller box or a flat view", max_px)
	end

	-- virtual box anchored at the origin
	local vmin = vector.new(0, 0, 0)
	local vmax = vector.subtract(size, 1)
	local colors = {}
	local function get_node(p)
		local x, z = map(p.x, p.z)
		local name, p2 = get(x, minp.y + p.y, z)
		return {name = name, param2 = p2}
	end

	isogen.get_color = function(node)
		local col, known = node_color(node.name, node.param2)
		if col then track(colors, node.name, col, known) end
		return col
	end

	local ok, res = pcall(function()
		local width, height = isogen.calculate_image_size(size, cube_len)
		local cx, cy = isogen.get_center_cube_offset(size, cube_len)
		local canvas = isogen.create_canvas(width, height)
		for i = 1, width * height do canvas.png_data[i] = BACKGROUND end

		local ipos = vector.new(1, -1, 1)
		local list = {}
		for x = vmin.x, vmax.x do
			for z = vmin.z, vmax.z do
				isogen.probe_position(vmin, vmax, vector.new(x, vmax.y, z), ipos, list, get_node, false)
			end
		end
		for x = vmin.x, vmax.x do
			for y = vmin.y, vmax.y - 1 do
				isogen.probe_position(vmin, vmax, vector.new(x, y, vmin.z), ipos, list, get_node, false)
			end
		end
		for z = vmin.z + 1, vmax.z do
			for y = vmin.y, vmax.y - 1 do
				isogen.probe_position(vmin, vmax, vector.new(vmin.x, y, z), ipos, list, get_node, false)
			end
		end
		table.sort(list, function(a, b) return a.order < b.order end)
		for _, e in ipairs(list) do
			local x, y = isogen.get_cube_position(cx, cy, cube_len, 0, e.pos)
			local c = e.color
			-- left/right faces darker, top brighter
			isogen.draw_cube(canvas, cube_len, x, y,
				{r = c.r * 0.8, g = c.g * 0.8, b = c.b * 0.8, a = c.a},
				{r = c.r * 0.65, g = c.g * 0.65, b = c.b * 0.65, a = c.a},
				{r = math.min(255, c.r * 1.05), g = math.min(255, c.g * 1.05), b = math.min(255, c.b * 1.05), a = c.a})
		end
		-- isogen's canvas stores fractional values after blending
		for i, c in ipairs(canvas.png_data) do canvas.png_data[i] = argb(c) end
		return {png = canvas:png(), width = width, height = height}
	end)
	isogen.get_color = isogen_get_color
	if not ok then error(res, 0) end

	local legend, approx = color_legend(colors)
	local faces = ({
		southwest = {"west", "south"}, southeast = {"south", "east"},
		northeast = {"east", "north"}, northwest = {"north", "west"},
	})[corner]
	local left, right = faces[1], faces[2]
	return res.png, {
		view = ("isometric from the %s corner, above. Left visible face: %s side, right visible face: %s side. "
			.. "Box %s .. %s."):format(corner, left, right, core.pos_to_string(minp), core.pos_to_string(maxp)),
		width = res.width, height = res.height, colors = legend, approximate_colors = approx,
	}
end

local VIEWS = {"top", "north", "south", "east", "west", "southwest", "southeast", "northeast", "northwest"}

llm.register_tool("render_view", {
	description = "Look at a box of the world to check a build. view: top, north, south, east or west "
		.. "(flat projection seen from that side, nearest node per cell), or southwest/southeast/northeast/"
		.. "northwest (isometric view from that corner, image only). format: text (character grid with legend, "
		.. "works always) or image (PNG, only if image output is enabled). Box max " .. MAX_DIM .. " per axis. "
		.. "Use it after building to find gaps, wrong orientation and misplaced parts.",
	parameters = {
		type = "object",
		properties = {
			pos1 = S.pos("corner 1"), pos2 = S.pos("corner 2"),
			view = {type = "string", enum = VIEWS},
			format = {type = "string", enum = {"text", "image"},
				description = "default: image if enabled, otherwise text"},
		},
		required = {"pos1", "pos2", "view"},
	},
	func = function(_, args)
		local minp, maxp = vector.sort(util.pos(args.pos1, "pos1"), util.pos(args.pos2, "pos2"))
		local size = vector.add(vector.subtract(maxp, minp), 1)
		if size.x > MAX_DIM or size.y > MAX_DIM or size.z > MAX_DIM then
			util.fail("box too large (%dx%dx%d, max %d per axis)", size.x, size.y, size.z, MAX_DIM)
		end
		local view = args.view
		local iso = CORNERS[view] ~= nil
		if not iso and not ortho_view(view, minp, maxp) then
			util.fail("view must be one of: %s", table.concat(VIEWS, ", "))
		end

		local images = llm.config().vision and has_isogen
		local format = args.format or ((images or iso) and "image" or "text")
		if format ~= "text" and format ~= "image" then util.fail("format must be text or image") end
		if format == "image" and not images then
			if not has_isogen then
				util.fail("image output needs the isogen mod; use format=text with a flat view")
			end
			util.fail("image output is disabled (llm.vision = false); use format=text with a flat view")
		end
		if iso and format == "text" then
			util.fail("isometric views are image only; use top/north/south/east/west for text")
		end

		core.load_area(minp, maxp)
		local get = read_box(minp, maxp)
		if format == "text" then
			return render_text(ortho_view(view, minp, maxp), get)
		end
		local png, info
		if iso then
			png, info = render_iso(view, minp, maxp, get, MAX_PX)
		else
			png, info = render_flat(ortho_view(view, minp, maxp), get, MAX_PX)
		end
		info.image = "attached in the next message"
		info._image = png
		return info
	end,
})
