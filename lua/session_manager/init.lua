-- lua/session_manager/init.lua
-- Główny moduł zarządzania sesjami Neovim z obsługą shada i markerów
local utils = require("session_manager.utils")

local M = {}
M.current_session = nil

-- Domyślne opcje kompatybilne z Linux / Windows / macOS
local default_opts = {
	base_dir = utils.join_path(vim.fn.stdpath("data"), "sessions"),
	extra_dirs = {
		utils.join_path(vim.fn.stdpath("data"), "auto-sessions"),
		utils.join_path(vim.fn.stdpath("data"), "persisted"),
	},
	help_mode = "notify", -- "notify" | "float" | "preview"
	default_keymaps = true, -- rejestruje domyślny skrót <leader>o do otwierania listy sesji
	scan_nvim_cfg_sessions = true, -- przeszukuje wszystkie profile w nvim_cfg/*/sessions
}

M.options = vim.deepcopy(default_opts)

--- Zwraca ścieżkę bazową dla danej sesji (bez rozszerzenia)
--- Jeśli sesja już istnieje w którymś z katalogów w M.search_dirs (np. w extra_dirs),
--- funkcja zwraca jej oryginalną lokalizację, zapobiegając powstawaniu duplikatów.
--- @param name string|table
--- @return string
local function get_session_base_path(name)
	if type(name) == "table" then
		if name.path and name.path ~= "" then
			return name.path:gsub("%.mks$", "")
		end
		name = name.filename or name.name or name.value
	end

	local clean_name = tostring(name or "")

	-- Sprawdź czy sesja już istnieje w znanych katalogach wyszukiwania
	if M.search_dirs then
		for _, dir in ipairs(M.search_dirs) do
			local test_file = utils.join_path(dir, clean_name .. ".mks")
			if vim.fn.filereadable(test_file) == 1 then
				return utils.join_path(dir, clean_name)
			end
		end
	end

	-- W przeciwnym razie użyj katalogu bazowego (base_dir)
	local session_dir = utils.normalize_path(M.options.base_dir)
	vim.fn.mkdir(session_dir, "p")

	return utils.join_path(session_dir, clean_name)
end

--- Zwraca pełną ścieżkę do pliku z małymi markerami dla danej sesji (.marks.json)
--- Zapisuje markery w podfolderze 'marks' w katalogu, w którym znajduje się sesja.
--- @param session_name string
--- @return string
local function get_marks_file(session)
	local base_path = get_session_base_path(session)
	local dir = vim.fn.fnamemodify(base_path, ":h")
	local name = vim.fn.fnamemodify(base_path, ":t")

	local marks_dir = utils.join_path(dir, "marks")
	vim.fn.mkdir(marks_dir, "p")

	return utils.join_path(marks_dir, name .. ".marks.json")
end

--- Zwraca ścieżkę do starszego pliku markerów (.marks.lua) dla zachowania kompatybilności
--- @param session_name string
--- @return string
local function get_legacy_marks_file(session)
	local base_path = get_session_base_path(session)
	return base_path .. ".marks.lua"
end

--- Zapisuje małe markery (a-z) dla WSZYSTKICH załadowanych buforów
--- @param session_name string
function M.save_small_marks(session_name)
	if not session_name or session_name == "" then
		return
	end

	local file = get_marks_file(session_name)
	local all_marks = {}

	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
			local buf_name = vim.api.nvim_buf_get_name(bufnr)
			if buf_name ~= "" and vim.bo[bufnr].buflisted then
				local buf_marks = {}
				for c = string.byte("a"), string.byte("z") do
					local m = string.char(c)
					local pos = vim.api.nvim_buf_get_mark(bufnr, m)
					if pos and pos[1] > 0 then
						buf_marks[m] = { pos[1], pos[2] }
					end
				end
				if next(buf_marks) ~= nil then
					local norm_buf_name = utils.normalize_path(buf_name)
					all_marks[norm_buf_name] = buf_marks
				end
			end
		end
	end

	utils.write_json_file(file, all_marks)
end

--- Przywraca małe markery dla wszystkich otwartych buforów (obsługuje JSON oraz wstecznie .marks.lua)
--- @param session_name string
function M.restore_small_marks(session)
	if not session or session == "" then
		return
	end

	local session_name = type(session) == "table" and session.name or session
	local file = get_marks_file(session)
	local all_marks = utils.read_json_file(file)

	-- Sprawdź również alternatywną lokalizację w base_dir/marks jeśli sesja była w extra_dirs
	if not all_marks then
		local fallback_marks_file = utils.join_path(M.options.base_dir, "marks", session_name .. ".marks.json")
		all_marks = utils.read_json_file(fallback_marks_file)
	end

	-- Kompatybilność wsteczna ze starym formatem .marks.lua
	if not all_marks then
		local legacy_file = get_legacy_marks_file(session)
		if vim.fn.filereadable(legacy_file) == 1 then
			local ok, data = pcall(dofile, legacy_file)
			if ok and type(data) == "table" then
				all_marks = data
			end
		end
	end

	if not all_marks then
		return
	end

	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
			local raw_buf_name = vim.api.nvim_buf_get_name(bufnr)
			local norm_buf_name = utils.normalize_path(raw_buf_name)
			local marks = all_marks[norm_buf_name] or all_marks[raw_buf_name]
			if marks then
				for mark_char, pos in pairs(marks) do
					pcall(vim.api.nvim_buf_set_mark, bufnr, mark_char, pos[1], pos[2], {})
				end
			end
		end
	end
end

--- Pobiera listę sesji utworzonych przez plugin persisted.nvim
--- @return table
local function get_persisted_sessions()
	local persisted_dir = utils.join_path(vim.fn.stdpath("data"), "persisted")
	local sessions = {}

	if vim.fn.isdirectory(persisted_dir) == 0 then
		return sessions
	end

	local glob_pattern = utils.join_path(persisted_dir, "*.vim"):gsub("\\", "/")
	local session_files = vim.fn.glob(glob_pattern, 1, 1)

	for _, file_path in ipairs(session_files) do
		local name = vim.fn.fnamemodify(file_path, ":t:r")
		if name:match("@@") then
			local parts = vim.split(name, "@@")
			table.remove(parts, 1) -- usuń pierwszy pusty element

			local branch = nil
			if #parts > 0 and not parts[#parts]:match("[/\\]") then
				branch = table.remove(parts)
			end

			local path = table.concat(parts, "/")
			local display_name = branch and string.format("%s (%s)", path, branch) or path

			table.insert(sessions, {
				name = display_name,
				path = utils.normalize_path(file_path),
				is_persisted = true,
				modified_time = vim.fn.getftime(file_path),
				modified = os.date("%Y-%m-%d %H:%M", vim.fn.getftime(file_path)),
				display = string.format("%-25s [persisted]", display_name),
			})
		end
	end

	return sessions
end

--- Pobiera wszystkie dostępne sesje ze wszystkich skonfigurowanych katalogów (base_dir + extra_dirs)
--- @return table
function M.get_all_sessions()
	local session_paths = {}
	local sessions_data = {}

	local search_dirs = M.search_dirs or { M.options.base_dir }

	for _, dir in ipairs(search_dirs) do
		local norm_dir = utils.normalize_path(dir)
		if vim.fn.isdirectory(norm_dir) == 1 then
			local session_files = vim.fn.globpath(norm_dir, "*.mks", false, true)

			for _, file_path in ipairs(session_files) do
				local norm_file = utils.normalize_path(file_path)

				if not session_paths[norm_file] then
					session_paths[norm_file] = true

					local file_name = vim.fn.fnamemodify(norm_file, ":t")
					local session_name = file_name:gsub("%.mks$", "")

					local timestamp = vim.fn.getftime(norm_file)
					local formatted_date = os.date("%Y-%m-%d %H:%M", timestamp)
					local dir_name = vim.fn.fnamemodify(norm_dir, ":t")
					local parent_name = vim.fn.fnamemodify(norm_dir, ":h:t")
					local dir_label = (dir_name == "sessions" and parent_name ~= "")
							and (parent_name .. "/" .. dir_name)
						or dir_name

					table.insert(sessions_data, {
						name = session_name,
						path = norm_file,
						dir = norm_dir,
						is_persisted = false,
						modified_time = timestamp,
						modified = formatted_date,
						display = string.format("%-20s %-16s (%s)", session_name, formatted_date, dir_label),
					})
				end
			end
		end
	end

	-- Dodanie unikalnych sesji z persisted.nvim
	for _, ps in ipairs(get_persisted_sessions()) do
		if not session_paths[ps.path] then
			session_paths[ps.path] = true
			table.insert(sessions_data, ps)
		end
	end

	return sessions_data
end

--- Obsługa niezapisanych buforów przed zamknięciem sesji
--- @return boolean
local function save_modified_buffers()
	local modified_buffers = {}
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
			if vim.bo[bufnr].modified and vim.bo[bufnr].buflisted then
				local fname = vim.api.nvim_buf_get_name(bufnr)
				table.insert(modified_buffers, {
					bufnr = bufnr,
					fname = fname,
					display_name = fname ~= "" and vim.fn.fnamemodify(fname, ":~:.") or "[Brak nazwy]",
				})
			end
		end
	end

	if #modified_buffers == 0 then
		return true
	end

	local choices = "&Zapisz wszystko\n&Pytaj o każdy\n&Odrzuć zmiany\n&Anuluj"
	local choice = vim.fn.confirm(
		string.format("⚠️  Masz %d niezapisanych buforów. Co chcesz zrobić?", #modified_buffers),
		choices,
		1
	)

	if choice == 0 or choice == 4 then -- Anuluj / Esc
		vim.notify("❌ Przywracanie sesji przerwane.", vim.log.levels.WARN)
		return false
	elseif choice == 3 then -- Odrzuć zmiany
		for _, b in ipairs(modified_buffers) do
			vim.bo[b.bufnr].modified = false
		end
		vim.notify("🗑️  Niezapisane zmiany zostały odrzucone.", vim.log.levels.INFO)
		return true
	elseif choice == 1 then -- Zapisz wszystko
		local ok, err = pcall(vim.cmd, "silent! wall")
		if not ok then
			vim.notify("❌ Błąd zapisu buforów: " .. tostring(err), vim.log.levels.ERROR)
			return false
		end
		vim.notify("✅ Wszystkie zmodyfikowane bufory zapisane.", vim.log.levels.INFO)
		return true
	else -- Pytaj o każdy bufor
		for _, b in ipairs(modified_buffers) do
			vim.api.nvim_set_current_buf(b.bufnr)
			vim.cmd("redraw")
			local ans = vim.fn.confirm(string.format("Zapisać bufor [%s]?", b.display_name), "&Tak\n&Nie\n&Anuluj", 1)
			if ans == 0 or ans == 3 then
				vim.notify("❌ Przywracanie sesji przerwane.", vim.log.levels.WARN)
				return false
			elseif ans == 1 then
				if b.fname == "" then
					vim.notify(
						"⚠️  Bufor nie ma nazwy pliku. Zapisz go ręcznie (:w <ścieżka>).",
						vim.log.levels.ERROR
					)
					return false
				end
				vim.cmd("silent! write " .. utils.escape(b.fname))
			end
		end
		return true
	end
end

--- Zapisuje bieżącą sesję, shada i markery
--- @param name string
function M.save(name)
	assert(name and name ~= "", "Nazwa sesji jest wymagana!")

	local base_path = get_session_base_path(name)
	local session_file = base_path .. ".mks"
	local shada_file = base_path .. ".shada"

	-- Bezpieczne wykonanie komend z escapowaniem ścieżek
	vim.cmd("mksession! " .. utils.escape(session_file))
	vim.cmd("wshada! " .. utils.escape(shada_file))
	M.save_small_marks({
		name = tostring(name),
		path = session_file,
	})

	-- Na Linuksie zabezpieczamy plik shada
	if not utils.is_win then
		pcall(vim.uv.fs_chmod, shada_file, 384)
	end

	M.current_session = name
	vim.opt.title = true
	vim.opt.titlestring = "Nvim: " .. tostring(name)

	vim.notify("✅ Sesja zapisana: " .. name, vim.log.levels.INFO)
end

--- Przywraca wskazaną sesję (ze standardowego katalogu lub z extra_dirs)
--- @param session_or_name string|table
function M.restore(session_or_name)
	if not save_modified_buffers() then
		return
	end

	local session_file = nil
	local shada_file = nil
	local session_name = nil

	if type(session_or_name) == "table" then
		session_name = session_or_name.name or session_or_name.value
		session_file = session_or_name.path
		if not session_name or not session_file then
			vim.notify("Nieprawidłowe dane sesji do przywrócenia.", vim.log.levels.ERROR)
			return
		end
		if session_file and not session_or_name.is_persisted then
			shada_file = session_file:gsub("%.mks$", ".shada")
		end
	else
		session_name = tostring(session_or_name)
		local base_path = get_session_base_path(session_name)
		session_file = base_path .. ".mks"
		shada_file = base_path .. ".shada"

		-- Jeśli plik nie istnieje bezpośrednio, sprawdź czy jest w innych katalogach sesji
		if vim.fn.filereadable(session_file) == 0 then
			for _, s in ipairs(M.get_all_sessions()) do
				if s.name == session_name then
					session_file = s.path
					if not s.is_persisted then
						shada_file = session_file:gsub("%.mks$", ".shada")
					else
						shada_file = nil
					end
					break
				end
			end
		end
	end

	if session_file and vim.fn.filereadable(session_file) == 1 then
		M.current_session = session_name
		vim.opt.title = true
		vim.opt.titlestring = "Nvim: " .. session_name

		-- Zamykamy okna pływające
		utils.close_all_floating_windows()

		-- Czyste wyczyszczenie wszystkich starych buforów przed załadowaniem sesji
		vim.cmd("silent! %bdelete!")

		-- Wczytanie shada przed plikiem sesji
		if shada_file and vim.fn.filereadable(shada_file) == 1 then
			vim.cmd("silent! rshada! " .. utils.escape(shada_file))
		end

		-- Wczytanie pliku sesji (silent! zapobiega hit-enter prompt)
		vim.cmd("silent! source " .. utils.escape(session_file))

		-- Przywrócenie małych markerów
		if not (type(session_or_name) == "table" and session_or_name.is_persisted) then
			M.restore_small_marks({
				name = session_name,
				path = session_file,
			})
		end

		vim.notify("✅ Sesja przywrócona: " .. session_name, vim.log.levels.INFO)
	else
		vim.notify(
			"❌ Nie znaleziono pliku sesji: " .. tostring(session_file or session_or_name),
			vim.log.levels.ERROR
		)
	end
end

--- Usuwa sesję i wszystkie powiązane z nią pliki (.mks, .shada, .marks.json, .marks.lua)
--- @param session table|string
function M.delete_session(session)
	-- Keep compatibility with callers that pass only a session name.
	if type(session) == "string" then
		local requested_name = session
		for _, item in ipairs(M.get_all_sessions()) do
			if item.name == requested_name then
				session = item
				break
			end
		end

		if type(session) == "string" then
			local base_path = get_session_base_path(session)
			session = {
				name = requested_name,
				path = base_path .. ".mks",
				is_persisted = false,
			}
		end
	end

	if type(session) ~= "table" or not session.path or not session.name then
		vim.notify("Nieprawidłowe dane sesji.", vim.log.levels.ERROR)
		return false
	end

	local session_path = utils.normalize_path(session.path)
	local session_name = session.name

	-- persisted.nvim sessions are standalone .vim files.
	if session.is_persisted then
		if vim.fn.filereadable(session_path) == 1 then
			local ok, err = os.remove(session_path)
			if not ok then
				vim.notify("Nie udało się usunąć sesji: " .. tostring(err), vim.log.levels.ERROR)
				return false
			end
		end

		if M.current_session == session_name then
			M.current_session = nil
			vim.opt.titlestring = ""
		end

		vim.notify("Usunięto sesję persisted: " .. tostring(session_name), vim.log.levels.INFO)
		return true
	end

	local base_path = session_path:gsub("%.mks$", "")
	local session_dir = vim.fn.fnamemodify(base_path, ":h")
	local base_name = vim.fn.fnamemodify(base_path, ":t")
	local marks_dir = utils.join_path(session_dir, "marks")

	-- Match the actual file names used by get_marks_file() and get_legacy_marks_file().
	local files = {
		session_path,
		base_path .. ".shada",
		utils.join_path(marks_dir, base_name .. ".marks.json"),
		base_path .. ".marks.lua",
	}

	for _, file in ipairs(files) do
		if vim.fn.filereadable(file) == 1 then
			local ok, err = os.remove(file)
			if not ok then
				vim.notify("Nie udało się usunąć pliku: " .. file .. "\n" .. tostring(err), vim.log.levels.ERROR)
				return false
			end
		end
	end

	if M.current_session == session_name then
		M.current_session = nil
		vim.opt.titlestring = ""
	end

	vim.notify("Usunięto sesję: " .. tostring(session_name), vim.log.levels.INFO)
	return true
end

--- Zmienia nazwę sesji
--- @param old_name string
--- @param new_name string
--- @return boolean, string
function M.rename_session(old_session, new_name)
	assert(old_session and new_name and new_name ~= "", "Wymagana jest stara i nowa nazwa!")

	local old_name = type(old_session) == "table" and (old_session.name or old_session.value) or tostring(old_session)
	local old_base = get_session_base_path(old_session)
	local old_mks = old_base .. ".mks"

	if vim.fn.filereadable(old_mks) == 0 then
		return false, "Sesja '" .. tostring(old_name) .. "' nie istnieje."
	end

	-- Keep the renamed session in its original profile/directory.
	local dir = vim.fn.fnamemodify(old_base, ":h")
	local new_base = utils.join_path(dir, new_name)
	local new_mks = new_base .. ".mks"

	if vim.fn.filereadable(new_mks) == 1 then
		return false, "Sesja '" .. new_name .. "' już istnieje."
	end

	local function try_rename(old_path, new_path)
		if vim.fn.filereadable(old_path) == 1 then
			local ok, err = os.rename(old_path, new_path)
			if not ok then
				return false, "Błąd zmiany nazwy " .. old_path .. ": " .. tostring(err)
			end
		end
		return true, nil
	end

	local ok, err = try_rename(old_mks, new_mks)
	if not ok then
		return false, err
	end

	ok, err = try_rename(old_base .. ".shada", new_base .. ".shada")
	if not ok then
		return false, err
	end

	local old_marks_dir = utils.join_path(dir, "marks")
	local old_marks = utils.join_path(old_marks_dir, vim.fn.fnamemodify(old_base, ":t") .. ".marks.json")
	local new_marks = utils.join_path(old_marks_dir, new_name .. ".marks.json")
	ok, err = try_rename(old_marks, new_marks)
	if not ok then
		return false, err
	end

	ok, err = try_rename(old_base .. ".marks.lua", new_base .. ".marks.lua")
	if not ok then
		return false, err
	end

	if M.current_session == old_name then
		M.current_session = new_name
		vim.opt.titlestring = "Nvim: " .. new_name
	end

	return true, "Sesja '" .. tostring(old_name) .. "' została zmieniona na '" .. new_name .. "'."
end

--- Skanuje wszystkie katalogi `nvim_cfg/*/sessions` i dodaje je do listy wyszukiwania
--- @param seen table
--- @param search_dirs table

local function add_nvim_cfg_session_dirs(seen, search_dirs)
	local roots = {}

	-- Detect nvim_cfg from the active profile.
	local config_dir = utils.normalize_path(vim.fn.stdpath("config"))
	local config_parent = utils.normalize_path(vim.fn.fnamemodify(config_dir, ":h"))

	if vim.fn.fnamemodify(config_parent, ":t") == "nvim_cfg" then
		table.insert(roots, config_parent)
	end

	-- Linux fallback.
	local linux_root = utils.join_path(vim.fn.expand("~/.local/share"), "nvim_cfg")

	if vim.fn.isdirectory(linux_root) == 1 and not vim.tbl_contains(roots, linux_root) then
		table.insert(roots, linux_root)
	end

	for _, root in ipairs(roots) do
		if vim.fn.isdirectory(root) == 1 then
			-- Support profile-data and legacy profile layouts.
			local patterns = {
				utils.join_path(root, "*-data", "sessions"),
				utils.join_path(root, "*", "sessions"),
			}

			for _, pattern in ipairs(patterns) do
				local found_dirs = vim.fn.glob(pattern, false, true)

				for _, dir in ipairs(found_dirs) do
					local normalized = utils.normalize_path(dir)

					if normalized ~= "" and vim.fn.isdirectory(normalized) == 1 and not seen[normalized] then
						seen[normalized] = true
						table.insert(search_dirs, normalized)
					end
				end
			end
		end
	end
end --- Inicjalizacja pluginu (setup)
--- @param opts table|nil
function M.setup(opts)
	M.options = vim.tbl_deep_extend("force", {}, default_opts, opts or {})

	-- Normalizacja ścieżki base_dir
	M.options.base_dir = utils.normalize_path(M.options.base_dir)

	-- Przygotowanie katalogu bazowego
	vim.fn.mkdir(M.options.base_dir, "p")

	-- Przygotowanie katalogów wyszukiwania (unikalne)
	local seen = { [M.options.base_dir] = true }
	M.search_dirs = { M.options.base_dir }

	if M.options.extra_dirs and type(M.options.extra_dirs) == "table" then
		for _, raw_dir in ipairs(M.options.extra_dirs) do
			local norm = utils.normalize_path(raw_dir)

			-- Sprawdź alternatywną ścieżkę jeśli zaczyna się od "share/" i nie istnieje lokalnie
			if norm ~= "" and vim.fn.isdirectory(norm) == 0 and norm:match("^share/") then
				local candidate = utils.join_path(vim.fn.expand("~/.local"), norm)
				if vim.fn.isdirectory(candidate) == 1 then
					norm = candidate
				end
			end

			-- Dodaj jeśli katalog istnieje na dysku
			if norm ~= "" and vim.fn.isdirectory(norm) == 1 and not seen[norm] then
				seen[norm] = true
				table.insert(M.search_dirs, norm)
			end
		end
	end

	-- Przeszukaj wszystkie profile w nvim_cfg/*/sessions
	if M.options.scan_nvim_cfg_sessions then
		add_nvim_cfg_session_dirs(seen, M.search_dirs)
	end

	-- Rejestracja komend
	require("session_manager.commands")

	-- Domyślny skrót do otwierania listy sesji
	if M.options.default_keymaps then
		vim.keymap.set("n", "<leader>o", "<cmd>Smgr list<CR>", {
			desc = "Session Manager: List sessions",
			silent = true,
		})
	end
end

return M
