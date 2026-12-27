--!nolint DeprecatedApi

--[[
	Taking my methods 💖💖
	I love a paster and a skid, puts disgust in my face
]]

local Hook = {
	OriginalNamecall = nil,
	OriginalIndex = nil,
	PreviousFunctions = {},
	DefaultConfig = {
		FunctionPatches = true
	}
}

type table = {
	[any]: any
}

type MetaFunc = (Instance, ...any) -> ...any
type UnkFunc = (...any) -> ...any

--// Modules
local Modules
local Process
local Configuration
local Config
local Communication

local ExeENV = getfenv(1)

local HookedInvokeCallbacks = setmetatable({}, {__mode = "k"})
local ConnectedRemotes = setmetatable({}, {__mode = "k"})

--// Верификационный токен для разметки собственных колбэков (Cobalt-style):
--// игровые переборщики getconnections не могут отличить наш логгер,
--// т.к. токен живёт в env функции и переживает clonefunction.
local SpyVerificationToken = tostring(tick()) .. "_" .. tostring(math.random(1, 1e6))

function Hook:Init(Data)
	Modules = Data.Modules

	Process = Modules.Process
	Communication = Modules.Communication or Communication
	Config = Modules.Config or Config
	Configuration = Modules.Configuration or Configuration
end

--// The callback is expected to return a nil value sometimes which should be ingored
local HookMiddle = newcclosure(function(OriginalFunc, Callback, AlwaysTable: boolean?, ...)
	--// Callback: packed-таблица результатов ИЛИ nil (= вызови оригинал).
	local Response = Callback(...)

	if Response ~= nil then
		if AlwaysTable then
			return Response
		end
		return table.unpack(Response, 1, Response.n)
	end

	local Results = table.pack(OriginalFunc(...))
	if AlwaysTable then
		return Results
	end
	return table.unpack(Results, 1, Results.n)
end)

local function Merge(Base: table, New: table)
	for Key, Value in next, New do
		Base[Key] = Value
	end
end

function Hook:Index(Object: Instance, Key: string)
	local identity = getthreadidentity()
	setthreadidentity(8)
	local returned = Object[Key]
	setthreadidentity(identity)
	return returned
end

function Hook:PushConfig(Overwrites)
	Merge(self, Overwrites)
end

--// getrawmetatable
function Hook:ReplaceMetaMethod(Object: Instance, Call: string, Callback: MetaFunc): MetaFunc
	local Metatable = getrawmetatable(Object)
	local OriginalFunc = clonefunction(Metatable[Call])

	--// Replace function
	setreadonly(Metatable, false)
	Metatable[Call] = newcclosure(function(...)
		return HookMiddle(OriginalFunc, Callback, false, ...)
	end)
	setreadonly(Metatable, true)

	return OriginalFunc
end

--// hookfunction
function Hook:HookFunction(Func: UnkFunc, Callback: UnkFunc)
	local OriginalFunc
	local WrappedCallback = newcclosure(Callback)
	OriginalFunc = hookfunction(Func, function(...)
		return HookMiddle(OriginalFunc, WrappedCallback, false, ...)
	end)
	return OriginalFunc
end

--// hookmetamethod
function Hook:HookMetaCall(Object: Instance, Call: string, Callback: MetaFunc): MetaFunc
	local Metatable = getrawmetatable(Object)
	local Unhooked

	Unhooked = self:HookFunction(Metatable[Call], function(...)
		return HookMiddle(Unhooked, Callback, true, ...)
	end)
	return Unhooked
end

function Hook:HookMetaMethod(Object: Instance, Call: string, Callback: MetaFunc): MetaFunc
	local Func = newcclosure(Callback)

	--// Getrawmetatable
	if Config.ReplaceMetaCallFunc then
		return self:ReplaceMetaMethod(Object, Call, Func)
	end

	--// Hookmetamethod
	return self:HookMetaCall(Object, Call, Func)
end

function Hook:PatchFunctions()
	--// Идемпотентность по модулю: BeginHooks может сработать дважды.
	if self._PatchedFunctions then
		print("[Sigma][Patch] повторный вызов PatchFunctions — пропускаю (хуки уже стоят)")
		return
	end
	self._PatchedFunctions = true

	--// [FIX 2026-11-19] Настоящий pcall — НЕ ХУКАЕМ его.
	local RealPcall = pcall
	local RealGetfenv = getfenv
	self.RealPcall = RealPcall
	self.RealGetfenv = RealGetfenv

	local NoPatch = (Configuration and Configuration.NoFunctionPatching)
		or (Config and Config.NoFunctionPatching)
	if NoPatch then
		print("[Sigma][Patch] SKIPPED: NoFunctionPatching = true")
		return
	end

	local GlobalEnv = nil
	do
		local OkEnv, Env = RealPcall(RealGetfenv, 0)
		if OkEnv and type(Env) == "table" then
			GlobalEnv = Env
		end
	end

	if GlobalEnv and rawget(GlobalEnv, "__SigmaFunctionPatched") then
		print("[Sigma][Patch] function patches уже стоят в этом Lua-state — пропускаю")
		return
	end

	local Unpack = table.unpack or unpack
	local HooksFired = 0

	--// [FIX 2026-11-19] ПОЧЕМУ НЕ hookfunction.
	--// Velocity на hookfunction(pcall, ...) сначала применяет детур,
	--// а потом бросает «ERROR: nil». Откат невозможен: любой сохранённый
	--// pcall (в т.ч. наш RealPcall) начинает указывать на хук → хук зовёт
	--// сам себя → C stack overflow → клиент кирпичится до реджойна.
	--// Поэтому builtin pcall остаётся нетронутым, а в глобальный env
	--// кладётся обёртка. Откат = одно присваивание.
	--// getfenv — по той же причине: только обёртка в env, без hookfunction.

	local function PatchMessage(Results, Func)
		local Error = Results[2]

		if type(Func) ~= "function" or iscclosure(Func) then return end
		if not string.find(Error, "C stack overflow", 1, true) then return end

		local Caller, Line = string.match(Error, "^(.-):(%d+): ")
		if not Caller then return end

		--// Раньше тут был gmatch по Caller как по паттерну — путь скрипта
		--// со спецсимволами ронял хук изнутри. Теперь только plain find.
		local Count, Start = 0, 1
		while true do
			local Found = string.find(Error, Caller, Start, true)
			if not Found then break end
			Count += 1
			Start = Found + 1
		end

		if Count ~= 196 then return end

		local Prefix = Caller .. ":" .. Line .. ": "
		if string.sub(Error, 1, #Prefix) ~= Prefix then return end

		Results[2] = Caller .. string.sub(Error, #Prefix + 1)
	end

	local function PcallWrapper(Func, ...)
		HooksFired += 1

		--// Настоящий pcall: ловит И C-ошибки, И Lua-ошибки, И ошибки
		--// движка. Наружу ничего не выйдет ни при каких условиях.
		local Results = table.pack(RealPcall(Func, ...))

		if Results[1] == false and type(Results[2]) == "string" then
			--// Патч сообщения не должен ломать сам pcall
			RealPcall(PatchMessage, Results, Func)
		end

		return Unpack(Results, 1, Results.n)
	end

	--// [FIX 2026-11-19] БЕЗ newcclosure.
	--// Проверено на Velocity: внутри newcclosure pcall перестаёт ловить
	--// ошибки Lua-функций (C-ошибки ловит: «pcall C error OK», а
	--// «pcall lua error FAIL»). Именно поэтому старый хук-обёртка
	--// newcclosure(...) терял защиту и ReGui-ошибки вылетали наружу.
	--// Обычная Lua-обёртка ведёт себя предсказуемо.
	local Wrapped = PcallWrapper

	--// Куда класть обёртку: настоящий глобальный env + env модуля
	--// (у некоторых загрузчиков это разные таблицы).
	local Targets = {}
	do
		local Seen = {}
		local OkModuleEnv, ModuleEnv = RealPcall(RealGetfenv, 1)

		for _, Env in next, {GlobalEnv, ModuleEnv} do
			if type(Env) == "table" and not Seen[Env] then
				Seen[Env] = true
				Targets[#Targets + 1] = Env
			end
		end
	end

	--// ── getfenv: ENV-escape защита (обычная Lua-обёртка) ────────────────
	--// [FIX 2026-11-19] БЕЗ hookfunction — как и pcall.
	--// Probe на Velocity подтвердил: обёртка со сдвигом +1 отдаёт ровно
	--// тот же env, что и настоящий getfenv, для уровней 1/2/0 и функции.
	--// Смысл: чужой скрипт не должен получить окружение исполнителя —
	--// там hookfunction, getgc, getrawmetatable и прочие маркеры.
	local GetfenvCalls = 0
	local EnvBlocked = 0
	local CheckCaller = (typeof(checkcaller) == "function") and checkcaller or nil

	--// КЛЮЧЕВОЕ: checkcaller должен возвращать true в НАШЕМ же потоке.
	--// Если исполнитель так не умеет — блокировка выключена целиком
	--// (fail-open), иначе мы заблокировали бы собственный env.
	local CanCheckCaller = false
	if CheckCaller then
		local OkCaller, Caller = RealPcall(CheckCaller)
		CanCheckCaller = OkCaller and Caller == true

		--// Второй замер — из loadstring-чанка (так грузятся ReGui/Ui).
		--// Если там checkcaller уже не наш, блокировать нельзя:
		--// мы бы роняли свои же библиотеки.
		if CanCheckCaller then
			local OkLoad, Chunk = RealPcall(loadstring,
				"return (typeof(checkcaller) == 'function') and checkcaller() == true")

			if OkLoad and type(Chunk) == "function" then
				local OkRun, IsOurs = RealPcall(Chunk)
				CanCheckCaller = OkRun and IsOurs == true
			else
				CanCheckCaller = false
			end
		end
	end

	local function IsExecutorEnv(Value)
		if type(Value) ~= "table" then return false end

		for _, Env in next, Targets do
			if Env == Value then return true end
		end

		return false
	end

	local function GetfenvWrapper(Target)
		GetfenvCalls += 1

		--// getfenv() без аргумента = уровень 1
		if Target == nil then Target = 1 end

		--// 0 = глобальное окружение; кадры обёртки тут не при чём
		if Target == 0 then
			return RealGetfenv(0)
		end

		local ENV
		if type(Target) == "number" then
			--// Заведомо невозможные уровни отбиваем сами: иначе настоящий
			--// getfenv бросит ошибку со ссылкой на наш чанк (утечка).
			if Target < 0 or Target > 250 then
				error("bad argument #1 to 'getfenv' (invalid level)", 2)
			end

			--// +1: один кадр стека — сама обёртка
			ENV = RealGetfenv(Target + 1)
		elseif type(Target) == "function" then
			--// функция — сдвиг не нужен
			ENV = RealGetfenv(Target)
		else
			error("bad argument #1 to 'getfenv' (number expected, got "
				.. type(Target) .. ")", 2)
		end

		if not IsExecutorEnv(ENV) then
			return ENV
		end

		--// Своим отдаём, чужим — нет.
		local IsOurs = true
		if CanCheckCaller then
			local OkCaller, Caller = RealPcall(CheckCaller)
			IsOurs = OkCaller and Caller == true
		end

		if not IsOurs then
			--// Запасной признак: наш колбэк, вызванный игровым потоком,
			--// живёт в окружении исполнителя — его не блокируем.
			--// level 2 = тот, кто позвал обёртку (level 1 — она сама).
			IsOurs = IsExecutorEnv(RealGetfenv(2))
		end

		if IsOurs then
			return ENV
		end

		EnvBlocked += 1

		--// Нативный текст, но без утечки имени нашего чанка:
		--// level 2 = тот, кто звал getfenv.
		error("bad argument #1 to 'getfenv' (invalid level)", 2)
	end

	local Previous = {}

	--// env с защищённым __newindex не должен ронять установку,
	--// поэтому каждое присваивание — отдельный pcall.
	for _, Env in next, Targets do
		local Old = {}

		RealPcall(function()
			Old.pcall = Env.pcall
			Env.pcall = Wrapped
		end)

		RealPcall(function()
			Old.getfenv = Env.getfenv
			Env.getfenv = GetfenvWrapper
		end)

		Previous[Env] = Old
	end

	local function Restore(Env, Name)
		local Old = Previous[Env]
		if not Old then return end

		local Value = Old[Name]
		if type(Value) ~= "function" then return end

		RealPcall(function()
			Env[Name] = Value
		end)
	end

	--// Внутренние модули берут настоящие функции через
	--// Hook:GetOriginalFunc(getfenv). Регистрируем обёртки как "хуки",
	--// иначе Process:FindCallingClosures на игровом потоке получил бы
	--// ошибку от env-защиты и зря поднял бы identity потока.
	self.PreviousFunctions[Wrapped] = RealPcall
	self.PreviousFunctions[GetfenvWrapper] = RealGetfenv

	print("[Sigma][Patch]  bind: pcall + getfenv -> wrappers (builtin не тронут)")

	if not CanCheckCaller then
		print("[Sigma][Patch]  checkcaller недоступен — env-защита в режиме fail-open")
	end

	--// ── Самопроверка ────────────────────────────────────────────────────
	local Checks = {}

	local function Report(Name, Ok, Detail)
		Checks[Name] = Ok and true or false

		local Line = string.format("[Sigma][Patch]  %-18s %s", Name, Ok and "OK" or "FAIL")
		if Detail ~= nil then
			Line ..= " (" .. tostring(Detail) .. ")"
		end
		print(Line)
	end

	--// 0. Builtin pcall вообще ловит Lua-ошибку в этом env?
	--// Если тут FAIL — в Lua-state уже сидит испорченный pcall,
	--// и никакая обёртка не поможет (нужен реджойн).
	local DirectA, DirectB = RealPcall(function()
		error("SIGMA_DIRECT_PROBE")
	end)
	Report("pcall direct", DirectA == false
		and type(DirectB) == "string"
		and string.find(DirectB, "SIGMA_DIRECT_PROBE", 1, true) ~= nil, DirectB)

	--// 1. Обёртка вообще используется?
	local HitsBefore = HooksFired
	RealPcall(function()
		pcall(function() return 1 end)
	end)
	local Live = HooksFired > HitsBefore
	Report("pcall live", Live, string.format("hits=%d", HooksFired - HitsBefore))

	--// 2. Несколько возвращаемых значений
	local OkAmount, Amount = RealPcall(function()
		return select("#", pcall(function() return 1, 2, 3 end))
	end)
	Report("pcall returns", OkAmount and Amount == 4, Amount)

	--// 3. Ошибка из Lua-функции
	local OkLua, LuaOk, LuaErr = RealPcall(function()
		return pcall(function() error("SIGMA_LUA_PROBE") end)
	end)
	Report("pcall lua error", OkLua and LuaOk == false
		and type(LuaErr) == "string"
		and string.find(LuaErr, "SIGMA_LUA_PROBE", 1, true) ~= nil, LuaErr)

	--// 4. Ошибка движка при записи свойства (ElementStyle/AutoSize из ReGui)
	local OkNative, NativeOk, NativeErr = RealPcall(function()
		local Probe = Instance.new("Frame")
		return pcall(function()
			Probe.ElementStyle = "SIGMA_NATIVE_PROBE"
		end)
	end)
	Report("pcall native error", OkNative and NativeOk == false
		and type(NativeErr) == "string"
		and string.find(NativeErr, "ElementStyle", 1, true) ~= nil, NativeErr)

	--// 5. Ошибка из C-функции
	local OkC, COk, CErr = RealPcall(function()
		return pcall(error, "SIGMA_C_PROBE")
	end)
	Report("pcall C error", OkC and COk == false and CErr == "SIGMA_C_PROBE", CErr)

	--// 6. Вложенный pcall
	local OkNest, NestA, NestB, NestErr = RealPcall(function()
		return pcall(function()
			return pcall(function() error("SIGMA_NESTED_PROBE") end)
		end)
	end)
	Report("pcall nested", OkNest and NestA == true and NestB == false
		and type(NestErr) == "string"
		and string.find(NestErr, "SIGMA_NESTED_PROBE", 1, true) ~= nil, NestErr)

	--// 7. Самое важное: исключение не выходит наружу из pcall
	local Escaped = RealPcall(function()
		pcall(function() error("SIGMA_ESCAPE_PROBE") end)
	end)
	local EscapeDetail = nil
	if Escaped ~= true then
		EscapeDetail = "ошибка вышла наружу"
	end
	Report("pcall no escape", Escaped == true, EscapeDetail)

	--// 8. Видна ли обёртка НОВЫМ чанкам — так грузится ReGui
	--// (loadstring получает глобальный env, а не env модуля)
	local ChunkHits = HooksFired
	local ChunkLive, ChunkOk, ChunkErr = false, nil, nil

	local OkChunk, Chunk = RealPcall(loadstring,
		[[return pcall(function() error("SIGMA_CHUNK_PROBE") end)]])

	if OkChunk and type(Chunk) == "function" then
		local OkRun, RunOk, RunErr = RealPcall(Chunk)
		ChunkLive = OkRun == true and HooksFired > ChunkHits
		ChunkOk = RunOk
		ChunkErr = RunErr
	end

	Report("pcall new chunk", ChunkLive
		and ChunkOk == false
		and type(ChunkErr) == "string"
		and string.find(ChunkErr, "SIGMA_CHUNK_PROBE", 1, true) ~= nil, ChunkErr)

	--// ── getfenv: проверки ───────────────────────────────────────────────
	--// Ожидание: env этого модуля, полученный без обёртки.
	local ExpectedEnv = RealGetfenv(1)

	local GfHits = GetfenvCalls
	local OkG1, Gf1 = RealPcall(function()
		return getfenv(1)
	end)
	Report("getfenv live", GetfenvCalls > GfHits,
		string.format("hits=%d", GetfenvCalls - GfHits))

	local Detail1 = nil
	if not OkG1 then
		Detail1 = Gf1
	elseif Gf1 ~= ExpectedEnv then
		Detail1 = "чужой env"
	end
	Report("getfenv(1)", OkG1 and Gf1 == ExpectedEnv, Detail1)

	--// Уровень 2: 1 = сама функция, 2 = тот, кто её вызвал
	local OkG2, Gf2 = RealPcall(function()
		local function Inner()
			return getfenv(2)
		end
		return Inner()
	end)
	local Detail2 = nil
	if not OkG2 then
		Detail2 = Gf2
	elseif Gf2 ~= ExpectedEnv then
		Detail2 = "сдвиг +1 неверен"
	end
	Report("getfenv(2)", OkG2 and Gf2 == ExpectedEnv, Detail2)

	--// 0 = глобальное окружение, без сдвига
	local OkG0, Gf0 = RealPcall(function()
		return getfenv(0)
	end)
	local Detail0 = nil
	if not OkG0 then
		Detail0 = Gf0
	elseif Gf0 ~= GlobalEnv then
		Detail0 = "0 уехал на другой env"
	end
	Report("getfenv(0)", OkG0 and Gf0 == GlobalEnv, Detail0)

	--// getfenv(function) — без сдвига, env свой
	local Marker = {}
	local ProbeFunc = function() end
	local OkSetFenv = RealPcall(setfenv, ProbeFunc, Marker)
	local OkGf, GfFunc = RealPcall(getfenv, ProbeFunc)

	local DetailFunc = nil
	if not OkSetFenv then
		DetailFunc = "setfenv недоступен"
	elseif not OkGf then
		DetailFunc = GfFunc
	elseif GfFunc ~= Marker then
		DetailFunc = "env функции не совпал"
	end
	Report("getfenv(func)", OkSetFenv and OkGf and GfFunc == Marker, DetailFunc)

	--// ReGui/Ui грузятся через loadstring и зовут getfenv() —
	--// обёртка не должна блокировать чанки самого исполнителя.
	local OkGChunk, GChunk = RealPcall(loadstring, "return getfenv()")
	local GChunkOk, GChunkDetail = false, nil

	if OkGChunk and type(GChunk) == "function" then
		local OkRun, Env = RealPcall(GChunk)
		GChunkOk = OkRun and type(Env) == "table"
		if not GChunkOk then
			GChunkDetail = Env
		end
	else
		GChunkDetail = GChunk
	end

	Report("getfenv in chunk", GChunkOk, GChunkDetail)

	local Healthy = Checks["pcall direct"]
		and Checks["pcall returns"]
		and Checks["pcall lua error"]
		and Checks["pcall native error"]
		and Checks["pcall C error"]
		and Checks["pcall nested"]
		and Checks["pcall no escape"]
		and Checks["pcall new chunk"]

	--// ── Вердикт ─────────────────────────────────────────────────────────
	if Live and not Healthy then
		if not Checks["pcall direct"] then
			print("[Sigma][Patch] ВНИМАНИЕ: builtin pcall испорчен ещё до нас — перезайди в игру")
		end

		print("[Sigma][Patch] ROLLBACK: обёртка pcall некорректна — возвращаю ссылки")

		for Env in next, Previous do
			Restore(Env, "pcall")
			Restore(Env, "getfenv")
		end

		print("[Sigma][Patch] pcall восстановлен, function patches отключены")
		return
	end

	if not Live then
		print("[Sigma][Patch] обёртка не видна в env модуля — function patches не применены")

		--// Ссылки, которые успели подменить, возвращаем назад.
		for Env in next, Previous do
			Restore(Env, "pcall")
			Restore(Env, "getfenv")
		end

		print("[Sigma][Patch] builtin pcall не тронут — клиент в безопасности")
		return
	end

	--// getfenv проверяется отдельно: если он не сошёлся, снимаем ТОЛЬКО его.
	local GfHealthy = Checks["getfenv live"]
		and Checks["getfenv(1)"]
		and Checks["getfenv(2)"]
		and Checks["getfenv(0)"]
		and Checks["getfenv(func)"]
		and Checks["getfenv in chunk"]

	if not GfHealthy then
		print("[Sigma][Patch] ROLLBACK: getfenv-обёртка некорректна — возвращаю ссылку")

		for Env in next, Previous do
			Restore(Env, "getfenv")
		end

		print("[Sigma][Patch] getfenv восстановлен, ENV-защита выключена (pcall-патч остался)")
	end

	if GlobalEnv then
		RealPcall(function()
			GlobalEnv.__SigmaFunctionPatched = true
		end)
	end

	print(string.format(
		"[Sigma][Patch] function patches активны | env-защита=%s | executor=%s",
		GfHealthy and "вкл" or "выкл",
		tostring(identifyexecutor and identifyexecutor() or (getexecutorname and getexecutorname()) or "?")
		))
end

function Hook:GetOriginalFunc(Func)
	if not Func then return Func end

	-- 1) PreviousFunctions (pcall / getfenv обёртки, hookfunction)
	if self.PreviousFunctions[Func] then
		return self.PreviousFunctions[Func]
	end

	-- 2) Detour: OriginalFunc в upvalues (универсально для любого скрипта)
	local OkC, C = pcall(getconstants, Func)
	if OkC and type(C) == "table" then
		local DetourMarkers = 0
		for _, k in ipairs(C) do
			if type(k) == "string" and (k == "Method" or k == "IsReceive"
				or k == "MetaMethod" or k == "Connect"
				or k == "OriginalFunc" or k == "IsExploit")
			then
				DetourMarkers += 1
			end
		end

		if DetourMarkers >= 3 then
			local OkUV, UV = pcall(getupvalues, Func)
			if OkUV and type(UV) == "table" then
				for _, v in ipairs(UV) do
					if typeof(v) == "function" then
						-- Не C-функция (иначе debug.info = "[C]" — бесполезно)
						local OkS, Src = pcall(debug.info, v, "s")
						if OkS and type(Src) == "string" and Src ~= "[C]" then
							return v
						end
					end
				end
			end
		end
	end

	return Func
end

--// Cobalt-style: проверка "это наш логгер?" — реестр по ссылке ИЛИ
--// env-токен (выживает при clonefunction)
function Hook:IsSpyConnectionFunction(Function): boolean
	if not Function then return false end
	if Process.LogConnectionFunctions[Function] then return true end

	local Success, Env = pcall(self.RealGetfenv or getfenv, Function)
	return Success
		and typeof(Env) == "table"
		and rawget(Env, "__SigmaSpyLogger") == SpyVerificationToken
end

function Hook:RunOnActors(Code: string, ChannelId: number)
	if not getactors or not run_on_actor then return end

	--// Cobalt-style ретрай: run_on_actor может падать на неинициализированных
	--// акторах (LuaStateProxy) — повторяем до 10 раз с паузой
	local function HookActor(Actor)
		task.spawn(function()
			local Hooked = false
			local Attempts = 0
			repeat
				Hooked = pcall(run_on_actor, Actor, Code, ChannelId)
				Attempts += 1
				if not Hooked then
					task.wait(0.25)
				end
			until Hooked or Attempts > 10
		end)
	end

	--// Современная библиотека: getactorstates может возвращать НЕ Actor-инстансы,
	--// а состояния — треды (run_on_thread) или LuaStateProxy (:Execute).
	--// Классический getactors() такие акторы не видит.
	local SkipClassic = false
	if typeof(getactorstates) == "function" then
		local Ok, States = pcall(getactorstates)
		if Ok and type(States) == "table" then
			local First = next(States)
			if type(First) == "thread" and typeof(run_on_thread) == "function" then
				for _, State in States do
					pcall(run_on_thread, State, Code, ChannelId)
				end
				SkipClassic = true -- состояния захуканы — getactors-проход не нужен
			elseif (type(First) == "userdata" or type(First) == "table") and First.IsActorState then
				local HookedAny = false
				for _, Proxy in States do
					if not Proxy.IsActorState then continue end
					local OkH = pcall(function()
						return Proxy:Execute(Code, ChannelId, Proxy:GetActors()[1])
					end)
					HookedAny = HookedAny or OkH
				end
				if HookedAny then
					SkipClassic = true
				end
			end
		end
	end

	--// Текущие + удалённые (неинициализированные) акторы — как в Cobalt
	if not SkipClassic then
		for _, Category in {getactors(), typeof(getdeletedactors) == "function" and getdeletedactors() or {}} do
			if Category then
				for _, Actor in next, Category do
					HookActor(Actor)
				end
			end
		end
	end

	--// Акторы, созданные ПОЗЖЕ: нативное событие → fallback DescendantAdded.
	--// В старой версии такие акторы вообще не хукались.
	local StateCreated = typeof(on_actor_state_created) == "RBXScriptSignal" and on_actor_state_created or nil
	if StateCreated then
		StateCreated:Connect(HookActor)
	else
		game.DescendantAdded:Connect(function(Instance)
			if typeof(Instance) == "Instance" and Instance:IsA("Actor") then
				HookActor(Instance)
			end
		end)
	end
end

local function ProcessRemote(OriginalFunc, MetaMethod: string, self, Method: string, ...)
	local Packed = table.pack(...)
	local Frozen = Process:DeepCloneTable(Packed)

	return Process:ProcessRemote({
		Method = Method,
		OriginalFunc = OriginalFunc,
		MetaMethod = MetaMethod,
		TransferType = "Send",
		IsExploit = checkcaller(),
	}, self, table.unpack(Frozen, 1, Frozen.n))
end

function Hook:HookRemoteTypeIndex(ClassName: string, FuncName: string)
	local Remote = Instance.new(ClassName)
	local Func = Remote[FuncName]
	local OriginalFunc

	OriginalFunc = self:HookFunction(Func, function(self, ...)
		if not Process:RemoteAllowed(self, "Send", FuncName) then
			return nil
		end
		return ProcessRemote(OriginalFunc, "Method", self, FuncName, ...)
	end)

	Remote:Destroy()
end

function Hook:HookRemoteIndexes()
	local RemoteClassData = Process.RemoteClassData
	for ClassName, Data in RemoteClassData do
		local Ok, Err = pcall(function()
			self:HookRemoteTypeIndex(ClassName, Data.Send[1])
		end)
		if not Ok then
			warn(("[Sigma] хук %s.%s не встал (%s)"):format(
				ClassName, Data.Send[1], tostring(Err)))
		end
	end
end

function Hook:BypassAdonis()
	if typeof(getgc) ~= "function" then return end

	task.spawn(function()
		local Detected, Kill
		local Deadline = os.clock() + 10

		repeat
			for _, v in getgc(true) do
				if typeof(v) == "table" then
					local DetectFunc = rawget(v, "Detected")
					local KillFunc = rawget(v, "Kill")

					if typeof(DetectFunc) == "function" and not Detected then
						Detected = DetectFunc
						hookfunction(Detected, function()
							return true
						end)
					end

					if rawget(v, "Variables") and rawget(v, "Process")
						and typeof(KillFunc) == "function" and not Kill
					then
						Kill = KillFunc
						hookfunction(Kill, function() end)
					end
				end
			end

			if Detected then break end
			task.wait(0.5)
		until Detected or os.clock() > Deadline

		if not Detected then return end

		local Old; Old = hookfunction(getrenv().debug.info, newcclosure(function(...)
			local LevelOrFunc = ...
			if LevelOrFunc == Detected then
				return coroutine.yield(coroutine.running())
			end
			return Old(...)
		end))
	end)
end				

function Hook:BeginHooks()
	--// [FIX 2026-11-19] Идемпотентность: BeginHooks срабатывает дважды,
	--// а повторная установка __namecall = двойные логи и двойная работа
	--// Process:ProcessRemote на каждый вызов.
	if self.OriginalNamecall then
		print("[Sigma][Patch] BeginHooks: __namecall уже стоит — пропускаю")
		return
	end

	--// Два режима, переключаются Configuration.UseOthHooks:
	--// true  — oth (отдельный тред): детекторам не виден, но обход
	--//         стека не видит игру → обе кнопки Decompile показывают
	--//         один скрипт (fallback getcallingscript).
	--// false — ПРЯМАЯ ЗАПИСЬ __namecall: обработчик на игровом треде,
	--//         полная атрибуция (SourceScript/CallerScript различаются).
	--//         Детекты Adonis нейтрализует BypassAdonis.
	--// Оба режима распаковывают результат (Unpack) — без этого игра
	--// получает таблицу вместо значений (зависание камеры).
	local UseOth = typeof(oth) == "table" and typeof(oth.hook) == "function"
		and (not Configuration or Configuration.UseOthHooks ~= false)

	local OriginalNameCall

	if UseOth then
		local OthOriginal
		OthOriginal = oth.hook(getrawmetatable(game).__namecall, function(self, ...)
			local Method = getnamecallmethod()

			local Ok, ReturnValues = pcall(ProcessRemote, OthOriginal, "__namecall", self, Method, ...)
			if Ok and ReturnValues then
				return Process:Unpack(ReturnValues)
			end
			if not Ok then
				warn(("[Sigma] namecall log FAILED for %s.%s: %s"):format(
					tostring(self), tostring(Method), tostring(ReturnValues)))
			end
			return OthOriginal(self, ...)
		end)
		OriginalNameCall = OthOriginal
	else
		OriginalNameCall = self:ReplaceMetaMethod(game, "__namecall", function(self, ...)
			local Method = getnamecallmethod()
			return ProcessRemote(OriginalNameCall, "__namecall", self, Method, ...)
		end)
	end

	--// [КРИТИЧНО] Хукаем FireServer/InvokeServer для конкретных классов.
	--// Без этого OriginalFunc в ProcessRemote = nil, и движок получает
	--// nil вместо результата вызова — ломается камера и всё остальное.
	self:HookRemoteIndexes()
	self:HookReceiveAssignment() -- [FIX] ловит OnClientInvoke/OnInvoke, назначенные ПОСЛЕ загрузки

	Merge(self, {
		OriginalNamecall = OriginalNameCall,
	})
end
--// Скрытие функции из стека (Cobalt делает так для детуров).
--// Executor без setstackhidden — просто пропускаем (pcall).
local function HideFromStack(Function)
	if typeof(setstackhidden) == "function" then
		pcall(setstackhidden, Function, true)
	end
	return Function
end				

function Hook:HookClientInvoke(Remote, Method, Callback)
	local Dbg = function(...)
		if Config and Config.Debug then
			print(("[Sigma][Recv] %s.%s | %s"):format(
				tostring(Remote and Remote:GetFullName()), tostring(Method), table.concat({...}, " | ")))
		end
	end

	local function TryHook(Function)
		if typeof(Function) ~= "function" then return false end
		if HookedInvokeCallbacks[Function] then Dbg("уже захукан"); return true end

		local OriginalFunc
		local Ok, Err = pcall(function()
			OriginalFunc = clonefunction(hookfunction(Function, function(...)
				local Pass = function(_Remote, ...)
					return OriginalFunc(...)
				end
				local ReturnValues = Process:ProcessRemote({
					Method = Method,
					IsReceive = true,
					MetaMethod = "Connect",
					OriginalFunc = Pass,
					IsExploit = checkcaller()
				}, Remote, ...)
				if ReturnValues then
					return table.unpack(ReturnValues, 1, ReturnValues.n)
				end
			end))
		end)

		Dbg("hookfunction:", Ok and "OK" or ("FAIL: " .. tostring(Err)))
		if not Ok then return false end
		HookedInvokeCallbacks[Function] = true
		return true
	end

	local Success, Function = pcall(getcallbackvalue, Remote, Method)
	Dbg("getcallbackvalue ok =", tostring(Success), "fn =", typeof(Function),
		(not Success and tostring(Function) or ""))

	if Success and TryHook(Function) then return end

	task.spawn(function()
		for _ = 1, 100 do -- ~10 секунд, дальше только __newindex-путь
			task.wait(0.1)
			local Ok, Fn = pcall(getcallbackvalue, Remote, Method)
			if Ok and TryHook(Fn) then
				break
			end
		end
	end)
end

function Hook:WrapReceiveCallback(Remote, Method, Function)
	if typeof(Function) ~= "function" then return Function end
	if HookedInvokeCallbacks[Function] then
		return Function
	end

	local OriginalFunc = clonefunction(Function)

	local Wrapped
	Wrapped = function(...)
		local Pass = function(_Remote, ...)
			return OriginalFunc(...)
		end
		local Results = table.pack(Process:ProcessRemote({
			Method = Method,
			IsReceive = true,
			MetaMethod = "Connect",
			OriginalFunc = Pass,
			IsExploit = checkcaller()
		}, Remote, ...))
		return table.unpack(Results, 1, Results.n)
	end

	--// [FIX] getcallbackvalue будет возвращать именно ОБЁРТКУ.
	--// Регистрируем её, иначе поллер в HookClientInvoke захукает
	--// обёртку повторно → двойной ProcessRemote на каждый вызов.
	HookedInvokeCallbacks[Wrapped] = true
	HookedInvokeCallbacks[OriginalFunc] = true

	return Wrapped
end

--// Перехват записи OnClientInvoke / OnInvoke.
--// Идемпотентно: вешается один раз на __newindex game (общий для всех инстансов).
function Hook:HookReceiveAssignment()
	if self._ReceiveNewindexHooked then return end
	self._ReceiveNewindexHooked = true

	local OriginalNewIndex
	OriginalNewIndex = self:HookFunction(getrawmetatable(game).__newindex, function(self, Key, Value)
		-- дёшево отсекаем всё, что не наше: строковая проверка до любых вызовов
		if type(Key) == "string"
			and (Key == "OnClientInvoke" or Key == "OnInvoke")
			and typeof(self) == "Instance"
			and typeof(Value) == "function"
		then
			local ClassData = Process:GetClassData(self)
			if ClassData and ClassData.IsRemoteFunction and table.find(ClassData.Receive, Key) then
				Value = Hook:WrapReceiveCallback(self, Key, Value)
			end
		end
		return OriginalNewIndex(self, Key, Value)
	end)
end

function Hook:MultiConnect(Remotes)
	for _, Remote in next, Remotes do
		self:ConnectClientRecive(Remote)
	end
end

function Hook:ConnectClientRecive(Remote)
	--// Check if the Remote class is allowed for receiving
	local Allowed = Process:RemoteAllowed(Remote, "Receive")
	if not Allowed then return end

	--// [DEDUP] Один remote — один коннект. Без этого DescendantAdded
	--// дёргал функцию по 2-3 раза на персонажа: лишние поллеры
	--// HookClientInvoke и дубли логов на каждый ивент.
	if ConnectedRemotes[Remote] then return end
	ConnectedRemotes[Remote] = true

	--// Check if the Object has Remote class data
	local ClassData = Process:GetClassData(Remote)
	if not ClassData then return end

	--// [FIX 2026-12-27] BindableEvent:Fire из актора ловится ТОЛЬКО
	--// hookfunction на ИНСТАНСЕ Remote.Fire, не на классе (проверено:
	--// HF_INST=392 в акторе, hookfunction(Instance.new("BindableEvent").Fire) — нет).
	--// Делаем это ДО guard'а, чтобы работало и в акторе, и в main.
	if ClassData.IsBindable and not ClassData.IsRemoteFunction then
		local OriginalFire = Remote.Fire
		if typeof(OriginalFire) == "function" then
			local Ok, Err = pcall(function()
				hookfunction(OriginalFire, function(self, ...)
					if not Process:RemoteAllowed(self, "Send", "Fire") then
						return nil
					end
					return ProcessRemote(OriginalFire, "Method", self, "Fire", ...)
				end)
			end)
			if not Ok then
				warn(("[Sigma] хук %s.Fire (инстанс) не встал (%s)"):format(
					tostring(Remote), tostring(Err)))
			end
		end
	end

	if Process.ExtraData and Process.ExtraData.IsActor and not ClassData.IsRemoteFunction then
		return
	end

	local IsRemoteFunction = ClassData.IsRemoteFunction
	local NoReciveHook = ClassData.NoReciveHook
	local Method = ClassData.Receive[1]
	if Config and Config.Debug then
		print(("[Sigma][Recv] connect %s.%s | actor=%s"):format(
			Remote:GetFullName(), Method,
			tostring(Process.ExtraData and Process.ExtraData.IsActor)))
	end

	--// Check if the Recive should be hooked
	if NoReciveHook then return end

	--// New callback function (скрыт из стека, Cobalt-style)
	local Callback = HideFromStack(function(...)
		local Ok, Ret = pcall(function(...)
			return Process:ProcessRemote({
				Method = Method,
				IsReceive = true,
				MetaMethod = "Connect",
				IsExploit = checkcaller()
			}, Remote, ...)
		end, ...)

		if not Ok then
			warn(("[Sigma][Recv] ProcessRemote error on %s.%s: %s")
				:format(tostring(Remote), tostring(Method), tostring(Ret)))
			return
		end
		return Ret
	end)

	--// Env-токен (Cobalt-style): помечаем функцию как свою — токен живёт
	--// в env и переживает clonefunction, в отличие от реестра по ссылке.
	local OriginalEnv = (self.RealGetfenv or getfenv)(Callback)
	setfenv(Callback, setmetatable({
		["__SigmaSpyLogger"] = SpyVerificationToken,
	}, {
		__index = OriginalEnv,
		__newindex = OriginalEnv,
	}))

	--// Не показывать собственный колбэк в списке соединений
	Process.LogConnectionFunctions[Callback] = true

	--// Connect remote
	if not IsRemoteFunction then
		Remote[Method]:Connect(Callback)
	else -- Remote functions
		--// [ANTI-DETECT] Детур OnClientInvoke требует hookfunction на
		--// игровой колбэк — детектится. В стелс-режиме пропускаем.
		if Configuration and Configuration.StealthReceive then return end
		self:HookClientInvoke(Remote, Method, Callback)
	end
end

function Hook:BeginService(Libraries, ExtraData, ChannelId, ...)
	--// Librareis
	local ReturnSpoofs = Libraries.ReturnSpoofs
	local ProcessLib = Libraries.Process
	local Communication = Libraries.Communication
	local Generation = Libraries.Generation
	local Config = Libraries.Config

	--// Check for configuration overwrites
	ProcessLib:CheckConfig(Config)

	--// Init data
	local InitData = {
		Modules = {
			ReturnSpoofs = ReturnSpoofs,
			Generation = Generation,
			Communication = Communication,
			Process = ProcessLib,
			Config = Config,
			Hook = self
		},
		Services = setmetatable({}, {
			__index = function(self, Name: string): Instance
				local Service = game:GetService(Name)
				return cloneref(Service)
			end,
		})
	}

	--// Init libraries
	Communication:Init(InitData)
	ProcessLib:Init(InitData)

	--// Communication configuration
	local Channel, IsWrapped = Communication:GetCommChannel(ChannelId)
	Communication:SetChannel(Channel)
	Communication:AddTypeCallbacks({
		["RemoteData"] = function(Id: string, RemoteData)
			ProcessLib:SetRemoteData(Id, RemoteData)
		end,
		["AllRemoteData"] = function(Key: string, Value)
			ProcessLib:SetAllRemoteData(Key, Value)
		end,
		["UpdateSpoofs"] = function(Content: string)
			local Spoofs = loadstring(Content)()
			ProcessLib:SetNewReturnSpoofs(Spoofs)
		end,
		["BeginHooks"] = function(Config)
			print("[Sigma][Patch] BeginHooks fired, PatchFunctions =", tostring(Config.PatchFunctions))

			--// [FIX 2026-12-27] В акторе НЕ вызываем PatchFunctions:
			--// он подменяет pcall/getfenv в env актора, после чего
			--// ReplaceMetaMethod(game, "__namecall", ...) в BeginHooks падает,
			--// __namecall в акторе не встаёт, и BindableEvent:Fire из актора
			--// не ловится (идёт через namecall). В main PatchFunctions остаётся —
			--// там он нужен для ENV-защиты.
			if Config.PatchFunctions and not (ExtraData and ExtraData.IsActor) then
				self:PatchFunctions()
			end

			self:BeginHooks()

			if ExtraData and ExtraData.IsActor then
				self:LoadReceiveHooks()
			end

			Communication:ConsolePrint("Hooks loaded")
		end
	})

	--// Process configuration
	ProcessLib:SetChannel(Channel, IsWrapped)
	ProcessLib:SetExtraData(ExtraData)

	--// Hook configuration
	self:Init(InitData)

	if ExtraData and ExtraData.IsActor then
		Communication:ConsolePrint("Actor connected!")
	end
end

function Hook:LoadMetaHooks(ActorCode: string, ChannelId: number)
	--// Hook actors
	if not Configuration or not Configuration.NoActors then
		self:RunOnActors(ActorCode, ChannelId)
	end

	--// Hook current thread
	self:BeginService(Modules, nil, ChannelId) 
end

function Hook:LoadReceiveHooks()
	local NoReceiveHooking = Config.NoReceiveHooking
	local BlackListedServices = Config.BlackListedServices

	if NoReceiveHooking then return end

	--// Remote added
	game.DescendantAdded:Connect(function(Remote) -- TODO
		self:ConnectClientRecive(Remote)
	end)

	--// Collect remotes with nil parents
	self:MultiConnect(getnilinstances())

	--// Search for remotes
	for _, Service in next, game:GetChildren() do
		if table.find(BlackListedServices, Service.ClassName) then continue end
		self:MultiConnect(Service:GetDescendants())
	end
end

function Hook:LoadHooks(ActorCode: string, ChannelId: number)
	self:BypassAdonis()
	self:LoadMetaHooks(ActorCode, ChannelId)
	self:LoadReceiveHooks()
end

return Hook
