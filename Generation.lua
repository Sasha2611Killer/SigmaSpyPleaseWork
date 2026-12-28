type table = {
	[any]: any
}

type RemoteData = {
	Remote: Instance,
	IsReceive: boolean?,
	MetaMethod: string,
	Args: table,
	Method: string,
	TransferType: string,
	ValueReplacements: table,
	NoVariables: boolean?
}

--// Module
local Generation = {
	DumpBaseName = "SigmaSpy-Dump %s.lua", -- "-- Generated with sigma spy BOIIIIIIIII (+9999999 AURA)\n"
	Header = "-- Generated with Sigma Spy Github: https://github.com/depthso/Sigma-Spy\n",
	ScriptTemplates = {
		["Remote"] = {
			{"%RemoteCall%"}
		},
		["Spam"] = {
			{"while wait() do"},
			{"%RemoteCall%", 2},
			{"end"}
		},
		["Repeat"] = {
			{"for Index = 1, 10 do"},
			{"%RemoteCall%", 2},
			{"end"}
		},
		["Block"] = {
			["__index"] = {
				{"local Old; Old = hookfunction(%Signal%, function(self, ...)"},
				{"if self == %Remote% then", 2},
				{"return", 3},
				{"end", 2},
				{"return Old(self, ...)", 2},
				{"end)"}
			},
			["__namecall"] = {
				{"local Old; Old = hookmetamethod(game, \"__namecall\", function(self, ...)"},
				{"local Method = getnamecallmethod()", 2},
				{"if self == %Remote% and Method == \"%Method%\" then", 2},
				{"return", 3},
				{"end", 2},
				{"return Old(self, ...)", 2},
				{"end)"}
			},
			["Connect"] = {
				{"for _, Connection in getconnections(%Signal%) do"},
				{"Connection:Disable()", 2},
				{"end"}
			}
		}
	}
}

--// Modules
local Config
local Hook
local ParserModule
local Flags
local Communication
local ThisScript = script

local function Merge(Base: table, New: table?)
	if not New then return end
	for Key, Value in next, New do
		Base[Key] = Value
	end
end

function Generation:CutCycles(Value, Seen)
	if typeof(Value) ~= "table" then return Value end
	Seen = Seen or {}
	if Seen[Value] then return "<cyclic table>" end
	Seen[Value] = true
	local Copy = {}
	for Key, Item in next, Value do
		Copy[self:CutCycles(Key, Seen)] = self:CutCycles(Item, Seen)
	end
	Seen[Value] = nil
	return Copy
end

function Generation:Init(Data: table)
	local Modules = Data.Modules
	local Configuration = Modules.Configuration

	--// Modules
	Config = Modules.Config
	Hook = Modules.Hook
	Flags = Modules.Flags
	Communication = Modules.Communication
	--// Import parser
	local ParserUrl = Configuration.ParserUrl
	self:LoadParser(ParserUrl)
end

function Generation:MakePrintable(String: string): string
	local Formatter = ParserModule.Modules.Formatter
	return Formatter:MakePrintable(String)
end

function Generation:TimeStampFile(FilePath: string): string
	local TimeStamp = os.date("%Y-%m-%d_%H-%M-%S")
	local Formatted = FilePath:format(TimeStamp)
	return Formatted
end

function Generation:WriteDump(Content: string): string
	local DumpBaseName = self.DumpBaseName
	local FilePath = self:TimeStampFile(DumpBaseName)

	--// Write to file
	writefile(FilePath, Content)

	return FilePath
end

local function WithPluginIdentity(Func)
	local Old = typeof(getthreadidentity) == "function" and getthreadidentity() or nil
	if typeof(setthreadidentity) == "function" then setthreadidentity(8) end
	local Ok, Result = pcall(Func)
	if Old then setthreadidentity(Old) end
	if not Ok then error(Result, 2) end
	return Result
end

function Generation:LoadParser(ModuleUrl: string)
	ParserModule = loadstring(game:HttpGet(ModuleUrl), "Parser")()

	--// [FIX] Parser падает "attempt to index nil with 'gsub'" в MakeName,
	--// если в аргументах (актор-логи) значение без валидного Name
	local Formatter = ParserModule.Modules.Formatter
	local OldMakeName = Formatter.MakeName
	Formatter.MakeName = function(self, Object)
		local Ok, Result = pcall(OldMakeName, self, Object)
		if Ok and type(Result) == "string" and Result ~= ""
			and not Result:match("^%d")                       -- не начинается с цифры
			and Result:match("^[%a_][%w_]*$")                 -- валидный Lua-идентификатор
		then
			return Result
		end
		return "Value"
	end
end

function Generation:MakeValueSwapsTable(): table
	local Formatter = ParserModule.Modules.Formatter
	return Formatter:MakeReplacements()
end

function Generation:SetSwapsCallback(Callback: (Interface: table) -> ())
	self.SwapsCallback = Callback
end

function Generation:GetBase(Module): (string, boolean)
	local NoComments = Flags:GetFlagValue("NoComments")
	local Header = self.Header

	local Code = NoComments and "" or Header

	--// Generate variables code
	local Variables = Module.Parser:MakeVariableCode({
		"Services", "Remote", "Variables"
	}, NoComments)

	local NoVariables = Variables == ""
	Code ..= Variables

	return Code, NoVariables
end

function Generation:GetSwaps()
	local Func = self.SwapsCallback
	local Swaps = {}

	local Interface = {}
	function Interface:AddSwap(Object: Instance, Data: table)
		if not Object then return end
		Swaps[Object] = Data
	end

	--// Invoke GetSwaps function
	Func(Interface)

	return Swaps
end

function Generation:PickVariableName(): string
	local Names = Config.VariableNames
	return Names[math.random(1, #Names)]
end

function Generation:NewParser(Extra: table?)
	local VariableName = self:PickVariableName()
	local Swaps = self:GetSwaps()

	local Configuration = {
		VariableBase = VariableName,
		Swaps = Swaps,
		IndexFunc = function(...)
			return Hook:Index(...)
		end,
	}

	--// Merge extra configuration
	Merge(Configuration, Extra)

	--// Create new parser instance
	return ParserModule:New(Configuration)
end

function Generation:Indent(IndentString: string, Line: string)
	return `{IndentString}{Line}`
end

type CallInfo = {
	Arguments: table,
	Indent: number,
	RemotePath: string,
	RemoteVariable: string,
	Module: table
}
function Generation:CallRemoteScript(Data, Info: CallInfo): string
	local IsReceive = Data.IsReceive
	local Method = Data.Method
	local Args = Data.Args

	local RemoteVariable = Info.RemoteVariable
	local Indent = Info.Indent or 0
	local Module = Info.Module

	local Variables = Module.Variables
	local Parser = Module.Parser
	local NoVariables = Data.NoVariables

	local IndentString = self:MakeIndent(Indent)

	--// Parse arguments
	local ParsedArgs, ItemsCount, IsArray = Parser:ParseTableIntoString({
		NoBrackets = true,
		NoVariables = NoVariables,
		Table = self:CutCycles(Args),
		Indent = Indent
	})

	--// Create table variable if not an array
	if not IsArray or NoVariables then
		ParsedArgs = Variables:MakeVariable({
			Value = ("{%s}"):format(ParsedArgs),
			Comment = not IsArray and "Arguments aren't ordered" or nil,
			Name = "RemoteArgs",
			Class = "Remote"
		})
	end

	--// Wrap in a unpack if the table is a dict
	if ItemsCount > 0 and not IsArray then
		ParsedArgs = `unpack({ParsedArgs}, 1, table.maxn({ParsedArgs}))`
	end

	--// Firesignal script for client recieves
	if IsReceive then
		local Comment = `-- This data was received from the server`

		--// OnInvoke/OnClientInvoke — колбэк-свойство (функция), НЕ сигнал
		if Method == "OnInvoke" or Method == "OnClientInvoke" then
			local Expected = nil
			local ReturnValues = Data.ReturnValues
			if type(ReturnValues) == "table" and (ReturnValues.n or 0) > 0 then
				local Packed = table.pack(table.unpack(ReturnValues, 1, ReturnValues.n))
				Packed.n = nil
				Expected = Parser:ParseTableIntoString({
					NoBrackets = true,
					Table = self:CutCycles(Packed),
					Indent = Indent
				})
			end

			--// АКТОР: колбэк живёт в Lua-state актора — исполняем чанк там
			if Data.IsActor then
				local ChunkLines = {}
				--// [FIX] В акторе НЕТ переменных парсера (ReplicatedStorage и т.д.)
				--// и identity может быть низким — объявляем сервисы ВНУТРИ чанка.
				table.insert(ChunkLines, [[local OldIdentity = typeof(getthreadidentity) == "function" and getthreadidentity() or nil
if typeof(setthreadidentity) == "function" then setthreadidentity(8) end]])
				if Data.NeedsGetNil then
					table.insert(ChunkLines, [[local function GetNil(Name, DebugId)
    local OldId = getthreadidentity()
    if typeof(setthreadidentity) == "function" then setthreadidentity(8) end
    local Result = nil
    for _, Object in getnilinstances() do
        if Object.Name == Name then
            local Ok, Id = pcall(function()
                return Object:GetDebugId()
            end)
            if Ok and Id == DebugId then
                Result = Object
                break
            end
        end
    end
    if OldId then setthreadidentity(OldId) end
    return Result
end]])
				end
				--// Сервисы, которые может использовать путь remote.
				--// Если парсер выводит другие — допиши сюда.
				table.insert(ChunkLines, [[local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local StarterPack = game:GetService("StarterPack")
local Lighting = game:GetService("Lighting")]])
				table.insert(ChunkLines, `local Remote = {Info.RemotePath}`)
				table.insert(ChunkLines, `local Callback = getcallbackvalue(Remote, "{Method}")`)
				table.insert(ChunkLines, `if typeof(Callback) ~= "function" then return end -- колбэк не в этом акторе`)
				table.insert(ChunkLines, `local Result = table.pack(Callback({ParsedArgs}))`)
				table.insert(ChunkLines, `print(("[Sigma replay] {Method}:", table.unpack(Result, 1, Result.n)))`)

				local Code = self:Indent(IndentString, Comment)
				Code ..= `\n{IndentString}-- Этот remote из ACTOR. Remote НЕ лежит внутри Actor — актор это Lua-state,`
				Code ..= `\n{IndentString}-- поэтому ищем акторов через getactors()/дерево и шлём чанк ВО ВСЕ:`
				Code ..= `\n{IndentString}-- чанк сам молча выходит, если колбэк не в этом состоянии.`
				Code ..= `\n{IndentString}local ActorChunk = [==[{table.concat(ChunkLines, "\n")}]==]`
				Code ..= `\n{IndentString}if typeof(run_on_actor) ~= "function" then`
				Code ..= `\n{IndentString}\twarn("run_on_actor недоступен на этом исполнителе")`
				Code ..= `\n{IndentString}else`
				Code ..= `\n{IndentString}\tlocal Actors = (typeof(getactors) == "function" and getactors()) or `
				Code ..= "{}"
				Code ..= `\n{IndentString}\tif #Actors == 0 then`
				Code ..= `\n{IndentString}\t\tlocal Found = game:FindFirstChildWhichIsA("Actor", true)`
				Code ..= `\n{IndentString}\t\tif Found then table.insert(Actors, Found) end`
				Code ..= `\n{IndentString}\tend`
				Code ..= `\n{IndentString}\tfor _, Actor in next, Actors do`
				Code ..= `\n{IndentString}\t\tlocal Ok, Err = pcall(run_on_actor, Actor, ActorChunk)`
				Code ..= `\n{IndentString}\t\tif Ok then`
				Code ..= `\n{IndentString}\t\t\tprint(("[Sigma replay] чанк отправлен в актор: %s"):format(Actor:GetFullName()))`
				Code ..= `\n{IndentString}\t\telse`
				Code ..= `\n{IndentString}\t\t\twarn("run_on_actor:", tostring(Err))`
				Code ..= `\n{IndentString}\t\tend`
				Code ..= `\n{IndentString}\tend`
				Code ..= `\n{IndentString}\tif #Actors == 0 then`
				Code ..= `\n{IndentString}\t\twarn("Акторы не обнаружены (ни через getactors, ни в дереве)")`
				Code ..= `\n{IndentString}\tend`
				Code ..= `\n{IndentString}end`
				if Expected then
					Code ..= `\n{IndentString}local ExpectedResult = table.pack({Expected})`
				end
				return Code
			end

			--// Обычный путь (не актор)
			local Code = self:Indent(IndentString, Comment)
			Code ..= `\n{IndentString}local Callback = getcallbackvalue({RemoteVariable}, "{Method}")`
			Code ..= `\n{IndentString}if typeof(Callback) ~= "function" then return warn("{Method} is not set") end`
			-- Cobalt-style: притворяемся игровым скриптом
			Code ..= `\n{IndentString}local OldIdentity = getthreadidentity()`
			Code ..= `\n{IndentString}local OldEnv = getfenv(0)`
			Code ..= `\n{IndentString}setthreadidentity(2)`
			Code ..= `\n{IndentString}setfenv(0, getfenv(Callback))`
			Code ..= `\n{IndentString}local Result = table.pack(Callback({ParsedArgs}))`
			Code ..= `\n{IndentString}setfenv(0, OldEnv)`
			Code ..= `\n{IndentString}setthreadidentity(OldIdentity)`
			if Expected then
				Code ..= `\n{IndentString}local ExpectedResult = table.pack({Expected})`
			end
			return Code
		end

		--// Настоящий сигнал (OnClientEvent, Event)
		local Second = ItemsCount <= 0 and "" or `, {ParsedArgs}`
		local Code = self:Indent(IndentString, Comment)
		Code ..= `\n{IndentString}firesignal({RemoteVariable}.{Method}{Second})`

		return Code
	end

	--// Remote invoke script
	return `{RemoteVariable}:{Method}({ParsedArgs})`
end


--// Variables: %VariableName%
function Generation:ApplyVariables(String: string, Variables: table, ...): string
	for Variable, Value in Variables do
		--// Invoke value function
		if typeof(Value) == "function" then
			Value = Value(...)
		end

		String = String:gsub(`%%{Variable}%%`, function()
			return Value
		end)
	end
	return String
end

function Generation:MakeIndent(Indent: number)
	return string.rep("	", Indent)
end

type ScriptData = {
	Variables: table,
	MetaMethod: string
}
function Generation:MakeCallCode(ScriptType: string, Data: ScriptData): string
	local ScriptTemplates = self.ScriptTemplates
	local Template = ScriptTemplates[ScriptType]

	assert(Template, `{ScriptType} is not a valid script type!`)

	local Variables = Data.Variables
	local MetaMethod = Data.MetaMethod
	local MetaMethods = {"__index", "__namecall", "Connect"}

	local function Compile(Template: table): string
		local Out = ""

		for Key, Value in next, Template do
			--// MetaMethod check
			local IsMetaTypeOnly = table.find(MetaMethods, Key)
			if IsMetaTypeOnly then
				if Key == MetaMethod then
					local Line = Compile(Value)
					Out ..= Line
				end
				continue
			end

			--// Information
			local Content, Indent = Value[1], Value[2] or 0
			Indent = math.clamp(Indent-1, 0, 9999)

			--// Make line
			local Line = self:ApplyVariables(Content, Variables, Indent)
			local IndentString = self:MakeIndent(Indent)

			--// Append to code
			Out ..= `{IndentString}{Line}\n`
		end

		return Out
	end

	return Compile(Template)
end

function Generation:RemoteScript(Module, Data: RemoteData, ScriptType: string): string
	return WithPluginIdentity(function()
		--// Unpack data
		local Remote = Data.Remote
		local Args = Data.Args
		local Method = Data.Method
		local MetaMethod = Data.MetaMethod

		--// Remote info
		local ClassName = Hook:Index(Remote, "ClassName")
		local IsNilParent = Hook:Index(Remote, "Parent") == nil

		local Variables = Module.Variables
		local Formatter = Module.Formatter

		--// [NIL-SWAP] Instance-значения с Parent == nil (Args И ReturnValues).
		--// Formatter печатает их криво: обрезок ["Name"] или nil → весь
		--// сгенерированный скрипт не компилируется. Меняем на текстовые
		--// токены ДО парсинга, после генерации токены → GetNil("Name", "Id").
		local NilTokens = {}
		local NilIndex = 0
		print("[DBG] Generation.CutCycles =", type(self.CutCycles), "| self =", tostring(self))

		local function SwapNilInstances(Value, Seen)
			if typeof(Value) == "Instance" then
				--// [FIX] Идём ВВЕРХ по цепочке. Живая цепочка обязана
				--// закончиться на game (DataModel). Старая проверка
				--// выходила на game (Parent == nil у DataModel — это
				--// норма) и считала ВСЁ nil-parented.
				local Current = Value
				while typeof(Current) == "Instance" and Current ~= game do
					Current = Hook:Index(Current, "Parent")
				end

				--// cloneref-цепочки: сверяем не только ссылку, но и класс
				local IsGame = (Current == game)
					or (typeof(Current) == "Instance"
						and Hook:Index(Current, "ClassName") == "DataModel")

				if IsGame then
					return Value -- вся цепочка жива, путь построится сам
				end

				--// Дошли до удалённого/безродительного инстанса —
				--// только тут честный GetNil
				NilIndex += 1
				local Name = tostring(Hook:Index(Value, "Name"))
				local OkId, DebugId = pcall(function()
					return Value:GetDebugId()
				end)

				Name = Name:gsub("\\", "\\\\"):gsub('"', '\\"')
				local Token = `@@SIGMA_GETNIL_{NilIndex}@@`
				NilTokens[Token] = `GetNil("{Name}", "{OkId and tostring(DebugId) or "0"}")`
				return Token
			elseif typeof(Value) == "userdata" then
				NilIndex += 1
				local Token = `@@SIGMA_STUB_{NilIndex}@@`
				NilTokens[Token] = "newproxy(true) --[[userdata not supported]]"
				return Token
			elseif type(Value) == "table" then
				Seen = Seen or {}
				if Seen[Value] then return "<cyclic table>" end
				Seen[Value] = true

				local New = {}
				for Key, Sub in next, Value do
					New[SwapNilInstances(Key, Seen)] = SwapNilInstances(Sub, Seen)
				end

				--// [FIX] Выход из ветки: общая ссылка (DAG) ≠ цикл
				Seen[Value] = nil
				return New
			end
			return Value
		end

		local GenData = setmetatable({
			Args = SwapNilInstances(self:CutCycles(Args)),
		}, {__index = Data})
		

		local ReturnValues = Data.ReturnValues
		if type(ReturnValues) == "table" then
			GenData.ReturnValues = SwapNilInstances(self:CutCycles(ReturnValues))
		else
			GenData.ReturnValues = false -- иначе __index отдаст сырой Data.ReturnValues
		end

		GenData.NeedsGetNil = NilIndex > 0

		--// Pre-render variables (уже с подставленными токенами)
		Variables:PrerenderVariables(self:CutCycles(Args), {"Instance"})


		--// Nil-parented remote: Cobalt-style GetNil lookup через getnilinstances
		local GetNilCode = nil
		local RemoteValue = Formatter:Format(Remote, {
			NoVariables = true
		})

		if IsNilParent then
			local DebugId = nil
			if Communication and Communication.GetDebugId then
				DebugId = Communication:GetDebugId(Remote)
			end
			if not DebugId then
				local Ok, Result = pcall(function()
					return Remote:GetDebugId()
				end)
				DebugId = Ok and Result or "0"
			end

			local Name = Hook:Index(Remote, "Name")
			Name = Name:gsub("\\", "\\\\"):gsub('"', '\\"')
			DebugId = tostring(DebugId):gsub("\\", "\\\\"):gsub('"', '\\"')

			RemoteValue = `GetNil("{Name}", "{DebugId}")`
		end

		--// [КЛЮЧЕВОЕ] GetNil нужен ВСЕГДА, когда есть хоть один нил-парент:
		--// у самого remote ИЛИ в аргументах/возвратах (условие — ИЛИ, не И)
		if IsNilParent or NilIndex > 0 then
			GetNilCode = [[local function GetNil(Name, DebugId)
	local OldIdentity = getthreadidentity()
	if typeof(setthreadidentity) == "function" then setthreadidentity(8) end
	local Result = nil
	for _, Object in getnilinstances() do
		if Object.Name == Name then
			local Ok, Id = pcall(function()
				return Object:GetDebugId()
			end)
			if Ok and Id == DebugId then
				Result = Object
				break
			end
		end
	end
	if OldIdentity then setthreadidentity(OldIdentity) end
	return Result
end

]]
		end

		--// Create remote variable
		local RemoteVariable = Variables:MakeVariable({
			Value = RemoteValue,
			Comment = `{ClassName} {IsNilParent and "| Remote parent is nil" or ""}`,
			Name = Formatter:MakeName(Remote),
			Lookup = Remote,
			Class = "Remote"
		})

		--// Generate call script
		local CallCode = self:MakeCallCode(ScriptType, {
			Variables = {
				["RemoteCall"] = function(Indent: number)
					return self:CallRemoteScript(GenData, {
						RemoteVariable = RemoteVariable,
						RemotePath = RemoteValue, -- ← ДОБАВИТЬ: путь к remote для чанка
						Indent = Indent,
						Module = Module
					})
				end,
				["Remote"] = RemoteVariable,
				["Method"] = Method,
				["Signal"] = `{RemoteVariable}.{Method}`
			},
			MetaMethod = MetaMethod
		})

		--// [КЛЮЧЕВОЕ] GetNil-код идёт ПЕРВЫМ: remote-переменная уже вызывает
		--// GetNil(...) в строке своего объявления — определение функции
		--// обязано быть ВЫШЕ строки вызова
		local Code = GetNilCode or ""
		Code ..= self:GetBase(Module)

		local FullCode = `{Code}\n{CallCode}`

		--// Токены в сгенерированном коде всегда в двойных кавычках (строковый
		--// литерал) — заменяем вместе с кавычками на вызов GetNil(...)
		for Token, Replacement in next, NilTokens do
			FullCode = FullCode:gsub('"' .. Token .. '"', Replacement)
			FullCode = FullCode:gsub(Token, Replacement) -- страховка
		end


		return FullCode
	end)
end

function Generation:ConnectionsTable(Signal: RBXScriptSignal): table
	local Connections = getconnections(Signal)
	local DataArray = {}

	for _, Connection in next, Connections do
		local Function = Connection.Function
		local Script = rawget(getfenv(Function), "script")

		--// Skip if self
		if Script == ThisScript then continue end

		--// Connection data
		local Data = {
			Function = Function,
			State = Connection.State,
			Script = Script
		}

		table.insert(DataArray, Data)
	end

	return DataArray
end

function Generation:TableScript(Module, Table: table): string
	--// Pre-render variables
	Module.Variables:PrerenderVariables(self:CutCycles(Table), {"Instance"})

	--// Parse arguments
	local ParsedTable = Module.Parser:ParseTableIntoString({
		Table = self:CutCycles(Table)
	})

	--// Generate script
	local Code, NoVariables = self:GetBase(Module)
	local Seperator = NoVariables and "" or "\n"
	Code ..= `{Seperator}return {ParsedTable}`

	return Code
end

function Generation:MakeTypesTable(Table: table): table
	local Types = {}

	for Key, Value in next, Table do
		local Type = typeof(Value)
		if Type == "table" then
			Type = self:MakeTypesTable(Value)
		end

		Types[Key] = Type
	end

	return Types
end

function Generation:ConnectionInfo(Remote: Instance, ClassData: table): table?
	local ReceiveMethods = ClassData.Receive
	if not ReceiveMethods then return end

	local Connections = {}
	for _, Method: string in next, ReceiveMethods do
		pcall(function() -- TODO: GETCALLBACKVALUE
			local Signal = Hook:Index(Remote, Method)
			Connections[Method] = self:ConnectionsTable(Signal)
		end)
	end

	return Connections
end

function Generation:AdvancedInfo(Module, Data: table): string
	--// Unpack remote data
	local Function = Data.CallingFunction
	local ClassData = Data.ClassData
	local Remote = Data.Remote
	local Args = Data.Args

	--// Advanced info table base
	local FunctionInfo = {
		["Caller"] = {
			["SourceScript"] = Data.SourceScript,
			["CallingScript"] = Data.CallingScript,
			["CallingFunction"] = Function
		},
		["Remote"] = {
			["Remote"] = Remote,
			["RemoteID"] = Data.Id,
			["Method"] = Data.Method,
			["Connections"] = self:ConnectionInfo(Remote, ClassData)
		},
		["Arguments"] = {
			["Length"] = #Args,
			["Types"] = self:MakeTypesTable(self:CutCycles(Args)),
		},
		["MetaMethod"] = Data.MetaMethod,
		["IsActor"] = Data.IsActor,
	}

	--// Some closures may not be lua
	if Function and islclosure(Function) then
		FunctionInfo["UpValues"] = debug.getupvalues(Function)
		FunctionInfo["Constants"] = debug.getconstants(Function)
	end

	--// Generate script
	return self:TableScript(Module, FunctionInfo)
end

function Generation:DumpLogs(Logs: table): string
	local BaseData
	local Parsed = {
		Remote = nil,
		Calls = {}
	}

	--// Create new parser instance
	local Module = Generation:NewParser()

	for _, Data in Logs do
		local Calls = Parsed.Calls
		local Table = {
			Args = self:CutCycles(Data.Args),
			Timestamp = Data.Timestamp,
			ReturnValues = self:CutCycles(Data.ReturnValues),
			Method = Data.Method,
			MetaMethod = Data.MetaMethod,
			CallingScript = Data.CallingScript,
		}

		--// Append
		table.insert(Calls, Table)

		--// Set BaseData
		if not BaseData then
			BaseData = Data
		end
	end

	--// Basedata merge
	Parsed.Remote = BaseData.Remote

	--// Compile and save
	local Output = self:TableScript(Module, Parsed)
	local FilePath = self:WriteDump(Output)

	return FilePath
end

return Generation
