class_name MimiCelManager
extends Node

const MIMICEL_DATA := "mimicel_data"

var id_a: int = -1
var id_b: int = -1

var marker_option: MarkerMenuOption
var mimic_option: MimicMenuOption

@onready var extension_api: Node  ## A variable for easy reference to the Api

class MarkerMenuOption:
	signal marker_toggled(marker: RefCounted)

	var _manager: MimiCelManager

	func _init(manager: MimiCelManager) -> void:
		_manager = manager

	func menu_item_clicked():
		_manager.extension_api.signals.signal_cel_switched(
			_manager.mimic_option.on_cel_switched, true
		)
		var project = _manager.extension_api.project.current_project
		if project:
			# Unmark prev Cel
			var marker_cels: MarkerCels = MimiCelManager.get_marker_cels(_manager.extension_api)
			# Mark current Cel
			var current_cel = _manager.extension_api.project.get_current_cel()
			var marked_cel := MimiCelManager.get_cel_marker(current_cel, marker_cels)
			if not marked_cel:
				marked_cel = current_cel
			marker_cels.toggle_mark_cel(marked_cel)
			project.set_meta(MimiCelManager.MIMICEL_DATA, var_to_str(marker_cels.serialize()))
			marker_toggled.emit(marked_cel, marked_cel in marker_cels.marks)
		_manager.extension_api.signals.signal_cel_switched(
			_manager.mimic_option.on_cel_switched
		)


class MimicMenuOption:
	var _manager: MimiCelManager
	var _last_selected_marked_cel: RefCounted

	func _init(manager: MimiCelManager) -> void:
		_manager = manager

	func on_mark_toggled(mark_cel: RefCounted, is_enabled: bool):
		if is_enabled:
			_last_selected_marked_cel = mark_cel
		else:
			if _last_selected_marked_cel == mark_cel:
				_last_selected_marked_cel = null

	func on_cel_switched() -> void:
		var marker_cels := MimiCelManager.get_marker_cels(_manager.extension_api, true)
		var project = _manager.extension_api.project.current_project
		if project:
			var current_cel: RefCounted = _manager.extension_api.project.get_current_cel()
			var marker_cel := MimiCelManager.get_cel_marker(current_cel, marker_cels)
			if marker_cel:
				_last_selected_marked_cel = marker_cel

	func menu_item_clicked() -> void:
		_manager.extension_api.signals.signal_cel_switched(on_cel_switched, true)
		var project = _manager.extension_api.project.current_project
		if project:
			var marker_cels := MimiCelManager.get_marker_cels(_manager.extension_api)
			if marker_cels:
				var target_cel = _manager.extension_api.project.get_current_cel()
				marker_cels.toggle_mimmic(target_cel, _last_selected_marked_cel)
				project.set_meta(MimiCelManager.MIMICEL_DATA, var_to_str(marker_cels.serialize()))
		_manager.extension_api.signals.signal_cel_switched(on_cel_switched)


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
						cel.set_meta(LAST_SHA_UID_META, str(cel.get_instance_id()).sha256_text())
		var new_data: Dictionary[int, Dictionary] = {}
		for mark_uid: int in data.keys():
			var mark_uid_hash := str(mark_uid).sha256_text()
			if new_uids.has(mark_uid_hash):
				var color: Color = data.get(mark_uid).get("mark_color", calculate_color())
				var cel_uids: PackedInt64Array = data.get(mark_uid).get_or_add("cel_uids", [])
				var new_cel_uids: PackedInt64Array = []
				for cel_uid: int in cel_uids:
					var cel_uid_hash := str(cel_uid).sha256_text()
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
			if mark_cel.has_meta(LAST_SHA_UID_META):
				mark_cel.remove_meta(LAST_SHA_UID_META)
			for mimic in mimics.get_or_add(mark_cel, []):
				toggle_mimmic(mimic, mark_cel, true)
			mark_cel.set("ui_color", Color(0, 0, 0, 0))
			marks.erase(mark_cel)
			colors.erase(mark_cel)
			mimics.erase(mark_cel)
		else:  # Mark Cel
			mark_cel.set_meta(LAST_SHA_UID_META, str(mark_cel.get_instance_id()).sha256_text())
			var cel_color := calculate_color()
			mark_cel.set("ui_color", cel_color)
			marks.append(mark_cel)
			colors.set(mark_cel, cel_color)
			mimics.set(mark_cel, [])

	func toggle_mimmic(
		mimic_cel: RefCounted, marker_cel: RefCounted = null, reset := false
	) -> void:
		if !marker_cel:
			for marker in marks:
				if mimics[marker].has(mimic_cel):
					marker_cel = marker
					break
		if !marker_cel or not marker_cel in marks or mimic_cel in marks:
			return
		if mimic_cel.get_class_name() == "PixelCel":
			if not mimic_cel in mimics[marker_cel]:  # Cel was toggled for the first time
				mimics[marker_cel].append(mimic_cel)
				if not mimic_cel in _tracked_cels:
					_tracked_cels.append(mimic_cel)
			var project: RefCounted = _api.project.current_project
			var layer: int = project.current_layer
			var frame: int = project.current_frame
			var original_image_data: Dictionary
			if mimic_cel.has_meta(ORIGINAL_IMAGE_META):
				original_image_data = str_to_var(mimic_cel.get_meta(ORIGINAL_IMAGE_META))
			if original_image_data.is_empty() and not reset:
				# Switch original with mimic
				var color = colors[marker_cel]
				color.a = 0.3
				mimic_cel.set("ui_color", color)
				mimic_cel.set_meta(LAST_SHA_UID_META, str(mimic_cel.get_instance_id()).sha256_text())
				mimic_cel.set_meta(ORIGINAL_IMAGE_META, var_to_str(mimic_cel.copy_content().data))
				var marked_image: Image = marker_cel.get_image()
				var temp_image = mimic_cel.create_empty_content()
				var is_indexed := false
				if marked_image.get("is_indexed") != null:
					is_indexed = marked_image.get("is_indexed")
				temp_image.copy_from_custom(marked_image, is_indexed)
				_api.project.set_pixelcel_image(temp_image, frame, layer)
			else:
				# Switch back
				mimics[marker_cel].erase(mimic_cel)
				if mimic_cel in _tracked_cels:
					_tracked_cels.erase(mimic_cel)
				if mimic_cel.has_meta(LAST_SHA_UID_META):
					mimic_cel.remove_meta(LAST_SHA_UID_META)
				mimic_cel.set("ui_color", Color(0, 0, 0, 0))
				if mimic_cel.has_meta(ORIGINAL_IMAGE_META):
					mimic_cel.remove_meta(ORIGINAL_IMAGE_META)
					var width: int = original_image_data.get("width", 0)
					var height: int = original_image_data.get("height", 0)
					var data: PackedByteArray = original_image_data.get("data", PackedByteArray())
					var original_image := Image.create_from_data(
						width, height, false, Image.FORMAT_RGBA8, data
					)
					_api.project.set_pixelcel_image(original_image, frame, layer)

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


static func get_cel_marker(cel: RefCounted, marker_cels: MarkerCels) -> RefCounted:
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


static func get_marker_cels(api: Node, should_resave := false) -> MarkerCels:
	var project = api.project.current_project
	if project:
		var new_data: Dictionary[int, Dictionary] = str_to_var(
			project.get_meta(
				MimiCelManager.MIMICEL_DATA,
				var_to_str({} as Dictionary[int, Dictionary])
			)
		) as Dictionary[int, Dictionary]
		if typeof(new_data) == TYPE_DICTIONARY:
			var marker_cels := MarkerCels.new(api, new_data)
			if should_resave:
				# MarkerCels.new() can modify the data to clean it, so we should save it again.
				project.set_meta(MimiCelManager.MIMICEL_DATA, var_to_str(new_data))
			return marker_cels
	return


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
	extension_api.signals.signal_cel_switched(mimic_option.on_cel_switched)
	marker_option.marker_toggled.connect(mimic_option.on_mark_toggled)

	id_a = extension_api.menu.add_menu_item(
		extension_api.menu.PROJECT, "Mark Cel", marker_option
	)
	id_b = extension_api.menu.add_menu_item(
		extension_api.menu.PROJECT, "Mimic Cel", mimic_option
	)
	_redefine_menu_buttons()
	extension_api.signals.signal_cel_switched(_redefine_menu_buttons)
	# |=============================|


func _redefine_menu_buttons():
	pass
	#if id_a >= 0:
		#extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_a)
	#if id_b >= 0:
		#extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_b)
	#var marker_cels := get_marker_cels(extension_api)
	#var current_cel: RefCounted = extension_api.project.get_current_cel()
	#if marker_cels:
		#if get_cel_marker(current_cel, marker_cels):
			#id_a = extension_api.menu.add_menu_item(
				#extension_api.menu.PROJECT, "Un-Mark Cel", marker_option
			#)
		#else:
			#id_a = extension_api.menu.add_menu_item(
				#extension_api.menu.PROJECT, "Mark Cel", marker_option
			#)
		#if (
			#marker_cels.is_mimic_cel(current_cel)
			#and marker_cels.is_mimicking(current_cel)
		#):
			#id_b = extension_api.menu.add_menu_item(
				#extension_api.menu.PROJECT, "Revert Cel to Original", mimic_option
			#)
		#else:
			#if not marker_cels.marks.is_empty():
				#id_b = extension_api.menu.add_menu_item(
					#extension_api.menu.PROJECT, "Mimic to last selected mark", mimic_option
				#)


func _exit_tree() -> void:
	extension_api.signals.signal_cel_switched(mimic_option.on_cel_switched, true)
	extension_api.signals.signal_cel_switched(_redefine_menu_buttons, true)
	if id_a != -1:
		extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_a)
	if id_b != -1:
		extension_api.menu.remove_menu_item(extension_api.menu.PROJECT, id_b)
