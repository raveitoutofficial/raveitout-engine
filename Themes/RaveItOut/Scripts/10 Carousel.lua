--[[
Song select carousel (prototype, 2026-11-30)

The goal is a song select that moves like a fast arcade jacket carousel: many
jackets visible at once, packed tightly on both sides of the centre preview,
quick to scroll, with the folders shown as tabs along the top.

The centre slot stays RIO's video preview box. The engine's MusicWheel still
does all the input, scrolling and two-part (difficulty) selection; this file
only decides where each jacket sits for a given (fractional) offset, so the
motion is smooth while the wheel moves.

Later, on iPad, touch swipes will drive the same wheel.

Set RIO_CAROUSEL = false to go back to the classic 5-jacket RIO wheel.
]]
RIO_CAROUSEL = true

-- Number of wheel items the engine creates when the carousel is on.
-- Odd, with enough spare items that no gap shows while scrolling fast.
RIO_CAROUSEL_ITEMS = 13

-- All sizes are in wheel units. ScreenSelectMusic zooms the wheel by 0.8.
local WHEEL_ZOOM   = 0.8
local JACKET       = 204           -- jacket size in MusicWheelItem Song NormalPart
local PREVIEW_HALF = 206 / WHEEL_ZOOM  -- the preview frame is 400 px wide, plus a small margin
local SIDE_ZOOM    = 0.42          -- side jackets
local SHRINK       = 0.05          -- each further slot is this much smaller
local GAP          = 22

-- x position and zoom of slot k (k >= 0, whole numbers).
local function slot(k)
	if k <= 0 then
		local z = MUSICWHEEL_SONG_NAMES and 1 or (1 + 1/3)
		return 0, z
	end
	local x = PREVIEW_HALF + GAP
	local z = SIDE_ZOOM
	for i = 1, k do
		local zi = SIDE_ZOOM * (1 - SHRINK * (i - 1))
		if i == 1 then
			x = x + JACKET * zi / 2
		else
			x = x + JACKET * z / 2 + GAP + JACKET * zi / 2
		end
		z = zi
	end
	return x, z
end

-- Precompute the slots once per screen width.
local cache_w, cache = nil, {}
local function slots()
	if cache_w ~= SCREEN_WIDTH then
		cache = {}
		for k = 0, math.floor(RIO_CAROUSEL_ITEMS / 2) + 1 do
			local x, z = slot(k)
			cache[k] = { x = x, z = z }
		end
		cache_w = SCREEN_WIDTH
	end
	return cache
end

function RioCarousel(self, offsetFromCenter, itemIndex, numItems)
	local s = slots()
	local a = math.abs(offsetFromCenter)
	local k = math.floor(a)
	local f = a - k
	local s0, s1 = s[k], s[k + 1]
	if not s0 then
		self:visible(false)
		return
	end
	s1 = s1 or s0
	local x = s0.x + (s1.x - s0.x) * f
	local z = s0.z + (s1.z - s0.z) * f
	if offsetFromCenter < 0 then x = -x end

	-- Fade out the jackets that run past the screen edge.
	local edge = (SCREEN_WIDTH / 2) / WHEEL_ZOOM
	local inner = math.abs(x) - JACKET * z / 2  -- distance from centre to the jacket's inner edge
	local alpha = 1
	if inner > edge then
		alpha = 0
	elseif inner > edge - 60 then
		alpha = (edge - inner) / 60
	end

	self:visible(alpha > 0)
	self:x(x)
	self:zoom(z)
	self:diffusealpha(alpha)
end

-- The wheel transform used by metrics.ini.
function RioWheelTransform(self, offsetFromCenter, itemIndex, numItems)
	if RIO_CAROUSEL then
		return RioCarousel(self, offsetFromCenter, itemIndex, numItems)
	end
	return RioWheel(self, offsetFromCenter, itemIndex, numItems)
end
