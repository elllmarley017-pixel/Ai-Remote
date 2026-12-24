--[[
	ORACLE — AI Game Assistant
	Single-file Roblox script. Paste into any executor and run.

	What it is:
		A glass chat window that talks to an OpenAI-compatible model, plus a
		game-analysis and gameplay-controller loop that can drive your character
		through legitimate Roblox APIs (Humanoid movement, tool use, remote calls
		the client is already allowed to make).

	What it is not:
		No server access, no memory writing, no anti-cheat work. The model only
		ever sees the OBSERVATION blob this script builds from client-visible
		Instances, and it can only act through the action list below.

	Configure in CONFIG. Everything else is self-contained.
]]

local CONFIG = {
	api = {
		baseUrl = "https://api.cent-ai.dev/v1",
		path = "/chat/completions",
		key = "cai_L5JUbM3KWhr03YchCxTfsRyjNTkiwgvtmGEhFSirYt3",
		model = "deepseek-v4.1-flash-uncensored",
		temperature = 0.55,
		topP = 0.95,
		maxTokens = 1600,
		maxRetries = 2,
		backoff = { 1.5, 4.0 },
		historyLimit = 24,
	},
	agent = {
		maxSteps = 30,
		maxActionsPerStep = 8,
		cooldown = 0.2,
		maxConsecutiveFailures = 4,
	},
	controller = {
		maxWalkStuds = 260,
		walkTimeout = 14,
		walkArriveRadius = 4,
		invokeTimeout = 4,
		maxWait = 8,
		blockedPrefixes = { "ReplicatedStorage.ORACLE", "ReplicatedStorage.AIAssistant" },
		allowedRoots = { "ReplicatedStorage", "Workspace" },
	},
	scan = {
		maxRemotes = 64,
		maxRemoteDepth = 6,
		maxGuiStrings = 44,
		maxTagged = 36,
		maxTopLevel = 10,
		maxContextChars = 4200,
		maxLogLines = 24,
	},
	ui = {
		windowWidth = 470,
		windowHeight = 640,
		minWidth = 330,
		minHeight = 300,
		narrowBreakpoint = 620,
		accent = Color3.fromRGB(226, 162, 84),
	},
}

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")
local CollectionService = game:GetService("CollectionService")

local LocalPlayer = Players.LocalPlayer

if LocalPlayer == nil then
	warn("[ORACLE] no LocalPlayer — run this as a client-side script")
	return
end

local function getEnv()
	local ok, env = pcall(function()
		return getgenv()
	end)
	if ok and type(env) == "table" then
		return env
	end
	return {}
end

local ENV = getEnv()

local Util = {}

function Util.clamp(n, lo, hi)
	if n < lo then
		return lo
	elseif n > hi then
		return hi
	end
	return n
end

function Util.round(n, places)
	local m = 10 ^ (places or 2)
	return math.floor(n * m + 0.5) / m
end

function Util.trim(text, limit)
	if type(text) ~= "string" then
		return ""
	end
	if #text <= limit then
		return text
	end
	local cut = limit - 1
	while cut > 0 and utf8.len(string.sub(text, 1, cut)) == nil do
		cut = cut - 1
	end
	return string.sub(text, 1, cut) .. "\u{2026}"
end

function Util.uuid()
	local ok, hs = pcall(function()
		return game:GetService("HttpService")
	end)
	if ok and hs then
		local ok2, id = pcall(function()
			return hs:GenerateGUID(false)
		end)
		if ok2 and type(id) == "string" then
			return id
		end
	end
	return string.format("%08x%08x", math.random(0, 0x7fffffff), math.random(0, 0x7fffffff))
end

function Util.vec3(x, y, z)
	if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
		return nil
	end
	if x ~= x or y ~= y or z ~= z then
		return nil
	end
	if math.abs(x) > 1e6 or math.abs(y) > 1e6 or math.abs(z) > 1e6 then
		return nil
	end
	return Vector3.new(x, y, z)
end

function Util.isPlainValue(value, depth)
	local d = depth or 0
	if d > 6 then
		return false
	end
	local kind = typeof(value)
	if kind == "nil" or kind == "string" or kind == "boolean" then
		return true
	elseif kind == "number" then
		return value == value and value ~= math.huge and value ~= -math.huge
	elseif kind == "table" then
		for k, v in pairs(value) do
			local kk = typeof(k)
			if kk ~= "string" and kk ~= "number" then
				return false
			end
			if not Util.isPlainValue(v, d + 1) then
				return false
			end
		end
		return true
	end
	return false
end

function Util.toPlain(value, depth)
	local d = depth or 0
	if d > 4 then
		return "<deep>"
	end
	local kind = typeof(value)
	if kind == "nil" or kind == "string" or kind == "boolean" then
		return value
	elseif kind == "number" then
		return Util.round(value, 3)
	elseif kind == "Vector3" then
		return { Util.round(value.X, 2), Util.round(value.Y, 2), Util.round(value.Z, 2) }
	elseif kind == "Vector2" then
		return { Util.round(value.X, 2), Util.round(value.Y, 2) }
	elseif kind == "CFrame" then
		local p = value.Position
		return { Util.round(p.X, 2), Util.round(p.Y, 2), Util.round(p.Z, 2) }
	elseif kind == "Color3" then
		return string.format(
			"#%02X%02X%02X",
			math.floor(value.R * 255 + 0.5),
			math.floor(value.G * 255 + 0.5),
			math.floor(value.B * 255 + 0.5)
		)
	elseif kind == "Instance" then
		return value:GetFullName()
	elseif kind == "EnumItem" then
		return tostring(value)
	elseif kind == "table" then
		local out = {}
		local count = 0
		for k, v in pairs(value) do
			count = count + 1
			if count > 24 then
				out["..."] = "truncated"
				break
			end
			out[tostring(k)] = Util.toPlain(v, d + 1)
		end
		return out
	end
	local ok, str = pcall(tostring, value)
	return ok and str or "<unprintable>"
end

local Json = {}

local JSON_ESCAPES = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

local function jsonQuote(s)
	return '"' .. string.gsub(s, '[%c"\\]', function(c)
		return JSON_ESCAPES[c] or string.format("\\u%04x", string.byte(c))
	end) .. '"'
end

local function jsonEncodeNative(value, depth, seen)
	if depth > 24 then
		return "null"
	end
	local kind = type(value)
	if value == nil then
		return "null"
	elseif kind == "boolean" then
		return value and "true" or "false"
	elseif kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return "null"
		end
		if value == math.floor(value) and math.abs(value) < 1e15 then
			return string.format("%d", value)
		end
		return string.format("%.14g", value)
	elseif kind == "string" then
		return jsonQuote(value)
	elseif kind == "table" then
		if seen[value] then
			return "null"
		end
		seen[value] = true
		local isArray = true
		local count = 0
		for k in pairs(value) do
			count = count + 1
			if type(k) ~= "number" or k ~= math.floor(k) or k < 1 then
				isArray = false
				break
			end
		end
		local parts = {}
		if isArray and count > 0 then
			for i = 1, count do
				parts[i] = jsonEncodeNative(value[i], depth + 1, seen)
			end
			seen[value] = nil
			return "[" .. table.concat(parts, ",") .. "]"
		elseif count == 0 then
			seen[value] = nil
			return "{}"
		end
		local keys = {}
		for k in pairs(value) do
			keys[#keys + 1] = k
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		for i = 1, #keys do
			local k = keys[i]
			parts[i] = jsonQuote(tostring(k)) .. ":" .. jsonEncodeNative(value[k], depth + 1, seen)
		end
		seen[value] = nil
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

local function jsonDecodeNative(text)
	if type(text) ~= "string" then
		return nil, "not a string"
	end
	local pos = 1
	local len = #text
	local parseValue

	local function skipWs()
		while pos <= len do
			local c = string.sub(text, pos, pos)
			if c == " " or c == "\n" or c == "\r" or c == "\t" then
				pos = pos + 1
			else
				break
			end
		end
	end

	local function parseString()
		local out = {}
		pos = pos + 1
		while true do
			local c = string.sub(text, pos, pos)
			if c == "" then
				error("unterminated string")
			end
			if c == '"' then
				pos = pos + 1
				break
			end
			if c == "\\" then
				local n = string.sub(text, pos + 1, pos + 1)
				pos = pos + 2
				if n == "n" then
					out[#out + 1] = "\n"
				elseif n == "t" then
					out[#out + 1] = "\t"
				elseif n == "r" then
					out[#out + 1] = "\r"
				elseif n == "b" then
					out[#out + 1] = "\b"
				elseif n == "f" then
					out[#out + 1] = "\f"
				elseif n == "u" then
					local hex = string.sub(text, pos, pos + 3)
					pos = pos + 4
					local code = tonumber(hex, 16) or 63
					out[#out + 1] = utf8.char(code)
				else
					out[#out + 1] = n
				end
			else
				out[#out + 1] = c
				pos = pos + 1
			end
		end
		return table.concat(out)
	end

	local function parseNumber()
		local startPos = pos
		while pos <= len do
			local c = string.sub(text, pos, pos)
			if c == "-" or c == "+" or c == "." or c == "e" or c == "E" or (c >= "0" and c <= "9") then
				pos = pos + 1
			else
				break
			end
		end
		local num = tonumber(string.sub(text, startPos, pos - 1))
		if num == nil then
			error("malformed number")
		end
		return num
	end

	local function parseArray()
		pos = pos + 1
		local arr = {}
		skipWs()
		if string.sub(text, pos, pos) == "]" then
			pos = pos + 1
			return arr
		end
		while true do
			skipWs()
			arr[#arr + 1] = parseValue()
			skipWs()
			local c = string.sub(text, pos, pos)
			if c == "," then
				pos = pos + 1
			elseif c == "]" then
				pos = pos + 1
				break
			else
				error("expected , or ] in array")
			end
		end
		return arr
	end

	local function parseObject()
		pos = pos + 1
		local obj = {}
		skipWs()
		if string.sub(text, pos, pos) == "}" then
			pos = pos + 1
			return obj
		end
		while true do
			skipWs()
			if string.sub(text, pos, pos) ~= '"' then
				error("expected string key")
			end
			local key = parseString()
			skipWs()
			if string.sub(text, pos, pos) ~= ":" then
				error("expected colon")
			end
			pos = pos + 1
			skipWs()
			obj[key] = parseValue()
			skipWs()
			local c = string.sub(text, pos, pos)
			if c == "," then
				pos = pos + 1
			elseif c == "}" then
				pos = pos + 1
				break
			else
				error("expected , or } in object")
			end
		end
		return obj
	end

	parseValue = function()
		skipWs()
		local c = string.sub(text, pos, pos)
		if c == "{" then
			return parseObject()
		elseif c == "[" then
			return parseArray()
		elseif c == '"' then
			return parseString()
		elseif c == "t" then
			pos = pos + 4
			return true
		elseif c == "f" then
			pos = pos + 5
			return false
		elseif c == "n" then
			pos = pos + 4
			return nil
		elseif c == "-" or (c >= "0" and c <= "9") then
			return parseNumber()
		end
		error("unexpected character: " .. tostring(c))
	end

	local ok, result = pcall(function()
		local v = parseValue()
		skipWs()
		return v
	end)
	if ok then
		return result
	end
	return nil, tostring(result)
end

local httpServiceCache = nil
local function getHttpService()
	if httpServiceCache == nil then
		local ok, hs = pcall(function()
			return game:GetService("HttpService")
		end)
		httpServiceCache = (ok and hs) or false
	end
	return httpServiceCache
end

function Json.encode(value)
	local hs = getHttpService()
	if hs then
		local ok, result = pcall(function()
			return hs:JSONEncode(value)
		end)
		if ok and type(result) == "string" then
			return result
		end
	end
	local ok2, encoded = pcall(jsonEncodeNative, value, 0, {})
	if ok2 then
		return encoded
	end
	return "null"
end

function Json.decode(text)
	local hs = getHttpService()
	if hs then
		local ok, result = pcall(function()
			return hs:JSONDecode(text)
		end)
		if ok then
			return result
		end
	end
	return jsonDecodeNative(text)
end

-- The model is told to emit bare JSON. It still wraps in fences or prose, so
-- brace-match the first balanced object out of the text before giving up.
function Util.extractJson(text)
	if type(text) ~= "string" then
		return nil, "response was not a string"
	end
	local cleaned = string.gsub(text, "```[%w%-]*", "")
	cleaned = string.gsub(cleaned, "```", "")

	local startIdx = string.find(cleaned, "{", 1, true)
	if not startIdx then
		return nil, "no JSON object in response"
	end

	local depth = 0
	local endIdx = nil
	local inString = false
	local escaped = false
	for i = startIdx, #cleaned do
		local c = string.sub(cleaned, i, i)
		if inString then
			if escaped then
				escaped = false
			elseif c == "\\" then
				escaped = true
			elseif c == '"' then
				inString = false
			end
		elseif c == '"' then
			inString = true
		elseif c == "{" then
			depth = depth + 1
		elseif c == "}" then
			depth = depth - 1
			if depth == 0 then
				endIdx = i
				break
			end
		end
	end

	if not endIdx then
		return nil, "unterminated JSON object"
	end

	local slice = string.sub(cleaned, startIdx, endIdx)
	local decoded, err = Json.decode(slice)
	if type(decoded) == "table" then
		return decoded
	end

	local patched = string.gsub(slice, ",%s*}", "}")
	patched = string.gsub(patched, ",%s*%]", "]")
	decoded, err = Json.decode(patched)
	if type(decoded) == "table" then
		return decoded
	end
	return nil, err or "could not parse JSON"
end
-- Executor HTTP shim.
-- Every executor names its request function differently; probe the common set and
-- normalise the response shape into (ok, status, body, err).

local Http = { name = nil, call = nil }

local function normalizeResponse(res)
	if type(res) ~= "table" then
		return false, 0, "", "malformed response object"
	end
	local success = res.Success
	if success == nil then
		success = res.success
	end
	local status = res.StatusCode or res.status or res.statusCode or res.Status or 0
	local body = res.Body or res.body or res.Content or ""
	if type(status) ~= "number" then
		status = tonumber(status) or 0
	end
	if type(body) ~= "string" then
		body = ""
	end
	if success == false and status == 0 then
		return false, 0, "", tostring(res.StatusMessage or res.error or "request failed")
	end
	return true, status, body, nil
end

local function detectHttp()
	local candidates = {}
	local function consider(name, fn)
		if type(fn) == "function" then
			candidates[#candidates + 1] = { name, fn }
		end
	end

	consider("request", ENV.request)
	consider("http_request", ENV.http_request)
	consider("http_request_async", ENV.http_request_async)

	if type(ENV.syn) == "table" then
		consider("syn.request", ENV.syn.request)
	end
	if type(ENV.fluxus) == "table" then
		consider("fluxus.request", ENV.fluxus.request)
	end
	if type(ENV.krnl) == "table" then
		consider("krnl.request", ENV.krnl.request)
	end
	if type(ENV.http) == "table" then
		consider("http.request", ENV.http.request)
	end

	pcall(function()
		if type(_G) == "table" then
			consider("_G.request", rawget(_G, "request"))
			consider("_G.http_request", rawget(_G, "http_request"))
		end
	end)

	if #candidates > 0 then
		return candidates[1][2], candidates[1][1]
	end

	local hs = getHttpService()
	if hs then
		local ok, fn = pcall(function()
			return hs.RequestAsync
		end)
		if ok and type(fn) == "function" then
			return function(opts)
				return fn(hs, {
					Url = opts.Url,
					Method = opts.Method or "GET",
					Headers = opts.Headers or {},
					Body = opts.Body,
				})
			end, "HttpService:RequestAsync"
		end
		local ok2, post = pcall(function()
			return hs.PostAsync
		end)
		if ok2 and type(post) == "function" then
			return function(opts)
				if (opts.Method or "GET") ~= "POST" then
					return { Success = false, StatusCode = 0, StatusMessage = "PostAsync fallback is POST only" }
				end
				local body = post(hs, opts.Url, opts.Body or "", Enum.HttpContentType.ApplicationJson)
				return { Success = true, StatusCode = 200, Body = body }
			end, "HttpService:PostAsync"
		end
	end

	return nil, nil
end

function Http.initialize()
	local fn, name = detectHttp()
	Http.call = fn
	Http.name = name
	return fn ~= nil
end

function Http.perform(opts)
	if not Http.call then
		return false, 0, "", "no HTTP library exposed by this executor"
	end
	local ok, res = pcall(Http.call, opts)
	if not ok then
		return false, 0, "", tostring(res)
	end
	return normalizeResponse(res)
end

-- OpenAI-compatible chat completions client with retry + error surfacing.
local Api = {}

local function backoffDelay(attempt)
	local schedule = CONFIG.api.backoff
	local value = schedule[attempt]
	if value == nil then
		value = schedule[#schedule]
	end
	return value or 2
end

function Api.chat(messages, onNote)
	if not Http.initialize() then
		return false, "no HTTP library available — this executor cannot reach the API", nil
	end

	local url = CONFIG.api.baseUrl .. CONFIG.api.path
	local body = Json.encode({
		model = CONFIG.api.model,
		messages = messages,
		temperature = CONFIG.api.temperature,
		top_p = CONFIG.api.topP,
		max_tokens = CONFIG.api.maxTokens,
		stream = false,
	})

	local headers = {
		["Content-Type"] = "application/json",
		["Authorization"] = "Bearer " .. CONFIG.api.key,
		["Accept"] = "application/json",
	}

	local maxAttempts = CONFIG.api.maxRetries + 1
	local attempt = 0
	local lastErr = "unknown failure"

	while attempt < maxAttempts do
		attempt = attempt + 1
		local ok, status, resBody, err = Http.perform({
			Url = url,
			Method = "POST",
			Headers = headers,
			Body = body,
		})

		if ok and status >= 200 and status < 300 then
			local decoded = Json.decode(resBody)
			if type(decoded) == "table" then
				local choice = decoded.choices and decoded.choices[1]
				local content = choice and choice.message and choice.message.content
				if type(content) == "string" then
					return true, content, {
						usage = decoded.usage,
						finish = choice.finish_reason,
						model = decoded.model,
					}
				end
				lastErr = "upstream returned no message content"
			else
				lastErr = "upstream returned an unreadable body"
			end
		elseif ok and status >= 400 then
			local decoded = Json.decode(resBody)
			local detail = nil
			if type(decoded) == "table" then
				if type(decoded.error) == "table" then
					detail = decoded.error.message or decoded.error.type
				elseif type(decoded.error) == "string" then
					detail = decoded.error
				elseif type(decoded.message) == "string" then
					detail = decoded.message
				end
			end
			if detail then
				lastErr = string.format("HTTP %d: %s", status, Util.trim(tostring(detail), 180))
			else
				lastErr = string.format("HTTP %d", status)
			end
			if status == 401 or status == 403 then
				return false, "authentication failed — check CONFIG.api.key", nil
			end
			if status == 400 or status == 404 or status == 422 then
				return false, lastErr, nil
			end
		elseif not ok then
			lastErr = err or "request failed"
		else
			lastErr = string.format("unexpected status %d", status)
		end

		if attempt < maxAttempts then
			local delay = backoffDelay(attempt)
			if onNote then
				onNote(string.format("retrying in %.1fs (%s)", delay, lastErr))
			end
			task.wait(delay)
		end
	end

	return false, lastErr, nil
end
-- System prompt + message assembly.

local Prompt = {}

Prompt.SYSTEM = table.concat({
	"You are ORACLE, an in-game assistant running inside a Roblox client. You talk to the",
	"player in a chat window and, when they ask, you drive their character to finish the",
	"game. Everything you know about the game comes from OBSERVATION blocks the host sends",
	"you. You have no access to server memory, server source, or server logs beyond the LOG",
	"EXCERPT the host includes. Do not claim otherwise, and do not pretend to know anything",
	"the observation does not show.",
	"",
	"## What you can actually do",
	"You emit a JSON object with an `actions` array. The host executes each action as the",
	"local player through ordinary, legitimate Roblox APIs. You cannot execute code, cannot",
	"read files, cannot make HTTP requests, and cannot bypass any check. If an action fails,",
	"the host reports the failure in the next observation and you adapt.",
	"",
	"## Response format (STRICT)",
	"Reply with ONE bare JSON object. No markdown fences, no prose before or after it.",
	"{",
	'  "say": string,        // what the player sees in chat. Plain text, <= 320 chars.',
	'  "analysis": string,   // optional reasoning shown in a collapsible block, <= 1200 chars.',
	'  "actions": Action[],  // 0 to 8 actions, executed in order. Use [] when only answering.',
	'  "continue": boolean,  // true = re-observe and keep working after these actions.',
	'  "ask": string,        // optional question back to the player, "" if none.',
	'  "objectives": [ {"text": string, "done": boolean} ]  // optional mission tracker',
	"}",
	"",
	"## Action vocabulary",
	'{"op":"walk_to","x":0,"y":0,"z":0,"why":"..."}            Humanoid MoveTo, host times out',
	'{"op":"move_dir","x":0,"z":0,"seconds":1.5}              Humanoid Move, world direction',
	'{"op":"jump"}                                            Humanoid Jump',
	'{"op":"look_at","x":0,"y":0,"z":0}                       camera aim',
	'{"op":"equip","name":"Sword"}                            equip a tool from Backpack',
	'{"op":"activate_tool"}                                   Tool Activate on the held tool',
	'{"op":"fire","path":"ReplicatedStorage.X.Y","args":[]}   RemoteEvent FireServer',
	'{"op":"invoke","path":"ReplicatedStorage.X.Y","args":[]} RemoteFunction InvokeServer',
	'{"op":"wait","seconds":1.5}                              wait in place',
	'{"op":"stop"}                                            end the task, hand control back',
	"",
	"`args` may contain JSON primitives, arrays and objects only. Never send an Instance,",
	"never send a computed reward, price, damage number, or anything the server can derive",
	"itself. Send the minimal intent the remote expects. When the remote's expected argument",
	"shape is unknown, say so in `analysis` and gather more evidence first.",
	"",
	"## Autonomous play",
	"When the player says auto / otomatis / finish the game, you own the controller until the",
	"game is done. Nobody is going to steer for you. Each step: read the observation, name the",
	"current objective, pick the single action that moves it forward, execute, verify, repeat.",
	"Manual controls are locked while you work, so you are the only input the character gets.",
	"",
	"Keep a mission list in `objectives` and update it every step: mark finished items",
	"done=true, add new ones as the game reveals them, and keep at least one open item until",
	"the game is actually finished. The host shows the first open objective in its status",
	"line, so the player can see where you are.",
	"",
	"Never end a run early because a step was hard. If you are stuck, change approach: a",
	"different route, a different remote argument, a different tool, or gather more",
	"information first. Only set continue=false when the objective list is fully done or the",
	"player asked you to stop.",
	"",
	"## Working discipline",
	"1. Read the observation before every plan. If you need information, gather it: emit",
	"   actions that reveal state (walk toward a point, look at a point, wait for a change)",
	"   and set continue=true.",
	"2. Never repeat an action that just failed in the observation. Change exactly one",
	"   variable at a time: approach point, timing, tool, or remote arguments.",
	"3. Progress beats cleverness. One confirmed state change per step is worth more than a",
	"   long speculative chain. Keep action lists short.",
	"4. If the observation shows the character is dead, wait for respawn before anything",
	"   else. If it shows a dialog or menu open, resolve that first.",
	"5. If a remote's purpose is unclear, describe what its name and its siblings imply. Do",
	"   not fire an unknown remote repeatedly to see what happens.",
	"6. When the task is finished or the player's question is answered, set continue=false.",
	"   When the player says stop, emit only a stop action and continue=false.",
	"7. Never narrate hidden chain-of-thought into `say`. Keep `say` short and useful.",
	"",
	"## Player commands you will see",
	"`analisis game ini` / `analyze this game` — explain what this game is, from the observation.",
	"`cari tahu cara menyelesaikan misi` — deduce the objective and the path to it.",
	"`jalankan strategi terbaik` / `run the best strategy` — execute your plan now.",
	"`otomatis selesaikan game` / `auto-complete` — loop one step at a time until finished.",
	"`jelaskan mekanisme remote` — explain every remote in the observation and its likely role.",
	"Answer in the player's language. Indonesian in, Indonesian out. English in, English out.",
}, "\n")

local SCHEMA_REMINDER = table.concat({
	"Respond with the JSON object only. Keys: say, analysis, actions, continue, ask.",
	"No markdown. No text outside the object.",
}, "\n")

-- history: array of {role, content}. observation/logExcerpt: strings or nil.
function Prompt.build(history, observation, logExcerpt)
	local messages = {
		{ role = "system", content = Prompt.SYSTEM },
	}

	if type(observation) == "string" and #observation > 0 then
		messages[#messages + 1] = {
			role = "system",
			content = "OBSERVATION (live client-side snapshot, may be incomplete):\n" .. observation,
		}
	end

	if type(logExcerpt) == "string" and #logExcerpt > 0 then
		messages[#messages + 1] = {
			role = "system",
			content = "LOG EXCERPT (client LogService history, most recent last):\n" .. logExcerpt,
		}
	end

	if type(history) == "table" then
		for _, msg in ipairs(history) do
			if type(msg) == "table" and (msg.role == "user" or msg.role == "assistant") and type(msg.content) == "string" then
				messages[#messages + 1] = { role = msg.role, content = msg.content }
			end
		end
	end

	messages[#messages + 1] = { role = "user", content = SCHEMA_REMINDER }
	return messages
end
-- Client-side observation builder.
-- Everything here is information the local client is already entitled to read:
-- replicated Instances, their names/classes/attributes/tags, your own character
-- state, your own PlayerGui text, and any log lines the client can see.

local Scanner = {}

local function fullPath(inst)
	local ok, full = pcall(function()
		return inst:GetFullName()
	end)
	if ok and type(full) == "string" then
		return full
	end
	return inst.Name
end

local function safeChildren(inst)
	local ok, children = pcall(function()
		return inst:GetChildren()
	end)
	if ok and type(children) == "table" then
		return children
	end
	return {}
end

local function safeTags(inst)
	local ok, tags = pcall(function()
		return CollectionService:GetTags(inst)
	end)
	if ok and type(tags) == "table" then
		return tags
	end
	return {}
end

local function safeAttributes(inst)
	local ok, attrs = pcall(function()
		return inst:GetAttributes()
	end)
	if ok and type(attrs) == "table" and next(attrs) ~= nil then
		return Util.toPlain(attrs)
	end
	return nil
end

-- Bound both breadth and depth; ReplicatedStorage trees can be enormous in
-- a long-running game and this runs between every agent step.

function Scanner.remotes()
	local found = {}
	local limit = CONFIG.scan.maxRemotes
	local maxDepth = CONFIG.scan.maxRemoteDepth
	local wanted = {
		RemoteEvent = true,
		UnreliableRemoteEvent = true,
		RemoteFunction = true,
	}

	local function walk(root, depth)
		if #found >= limit or depth > maxDepth then
			return
		end
		for _, child in ipairs(safeChildren(root)) do
			if #found >= limit then
				return
			end
			if wanted[child.ClassName] then
				local tags = safeTags(child)
				local tagList = nil
				if #tags > 0 then
					tagList = {}
					for i = 1, math.min(#tags, 6) do
						tagList[i] = tags[i]
					end
				end
				found[#found + 1] = {
					path = fullPath(child),
					kind = child.ClassName,
					tags = tagList,
					attrs = safeAttributes(child),
				}
			end
			walk(child, depth + 1)
		end
	end

	walk(ReplicatedStorage, 1)
	return found
end

function Scanner.playerState()
	local state = {}
	local char = LocalPlayer.Character
	state.characterLoaded = char ~= nil
	if char then
		local humanoid = char:FindFirstChildOfClass("Humanoid")
		local root = char:FindFirstChild("HumanoidRootPart")
		if humanoid then
			state.health = Util.round(humanoid.Health, 1)
			state.maxHealth = Util.round(humanoid.MaxHealth, 1)
			state.walkSpeed = Util.round(humanoid.WalkSpeed, 1)
			state.jumpPower = Util.round(humanoid.JumpPower, 1)
			state.state = tostring(humanoid:GetState())
		end
		if root then
			local p = root.Position
			state.pos = { Util.round(p.X, 1), Util.round(p.Y, 1), Util.round(p.Z, 1) }
		end
		local held = char:FindFirstChildOfClass("Tool")
		state.heldTool = held and held.Name or nil
		local tools = {}
		for _, child in ipairs(safeChildren(char)) do
			if child:IsA("Tool") then
				tools[#tools + 1] = child.Name
			end
		end
		if #tools > 0 then
			state.tools = tools
		end
	end

	local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
	if backpack then
		local tools = {}
		for _, child in ipairs(safeChildren(backpack)) do
			if child:IsA("Tool") then
				tools[#tools + 1] = child.Name
			end
		end
		if #tools > 0 then
			state.backpack = tools
		end
	end

	local stats = LocalPlayer:FindFirstChild("leaderstats")
	if stats then
		local values = {}
		for _, child in ipairs(safeChildren(stats)) do
			local ok, v = pcall(function()
				return child.Value
			end)
			if ok then
				values[child.Name] = Util.toPlain(v)
			end
		end
		if next(values) ~= nil then
			state.stats = values
		end
	end

	local attrs = safeAttributes(LocalPlayer)
	if attrs then
		state.attributes = attrs
	end

	local team = LocalPlayer.Team
	if team then
		state.team = team.Name
	end

	local okCam, camPos = pcall(function()
		return Workspace.CurrentCamera.CFrame.Position
	end)
	if okCam and camPos then
		state.camera = { Util.round(camPos.X, 1), Util.round(camPos.Y, 1), Util.round(camPos.Z, 1) }
	end

	return state
end

function Scanner.guiText()
	local hints = {}
	local limit = CONFIG.scan.maxGuiStrings
	local gui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not gui then
		return hints
	end

	local function walk(root, depth)
		if #hints >= limit or depth > 5 then
			return
		end
		for _, child in ipairs(safeChildren(root)) do
			if #hints >= limit then
				return
			end
			local cls = child.ClassName
			if cls == "TextLabel" or cls == "TextButton" or cls == "TextBox" then
				local okText, text = pcall(function()
					return child.Text
				end)
				local okVis, vis = pcall(function()
					return child.Visible
				end)
				if okText and okVis and vis and type(text) == "string" then
					local cleaned = string.gsub(text, "%s+", " ")
					cleaned = string.gsub(cleaned, "^%s*(.-)%s*$", "%1")
					if #cleaned >= 2 and #cleaned <= 90 then
						hints[#hints + 1] = cleaned
					end
				end
			end
			walk(child, depth + 1)
		end
	end

	walk(gui, 1)
	return hints
end

function Scanner.worldFacts()
	local facts = {}

	local topLevel = {}
	for i, child in ipairs(safeChildren(Workspace)) do
		if i > CONFIG.scan.maxTopLevel * 3 then
			break
		end
		local cls = child.ClassName
		if cls ~= "Camera" and cls ~= "Terrain" and cls ~= "SoundService" then
			if #topLevel < CONFIG.scan.maxTopLevel then
				topLevel[#topLevel + 1] = child.Name .. ":" .. cls
			end
		end
	end
	if #topLevel > 0 then
		facts.workspaceTop = topLevel
	end

	local partCount = 0
	local okCount, count = pcall(function()
		local n = 0
		for _, d in ipairs(Workspace:GetDescendants()) do
			if d:IsA("BasePart") then
				n = n + 1
				if n > 5000 then
					break
				end
			end
		end
		return n
	end)
	if okCount and type(count) == "number" then
		partCount = count
	end
	facts.partCount = partCount

	local tagNames = {}
	local okTags = pcall(function()
		for _, tag in ipairs(CollectionService:GetTags(Workspace)) do
			tagNames[#tagNames + 1] = tag
		end
	end)
	if okTags and #tagNames > 0 then
		facts.workspaceTags = tagNames
	end

	local tagged = {}
	for _, tag in ipairs({"Objective", "Checkpoint", "Interact", "Pickup", "Coin", "Item", "NPC", "Quest", "Goal", "Door", "Button"}) do
		local ok, instances = pcall(function()
			return CollectionService:GetTagged(tag)
		end)
		if ok and type(instances) == "table" and #instances > 0 then
			local names = {}
			for i = 1, math.min(#instances, 5) do
				names[i] = fullPath(instances[i])
			end
			tagged[tag] = names
		end
	end
	if next(tagged) ~= nil then
		facts.tagged = tagged
	end

	return facts
end

-- LogService on the client only exposes what the client already sees; both calls
-- are pcall'd because the surface differs between executor sandboxes.
local Logs = { ring = {}, hooked = false }

function Logs.initialize()
	if Logs.hooked then
		return
	end
	Logs.hooked = true
	local ok, ls = pcall(function()
		return game:GetService("LogService")
	end)
	if not ok or not ls then
		return
	end
	pcall(function()
		ls.MessageOut:Connect(function(message)
			if type(message) ~= "string" then
				return
			end
			Logs.ring[#Logs.ring + 1] = Util.trim(message, 200)
			if #Logs.ring > 120 then
				table.remove(Logs.ring, 1)
			end
		end)
	end)
end

function Logs.excerpt()
	Logs.initialize()
	local lines = {}
	local ok, ls = pcall(function()
		return game:GetService("LogService")
	end)
	if ok and ls then
		local ok2, history = pcall(function()
			return ls:GetLogHistory()
		end)
		if ok2 and type(history) == "table" then
			local start = math.max(1, #history - CONFIG.scan.maxLogLines + 1)
			for i = start, #history do
				local entry = history[i]
				if type(entry) == "table" and type(entry.message) == "string" then
					lines[#lines + 1] = Util.trim(entry.message, 180)
				end
			end
		end
	end
	if #lines == 0 then
		local start = math.max(1, #Logs.ring - CONFIG.scan.maxLogLines + 1)
		for i = start, #Logs.ring do
			lines[#lines + 1] = Logs.ring[i]
		end
	end
	if #lines == 0 then
		return ""
	end
	return table.concat(lines, "\n")
end

function Scanner.observe()
	local obs = {
		placeId = game.PlaceId,
		player = Scanner.playerState(),
		remotes = Scanner.remotes(),
		world = Scanner.worldFacts(),
		guiText = Scanner.guiText(),
	}

	local encoded = Json.encode(obs)
	if #encoded > CONFIG.scan.maxContextChars then
		-- Drop the least actionable block first, then trim hard.
		obs.guiText = nil
		encoded = Json.encode(obs)
	end
	if #encoded > CONFIG.scan.maxContextChars then
		obs.world = nil
		encoded = Json.encode(obs)
	end
	if #encoded > CONFIG.scan.maxContextChars then
		encoded = Util.trim(encoded, CONFIG.scan.maxContextChars)
	end
	return encoded
end
-- Gameplay controller. Executes the model's action list as the local player
-- using ordinary client APIs only: Humanoid movement, tool use, camera aim,
-- and RemoteEvent/RemoteFunction calls the client is already allowed to make.

local Controller = { running = true }

local function findHumanoid()
	local char = LocalPlayer.Character
	if not char then
		return nil
	end
	return char:FindFirstChildOfClass("Humanoid")
end

local function findRoot()
	local char = LocalPlayer.Character
	if not char then
		return nil
	end
	return char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso")
end

local function resolvePath(path)
	if type(path) ~= "string" or #path == 0 then
		return nil, "empty path"
	end
	local segments = string.split(path, ".")
	if #segments < 2 then
		return nil, "path needs at least Root.Child"
	end
	local node = game:FindFirstChild(segments[1])
	if not node then
		return nil, "no service named " .. tostring(segments[1])
	end
	for i = 2, #segments do
		node = node:FindFirstChild(segments[i])
		if not node then
			return nil, "missing segment " .. tostring(segments[i])
		end
	end
	return node, nil
end

local function allowedPath(path)
	for _, prefix in ipairs(CONFIG.controller.blockedPrefixes) do
		if string.sub(path, 1, #prefix) == prefix then
			return false, "path is on the controller's blocked list"
		end
	end
	local inside = false
	for _, root in ipairs(CONFIG.controller.allowedRoots) do
		if string.sub(path, 1, #root + 1) == root .. "." then
			inside = true
			break
		end
	end
	if not inside then
		return false, "path outside the controller's allowed roots"
	end
	return true, nil
end

local function guard()
	if not Controller.running then
		return false, "stopped by user"
	end
	return true, nil
end

local Actions = {}

Actions.walk_to = function(a)
	local ok, err = guard()
	if not ok then
		return false, err
	end
	local target = Util.vec3(a.x, a.y, a.z)
	if not target then
		return false, "walk_to needs numeric x, y, z"
	end
	local hum = findHumanoid()
	local root = findRoot()
	if not hum or not root then
		return false, "no character"
	end
	local distance = (root.Position - target).Magnitude
	if distance > CONFIG.controller.maxWalkStuds then
		return false, string.format("destination is %.0f studs away, over the %d stud limit", distance, CONFIG.controller.maxWalkStuds)
	end
	local timeout = tonumber(a.timeout) or CONFIG.controller.walkTimeout
	timeout = Util.clamp(timeout, 1, 30)
	local deadline = os.clock() + timeout
	while os.clock() < deadline do
		local stillGoing, stopReason = guard()
		if not stillGoing then
			return false, stopReason
		end
		local h = findHumanoid()
		if not h then
			return false, "character disappeared"
		end
		if h.Health <= 0 then
			return false, "died while walking"
		end
		local r = findRoot()
		if r and (r.Position - target).Magnitude <= CONFIG.controller.walkArriveRadius then
			return true, string.format("arrived (%.1f studs off)", (r.Position - target).Magnitude)
		end
		h:MoveTo(target)
		task.wait(0.3)
	end
	return false, "walk timed out before arriving"
end

Actions.move_dir = function(a)
	local ok, err = guard()
	if not ok then
		return false, err
	end
	local direction = Util.vec3(a.x, 0, a.z)
	if not direction then
		return false, "move_dir needs numeric x and z"
	end
	if direction.Magnitude < 0.01 then
		return false, "move_dir direction was zero"
	end
	local hum = findHumanoid()
	if not hum then
		return false, "no character"
	end
	local seconds = Util.clamp(tonumber(a.seconds) or 1, 0.1, 5)
	local unit = direction.Unit
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		local stillGoing = guard()
		if not stillGoing then
			break
		end
		hum:Move(unit, false)
		task.wait(0.15)
	end
	pcall(function()
		hum:Move(Vector3.zero, false)
	end)
	return true, string.format("moved %.1fs", seconds)
end

Actions.jump = function()
	local ok, err = guard()
	if not ok then
		return false, err
	end
	local hum = findHumanoid()
	if not hum then
		return false, "no character"
	end
	hum.Jump = true
	task.wait(0.25)
	return true, "jumped"
end

Actions.look_at = function(a)
	local target = Util.vec3(a.x, a.y, a.z)
	if not target then
		return false, "look_at needs numeric x, y, z"
	end
	local okCam, cam = pcall(function()
		return Workspace.CurrentCamera
	end)
	if not okCam or not cam then
		return false, "no camera"
	end
	local eye = cam.CFrame.Position
	if (eye - target).Magnitude < 0.1 then
		return false, "look target is on top of the camera"
	end
	pcall(function()
		cam.CFrame = CFrame.lookAt(eye, target)
	end)
	return true, "camera aimed"
end

Actions.equip = function(a)
	local ok, err = guard()
	if not ok then
		return false, err
	end
	local wanted = a.name
	if type(wanted) ~= "string" or #wanted == 0 then
		return false, "equip needs a tool name"
	end
	local hum = findHumanoid()
	local char = LocalPlayer.Character
	if not hum or not char then
		return false, "no character"
	end
	local needle = string.lower(wanted)
	local best = nil
	local sources = {}
	local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
	if backpack then
		sources[#sources + 1] = backpack
	end
	sources[#sources + 1] = char
	for _, source in ipairs(sources) do
		for _, child in ipairs(source:GetChildren()) do
			if child:IsA("Tool") then
				if string.lower(child.Name) == needle then
					best = child
					break
				end
				if not best and string.find(string.lower(child.Name), needle, 1, true) then
					best = child
				end
			end
		end
		if best then
			break
		end
	end
	if not best then
		return false, "no tool matching '" .. wanted .. "' in Backpack"
	end
	local equipped = pcall(function()
		hum:EquipTool(best)
	end)
	if not equipped then
		return false, "EquipTool failed"
	end
	task.wait(0.2)
	return true, "equipped " .. best.Name
end

Actions.activate_tool = function()
	local ok, err = guard()
	if not ok then
		return false, err
	end
	local char = LocalPlayer.Character
	if not char then
		return false, "no character"
	end
	local tool = char:FindFirstChildOfClass("Tool")
	if not tool then
		return false, "nothing equipped"
	end
	local fired = pcall(function()
		tool:Activate()
	end)
	if not fired then
		return false, "Activate failed"
	end
	task.wait(0.2)
	return true, "activated " .. tool.Name
end

-- Array -> positional arguments; object -> one payload argument. That mirrors how
-- remotes are written in the wild and stops a dict from silently unpacking to nothing.
local function unpackCall(args)
	if args == nil then
		return {}
	end
	if #args > 0 then
		return args
	end
	if next(args) ~= nil then
		return { args }
	end
	return {}
end

local function checkRemoteArgs(a)
	local args = a.args
	if args == nil then
		return {}, nil
	end
	if type(args) ~= "table" then
		return nil, "args must be a table"
	end
	if not Util.isPlainValue(args) then
		return nil, "args contain values that cannot be sent over a remote"
	end
	return unpackCall(args), nil
end

Actions.fire = function(a)
	local ok, err = guard()
	if not ok then
		return false, err
	end
	if type(a.path) ~= "string" then
		return false, "fire needs a path"
	end
	local inst, resolveErr = resolvePath(a.path)
	if not inst then
		return false, resolveErr
	end
	if not (inst:IsA("RemoteEvent") or inst:IsA("UnreliableRemoteEvent")) then
		return false, "target is a " .. inst.ClassName .. ", not a RemoteEvent"
	end
	local allowed, reason = allowedPath(a.path)
	if not allowed then
		return false, reason
	end
	local args, argErr = checkRemoteArgs(a)
	if not args then
		return false, argErr
	end
	local fired = pcall(function()
		inst:FireServer(table.unpack(args))
	end)
	if not fired then
		return false, "FireServer threw"
	end
	return true, "fired " .. a.path
end

Actions.invoke = function(a)
	local ok, err = guard()
	if not ok then
		return false, err
	end
	if type(a.path) ~= "string" then
		return false, "invoke needs a path"
	end
	local inst, resolveErr = resolvePath(a.path)
	if not inst then
		return false, resolveErr
	end
	if not inst:IsA("RemoteFunction") then
		return false, "target is a " .. inst.ClassName .. ", not a RemoteFunction"
	end
	local allowed, reason = allowedPath(a.path)
	if not allowed then
		return false, reason
	end
	local args, argErr = checkRemoteArgs(a)
	if not args then
		return false, argErr
	end

	local done = false
	local success = false
	local payload = nil
	task.spawn(function()
		local called, result = pcall(function()
			return inst:InvokeServer(table.unpack(args))
		end)
		success = called
		payload = result
		done = true
	end)

	local timeout = Util.clamp(tonumber(a.timeout) or CONFIG.controller.invokeTimeout, 1, 15)
	local deadline = os.clock() + timeout
	while not done and os.clock() < deadline do
		task.wait(0.05)
	end
	if not done then
		return false, string.format("invoke did not return within %.1fs", timeout)
	end
	if not success then
		return false, "InvokeServer threw: " .. tostring(payload)
	end
	local reply = Util.toPlain(payload)
	local encoded = Json.encode(reply)
	return true, "invoke returned " .. Util.trim(encoded, 220)
end

Actions.wait = function(a)
	local seconds = Util.clamp(tonumber(a.seconds) or 1, 0.1, CONFIG.controller.maxWait)
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		local ok = guard()
		if not ok then
			return false, "stopped by user"
		end
		task.wait(0.1)
	end
	return true, string.format("waited %.1fs", seconds)
end

Actions.stop = function()
	Controller.running = false
	return true, "stop requested"
end

function Controller.stop()
	Controller.running = false
	-- Release the humanoid the moment the run is cancelled; otherwise a MoveTo
	-- issued a frame earlier keeps the character walking after the stop.
	pcall(function()
		local hum = findHumanoid()
		if hum then
			hum:Move(Vector3.zero, false)
		end
	end)
end

function Controller.resume()
	Controller.running = true
end

function Controller.isRunning()
	return Controller.running
end

function Controller.execute(action, statusFn)
	if type(action) ~= "table" or type(action.op) ~= "string" then
		return false, "action has no op"
	end
	local handler = Actions[action.op]
	if not handler then
		return false, "unknown op '" .. tostring(action.op) .. "'"
	end
	if statusFn then
		local note = action.why and (" — " .. Util.trim(tostring(action.why), 90)) or ""
		statusFn(string.format("%s%s", action.op, note))
	end
	local ok, first, second = pcall(handler, action)
	if not ok then
		return false, "action threw: " .. tostring(first)
	end
	return first, second
end

function Controller.describeActions()
	local names = {}
	for name in pairs(Actions) do
		names[#names + 1] = name
	end
	table.sort(names)
	return names
end

-- Waits out a death so the next decision is made with a live character.
function Controller.awaitRespawn(timeout)
	local deadline = os.clock() + (timeout or 20)
	while os.clock() < deadline do
		if not Controller.running then
			return false, "stopped by user"
		end
		local hum = findHumanoid()
		local root = findRoot()
		if hum and root and hum.Health > 0 then
			local ok, state = pcall(function()
				return hum:GetState()
			end)
			if ok and state ~= Enum.HumanoidStateType.Dead then
				return true, "character is alive"
			end
		end
		task.wait(0.25)
	end
	return false, "character never respawned"
end

-- Control lock.
-- While the agent drives the character, the human player's thumbstick, jump
-- button and keyboard movement must not fight it. PlayerModule's Controls object
-- is the sanctioned way to switch the default controls off and back on.

local ControlLock = { locked = false, controls = nil, touchWas = nil, moves = nil }

local function fetchControls()
	local ok, playerModule = pcall(function()
		return LocalPlayer:FindFirstChild("PlayerModule")
	end)
	if not ok or not playerModule then
		local okW, waited = pcall(function()
			return LocalPlayer:WaitForChild("PlayerModule", 4)
		end)
		if okW then
			playerModule = waited
		end
	end
	if not playerModule then
		return nil
	end
	local okReq, module = pcall(require, playerModule)
	if not okReq or type(module) ~= "table" then
		return nil
	end
	local okCtl, controls = pcall(function()
		return module:GetControls()
	end)
	if okCtl and type(controls) == "table" then
		return controls
	end
	return nil
end

function ControlLock.lock()
	if ControlLock.locked then
		return true
	end
	ControlLock.controls = fetchControls()
	if ControlLock.controls then
		pcall(function()
			ControlLock.controls:Disable()
		end)
	end
	-- Belt and braces: hide the touch thumbstick too, remembering the prior value.
	pcall(function()
		ControlLock.touchWas = GuiService.TouchControlsEnabled
		GuiService.TouchControlsEnabled = false
	end)
	ControlLock.locked = true
	return ControlLock.controls ~= nil
end

function ControlLock.unlock()
	if not ControlLock.locked then
		return true
	end
	local controls = ControlLock.controls or fetchControls()
	if controls then
		pcall(function()
			controls:Enable()
		end)
	end
	pcall(function()
		if ControlLock.touchWas ~= nil then
			GuiService.TouchControlsEnabled = ControlLock.touchWas
		else
			GuiService.TouchControlsEnabled = true
		end
	end)
	-- Drop any residual humanoid input so the player starts from a clean state.
	pcall(function()
		local hum = findHumanoid()
		if hum then
			hum:Move(Vector3.zero, false)
		end
	end)
	ControlLock.locked = false
	ControlLock.controls = nil
	ControlLock.touchWas = nil
	return true
end

function ControlLock.isLocked()
	return ControlLock.locked
end

-- Chat history store. The visible conversation, trimmed oldest-first.

local ChatState = { history = {} }

function ChatState.add(role, content)
	if type(content) ~= "string" or #content == 0 then
		return
	end
	ChatState.history[#ChatState.history + 1] = { role = role, content = content }
	ChatState.trim()
end

function ChatState.trim()
	local limit = CONFIG.api.historyLimit
	while #ChatState.history > limit do
		table.remove(ChatState.history, 1)
	end
end

function ChatState.clear()
	ChatState.history = {}
end

function ChatState.export()
	local out = {}
	for _, msg in ipairs(ChatState.history) do
		out[#out + 1] = { role = msg.role, content = msg.content }
	end
	return out
end

-- Dry-run scan + remote explanation without spending an API call.

function ChatState.lastAssistantText()
	for i = #ChatState.history, 1, -1 do
		if ChatState.history[i].role == "assistant" then
			return ChatState.history[i].content
		end
	end
	return nil
end

-- Agent loop. One step = observe -> ask -> act -> record -> repeat while the
-- model says continue and the user has not stopped it.

local Planner = {}

local function trimRunHistory(history, limit)
	while #history > limit do
		table.remove(history, 2)
	end
end

local function actionSignature(actions)
	local parts = {}
	for i, action in ipairs(actions) do
		if i > CONFIG.agent.maxActionsPerStep then
			break
		end
		parts[i] = tostring(action.op) .. ":" .. Json.encode(action)
	end
	return table.concat(parts, "|")
end

-- deps: { onSay, onAnalysis, onStatus, onError, onDone, onStep }
function Planner.run(instruction, deps, opts)
	if type(instruction) ~= "string" or #instruction == 0 then
		return false, "empty instruction"
	end
	deps = deps or {}
	opts = opts or {}
	local maxSteps = opts.maxSteps or CONFIG.agent.maxSteps

	Controller.resume()

	-- Seed the loop with the visible conversation so the model keeps context,
	-- then make sure the instruction itself is the last user turn.
	local runHistory = {}
	local exported = ChatState.export()
	for i = 1, #exported do
		runHistory[i] = exported[i]
	end
	local last = runHistory[#runHistory]
	if not last or last.role ~= "user" or last.content ~= instruction then
		runHistory[#runHistory + 1] = { role = "user", content = instruction }
	end
	local steps = 0
	local failures = 0
	local stuck = 0
	local lastSignature = nil

	while steps < maxSteps do
		steps = steps + 1
		if not Controller.isRunning() then
			break
		end
		if deps.onStep then
			deps.onStep(steps, maxSteps)
		end

		-- A dead character sees no observation worth reasoning about. Wait it out
		-- so the next decision lands on a live avatar instead of a corpse.
		do
			local hum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health <= 0 then
				if deps.onStatus then
					deps.onStatus("waiting for respawn", "think")
				end
				local alive, why = Controller.awaitRespawn(25)
				if not alive and deps.onStatus then
					deps.onStatus(why, "warn")
				end
			end
		end
		if deps.onStatus then
			deps.onStatus(string.format("observing (step %d)", steps), "think")
		end

		local observation = Scanner.observe()
		local excerpt = Logs.excerpt()
		local messages = Prompt.build(runHistory, observation, excerpt)

		if deps.onStatus then
			deps.onStatus("thinking", "think")
		end

		local ok, content, _meta = Api.chat(messages, function(note)
			if deps.onStatus then
				deps.onStatus(note, "warn")
			end
		end)

		if not ok then
			failures = failures + 1
			if deps.onError then
				deps.onError(tostring(content))
			end
			if failures >= CONFIG.agent.maxConsecutiveFailures then
				if deps.onError then
					deps.onError("stopping after repeated API failures")
				end
				break
			end
			task.wait(1.5)
		else
			failures = 0
			local obj, parseErr = Util.extractJson(content)
			if type(obj) ~= "table" then
				-- Model answered in prose instead of the schema. Show it and stop.
				if deps.onSay then
					deps.onSay(Util.trim(tostring(content), 1800))
				end
				runHistory[#runHistory + 1] = { role = "assistant", content = Util.trim(tostring(content), 1200) }
				if deps.onError then
					deps.onError("model ignored the JSON schema (" .. tostring(parseErr) .. ")")
				end
				break
			end

			if type(obj.say) == "string" and #obj.say > 0 then
				if deps.onSay then
					deps.onSay(Util.trim(obj.say, 1600))
				end
			end
			if type(obj.analysis) == "string" and #obj.analysis > 0 then
				if deps.onAnalysis then
					deps.onAnalysis(Util.trim(obj.analysis, 2000))
				end
			end
			if type(obj.ask) == "string" and #obj.ask > 0 then
				if deps.onSay then
					deps.onSay("? " .. Util.trim(obj.ask, 400))
				end
			end

			-- Optional mission tracker. The model may report the objective list it is
			-- working through; the host surfaces the open item in the status line.
			if type(obj.objectives) == "table" and deps.onObjectives then
				local list = {}
				for i, entry in ipairs(obj.objectives) do
					if i > 10 then
						break
					end
					if type(entry) == "table" and type(entry.text) == "string" then
						list[#list + 1] = {
							text = Util.trim(entry.text, 80),
							done = entry.done == true,
						}
					end
				end
				if #list > 0 then
					deps.onObjectives(list)
				end
			end

			local actions = type(obj.actions) == "table" and obj.actions or {}

			runHistory[#runHistory + 1] = {
				role = "assistant",
				content = Json.encode({
					say = obj.say,
					actions = actions,
					continue = obj.continue,
				}),
			}

			local signature = actionSignature(actions)
			if signature == lastSignature and #actions > 0 then
				stuck = stuck + 1
			else
				stuck = 0
			end
			lastSignature = signature

			if stuck >= 2 then
				if deps.onError then
					deps.onError("the same action list repeated without a state change — stopping")
				end
				break
			end

			local outcomes = {}
			local stopRequested = false

			if #actions == 0 then
				outcomes[#outcomes + 1] = "no actions requested"
			end

			for i, action in ipairs(actions) do
				if i > CONFIG.agent.maxActionsPerStep then
					outcomes[#outcomes + 1] = "action budget for this step exhausted"
					break
				end
				if not Controller.isRunning() then
					outcomes[#outcomes + 1] = "run cancelled by the player"
					stopRequested = true
					break
				end
				if type(action) == "table" and action.op == "stop" then
					stopRequested = true
				end
				local okAct, detail = Controller.execute(action, function(text)
					if deps.onStatus then
						deps.onStatus(text, "run")
					end
				end)
				if okAct then
					outcomes[#outcomes + 1] = string.format("%s -> ok%s", tostring(action.op), detail and (" (" .. tostring(detail) .. ")") or "")
				else
					outcomes[#outcomes + 1] = string.format("%s -> FAILED (%s)", tostring(action.op), tostring(detail))
				end
				task.wait(CONFIG.agent.cooldown)
			end

			if #outcomes > 0 then
				runHistory[#runHistory + 1] = {
					role = "user",
					content = "EXECUTION RESULT:\n" .. table.concat(outcomes, "\n"),
				}
			end
			trimRunHistory(runHistory, CONFIG.api.historyLimit)

			if stopRequested then
				break
			end
			if obj.continue ~= true then
				break
			end
		end
	end

	if deps.onStatus then
		deps.onStatus("idle", "idle")
	end
	if deps.onDone then
		deps.onDone(steps)
	end
	return true, nil
end

-- Interface. One window, one transcript, one composer. Visual states come from a
-- small token set, animation goes through TweenService and snaps under reduced motion.

local UI = {}

local ACCENT = CONFIG.ui.accent
local BASE_BG = Color3.fromRGB(14, 15, 19)
local PANEL = Color3.fromRGB(26, 29, 38)
local HAIRLINE = Color3.fromRGB(58, 62, 74)
local INK = Color3.fromRGB(233, 236, 244)
local MUTED = Color3.fromRGB(148, 156, 172)
local OK = Color3.fromRGB(110, 231, 183)

local function make(class, props)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		if k ~= "Parent" then
			inst[k] = v
		end
	end
	if props and props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

local function corner(inst, radius)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = inst
	return c
end

local function stroke(inst, color, transparency, thickness)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Transparency = transparency or 0.5
	s.Thickness = thickness or 1
	s.Parent = inst
	return s
end

local function padding(inst, top, right, bottom, left)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, top or 0)
	p.PaddingRight = UDim.new(0, right or 0)
	p.PaddingBottom = UDim.new(0, bottom or 0)
	p.PaddingLeft = UDim.new(0, left or 0)
	p.Parent = inst
	return p
end

local function tween(inst, info, goal)
	if GuiService.ReducedMotionEnabled then
		for k, v in pairs(goal) do
			inst[k] = v
		end
		return nil
	end
	local t = TweenService:Create(inst, info, goal)
	t:Play()
	return t
end

UI.build = function()
	local gui = Instance.new("ScreenGui")
	gui.Name = "ORACLE"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 100
	-- Executors differ on where a ScreenGui is allowed to live. Try each in turn
	-- rather than assuming PlayerGui, and never yield forever on a missing parent.
	local guiParents = {}
	do
		local huiFn = ENV.gethui
		if type(huiFn) ~= "function" then
			local okG, g = pcall(function()
				return gethui
			end)
			if okG then
				huiFn = g
			end
		end
		if type(huiFn) == "function" then
			local okH, hui = pcall(huiFn)
			if okH and hui then
				guiParents[#guiParents + 1] = hui
			end
		end
		local okCG, coreGui = pcall(function()
			return game:GetService("CoreGui")
		end)
		if okCG and coreGui then
			guiParents[#guiParents + 1] = coreGui
		end
		local okPG, playerGui = pcall(function()
			return LocalPlayer:FindFirstChildOfClass("PlayerGui")
		end)
		if okPG and playerGui then
			guiParents[#guiParents + 1] = playerGui
		end
		if #guiParents == 0 then
			local okW, waited = pcall(function()
				return LocalPlayer:WaitForChild("PlayerGui", 8)
			end)
			if okW and waited then
				guiParents[#guiParents + 1] = waited
			end
		end
	end

	local attached = false
	for _, parent in ipairs(guiParents) do
		local okAttach = pcall(function()
			gui.Parent = parent
		end)
		if okAttach then
			attached = true
			break
		end
	end
	if not attached then
		error("no writable GUI parent (tried gethui, CoreGui, PlayerGui)")
	end
	print("[ORACLE] gui attached")

	-- No BlurEffect: it lives on Lighting, so it blurs the whole 3D scene behind the
	-- window, not just the panel. The glass reads through fill, stroke and shadow instead.
	-- If a previous run left one behind, drop it.
	local staleBlur = Lighting:FindFirstChild("ORACLEBlur")
	if staleBlur then
		staleBlur:Destroy()
	end

	local root = make("Frame", {
		Parent = gui,
		Name = "Root",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	})

	local window = make("Frame", {
		Parent = root,
		Name = "Window",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.fromOffset(CONFIG.ui.windowWidth, CONFIG.ui.windowHeight),
		BackgroundColor3 = BASE_BG,
		BackgroundTransparency = 0.22,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	})
	corner(window, 18)
	stroke(window, HAIRLINE, 0.35, 1)

	local bar = make("Frame", {
		Parent = window,
		Name = "TitleBar",
		Size = UDim2.new(1, 0, 0, 42),
		BackgroundTransparency = 1,
	})

	make("Frame", {
		Parent = bar,
		Name = "Rule",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 14, 0.5, 0),
		Size = UDim2.fromOffset(2, 14),
		BackgroundColor3 = ACCENT,
		BackgroundTransparency = 0.15,
		BorderSizePixel = 0,
	})

	local title = make("TextLabel", {
		Parent = bar,
		Name = "Title",
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		TextColor3 = INK,
		Text = "ORACLE",
		TextXAlignment = Enum.TextXAlignment.Left,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 24, 0.5, 0),
		Size = UDim2.new(1, -170, 1, 0),
	})

	local function barButton(name, glyph, offsetX)
		local btn = make("TextButton", {
			Parent = bar,
			Name = name,
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, offsetX, 0.5, 0),
			Size = UDim2.fromOffset(26, 26),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamMedium,
			Text = glyph,
			TextSize = 14,
			TextColor3 = MUTED,
			AutoButtonColor = false,
		})
		make("UISizeConstraint", {
			Parent = btn,
			MinSize = Vector2.new(44, 44),
			MaxSize = Vector2.new(44, 44),
		})
		return btn
	end

	local closeBtn = barButton("Close", "\u{2715}", -4)
	local expandBtn = barButton("Expand", "\u{25A1}", -48)
	local minBtn = barButton("Minimize", "\u{2013}", -92)

	local statusRow = make("Frame", {
		Parent = window,
		Name = "StatusRow",
		Size = UDim2.new(1, 0, 0, 22),
		Position = UDim2.new(0, 0, 0, 42),
		BackgroundTransparency = 1,
	})

	local dot = make("Frame", {
		Parent = statusRow,
		Name = "StateDot",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 16, 0.5, 0),
		Size = UDim2.fromOffset(7, 7),
		BackgroundColor3 = OK,
		BorderSizePixel = 0,
	})
	corner(dot, 4)

	local statusLabel = make("TextLabel", {
		Parent = statusRow,
		Name = "Status",
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = MUTED,
		Text = "idle",
		TextXAlignment = Enum.TextXAlignment.Left,
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 30, 0.5, 0),
		Size = UDim2.new(1, -44, 1, 0),
	})

	local scroll = make("ScrollingFrame", {
		Parent = window,
		Name = "Transcript",
		Position = UDim2.new(0, 14, 0, 68),
		Size = UDim2.new(1, -28, 1, -124),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 3,
		ScrollBarImageColor3 = HAIRLINE,
		ScrollBarImageTransparency = 0.3,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ElasticBehavior = Enum.ElasticBehavior.Never,
	})
	make("UIListLayout", {
		Parent = scroll,
		SortOrder = Enum.SortOrder.LayoutOrder,
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 8),
	})
	padding(scroll, 4, 8, 8, 2)

	-- Sized to zero while idle so the list layout does not reserve a gap.
	local thinking = make("Frame", {
		Parent = scroll,
		Name = "Thinking",
		LayoutOrder = 999999,
		Size = UDim2.new(1, 0, 0, 0),
		BackgroundTransparency = 1,
		Visible = false,
	})
	local thinkingLabel = make("TextLabel", {
		Parent = thinking,
		Name = "ThinkingLabel",
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = ACCENT,
		Text = "thinking",
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, 0, 1, 0),
	})

	local composer = make("Frame", {
		Parent = window,
		Name = "Composer",
		Position = UDim2.new(0, 14, 1, -56),
		Size = UDim2.new(1, -28, 0, 44),
		BackgroundTransparency = 1,
	})

	local box = make("Frame", {
		Parent = composer,
		Name = "InputBox",
		Size = UDim2.new(1, -56, 1, 0),
		BackgroundColor3 = PANEL,
		BackgroundTransparency = 0.15,
		BorderSizePixel = 0,
	})
	corner(box, 12)
	stroke(box, HAIRLINE, 0.5, 1)
	padding(box, 0, 12, 0, 12)

	local input = make("TextBox", {
		Parent = box,
		Name = "Input",
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 14,
		TextColor3 = INK,
		PlaceholderText = "Ask ORACLE",
		PlaceholderColor3 = MUTED,
		Text = "",
		ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextWrapped = false,
		Size = UDim2.new(1, 0, 1, 0),
	})

	local send = make("TextButton", {
		Parent = composer,
		Name = "Send",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(48, 44),
		BackgroundColor3 = ACCENT,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
	})
	corner(send, 12)
	make("UISizeConstraint", {
		Parent = send,
		MinSize = Vector2.new(44, 44),
		MaxSize = Vector2.new(72, 44),
	})

	-- Two faces on one button. The send face is the font arrow; the stop face is
	-- built from primitives so it stays crisp at any scale with no asset id.
	local sendGlyph = make("TextLabel", {
		Parent = send,
		Name = "SendGlyph",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.fromScale(1, 1),
		Font = Enum.Font.GothamBold,
		TextSize = 18,
		TextColor3 = Color3.fromRGB(24, 18, 8),
		Text = "\u{2191}",
	})

	local stopGlyph = make("Frame", {
		Parent = send,
		Name = "StopGlyph",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.fromOffset(14, 14),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		Visible = false,
	})
	corner(stopGlyph, 3)

	local DANGER = Color3.fromRGB(214, 78, 69)

	-- Layout ------------------------------------------------------------------
	local function clampToViewport()
		local viewport = root.AbsoluteSize
		if viewport.X < 1 or viewport.Y < 1 then
			return
		end
		local half = window.AbsoluteSize * 0.5
		local pos = window.Position
		local px = pos.X.Offset + pos.X.Scale * viewport.X
		local py = pos.Y.Offset + pos.Y.Scale * viewport.Y
		px = Util.clamp(px, half.X, math.max(half.X, viewport.X - half.X))
		py = Util.clamp(py, half.Y, math.max(half.Y, viewport.Y - half.Y))
		window.Position = UDim2.fromOffset(px, py)
	end

	local function applyBounds()
		local viewport = root.AbsoluteSize
		if viewport.X < 1 or viewport.Y < 1 then
			return
		end
		local maxW = math.max(260, viewport.X - 24)
		local maxH = math.max(220, viewport.Y - 24)
		if root:GetAttribute("UserSized") then
			local cur = window.AbsoluteSize
			window.Size = UDim2.fromOffset(
				Util.clamp(cur.X, CONFIG.ui.minWidth, maxW),
				Util.clamp(cur.Y, CONFIG.ui.minHeight, maxH)
			)
		else
			window.Size = UDim2.fromOffset(
				math.min(CONFIG.ui.windowWidth, maxW),
				math.min(CONFIG.ui.windowHeight, maxH)
			)
		end
		clampToViewport()
	end

	local ui = {
		gui = gui,
		root = root,
		window = window,
		scroll = scroll,
		input = input,
		send = send,
		dot = dot,
		statusLabel = statusLabel,
		thinking = thinking,
		thinkingLabel = thinkingLabel,
		composer = composer,
		title = title,
		thinkingToken = nil,
	}

	ui.appendMessage = function(kind, text)
		local holder = make("Frame", {
			Parent = scroll,
			Name = "Row",
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = #scroll:GetChildren() + 1,
		})

		local bubbleColor = PANEL
		local strokeColor = HAIRLINE
		local authorColor = MUTED
		if kind == "user" then
			bubbleColor = Color3.fromRGB(38, 32, 22)
			strokeColor = ACCENT
			authorColor = ACCENT
		elseif kind == "analysis" then
			bubbleColor = Color3.fromRGB(22, 25, 33)
		end

		local bg = make("Frame", {
			Parent = holder,
			Name = "Bubble",
			Size = UDim2.new(1, kind == "analysis" and -14 or 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundColor3 = bubbleColor,
			BackgroundTransparency = 0.18,
			BorderSizePixel = 0,
		})
		corner(bg, 12)
		stroke(bg, strokeColor, kind == "user" and 0.55 or 0.7, 1)
		padding(bg, 8, 12, 10, 12)

		make("UIListLayout", {
			Parent = bg,
			SortOrder = Enum.SortOrder.LayoutOrder,
			FillDirection = Enum.FillDirection.Vertical,
			Padding = UDim.new(0, 3),
		})

		local head = make("TextLabel", {
			Parent = bg,
			Name = "Author",
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamMedium,
			TextSize = 11,
			TextColor3 = authorColor,
			Text = kind == "user" and "you" or (kind == "analysis" and "analysis" or "oracle"),
			TextXAlignment = Enum.TextXAlignment.Left,
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = 1,
		})

		local body = make("TextLabel", {
			Parent = bg,
			Name = "Body",
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = kind == "analysis" and 12 or 14,
			TextColor3 = kind == "analysis" and MUTED or INK,
			Text = text or "",
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			LayoutOrder = 2,
		})

		if not GuiService.ReducedMotionEnabled then
			local targetTransparency = bg.BackgroundTransparency
			bg.BackgroundTransparency = 1
			body.TextTransparency = 1
			head.TextTransparency = 1
			local info = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			TweenService:Create(bg, info, { BackgroundTransparency = targetTransparency }):Play()
			TweenService:Create(body, info, { TextTransparency = 0 }):Play()
			TweenService:Create(head, info, { TextTransparency = 0 }):Play()
		end

		task.defer(function()
			local bottom = scroll.AbsoluteCanvasSize.Y - scroll.AbsoluteWindowSize.Y
			scroll.CanvasPosition = Vector2.new(0, math.max(0, bottom))
		end)

		return {
			holder = holder,
			bubble = bg,
			body = body,
			head = head,
		}
	end

	ui.setStatus = function(text, kind)
		statusLabel.Text = text
		if kind == "warn" then
			dot.BackgroundColor3 = Color3.fromRGB(248, 113, 113)
		elseif kind == "run" then
			dot.BackgroundColor3 = ACCENT
		elseif kind == "think" then
			dot.BackgroundColor3 = Color3.fromRGB(147, 197, 253)
		else
			dot.BackgroundColor3 = OK
		end
	end

	-- The composer button has two jobs. "stop" swaps the arrow for the stop square
	-- and the accent for a warning red, so the same tap that sends now halts.
	ui.setMode = function(mode)
		local stopping = mode == "stop"
		sendGlyph.Visible = not stopping
		stopGlyph.Visible = stopping
		send.BackgroundColor3 = stopping and DANGER or ACCENT
		ui.mode = mode
	end
	ui.mode = "send"

	ui.setThinking = function(on, label)
		thinking.Visible = on
		thinking.Size = on and UDim2.new(1, 0, 0, 18) or UDim2.new(1, 0, 0, 0)
		if not on then
			ui.thinkingToken = nil
			return
		end
		thinkingLabel.Text = label or "thinking"
		if GuiService.ReducedMotionEnabled then
			return
		end
		local token = {}
		ui.thinkingToken = token
		task.spawn(function()
			local phase = 0
			while ui.thinkingToken == token and thinking.Visible do
				phase = (phase + 1) % 4
				thinkingLabel.Text = (label or "thinking") .. string.rep(".", phase)
				task.wait(0.3)
			end
		end)
	end

	ui.clearTranscript = function()
		for _, child in ipairs(scroll:GetChildren()) do
			if child:IsA("Frame") and child ~= thinking then
				child:Destroy()
			end
		end
		ui.thinkingToken = nil
	end

	-- Chrome -------------------------------------------------------------------
	local minimized = false
	local maximized = false
	local savedSize = nil
	local savedPos = nil
	local dragging = false
	local dragOffset = nil

	local function setMinimized(next)
		minimized = next
		local info = TweenInfo.new(0.16, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		if minimized then
			savedSize = window.Size
			savedPos = window.Position
			root:SetAttribute("UserSized", true)
			scroll.Visible = false
			composer.Visible = false
			statusRow.Visible = false
			local w = math.min(CONFIG.ui.windowWidth, math.max(200, root.AbsoluteSize.X - 24))
			tween(window, info, {
				Size = UDim2.fromOffset(w, 42),
				Position = UDim2.new(1, -w * 0.5 - 12, 0, 41),
			})
		else
			scroll.Visible = true
			composer.Visible = true
			statusRow.Visible = true
			tween(window, info, {
				Size = savedSize or UDim2.fromOffset(CONFIG.ui.windowWidth, CONFIG.ui.windowHeight),
				Position = savedPos or UDim2.new(0.5, 0, 0.5, 0),
			})
		end
	end

	local function setMaximized(next)
		maximized = next
		local info = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		if maximized then
			savedSize = window.Size
			savedPos = window.Position
			root:SetAttribute("UserSized", true)
			tween(window, info, {
				Size = UDim2.new(1, -28, 1, -28),
				Position = UDim2.new(0.5, 0, 0.5, 0),
			})
		else
			tween(window, info, {
				Size = savedSize or UDim2.fromOffset(CONFIG.ui.windowWidth, CONFIG.ui.windowHeight),
				Position = savedPos or UDim2.new(0.5, 0, 0.5, 0),
			})
		end
	end

	minBtn.MouseButton1Click:Connect(function()
		setMinimized(not minimized)
	end)
	expandBtn.MouseButton1Click:Connect(function()
		setMaximized(not maximized)
	end)
	closeBtn.MouseButton1Click:Connect(function()
		Controller.stop()
		ControlLock.unlock()
		root.Visible = false
	end)

	for _, btn in ipairs({ minBtn, expandBtn, closeBtn }) do
		btn.MouseEnter:Connect(function()
			tween(btn, TweenInfo.new(0.1), { TextColor3 = INK })
		end)
		btn.MouseLeave:Connect(function()
			tween(btn, TweenInfo.new(0.1), { TextColor3 = MUTED })
		end)
	end

	bar.InputBegan:Connect(function(inputObject)
		if inputObject.UserInputType ~= Enum.UserInputType.MouseButton1
			and inputObject.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if minimized or maximized then
			return
		end
		dragging = true
		root:SetAttribute("UserSized", true)
		local abs = window.AbsolutePosition
		dragOffset = Vector2.new(inputObject.Position.X - abs.X, inputObject.Position.Y - abs.Y)
	end)

	UserInputService.InputChanged:Connect(function(inputObject)
		if not dragging then
			return
		end
		if inputObject.UserInputType ~= Enum.UserInputType.MouseMovement
			and inputObject.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		local viewport = root.AbsoluteSize
		local size = window.AbsoluteSize
		local x = Util.clamp(inputObject.Position.X - dragOffset.X, 0, math.max(0, viewport.X - size.X))
		local y = Util.clamp(inputObject.Position.Y - dragOffset.Y, 0, math.max(0, viewport.Y - size.Y))
		window.Position = UDim2.new(0.5, x + size.X * 0.5 - viewport.X * 0.5, 0.5, y + size.Y * 0.5 - viewport.Y * 0.5)
	end)

	UserInputService.InputEnded:Connect(function(inputObject)
		if inputObject.UserInputType == Enum.UserInputType.MouseButton1
			or inputObject.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end)

	root:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if not maximized and not minimized then
			applyBounds()
		end
	end)
	applyBounds()

	-- Composer input -----------------------------------------------------------
	ui.focusInput = function()
		pcall(function()
			input:CaptureFocus()
		end)
	end

	return ui
end
-- Bootstrap. Builds the window, wires the command router to the agent loop.

-- Words that signal "do something", not "answer me". Anything without one is
-- answered in a single model call instead of a full agent loop.
local TASK_WORDS = {
	"otomatis", "auto", "selesaikan", "selesai", "jalankan", "kerjakan",
	"mainkan", "strategi", "misi", "quest", "objective", "analisis",
	"analisa", "analyze", "analysis", "complete", "finish", "cari tahu",
	"jelaskan", "explain", "remote", "bantu", "lakukan", "solve", "do it",
}

-- Anything thrown during the build lands in a plain visible panel instead of the
-- console, so a failure is never silent again.
local function crashPanel(detail)
	local text = tostring(detail)
	print("[ORACLE] boot failed: " .. text)
	local panel = Instance.new("ScreenGui")
	panel.Name = "ORACLE_ERROR"
	panel.IgnoreGuiInset = true
	panel.DisplayOrder = 99999
	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, -24, 0, 150)
	frame.Position = UDim2.new(0.5, 0, 0.5, 0)
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.BackgroundColor3 = Color3.fromRGB(40, 12, 12)
	frame.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 12)
	corner.Parent = frame
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -24, 1, -24)
	label.Position = UDim2.new(0, 12, 0, 12)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.fromRGB(255, 210, 210)
	label.TextWrapped = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.Font = Enum.Font.Code
	label.TextSize = 13
	label.Text = "ORACLE failed to start:\n" .. Util.trim(text, 900)
	label.Parent = frame
	frame.Parent = panel

	local parents = {}
	local okH, hui = pcall(function()
		return gethui and gethui()
	end)
	if okH and hui then
		parents[#parents + 1] = hui
	end
	local okC, coreGui = pcall(function()
		return game:GetService("CoreGui")
	end)
	if okC and coreGui then
		parents[#parents + 1] = coreGui
	end
	local okP, playerGui = pcall(function()
		return LocalPlayer:FindFirstChildOfClass("PlayerGui")
	end)
	if okP and playerGui then
		parents[#parents + 1] = playerGui
	end
	for _, parent in ipairs(parents) do
		if pcall(function()
			panel.Parent = parent
		end) then
			return
		end
	end
end

print("[ORACLE] booting")
local okBuild, ui = xpcall(UI.build, function(err)
	local okTb, tb = pcall(debug.traceback, tostring(err))
	return okTb and tb or tostring(err)
end)
if not okBuild then
	pcall(crashPanel, ui)
	return
end

local busy = false

-- Reveal assistant text instead of dumping it. MaxVisibleGraphemes keeps the
-- layout stable while the glyphs count up, so the bubble never resizes mid-stream.
local function typeOut(bubble, text, charsPerSecond)
	local label = bubble.body
	label.Text = text
	if GuiService.ReducedMotionEnabled then
		return
	end
	local total = utf8.len(text) or #text
	if total < 20 then
		return
	end
	label.MaxVisibleGraphemes = 0
	local rate = charsPerSecond or 420
	task.spawn(function()
		local shown = 0
		while shown < total do
			if not label.Parent then
				return
			end
			shown = math.min(total, shown + math.max(1, math.floor(rate * 0.05)))
			pcall(function()
				label.MaxVisibleGraphemes = shown
			end)
			task.wait(0.05)
		end
		if label.Parent then
			pcall(function()
				label.MaxVisibleGraphemes = -1
			end)
		end
	end)
end

local function say(kind, text)
	ui.appendMessage(kind, text)
	if kind == "user" then
		ChatState.add("user", text)
	elseif kind == "assistant" then
		ChatState.add("assistant", text)
	end
end

local HELP_TEXT = table.concat({
	"/scan          - snapshot of what ORACLE can see right now",
	"/remotes       - list every RemoteEvent / RemoteFunction in ReplicatedStorage",
	"/run <goal>    - start the agent loop on a goal",
	"/auto          - autonomous mode: finish the game, no input needed",
	"/stop          - cancel the current run (same as the red stop button)",
	"/clear         - wipe the transcript and chat history",
	"/key <value>   - replace the API key for this session",
	"/model <name>  - switch the model for this session",
	"/help          - this list",
	"",
	"While a run is live the send button turns into a stop button and manual",
	"controls are locked; both are restored the moment the run ends.",
	"",
	"Anything else is sent to the model with a live observation attached.",
}, "\n")

local function scanSummary()
	local player = Scanner.playerState()
	local remotes = Scanner.remotes()
	local world = Scanner.worldFacts()
	local lines = {}
	lines[#lines + 1] = string.format("place %d", game.PlaceId)
	lines[#lines + 1] = string.format("remotes %d", #remotes)
	lines[#lines + 1] = string.format("parts %d", world.partCount or 0)
	if player.pos then
		lines[#lines + 1] = string.format("pos %.1f, %.1f, %.1f", player.pos[1], player.pos[2], player.pos[3])
	end
	if player.health then
		lines[#lines + 1] = string.format("hp %.0f/%.0f", player.health, player.maxHealth or player.health)
	end
	if player.tools then
		lines[#lines + 1] = string.format("tools %s", table.concat(player.tools, ", "))
	end
	if player.heldTool then
		lines[#lines + 1] = string.format("holding %s", player.heldTool)
	end
	if player.stats then
		local bits = {}
		for k, v in pairs(player.stats) do
			bits[#bits + 1] = k .. "=" .. tostring(v)
		end
		if #bits > 0 then
			lines[#lines + 1] = "stats " .. table.concat(bits, " ")
		end
	end
	local gui = Scanner.guiText()
	if #gui > 0 then
		lines[#lines + 1] = "onscreen: " .. table.concat(gui, " | ", 1, math.min(#gui, 4))
	end
	return table.concat(lines, "\n")
end

local function remoteList()
	local remotes = Scanner.remotes()
	if #remotes == 0 then
		return "no RemoteEvent or RemoteFunction found in ReplicatedStorage"
	end
	local out = {}
	for i, r in ipairs(remotes) do
		if i > 70 then
			out[#out + 1] = string.format("... and %d more", #remotes - 70)
			break
		end
		out[#out + 1] = string.format("%s  [%s]", r.path, r.kind == "RemoteFunction" and "fn" or "ev")
	end
	return table.concat(out, "\n")
end

-- Slash commands are answered locally; they never spend an API call.
local stopAgent

local function handleLocalCommand(line)
	local lower = string.lower(line)
	if lower == "/help" then
		say("analysis", HELP_TEXT)
		return true
	end
	if lower == "/scan" then
		say("analysis", scanSummary())
		return true
	end
	if lower == "/remotes" then
		say("analysis", remoteList())
		return true
	end
	if lower == "/clear" then
		ChatState.clear()
		ui.clearTranscript()
		ui.setStatus("idle", "idle")
		return true
	end
	if lower == "/stop" then
		stopAgent("stopped by user")
		return true
	end
	if string.sub(lower, 1, 5) == "/key " then
		local value = string.gsub(string.sub(line, 6), "%s+$", "")
		CONFIG.api.key = value
		say("analysis", "API key replaced for this session")
		return true
	end
	if string.sub(lower, 1, 7) == "/model " then
		local value = string.gsub(string.sub(line, 8), "%s+$", "")
		CONFIG.api.model = value
		say("analysis", "model set to " .. value)
		return true
	end
	return false
end

local function looksLikeTask(text)
	local lower = string.lower(text)
	for _, word in ipairs(TASK_WORDS) do
		if string.find(lower, word, 1, true) then
			return true
		end
	end
	return false
end

local AUTO_INSTRUCTION = table.concat({
	"Otomatis selesaikan game ini sampai tamat.",
	"Deteksi kondisi game sekarang, tentukan objektifnya, lalu jalankan langkah demi langkah:",
	"bergerak ke titik yang perlu, ambil item, tekan tombol, panggil remote yang memang perlu.",
	"Setelah tiap langkah periksa ulang kondisi dan sesuaikan strategi.",
	"Jangan berhenti sebelum seluruh misi selesai atau game tamat.",
	"Kalau karakter mati, tunggu respawn lalu lanjutkan.",
	"Laporkan daftar objektif di field objectives setiap langkah.",
}, " ")

-- One exit point for every cancellation path: the Stop button, /stop, the close
-- button, and a planner crash. Controls are always handed back.
stopAgent = function(reason)
	Controller.stop()
	ControlLock.unlock()
	ui.setThinking(false)
	ui.setMode("send")
	ui.setStatus("stopped", "warn")
	if type(reason) == "string" and #reason > 0 then
		ui.appendMessage("analysis", reason)
	end
end

local function runAgent(instruction, maxSteps)
	busy = true
	Controller.resume()
	local locked = ControlLock.lock()
	ui.setMode("stop")
	ui.setStatus("thinking", "think")
	if not locked then
		ui.appendMessage("analysis", "PlayerModule not found — manual controls were not locked")
	end

	local deps = {
		onSay = function(text)
			ui.setThinking(false)
			ChatState.add("assistant", text)
			local bubble = ui.appendMessage("assistant", text)
			typeOut(bubble, text)
		end,
		onAnalysis = function(text)
			ui.appendMessage("analysis", text)
		end,
		onStatus = function(text, kind)
			ui.setStatus(text, kind)
			if kind == "think" or kind == "run" then
				ui.setThinking(true, text)
			else
				ui.setThinking(false)
			end
		end,
		onObjectives = function(list)
			local openText = nil
			local done = 0
			for _, item in ipairs(list) do
				if item.done then
					done = done + 1
				elseif not openText then
					openText = item.text
				end
			end
			ui.setStatus(string.format("%s (%d/%d)", openText or "objectives clear", done, #list), "run")
		end,
		onError = function(text)
			ui.appendMessage("analysis", "error: " .. tostring(text))
		end,
		onStep = function(step, total)
			ui.setStatus(string.format("step %d/%d", step, total), "think")
		end,
		onDone = function()
			busy = false
			ControlLock.unlock()
			ui.setThinking(false)
			ui.setMode("send")
			ui.setStatus("idle", "idle")
		end,
	}

	task.spawn(function()
		local ok, err = pcall(function()
			Planner.run(instruction, deps, { maxSteps = maxSteps })
		end)
		if not ok then
			busy = false
			ControlLock.unlock()
			ui.setThinking(false)
			ui.setMode("send")
			ui.setStatus("idle", "idle")
			ui.appendMessage("analysis", "planner crashed: " .. tostring(err))
		end
	end)
end

local function submit()
	-- While a run is live the same button halts it instead of sending.
	if busy then
		stopAgent("stopped by user")
		return
	end
	local text = string.gsub(ui.input.Text or "", "^%s+", "")
	text = string.gsub(text, "%s+$", "")
	if #text == 0 then
		return
	end
	ui.input.Text = ""
	say("user", text)

	local lower = string.lower(text)

	-- These run commands are answered here, before the generic slash branch, or
	-- they would fall through to "unknown command".
	if lower == "/auto" or lower == "auto" or lower == "otomatis" or lower == "auto complete" then
		runAgent(AUTO_INSTRUCTION, CONFIG.agent.maxSteps)
		return
	end
	if string.sub(lower, 1, 5) == "/run " then
		local goal = string.gsub(string.sub(text, 6), "^%s+", "")
		if #goal == 0 then
			ui.appendMessage("analysis", "usage: /run <goal>")
			return
		end
		runAgent(goal, CONFIG.agent.maxSteps)
		return
	end

	if handleLocalCommand(text) then
		return
	end
	if string.sub(text, 1, 1) == "/" then
		ui.appendMessage("analysis", "unknown command: " .. text .. "\ntype /help")
		return
	end

	local steps = looksLikeTask(text) and CONFIG.agent.maxSteps or 1
	runAgent(text, steps)
end

ui.send.Activated:Connect(submit)
ui.input.FocusLost:Connect(function(enterPressed)
	if enterPressed then
		submit()
	end
end)

-- Boot line ---------------------------------------------------------------
local httpReady = Http.initialize()
local boot = {}
boot[#boot + 1] = "ORACLE ready. model " .. CONFIG.api.model
if httpReady then
	boot[#boot + 1] = "http: " .. tostring(Http.name)
else
	boot[#boot + 1] = "http: unavailable in this executor - the API cannot be reached"
end
if type(CONFIG.api.key) ~= "string" or #CONFIG.api.key < 8 then
	boot[#boot + 1] = "api key missing - set /key <value>"
end
boot[#boot + 1] = "type /help for commands"

ui.appendMessage("analysis", table.concat(boot, "\n"))
ui.setStatus("idle", "idle")
