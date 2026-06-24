class_name MimiCelManager
extends Node

const MIMICEL_DATA := "mimicel_data"

var id_a: int = -1
var id_b: int = -1

var marker_option: MarkerMenuOption
var mimic_option: MimicMenuOption
var marker_cels: MarkerCels

@onready var extension_api: Node  ## A variable for easy reference to the Api

class MarkerMenuOption:
	signal marker_toggled(marker: RefCounted)

	var _manager: MimiCelManager

	func _init(manager: MimiCelManager) -> void:
		_manager = manager

	func menu_item_clicked():
		var project = _manager.extension_api.project.current_project
		if project:
			var marker_cels: MarkerCels = _manager.update_get_marker_data()
			var current_cel = _manager.extension_api.project.get_current_cel()
			var marked_cel := _manager.get_cel_marker(current_cel)
			var undo_redo: UndoRedo = project.undo_redo
			undo_redo.create_action("Create Mark")
			undo_redo.add_do_method(_manager.manage_update_signals.bind(true))
			undo_redo.add_undo_method(_manager.manage_update_signals.bind(true))
			undo_redo.add_undo_method(marker_cels.toggle_mark_cel.bind(current_cel))
			if marked_cel in marker_cels.marks:  # Cel is being Unmarked during redo
				for mimic in marker_cels.mimics.get_or_add(marked_cel, []).duplicate():
					undo_redo.add_undo_method(marker_cels.toggle_mimmic.bind(mimic, marked_cel))
			if marker_cels.is_mimic_cel(current_cel):
				# Reparent it
				undo_redo.add_do_method(marker_cels.toggle_mimmic.bind(current_cel))
				undo_redo.add_undo_method(
					marker_cels.toggle_mimmic.bind(
						current_cel, _manager.get_cel_marker(current_cel)
					)
				)
			undo_redo.add_do_method(marker_cels.toggle_mark_cel.bind(current_cel))
			undo_redo.add_do_method(_manager.save_marker_data)
			undo_redo.add_undo_method(_manager.save_marker_data)
			undo_redo.add_do_method(
				marker_toggled.emit.bind(current_cel, current_cel in marker_cels.marks)
			)
			undo_redo.add_undo_method(
				marker_toggled.emit.bind(current_cel, current_cel in marker_cels.marks)
			)
			undo_redo.add_do_method(_manager.manage_update_signals)
			undo_redo.add_undo_method(_manager.manage_update_signals)
			var global = _manager.extension_api.general.get_global()
			undo_redo.add_do_method(global.undo_or_redo.bind(false))
			undo_redo.add_undo_method(global.undo_or_redo.bind(true))
			undo_redo.commit_action()


class MimicMenuOption:
	var _manager: MimiCelManager
	var last_selected_marked_cel: RefCounted

	func _init(manager: MimiCelManager) -> void:
		_manager = manager

	func on_mark_toggled(mark_cel: RefCounted, is_enabled: bool):
		if is_enabled:
			last_selected_marked_cel = mark_cel
		else:
			if last_selected_marked_cel == mark_cel:
				last_selected_marked_cel = null

	func on_cel_switched() -> void:
		var project = _manager.extension_api.project.current_project
		if project:
			var current_cel: RefCounted = _manager.extension_api.project.get_current_cel()
			var marker_cel := _manager.get_cel_marker(current_cel)
			if marker_cel:
				last_selected_marked_cel = marker_cel
			_manager.update_get_marker_data()
			_manager.save_marker_data()

	func menu_item_clicked() -> void:
		var project = _manager.extension_api.project.current_project
		if project:
			var undo_redo: UndoRedo = project.undo_redo
			undo_redo.create_action("Assign Mimic")
			undo_redo.add_do_method(_manager.manage_update_signals.bind(true))
			undo_redo.add_undo_method(_manager.manage_update_signals.bind(true))
			var marker_cels := _manager.update_get_marker_data()
			if marker_cels:
				var target_cel = _manager.extension_api.project.get_current_cel()
				undo_redo.add_do_method(
					marker_cels.toggle_mimmic.bind(target_cel, last_selected_marked_cel)
				)
				undo_redo.add_undo_method(
					marker_cels.toggle_mimmic.bind(target_cel, last_selected_marked_cel)
				)
				undo_redo.add_do_method(_manager.save_marker_data)
				undo_redo.add_undo_method(_manager.save_marker_data)
			undo_redo.add_do_method(_manager.manage_update_signals)
			undo_redo.add_undo_method(_manager.manage_update_signals)
			var global = _manager.extension_api.general.get_global()
			undo_redo.add_do_method(global.undo_or_redo.bind(false))
			undo_redo.add_undo_method(global.undo_or_redo.bind(true))
			undo_redo.commit_action()


class MarkerCels:
	const IS_ORIGINAL_META := "mimicel_is_origimal"
	const ORIGINAL_IMAGE_META := "original_image"
	const LAST_SHA_UID_META := "last_uid"

	var marks: Array[RefCounted] = []
	var colors: Dictionary[RefCounted, Color] = {}
	var mimics: Dictionary[RefCounted, Array] = {}
	var _tracked_cels := []  # Array to avoid duplication
	var _api: Node

	func attempt_resolve_uids(data: Dictionary[int, Dictionary]) -> void:
		if data.keys().is_empty():
			return
		if is_instance_id_valid(int(data.keys()[0])):  # A test to see if this is even required.
			return
		var project = _api.project.current_project
		var new_uids: Dictionary[String, int]
		if project:
			for frame: RefCounted in project.frames:
				for cel: RefCounted in frame.cels:
					if cel.has_meta(LAST_SHA_UID_META):
						new_uids[cel.get_meta(LAST_SHA_UID_META)] = cel.get_instance_id()
						cel.set_meta(LAST_SHA_UID_META, str(cel.get_instance_id()))
		var new_data: Dictionary[int, Dictionary] = {}
		for mark_uid: int in data.keys():
			var mark_uid_hash := str(mark_uid)
			if new_uids.has(mark_uid_hash):
				var color: Color = data.get(mark_uid).get("mark_color", calculate_color())
				var cel_uids: PackedInt64Array = data.get(mark_uid).get_or_add("cel_uids", [])
				var new_cel_uids: PackedInt64Array = []
				for cel_uid: int in cel_uids:
					var cel_uid_hash := str(cel_uid)
					if new_uids.has(cel_uid_hash):
						new_cel_uids.append(new_uids[cel_uid_hash])
				new_data[new_uids[mark_uid_hash]] = {
					"mark_color": color,
					"cel_uids": new_cel_uids
				}
		data.clear()
		data.merge(new_data)

	func _init(api: Node, data: Dictionary[int, Dictionary]) -> void:
		_api = api
		deserialize(data)

	func deserialize(data: Dictionary[int, Dictionary]):
		# Clear last date
		marks.clear()
		mimics.clear()
		colors.clear()
		_tracked_cels.clear()
		# Add new data
		attempt_resolve_uids(data)
		for mark_uid in data.keys():
			if is_instance_id_valid(int(mark_uid)):
				var marked_cel: RefCounted = instance_from_id(mark_uid)
				marks.append(marked_cel)
				if typeof(data.get(mark_uid)) != TYPE_DICTIONARY:
					data.erase(mark_uid)
					continue

				var color: Color = data.get(mark_uid).get_or_add("mark_color", calculate_color())
				colors[marked_cel] = color
				marked_cel.set("ui_color", color)

				var mimic_cels = []
				var cel_uids: Array = data.get(mark_uid).get_or_add("cel_uids", [])
				for cel_uid: int in cel_uids:
					if is_instance_id_valid(int(cel_uid)):
						var mimic_cel := instance_from_id(cel_uid) as RefCounted
						if not mimic_cel in _tracked_cels:  # Check for duplication
							_tracked_cels.append(mimic_cel)
							mimic_cels.append(mimic_cel)
							update_mimic_no_undo(marked_cel, mimic_cel)
					else:
						cel_uids.erase(mark_uid)
				mimics[marked_cel] = mimic_cels
			else:
				data.erase(mark_uid)

	func calculate_color() -> Color:
		var hues := PackedFloat32Array()
		var current_color := Color("66ff66")
		for color: Color in colors.values():
			hues.append(color.h)
		if hues.is_empty():
			current_color.h = Color.GREEN.h
			return current_color
		else:  # Calculate the largest gap in hue between existing link sets:
			hues.sort()
			# Start gap between the highest and lowest hues, otherwise its hard to include
			var largest_gap_pos := hues[-1]
			var largest_gap_size := 1.0 - (hues[-1] - hues[0])
			for h in hues.size() - 1:
				var gap_size: float = hues[h + 1] - hues[h]
				if gap_size > largest_gap_size:
					largest_gap_pos = hues[h]
					largest_gap_size = gap_size
			current_color.h = wrapf(largest_gap_pos + largest_gap_size / 2.0, 0, 1)
			return current_color

	func update_mimic_no_undo(marker: RefCounted, mimic: RefCounted):
		if mimic.get_class_name() == "PixelCel":
			var marked_image: Image = marker.get_image()
			if marked_image.get_data() == mimic.get_image().get_data():
				return
			var temp_image: Image = mimic.create_empty_content()
			var is_indexed := false
			if marked_image.get("is_indexed") != null:
				is_indexed = marked_image.get("is_indexed")
			temp_image.copy_from_custom(marked_image, is_indexed)
			mimic.set_content(temp_image)
			_api.general.get_global().canvas.queue_redraw()
			var color := colors[marker]
			color.a = 0.3
			mimic.set("ui_color", color)

	func is_mimic_cel(cel: RefCounted) -> bool:
		return cel in _tracked_cels

	func toggle_mark_cel(mark_cel: RefCounted):
		if mark_cel in marks:  # Unmark cel
			for mimic in mimics.get_or_add(mark_cel, []).duplicate():
				toggle_mimmic(mimic, mark_cel)
			if mark_cel.has_meta(LAST_SHA_UID_META):
				mark_cel.remove_meta(LAST_SHA_UID_META)
			mark_cel.set("ui_color", Color(0, 0, 0, 0))
			marks.erase(mark_cel)
			colors.erase(mark_cel)
			mimics.erase(mark_cel)
		else:  # Mark Cel
			mark_cel.set_meta(LAST_SHA_UID_META, str(mark_cel.get_instance_id()))
			var cel_color := calculate_color()
			mark_cel.set("ui_color", cel_color)
			marks.append(mark_cel)
			colors.set(mark_cel, cel_color)
			mimics.set(mark_cel, [])

	func toggle_mimmic(
		mimic_cel: RefCounted, marker_cel: RefCounted = null
	) -> void:
		if !marker_cel:
			for marker in marks:
				if mimics[marker].has(mimic_cel):
					marker_cel = marker
					break
		if !marker_cel or not marker_cel in marks or mimic_cel in marks:
			if !marker_cel:
				_api.dialog.show_error(
					"Please Select a Marker by clicking on it, and then click this cel again."
				)
			return
		if mimic_cel.get_class_name() == "PixelCel":
			if not mimic_cel in mimics[marker_cel]:  # Cel was toggled for the first time
				mimics[marker_cel].append(mimic_cel)
				if not mimic_cel in _tracked_cels:
					_tracked_cels.append(mimic_cel)
			var original_image_data: Dictionary
			if mimic_cel.has_meta(ORIGINAL_IMAGE_META):
				original_image_data = str_to_var(mimic_cel.get_meta(ORIGINAL_IMAGE_META))
				mimic_cel.remove_meta(ORIGINAL_IMAGE_META)
			if original_image_data.is_empty():
				# Switch original with mimic
				var color = colors[marker_cel]
				color.a = 0.3
				mimic_cel.set("ui_color", color)
				mimic_cel.set_meta(LAST_SHA_UID_META, str(mimic_cel.get_instance_id()))
				mimic_cel.set_meta(ORIGINAL_IMAGE_META, var_to_str(mimic_cel.copy_content().data))
				var marked_image: Image = marker_cel.get_image()
				var temp_image = mimic_cel.create_empty_content()
				var is_indexed := false
				if marked_image.get("is_indexed") != null:
					is_indexed = marked_image.get("is_indexed")
				temp_image.copy_from_custom(marked_image, is_indexed)
				mimic_cel.set_content(temp_image)
			else:
				# Switch back
				mimics[marker_cel].erase(mimic_cel)
				if mimic_cel in _tracked_cels:
					_tracked_cels.erase(mimic_cel)
				if mimic_cel.has_meta(LAST_SHA_UID_META):
					mimic_cel.remove_meta(LAST_SHA_UID_META)
				mimic_cel.set("ui_color", Color(0, 0, 0, 0))
				var width: int = original_image_data.get("width", 0)
				var height: int = original_image_data.get("height", 0)
				var data: PackedByteArray = original_image_data.get("data", PackedByteArray())
				var original_image := Image.create_from_data(
					width, height, false, Image.FORMAT_RGBA8, data
				)
				mimic_cel.set_content(original_image)

	func serialize() -> Dictionary:
		var data: Dictionary[int, Dictionary] = {}
		for mark: RefCounted in marks:
			var cel_uids: PackedInt64Array = []
			for cel: RefCounted in mimics[mark]:
				cel_uids.append(cel.get_instance_id())
			data[mark.get_instance_id()] = {
				"mark_color": mark.get("ui_color"),
				"cel_uids": cel_uids
			}
		return data


func get_cel_marker(cel: RefCounted) -> RefCounted:
	var marker: RefCounted = null
	if not marker_cels:
		return marker
	if cel in marker_cels.marks:
		marker = cel
	else:
		for mark in marker_cels.marks:
			if marker_cels.mimics[mark].has(cel):
				marker = mark
				break
	return marker


func update_get_marker_data(should_resave := false) -> MarkerCels:
	var project = extension_api.project.current_project
	if project:
		var new_data: Dictionary[int, Dictionary] = str_to_var(
			project.get_meta(
				MimiCelManager.MIMICEL_DATA,
				var_to_str({} as Dictionary[int, Dictionary])
			)
		) as Dictionary[int, Dictionary]
		if typeof(new_data) == TYPE_DICTIONARY:
			if not marker_cels:
				marker_cels = MarkerCels.new(extension_api, new_data)
			else:
				marker_cels.deserialize(new_data)
			if should_resave:
				# MarkerCels.new() can modify the data to clean it, so we should save it again.
				project.set_meta(MimiCelManager.MIMICEL_DATA, var_to_str(new_data))
			return marker_cels
	return


func save_marker_data():
	var project = extension_api.project.current_project
	if project:
		project.set_meta(MimiCelManager.MIMICEL_DATA, var_to_str(marker_cels.serialize()))


func manage_update_signals(is_disconnecting := false):
	extension_api.signals.signal_cel_switched(
		mimic_option.on_cel_switched, is_disconnecting
	)
	extension_api.signals.signal_current_cel_texture_changed(
		mimic_option.on_cel_switched, is_disconnecting
	)


## This script acts as a setup for the extension
func _enter_tree() -> void:
	# NOTE: Use get_node_or_null("/root/ExtensionsApi") to access api.
	# NOTE: See https://www.oramainteractive.com/Pixelorama-Docs/extension_system/extension_api for
	# detailed documentation.
	extension_api = get_node_or_null("/root/ExtensionsApi")

	# |==== Your code goes here ====|
	# Check for changes when project is switched.
	marker_option = MarkerMenuOption.new(self)
	mimic_option = MimicMenuOption.new(self)
	manage_update_signals()
	marker_option.marker_toggled.connect(mimic_option.on_mark_toggled)
	update_get_marker_data()

	id_a = extension_api.menu.add_menu_item(
		extension_api.menu.PROJECT, "Mark/Unmark Cel", marker_option
	)
	id_b = extension_api.menu.add_menu_item(
		extension_api.menu.PROJECT, "Mimic last Marker / Revert", mimic_option
	)
	# |=============================|


func _exit_tree() -> void:
	manage_update_signals(true)
	if id_a != -1:
		extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_a)
	if id_b != -1:
		extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_b)
