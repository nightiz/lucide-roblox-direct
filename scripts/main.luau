--// Lune stuff \\--
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")
local process = require("@lune/process")
local stdio = require("@lune/stdio")
local serde = require("@lune/serde")

--// Types \\--
type UploadAssetOptions = {
	path: string,
	name: string,
	description: string?,
}

--// Constants \\--
local BUILD_VERSION = DateTime.now():toIsoDate()
local ROBLOX_API_TOKEN = process.env["ROBLOX_API_TOKEN"]
local ROBLOX_CREATOR_ID = process.env["ROBLOX_CREATOR_ID"]
local DRY_RUN = process.env["DRY_RUN"] == "1"

--// Serialization \\--
local LuaEncode = require("./utils/LuaEncode")

--// Utility functions \\--
local function NormalizePath(p: string): string
	if process.os == "windows" then
		return (p:gsub("/", "\\"))
	end
	return p
end

function ReplaceScriptGlobals(script: string, replacements: { [string]: string }): string
	for key, value in replacements do
		script = script:gsub(key, value)
	end
	return script
end

function RunCommand(cmd: string | { string }, cwd: string?, check: boolean?): any
	local checkFlag = if check == nil then true else check

	local options = {}
	if cwd then
		options.cwd = cwd
	end

	local result
	if type(cmd) == "table" then
		-- Bypass cmd.exe on Windows so quoted paths aren't mangled into literal quotes
		result = process.exec(cmd[1], table.move(cmd, 2, #cmd, 1, {}), options)
	else
		local shell = if process.os == "windows" then "cmd" else "sh"
		local flag = if process.os == "windows" then "/c" else "-c"
		result = process.exec(shell, { flag, cmd }, options)
	end

	if checkFlag and not result.ok then
		local display = if type(cmd) == "table" then table.concat(cmd, " ") else cmd
		stdio.ewrite(`Error running command: {display}\n`)
		stdio.ewrite(`Exit code: {result.code}\nOutput:{result.stdout}\n{result.stderr}\n`)
	end

	return result
end

function UploadImageAssetToRoblox(options: UploadAssetOptions): string
	if DRY_RUN or not ROBLOX_API_TOKEN then
		print(`[DRY RUN] Skipping Roblox upload for "{options.name}" ({options.path})`)
		return "0"
	end

	assert(ROBLOX_CREATOR_ID, "ROBLOX_CREATOR_ID environment variable is not set")

	local scriptPath = NormalizePath("scripts/utils/Upload.py")
	local assetPath = NormalizePath(options.path)
	local pythonBin = if process.os == "windows" then "py" else "python3"

	local Result = RunCommand({
		pythonBin,
		scriptPath,
		assetPath,
		"--name",
		options.name,
		"--description",
		options.description or "",
		"--auth",
		ROBLOX_API_TOKEN,
		"--creator-id",
		tostring(ROBLOX_CREATOR_ID),
	}, nil, true)

	if not Result.ok then
		stdio.ewrite(`Failed to upload image asset: {Result.stderr}\n`)
		process.exit(1)
	end

	local CleanedOutput = Result.stdout:gsub("\n", ""):gsub("\r", "")
	CleanedOutput = CleanedOutput:gsub(" ", "")

	return CleanedOutput
end

--// Setup functions \\--
function SetupDirectories()
	print("Setting up directories...")

	if not fs.isDir("build") then
		fs.writeDir("build")
	end

	if fs.isDir(".tarmac-debug") then
		fs.removeDir(".tarmac-debug")
	end

	if fs.isDir("build/outputs") then
		fs.removeDir("build/outputs")
	end

	fs.writeDir("build/outputs")
	fs.writeDir("build/outputs/formatted_icons")
end

function SetupLucide()
	if not fs.isDir("build/lucide/.git") then
		if fs.isDir("build/lucide") then
			fs.removeDir("build/lucide")
		end

		print("Cloning Lucide repository...")
		local cloneRes = RunCommand(
			"git clone --depth=1 --filter=blob:none --sparse https://github.com/lucide-icons/lucide.git",
			"build"
		)
		assert(cloneRes.ok, "Failed to clone Lucide repository")
	end

	local sparseRes = RunCommand("git sparse-checkout set --no-cone icons LICENSE", "build/lucide")
	assert(sparseRes.ok, "Failed to configure sparse-checkout")

	local pullRes = RunCommand("git pull origin main", "build/lucide")
	assert(pullRes.ok, "Failed to pull Lucide repository")
end

--// Conversion and Processing Functions \\--
function ConvertSvgsToPngs()
	print("Converting SVG files to PNG...")

	local svgFiles = {}
	if fs.isDir("build/lucide/icons") then
		for _, file in fs.readDir("build/lucide/icons") do
			if file:match("%.svg$") then
				table.insert(svgFiles, `build/lucide/icons/{file}`)
			end
		end
	end

	if #svgFiles == 0 then
		print("No SVG files found!")
		return
	end

	print(`Found {#svgFiles} SVG files to convert...`)

	local MAX_WORKERS = 8
	local nextIndex = 1
	local completed = 0
	local loggedError = false

	for _ = 1, math.min(MAX_WORKERS, #svgFiles) do
		task.spawn(function()
			while true do
				local idx = nextIndex
				if idx > #svgFiles then
					break
				end
				nextIndex += 1

				local svgFile = svgFiles[idx]
				local svgName = svgFile:match("([^/]+)%.svg$") or svgFile
				local outputPath = `build/outputs/formatted_icons/{svgName}.png`

				local inPath = NormalizePath(svgFile)
				local outPath = NormalizePath(outputPath)

				local cmd = {
					"inkscape",
					inPath,
					"--export-type=png",
					`--export-filename={outPath}`,
					"--export-width=24",
					"--export-height=24",
					"--export-background-opacity=0",
				}

				local result = RunCommand(cmd, nil, false)
				completed += 1

				if result.ok and fs.isFile(outputPath) then
					print(`[{completed}/{#svgFiles}] ✓ Converted {svgFile:match("[^/]+$")}`)
				else
					print(`[{completed}/{#svgFiles}] ✗ Failed {svgFile:match("[^/]+$")}: Exit code {result.code}`)
					if not loggedError then
						loggedError = true
						stdio.ewrite(`First Inkscape error output:\n{result.stderr}\n{result.stdout}\n`)
					end
				end
			end
		end)
	end

	repeat
		task.wait(0.1)
	until completed == #svgFiles
end

function ProcessPngs()
	print("Processing PNG files with ImageMagick...")

	local pngFiles = {}
	if fs.isDir("build/outputs/formatted_icons") then
		for _, file in fs.readDir("build/outputs/formatted_icons") do
			if file:match("%.png$") then
				table.insert(pngFiles, `build/outputs/formatted_icons/{file}`)
			end
		end
	end

	if #pngFiles == 0 then
		print("No PNG files found to process!")
		return
	end

	print(`Found {#pngFiles} PNG files to process...`)

	local MAX_WORKERS = 8
	local nextIndex = 1
	local completed = 0
	local loggedError = false

	for _ = 1, math.min(MAX_WORKERS, #pngFiles) do
		task.spawn(function()
			while true do
				local idx = nextIndex
				if idx > #pngFiles then
					break
				end
				nextIndex += 1

				local pngFile = pngFiles[idx]
				local nativePath = NormalizePath(pngFile)
				local cmd = {
					"magick",
					nativePath,
					"-channel",
					"RGB",
					"-negate",
					"+channel",
					"-alpha",
					"on",
					"-type",
					"TrueColorAlpha",
					"-colorspace",
					"sRGB",
					"-define",
					"png:color-type=6",
					nativePath,
				}

				local result = RunCommand(cmd, nil, false)
				completed += 1

				if result.ok then
					print(`[{completed}/{#pngFiles}] ✓ Processed {pngFile:match("[^/]+$")}`)
				else
					print(`[{completed}/{#pngFiles}] ✗ Failed to process {pngFile:match("[^/]+$")}: Exit code {result.code}`)
					if not loggedError then
						loggedError = true
						stdio.ewrite(`First ImageMagick error output:\n{result.stderr}\n{result.stdout}\n`)
					end
				end
			end
		end)
	end

	repeat
		task.wait(0.1)
	until completed == #pngFiles
end

--// Main \\--
print("Starting Lucide icon update script...")

SetupDirectories()
SetupLucide()

assert(RunCommand("npm run build:font").ok, "Failed to generate Lucide font")
local FontData = serde.decode("json", fs.readFile("fonts/codepoints.json"))

ConvertSvgsToPngs()
ProcessPngs()

-- Verify PNGs exist before running tarmac
local generatedPngs = fs.readDir("build/outputs/formatted_icons")
if #generatedPngs == 0 then
	stdio.ewrite("Aborting: build/outputs/formatted_icons is empty. Fix SVG-to-PNG conversion first.\n")
	process.exit(1)
end

-- Create spritesheet
print("Creating spritesheet...")
local SpriteSheetResult = RunCommand("tarmac sync --target debug")
if not SpriteSheetResult.ok then
	print("Error occured while creating spritesheet via tarmac")
	process.exit(1)
end

-- Fetch icon mappings
local TarmacIconMappings = {}
do
	local Vector2Library = [[local Vector2 = {}

function Vector2.new(x: number, y: number)
    return { x, y }
end]]

	local CorrectedMappings = fs.readFile("build/outputs/mappings.lua"):gsub("repeat = {", '["repeat"] = {')
	TarmacIconMappings = luau.load(table.concat({
		Vector2Library,
		CorrectedMappings,
	}, "\n"))()["formatted_icons"]
end

-- Move Sprites to spritesheets directory
local SpritesheetFiles = fs.readDir(".tarmac-debug")
if fs.isDir("spritesheets") then
	fs.removeDir("spritesheets")
end
fs.writeDir("spritesheets")

for _, file in SpritesheetFiles do
	local baseName = file:gsub("%.png$", "")
	fs.copy(`.tarmac-debug/{file}`, `spritesheets/{baseName}.png`, { overwrite = true })
end

-- Generate icon data
local IconData = {}
local InsertedIds = {}
do
	local IconNames = {}
	local ImageAssets = {}
	local RectInfo = {}

	for name, data in TarmacIconMappings do
		local id = data.Image:gsub("rbxassetid://", "")
		id = tonumber(id)

		if not InsertedIds[id] then
			InsertedIds[id] = true
			ImageAssets[id] = data.Image
		end

		table.insert(IconNames, name)

		table.insert(RectInfo, {
			tonumber(id),
			data.ImageRectSize,
			data.ImageRectOffset,
		})
	end

	IconData = { IconNames, ImageAssets, { [48] = RectInfo } }
end

local SerializedData = LuaEncode(IconData)

local RealRobloxContentID = {}
for id, _ in InsertedIds do
	local assetId = UploadImageAssetToRoblox({
		path = `spritesheets/{id}.png`,
		name = `Lucide Spritesheet {id}`,
		description = `Spritesheet for all lucide icons. Built at {BUILD_VERSION}.`,
	})

	print("Successfully uploaded a Lucide Spritesheet with Content ID:", assetId)

	RealRobloxContentID[id] = assetId
end

for id, _ in InsertedIds do
	SerializedData = SerializedData:gsub(
		`"rbxassetid://{id}"`,
		`if USE_CUSTOM_SPRITES then AssetManager.GetAsset(ASSET_FOLDER .. "/{id}.png") else "rbxassetid://{RealRobloxContentID[id]}"`
	)
end

-- Hash every generated asset so the loader caches each build in its own folder
local AssetHashes = { FontData.version }
local SortedSpritesheets = fs.readDir("spritesheets")
table.sort(SortedSpritesheets)
for _, file in SortedSpritesheets do
	table.insert(AssetHashes, serde.hash("sha256", fs.readFile(`spritesheets/{file}`)))
end
local AssetHash = serde.hash("sha256", table.concat(AssetHashes, "\n"))

local function GetAssetBaseUrl(): string
	local repo = process.env["GITHUB_REPOSITORY"]
	if not repo or repo == "" then
		local res = RunCommand({ "git", "remote", "get-url", "origin" }, nil, false)
		if res.ok then
			repo = res.stdout:gsub("%s+$", ""):gsub("%.git$", ""):match("[:/]([^:/]+/[^:/]+)$")
		end
	end
	assert(repo and repo ~= "", "Could not determine GitHub repository (set GITHUB_REPOSITORY or git origin)")

	local branch = process.env["GITHUB_REF_NAME"]
	if not branch or branch == "" then
		local res = RunCommand({ "git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD" }, nil, false)
		branch = if res.ok then res.stdout:gsub("%s+$", ""):match("^origin/(.+)$") else nil
	end
	return `https://raw.githubusercontent.com/{repo}/refs/heads/{branch or "main"}/`
end

-- Updating source.lua
local Template = fs.readFile("scripts/assets/template.luau")

fs.writeFile(
	"source.lua",
	ReplaceScriptGlobals(Template, {
		["DATA_SPRITESHEETS"] = #SortedSpritesheets,
		["DATA_ICON_MAPPINGS"] = SerializedData,
		["DATA_FONT_MAPPINGS"] = LuaEncode(FontData.icons),
		["DATA_ASSET_BASE_URL"] = `"{GetAssetBaseUrl()}"`,
		["DATA_ASSET_HASH"] = `"{AssetHash}"`,
	})
)

print("Lucide icon update script completed successfully!")