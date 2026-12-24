local player = ...
local pn = ToEnumShortString(player)

local mods = SL[pn].ActiveModifiers
if SL.Global.GameMode == "Casual" then return end
if not mods.ColumnCues then return end

-- TODO: we shouldn't hardcode this and instead just pass if col is a mine directly.
local MINE_NOTE_TYPE = 4

local NormalizeColumnCues = function(columnCues)
	if columnCues == nil then return {} end
	for _, cue in ipairs(columnCues) do
		for _, col in ipairs(cue.columns) do
			col.isMine = (col.noteType == MINE_NOTE_TYPE)
			col.noteType = nil
		end
	end
	return columnCues
end

local ParseColumnCues = function(steps, player)
	if steps == nil then return {} end
	return NormalizeColumnCues(steps:GetColumnCues(SL.Global.ColumnCueMinTime, player))
end

local ParsePlayerColumnCues = function(playerActor)
	return NormalizeColumnCues(playerActor:GetColumnCues(SL.Global.ColumnCueMinTime))
end

local playerState = GAMESTATE:GetPlayerState(player)
local columnCues = {}

local numColumns = GAMESTATE:GetCurrentStyle():ColumnsPerPlayer()
local style = GAMESTATE:GetCurrentStyle(player)
local isRoutine = style:GetStyleType() == "StyleType_TwoPlayersSharedSides"
local width = style:GetWidth(player)

-- Player:GetColumnCues() already reflects NoteData transforms/turns (Mirror, Left,
-- Right, Shuffle, NoMines, course/chart attacks, etc.), but Flip and Invert are
-- visual ArrowEffects and still need column remapping.
local GetVisualColumnMapping = function(player)
	local po = GAMESTATE:GetPlayerState(player):GetCurrentPlayerOptions()
	local flip = po:Flip() > 0
	local invert = po:Invert() > 0

	-- Combining flip and invert results in unusual spacing so ignore it.
	if flip and invert then
		return nil
	end

	-- Only support flip/invert in modes with 4 or 8 columns.
	if numColumns ~= 4 and numColumns ~= 8 then
		if not (flip or invert) then
			return range(numColumns)
		else
			return nil
		end
	end

	local column_mapping = {1, 2, 3, 4}

	if flip then
		column_mapping = {column_mapping[4], column_mapping[3], column_mapping[2], column_mapping[1]}
	end

	if invert then
		column_mapping = {column_mapping[2], column_mapping[1], column_mapping[4], column_mapping[3]}
	end

	if numColumns == 8 then
		for i=1,4 do
			column_mapping[4+i] = column_mapping[i] + 4
		end

		if flip then
			for i=1,4 do
				column_mapping[i] = column_mapping[i] + 4
				column_mapping[i+4] = column_mapping[i+4] - 4
			end
		end
	end

	return column_mapping
end

local yOffset = 80
local reverseOffset = THEME:GetMetric("Player", "ReceptorArrowsYReverse")
local fadeTime = 0.15
local curIndex = 1
local updatedFirstTime = false
local breakTime = 0
local text = nil

local playerActor = nil
local hasInitialized = false
local usingPlayerCues = false
local fallbackMapping = nil
local activeCueCols = nil
local activeCueEndTime = nil

local font = mods.ComboFont
if font == "Wendy" or font == "Wendy (Cursed)" then
	font = "Wendy/_wendy small"
else
	font = "_Combo Fonts/" .. font .. "/"
end

local ResolvePlayerActor = function()
	if playerActor ~= nil then return playerActor end
	local topScreen = SCREENMAN:GetTopScreen()
	if topScreen then
		local child = topScreen:GetChild("Player" .. pn)
		if child then
			playerActor = child
		end
	end
	return playerActor
end

local StopAllFlashes = function(self)
	for columnIndex = 1, numColumns do
		local colFrame = self:GetChild("Column" .. columnIndex)
		if colFrame then
			local flash = colFrame:GetChild("ColumnFlash")
			if flash then
				flash:stoptweening():diffuse(0, 0, 0, 0)
			end
		end
	end
	if text ~= nil then
		text:stoptweening():diffuse(0, 0, 0, 0)
	end
	breakTime = 0
	activeCueCols = nil
	activeCueEndTime = nil
end

local BuildCueColsMap = function(cue)
	local mapped = {}
	if cue == nil or cue.columns == nil then return mapped end

	local mapping = usingPlayerCues and GetVisualColumnMapping(player) or fallbackMapping
	if mapping == nil then return mapped end

	for col_mine in ivalues(cue.columns) do
		local col = mapping[col_mine.colNum]
		if col and col >= 1 and col <= numColumns then
			mapped[col] = col_mine.isMine and true or false
		end
	end
	return mapped
end

local SameCueCols = function(a, b)
	if a == nil or b == nil then return false end
	for k, v in pairs(a) do
		if b[k] ~= v then return false end
	end
	for k, v in pairs(b) do
		if a[k] ~= v then return false end
	end
	return true
end

local TriggerCue = function(self, cue, scaledDuration, cueEndTime)
	-- Make sure there's still something to display after any potential scaling.
	if scaledDuration <= 2 * fadeTime then return end

	local newCols = BuildCueColsMap(cue)
	local hasAny = false

	for col = 1, numColumns do
		local isMine = newCols[col]
		if isMine ~= nil then
			hasAny = true
			self:GetChild("Column" .. col):GetChild("ColumnFlash"):playcommand("Flash", {
				duration=scaledDuration,
				isMine=isMine
			})
		end
	end

	if hasAny then
		activeCueCols = newCols
		activeCueEndTime = cueEndTime
	end
end

local LoadColumnCues = function(self, resyncToCurTime)
	playerState = GAMESTATE:GetPlayerState(player)
	local pActor = ResolvePlayerActor()

	if pActor and pActor.GetColumnCues then
		usingPlayerCues = true
		fallbackMapping = nil
		columnCues = ParsePlayerColumnCues(pActor)
	else
		usingPlayerCues = false
		fallbackMapping = GetColumnMapping(player)
		if fallbackMapping == nil then
			columnCues = {}
		else
			local steps = GetCurrentChartSteps(player)
			columnCues = ParseColumnCues(steps, player)
		end
	end

	if not resyncToCurTime then
		StopAllFlashes(self)
		curIndex = 1
		updatedFirstTime = false
		return
	end

	-- Re-sync curIndex after mid-song NoteData transforms (e.g., course/chart attacks)
	-- or when starting playback mid-chart in Practice Mode.
	local curTime = playerState:GetSongPosition():GetMusicSecondsVisible()
	local rate = SL.Global.ActiveModifiers.MusicRate
	if activeCueEndTime ~= nil and curTime >= activeCueEndTime then
		activeCueCols = nil
		activeCueEndTime = nil
	end

	local foundActiveCue = false
	curIndex = 1
	while curIndex <= #columnCues do
		local cue = columnCues[curIndex]
		local endTime = cue.startTime + cue.duration
		if endTime <= curTime then
			curIndex = curIndex + 1
		else
			local startTime = cue.startTime
			if curIndex == 1 and curTime < 0 then
				startTime = startTime + curTime
				updatedFirstTime = true
			end
			if startTime <= curTime then
				foundActiveCue = true
				local newCols = BuildCueColsMap(cue)
				local sameEndTime = activeCueEndTime ~= nil and math.abs(activeCueEndTime - endTime) <= 0.01
				if not (SameCueCols(activeCueCols, newCols) and sameEndTime) then
					StopAllFlashes(self)
					local remaining = (endTime - curTime) / rate
					TriggerCue(self, cue, remaining, endTime)
				end
				curIndex = curIndex + 1
			end
			break
		end
	end

	if not foundActiveCue and activeCueCols ~= nil then
		StopAllFlashes(self)
	end
end

local Update = function(self, delta)
	local topScreen = SCREENMAN:GetTopScreen()
	if topScreen and topScreen.IsPaused and topScreen:IsPaused() then return end

	if curIndex <= #columnCues then
		local curTime = playerState:GetSongPosition():GetMusicSecondsVisible()
		local columnCue = columnCues[curIndex]
		local startTime = columnCue.startTime
		local duration = columnCue.duration
		local endTime = startTime + duration
		-- MusicSecondsVisible might be negative before the chart actually starts.
		-- In addition, sometimes charts might start on beat 0, and we still want to
		-- accurately display the first column cue. To do this, we just adjust the
		-- duration and start times of the first cue to account for this negative
		-- time.
		-- We only have to do this for the first column cue as the others should
		-- have accurate start times.
		-- TODO(teejusb): The timing for this seems to be off by a little bit. It's
		-- not toooo bad but see if we can make this more accurate.
		if curIndex == 1 and not updatedFirstTime and curTime < 0 then
			duration = duration - curTime
			startTime = startTime + curTime
			updatedFirstTime = true
		end
		if startTime <= curTime then
			-- Get the current music rate.
			-- Note that Lua files might change the rate mode so this might not be accurate.
			-- It's hard to handle that case since we don't exactly know when a file will apply a rate mod.
			local rate = SL.Global.ActiveModifiers.MusicRate
			local scaledDuration = duration / rate
			TriggerCue(self, columnCue, scaledDuration, endTime)
			curIndex = curIndex + 1
		end
	end
end

local af = Def.ActorFrame{
	InitCommand=function(self)
		self:xy( GetNotefieldX(player), yOffset)
		local zoom_factor = 1 - scale( mods.Mini:gsub("%%","")/100, 0, 2, 0, 1)
		self:zoomx( zoom_factor )
		self:queuecommand("SetUpdate")
	end,
	OnCommand=function(self)
		hasInitialized = true
		ResolvePlayerActor()
		LoadColumnCues(self, false)
	end,
	SetUpdateCommand=function(self)
		self:SetUpdateFunction(Update)
	end,
	DoneLoadingNextSongMessageCommand=function(self)
		-- In ScreenGameplay::Init, DoneLoadingNextSong fires before OnCommand
		-- while ScreenGameplay is still initializing; OnCommand handles song 1.
		if hasInitialized then
			LoadColumnCues(self, false)
		end
	end,
	NoteDataTransformedMessageCommand=function(self, params)
		if params and params.Player == player and hasInitialized then
			LoadColumnCues(self, true)
		end
	end,
	PlayingCommand=function(self)
		StopAllFlashes(self)
		LoadColumnCues(self, true)
	end,
}

local IsReversedColumn = function(player, columnIndex)
	local columns = {}
	for i=1, numColumns do
		columns[#columns + 1] = false
	end

	local opts = GAMESTATE:GetPlayerState(player):GetCurrentPlayerOptions()
	if opts:Reverse() == 1 then
		for column,val in ipairs(columns) do
			columns[column] = not val
		end
	end

	if opts:Alternate() == 1 then
		for column,val in ipairs(columns) do
			if column % 2 == 0 then
				columns[column] = not val
			end
		end
	end

	if opts:Split() == 1 then
		for column,val in ipairs(columns) do
			if column > numColumns / 2 then
				columns[column] = not val
			end
		end
	end

	if opts:Cross() == 1 then
		local firstChunk = numColumns / 4
		local lastChunk = numColumns - firstChunk
		for column,val in ipairs(columns) do
			if column > firstChunk and column <= lastChunk then
				columns[column] = not val
			end
		end
	end

	return columns[columnIndex]
end

for columnIndex=1,numColumns do
	af[#af+1] = Def.ActorFrame{
		Name="Column"..columnIndex,
		Def.Quad{
			Name="ColumnFlash",
			InitCommand=function(self)
				self:diffuse(0,0,0,0)
					:x((columnIndex - (numColumns/2 + 0.5)) * (width/numColumns))
					:vertalign(top)
					:setsize(width/numColumns, _screen.h - yOffset)
					:fadebottom(0.333)

				if IsReversedColumn(player, columnIndex) then
					self:rotationz(180)
					self:y(yOffset * 2 + reverseOffset + (width/numColumns)/2)
				end
			end,
			FlashCommand=function(self, params)
				local flashDuration = params.duration
				local clr
				if params.isMine then
					clr = color("1,0,0,0.12")
				elseif isRoutine and pn == 'P2' then
					clr = color("1,0.4,1,0.12")
				else
					clr = color("0.3,1,1,0.12")
				end
				self:stoptweening()
					:decelerate(fadeTime)
					:diffuse(clr)
					:sleep(flashDuration - 2*fadeTime)
					:accelerate(fadeTime)
					:diffuse(0,0,0,0)

				if flashDuration >= 5 then
					breakTime = flashDuration
					if text ~= nil then
						text:stoptweening()
							:x((columnIndex - (numColumns/2 + 0.5)) * (width/numColumns))
							:decelerate(fadeTime)
							:diffuse(Color.White)
							:settext(round(flashDuration, 1))
							:playcommand("UpdateBreak")
					end
				end
			end
		},
		Def.BitmapText {
			Name="ColumnText",
			Font=font,
			Text="",
			InitCommand=function(self)
				local zoom_factor = 1 - scale( mods.Mini:gsub("%%","")/100, 0, 2, 0, 1)
				self:zoom(0.5)
					:zoomx(0.5/zoom_factor)
					:diffuse(0,0,0,0)
					:horizalign(center)
					:x((columnIndex - (numColumns/2 + 0.5)) * (width/numColumns))
				
				if IsReversedColumn(player, columnIndex) then
					self:y(260)
				else
					self:y(80)
				end
					
				text = self
			end,
			UpdateBreakCommand=function(self)
				-- if BreakTime == nil then BreakTime = 0 end
				if breakTime > 0.5 then
					breakTime = breakTime - 0.1
					if breakTime > 0.5 then
						self:sleep(0.1)
							:settext(round(breakTime))
							:queuecommand("UpdateBreak")
					else
						self:diffuse(0,0,0,0)
					end
				else
					self:diffuse(0,0,0,0)
				end
			end,
		}
	}
end

return af
