## Items of missing mods in the game's own save files, found by their ext_resource paths.
## A save that names a missing item does not load, so Clean saves strips those items.

const _SAVE_CLASS_RE := '^\\[gd_resource [^\\]]*script_class="(\\w+)"'
const _EXT_PATH_RE := '(?m)^\\[ext_resource [^\\]]*path="([^"]+)"'
const _REF_RE := '(Ext|Sub)Resource\\("([^"]+)"\\)'
const _ARRAY_LINE_RE := '^(\\w+ = Array\\[[^\\]]*\\]\\()\\[(.*)\\](\\))$'

const _SLOTS_DIR := "user://MultiSaveSlots"
const _DISMISSED_SECTION := "save_item_warnings"  # mod_config.cfg: mod dir -> JSON array of the paths whose warning was dismissed

var _game_files := {}  # res:// paths in the game's pck, read on first use; empty if unreadable


# {path: text} of the game's own save files (the save classes in RTV_RESOURCE_SERIALIZED_SKIP): the live ones in user://, and, with a multi-slot mod
# (Multi Save Slots keeps each slot in user://MultiSaveSlots/slot<N>/ and copies the active one to user://), the other slots' too: they load the
# same way once that slot is picked. The active slot's own folder is a mirror of user:// and is skipped.
func _vanilla_saves() -> Dictionary:
	var saves := {}
	_collect_saves("user://", saves)
	var active := _active_slot()
	for slot: String in DirAccess.get_directories_at(_SLOTS_DIR):
		if slot != "slot" + str(active):
			_collect_saves(_SLOTS_DIR + "/" + slot + "/", saves)
	return saves


func _collect_saves(dir: String, into: Dictionary) -> void:
	for file: String in DirAccess.get_files_at(dir):
		var text := FileAccess.get_file_as_string(dir + file) if file.ends_with(".tres") else ""
		var save_class := RegEx.create_from_string(_SAVE_CLASS_RE).search(text)
		if save_class != null and RTV_RESOURCE_SERIALIZED_SKIP.has(save_class.get_string(1) + ".gd"):
			into[dir + file] = text


# The active slot number of Multi Save Slots, or 0 without it.
func _active_slot() -> int:
	var state := ConfigFile.new()
	return int(state.get_value("state", "active_slot", 0)) if state.load(_SLOTS_DIR + "/state.cfg") == OK else 0


# The name of a save to show: "Character.tres" for a live one, with the slot's name when a multi-slot mod is there ("Character.tres (slot "Ironman")").
func _save_label(path: String) -> String:
	var parts := path.trim_prefix("user://").split("/")
	var slot_dir := parts[1] if parts.size() == 3 and parts[0] == "MultiSaveSlots" else ("slot" + str(_active_slot()) if _active_slot() > 0 else "")
	if slot_dir == "":
		return parts[-1]
	var meta := ConfigFile.new()
	var shown := str(meta.get_value("meta", "display_name", slot_dir.trim_prefix("slot"))) if meta.load(_SLOTS_DIR + "/" + slot_dir + "/_meta.cfg") == OK else slot_dir.trim_prefix("slot")
	return '%s (slot %s%s)' % [parts[-1], shown, ", not the active one" if parts.size() == 3 else ", active"]


# What the saves hold that neither the game nor an enabled mod ships, in two groups:
#   "gone": {save path: [res:// paths]}: the mod the path belongs to is not there at all (no enabled mod ships a file under res://mods/<dir>/), or
#           the path is not under a mod's folder. These gate Clean saves.
#   "unverified": {mod dir: {path: [saves that name it]}}: the mod IS there but does not ship this file (a resource it makes at run time, or a file a new version dropped).
#           Never stripped; only warned about, and the warning can be dismissed (see _unverified_to_warn).
# A mod disabled in the launcher is still mounted this session, so only the game's own file list can tell it apart.
func _scan_saves() -> Dictionary:
	var gone := {}
	var unverified := {}
	var shipped := {}
	var mod_dirs := {}
	var enabled_read := false
	var saves := _vanilla_saves()
	for path: String in saves:
		var missing := []
		for p in _save_item_paths(saves[path]):
			if not p.begins_with("res://") or _is_game_file(p):
				continue
			if not enabled_read:
				enabled_read = true
				shipped = _paths_of_enabled_mods()
				for shipped_path: String in shipped:
					var shipped_dir := _mod_dir_of(shipped_path)
					if shipped_dir != "":
						mod_dirs[shipped_dir] = true
			if shipped.has(p):
				continue
			var dir := _mod_dir_of(p)
			if dir != "" and mod_dirs.has(dir):
				if not unverified.has(dir):
					unverified[dir] = {}
				if not unverified[dir].has(p):
					unverified[dir][p] = []
				unverified[dir][p].append(path)
			else:
				missing.append(p)
		if not missing.is_empty():
			gone[path] = missing
	return {"gone": gone, "unverified": unverified}


func _missing_items_in_saves() -> Dictionary:
	return _scan_saves()["gone"]


# <dir> of res://mods/<dir>/...; "" for any other path.
func _mod_dir_of(path: String) -> String:
	var parts := path.trim_prefix("res://").split("/")
	return parts[1] if parts[0] == "mods" and parts.size() > 2 else ""


func _is_game_file(path: String) -> bool:
	if _game_files.is_empty():
		for entry in _parse_pck_file_list(_locate_game_pck()):
			# The pck lists resources as <name>.remap, imported assets as <name>.import and compiled scripts as .gdc.
			var file := ("res://" + entry.trim_prefix("res://").trim_prefix("/")).trim_suffix(".remap").trim_suffix(".import")
			if file.ends_with(".gdc"):
				file = file.trim_suffix(".gdc") + ".gd"
			_game_files[file] = true
	return _game_files.has(path) if not _game_files.is_empty() else ResourceLoader.exists(path)


# {save path: [paths]} of the items in `mod_paths` (what one mod ships) that the saves hold.
func _items_in_saves(mod_paths: Dictionary) -> Dictionary:
	var found := {}
	var saves := _vanilla_saves()
	for path: String in saves:
		var held := _save_item_paths(saves[path]).filter(func(p: String) -> bool: return mod_paths.has(p))
		if not held.is_empty():
			found[path] = held
	return found


func _save_item_paths(text: String) -> Array[String]:
	var paths: Array[String] = []
	for m in RegEx.create_from_string(_EXT_PATH_RE).search_all(text):
		paths.append(m.get_string(1))
	return paths


func _paths_of_enabled_mods() -> Dictionary:
	var paths := {}
	for entry in _ui_mod_entries:
		if entry["enabled"]:
			paths.merge(_entry_paths(entry))
	return paths


# Every res:// path the mod ships. An imported asset ships as <file>.import plus the imported copy, not the source file (a mod's PNG
# icon is only <name>.png.import in its archive), yet the game and the saves name the source path: both count.
func _entry_paths(entry: Dictionary) -> Dictionary:
	var paths := _raw_entry_paths(entry)
	for file: String in paths.keys():
		if file.ends_with(".import") or file.ends_with(".remap"):
			paths[file.get_basename()] = true
	return paths


func _raw_entry_paths(entry: Dictionary) -> Dictionary:
	var paths := {}
	if entry["ext"] == "folder":
		_list_files(entry["full_path"], "res://", paths)
	elif entry["ext"] == "pck":
		for p in _parse_pck_file_list(entry["full_path"]):
			paths[p if p.begins_with("res://") else "res://" + p.trim_prefix("/")] = true
	else:
		paths = read_mod_config(entry["full_path"])["files"]
	return paths


func _list_files(disk_dir: String, res_dir: String, out: Dictionary) -> void:
	var dir := DirAccess.open(disk_dir)
	if dir == null:
		return
	for sub in dir.get_directories():
		_list_files(disk_dir.path_join(sub), res_dir + sub + "/", out)
	for file in dir.get_files():
		out[res_dir + file] = true


# The save text without the items at `gone`; "" when a reference to one is not of a shape handled.
# Removed: their ext_resource lines, the SlotData that holds one as itemData, and every array entry naming them.
func _strip_gone_items(text: String, gone: Array) -> String:
	var lines := text.split("\n")
	var gone_ids := {}
	var dead_slots := {}
	var slot_id := ""
	for line in lines:
		if line.begins_with("[ext_resource ") and gone.has(_attr(line, "path")):
			gone_ids[_attr(line, "id")] = true
		elif line.begins_with("["):
			slot_id = _attr(line, "id") if line.begins_with("[sub_resource ") else ""
		elif slot_id != "" and line.begins_with("itemData = ExtResource(") and gone_ids.has(line.get_slice('"', 1)):
			dead_slots[slot_id] = true

	var ref_re := RegEx.create_from_string(_REF_RE)
	var array_re := RegEx.create_from_string(_ARRAY_LINE_RE)
	var out := PackedStringArray()
	var in_dead_slot := false
	for line in lines:
		if line.begins_with("["):
			in_dead_slot = line.begins_with("[sub_resource ") and dead_slots.has(_attr(line, "id"))
			if line.begins_with("[ext_resource ") and gone_ids.has(_attr(line, "id")):
				continue
		elif not in_dead_slot:
			var array := array_re.search(line)
			if array != null:
				var kept := []
				for item in array.get_string(2).split(", ", false):
					if not _is_removed(item, ref_re, gone_ids, dead_slots):
						kept.append(item)
				line = array.get_string(1) + "[" + ", ".join(kept) + "]" + array.get_string(3)
			if _is_removed(line, ref_re, gone_ids, dead_slots):
				return ""
		if not in_dead_slot:
			out.append(line)
	return "\n".join(out)


# Whether the text names a removed ext_resource or a removed SlotData.
func _is_removed(text: String, ref_re: RegEx, gone_ids: Dictionary, dead_slots: Dictionary) -> bool:
	for ref in ref_re.search_all(text):
		if (dead_slots if ref.get_string(1) == "Sub" else gone_ids).has(ref.get_string(2)):
			return true
	return false


# The value of key="..." in a resource header line.
func _attr(line: String, key: String) -> String:
	return line.get_slice(key + '="', 1).get_slice('"', 0)


# Cleans each scanned save after copying it to <name>.pre_clean_<unix time>. Returns the files cleaned.
func _clean_saves(scan: Dictionary) -> int:
	var cleaned := 0
	var stamp := str(int(Time.get_unix_time_from_system()))
	for path: String in scan:
		var clean := _strip_gone_items(FileAccess.get_file_as_string(path), scan[path])
		if clean == "":
			_log_warning("[Saves] " + path.get_file() + " has references that cannot be removed; left as is")
			continue
		DirAccess.copy_absolute(path, path + ".pre_clean_" + stamp)
		if not _static_write_cfg_atomic(path, clean):
			_log_warning("[Saves] could not write " + path.get_file() + ": " + _static_cfg_write_error)
			continue
		_log_info("[Saves] removed %d missing item path(s) from %s" % [scan[path].size(), path.get_file()])
		cleaned += 1
	return cleaned


# {mod name: {paths: [...], saves: [labels]}} for the UI: which mod, which files, and in which saves.
func _gone_by_mod(scan: Dictionary) -> Dictionary:
	var by_mod := {}
	for save: String in scan:
		for p: String in scan[save]:
			var name := _mod_dir_of(p) if _mod_dir_of(p) != "" else p.get_file()
			if not by_mod.has(name):
				by_mod[name] = {"paths": [], "saves": []}
			by_mod[name]["paths"].append(p)
			if not by_mod[name]["saves"].has(_save_label(save)):
				by_mod[name]["saves"].append(_save_label(save))
	return by_mod


# res://mods/<name>/... gives <name>; any other path gives its file name.
func _mod_names(scan: Dictionary) -> PackedStringArray:
	var names := {}
	for paths: Array in scan.values():
		for p: String in paths:
			var parts := p.trim_prefix("res://").split("/")
			names[parts[1] if parts[0] == "mods" and parts.size() > 2 else p.get_file()] = true
	var list := PackedStringArray(names.keys())
	list.sort()
	return list


func _confirm_clean_saves(scan: Dictionary) -> bool:
	var d := ConfirmationDialog.new()
	d.title = "Clean saves"
	d.ok_button_text = "Clean"
	var labels := []
	for save: String in scan:
		labels.append(_save_label(save))
	d.dialog_text = "Remove the items of %s from %d save file(s)?\n\n%s\n\nThis cannot be undone. Each file is copied to <name>.pre_clean_<time> first, but the game never restores from that copy." % [
			", ".join(_mod_names(scan)), scan.size(), "\n".join(labels)]
	_attach_ui_dialog(d)
	style_dialog_danger_button(d.get_ok_button())
	return await _await_dialog_choice(d)


# After removing missing mods: offers to clean the saves that still hold their items.
func _offer_clean_saves() -> void:
	var scan := _missing_items_in_saves()
	if not scan.is_empty() and await _confirm_clean_saves(scan):
		_clean_saves(scan)


# {mod dir: {paths, saves: labels}} of the unverified items to warn about: those of a mod with a path its dismissed snapshot does not hold. A dismissal is a
# snapshot of what was unverified then, per mod, so an update that ships the file (the path leaves the set) or one more path going missing
# (it is not in the snapshot) brings the warning back; a snapshot is trimmed to the paths still unverified, so one that was fixed and breaks
# again warns again.
func _unverified_to_warn(unverified: Dictionary) -> Dictionary:
	var snapshots := _dismissed_snapshots()
	var warn := {}
	var trimmed := false
	for dir: String in unverified:
		var now: Dictionary = unverified[dir]
		var known: Dictionary = snapshots.get(dir, {})
		if now.keys().any(func(p: String) -> bool: return not known.has(p)):
			var paths: Array = now.keys()
			paths.sort()
			var saves := {}
			for p: String in paths:
				for save: String in now[p]:
					saves[_save_label(save)] = true
			warn[dir] = {"paths": paths, "saves": saves.keys()}
	for dir: String in snapshots.keys():
		var now: Dictionary = unverified.get(dir, {})
		var kept := {}
		for p: String in snapshots[dir]:
			if now.has(p):
				kept[p] = true
		if kept.size() != (snapshots[dir] as Dictionary).size():
			trimmed = true
			if kept.is_empty():
				snapshots.erase(dir)
			else:
				snapshots[dir] = kept
	if trimmed:
		_write_dismissed_snapshots(snapshots)
	return warn


func _dismiss_unverified(dir: String, paths: Array) -> void:
	var snapshots := _dismissed_snapshots()
	var kept := {}
	for p in paths:
		kept[p] = true
	snapshots[dir] = kept
	_write_dismissed_snapshots(snapshots)


# {mod dir: {path: true}}
func _dismissed_snapshots() -> Dictionary:
	var out := {}
	var cfg := ConfigFile.new()
	if _ui_cfg_load(cfg) != OK or not cfg.has_section(_DISMISSED_SECTION):
		return out
	for dir: String in cfg.get_section_keys(_DISMISSED_SECTION):
		var parsed: Variant = JSON.parse_string(str(cfg.get_value(_DISMISSED_SECTION, dir)))
		if parsed is Array:
			var paths := {}
			for p in parsed:
				paths[str(p)] = true
			out[dir] = paths
	return out


func _write_dismissed_snapshots(snapshots: Dictionary) -> void:
	var cfg := ConfigFile.new()
	if _mod_sources_write_blocked(_ui_cfg_load(cfg), "the dismissed save warnings"):
		return
	if cfg.has_section(_DISMISSED_SECTION):
		cfg.erase_section(_DISMISSED_SECTION)
	for dir: String in snapshots:
		var paths: Array = (snapshots[dir] as Dictionary).keys()
		paths.sort()
		cfg.set_value(_DISMISSED_SECTION, dir, JSON.stringify(paths))
	_persist_ui_cfg(cfg)
