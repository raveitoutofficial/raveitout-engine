-- Carousel: folders are square jackets the same size as the song jackets
-- (204), so the wheel spacing looks even. Song groups get their own
-- placeholder jacket (Graphics/GroupJackets, made by ios/Art/make_group_jackets.py);
-- any other folder (sorts such as levels or titles) gets the blank jacket
-- with its name written on it.
if RIO_CAROUSEL then
	local SIZE = 204
	local JACKETS = {	-- a word in the folder name -> jacket
		{ "worldwide", "worldwide" }, { "season 2", "season2" }, { "miami", "miami" },
		{ "wip", "wip" }, { "work in progress", "wip" }, { "mixtape", "mixtapes" }, { "easy", "easy" },
	}
	local function jacketFor(name)
		local low = string.lower(name or "")
		for _, j in ipairs(JACKETS) do
			if string.find(low, j[1], 1, true) then return j[2] end
		end
		return nil
	end
	return Def.ActorFrame{
		Def.Sprite{
			SetMessageCommand=function(self, param)
				local j = jacketFor(param.Text)
				self:Load(THEME:GetCurrentThemeDirectory().."Graphics/GroupJackets/"..(j or "generic")..".png", "mipmaps")
				self:scaletoclipped(SIZE, SIZE)
			end;
		};
		LoadFont("bebas/_bebas neue bold 90px")..{
			InitCommand=function(self) self:y(7):zoom(0.36):maxwidth((SIZE - 20) / 0.36) end;
			SetMessageCommand=function(self, param)
				if jacketFor(param.Text) then
					self:settext("")
				else
					-- strip a "01 - " style number prefix, like the folder tabs
					self:settext(string.upper((string.gsub(param.Text or "", "^%d%d? ?%- ?", ""))))
				end
			end;
		};
	};
end


return Def.ActorFrame{
	LoadActor("folder")..{
	SetMessageCommand=function(self,param)
		local group = SONGMAN:GetSongGroupBannerPath(param.Text);
		if FILEMAN:DoesFileExist(group) then
			self:Load(group);
			self:scaletoclipped(128,120);
		else
			self:Load(THEME:GetPathG("","MusicWheelItem SectionCollapsed NormalPart/folder"));
		end;
	end;
	};
	
	Def.Quad{
		InitCommand=cmd(horizalign,center;zoomto,128,120;diffuse,0,0,0,0.65;x,0;y,0;);
		SetMessageCommand=function(self,param)
			if FILEMAN:DoesFileExist(SONGMAN:GetSongGroupBannerPath(param.Text)) then
				self:visible(true);
			else
				self:visible(false);
			end;
		end;
	};
	
};