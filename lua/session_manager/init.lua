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
