extends CanvasLayer

const BO_SETTINGS = preload("res://mods-unpacked/Brotato-CoopPlus/global/bo_settings.gd")
const POSITION_FILE = "user://coop_plus/damage_meter.json"

const COLORS = [Color("7fd4ff"), Color("ffba73"), Color("bd9cff"), Color("9be09f")]
# Vanilla stat-panel small icons (res://items/stats/...), matching the
# in-game 属性 screen instead of the larger upgrade icons.
const STAT_ICONS = {
	"stat_levels": "res://items/upgrades/upgrade_icon.png",
	"stat_evolution": "res://items/stats/evolution.png",
	"stat_curse": "res://dlcs/dlc_1/resources/graphics/curse_icon.png",
	"stat_max_hp": "res://items/stats/max_hp.png",
	"stat_hp_regeneration": "res://items/stats/hp_regeneration.png",
	"stat_lifesteal": "res://items/stats/lifesteal.png",
	"stat_percent_damage": "res://items/stats/percent_damage.png",
	"stat_melee_damage": "res://items/stats/melee_damage.png",
	"stat_ranged_damage": "res://items/stats/ranged_damage.png",
	"stat_elemental_damage": "res://items/stats/elemental_damage.png",
	"stat_attack_speed": "res://items/stats/attack_speed.png",
	"stat_crit_chance": "res://items/stats/crit_chance.png",
	"stat_engineering": "res://items/stats/engineering.png",
	"stat_range": "res://items/stats/range.png",
	"stat_armor": "res://items/stats/armor.png",
	"stat_dodge": "res://items/stats/dodge.png",
	"stat_speed": "res://items/stats/speed.png",
	"stat_luck": "res://items/stats/luck.png",
	"stat_harvesting": "res://items/stats/harvesting.png"
}
var hud
var grid
var status
var report
var report_text
var report_title
var cells = []
var buttons = []
var font
var damage_font
var stats_font
var applied_damage_size = 0
var applied_stats_size = 0
var state = {}
var enabled = true
var allowed = false
var paused = false
var report_open = false
var selected = 0
var position_mode = 0
var scale_mode = 1
# Damage-meter panel drag / remembered position (pixels in the current view).
var custom_position = null
var dragging = false
var drag_offset = Vector2.ZERO
var stats_hud
var stats_panels = []
var stats_title
var stats_cells = []
var stats_icons = []
var stats_rows = []
var stats_entries = []
var stats_player_count = 1
var stats_stacked = false
var applied_stacked = false
var stats_enabled = true
var stats_selected = 0
var stats_position_mode = 0
var stats_scale_mode = 1

func _ready() -> void:
	layer = 80
	pause_mode = Node.PAUSE_MODE_PROCESS
	var base = "res://resources/fonts/actual/base/font_22.tres"
	if ResourceLoader.exists(base):
		font = load(base).duplicate()
		font.set("size", 16)
		font.set("outline_size", 1)
		damage_font = font.duplicate()
		stats_font = font.duplicate()
	hud = PanelContainer.new()
	hud.name = "CombatOnlyDamageHUD"
	hud.mouse_filter = Control.MOUSE_FILTER_STOP
	hud.connect("gui_input", self, "_on_hud_gui_input")
	hud.add_stylebox_override("panel", _style(0.46))
	add_child(hud)
	_load_position()
	var box = VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_constant_override("separation", 0)
	hud.add_child(box)
	grid = GridContainer.new()
	grid.columns = 4
	grid.add_constant_override("hseparation", 7)
	grid.add_constant_override("vseparation", 0)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(grid)
	for title in ["", "波均DPS", "本波", "本局"]:
		var label = _label(title, Color("aab5c4"))
		label.align = Label.ALIGN_RIGHT
		grid.add_child(label)
	for player in range(4):
		var row = []
		for column in range(4):
			var label = _label("P%d" % (player + 1) if column == 0 else "0", COLORS[player])
			label.align = Label.ALIGN_LEFT if column == 0 else Label.ALIGN_RIGHT
			label.rect_min_size.x = 24 if column == 0 else 62
			grid.add_child(label)
			row.append(label)
		cells.append(row)
	status = _label("等待房主统计…", Color("d5b97c"))
	box.add_child(status)
	_create_attributes()
	_create_report()
	refresh({}, false, false, "")

func _style(alpha: float) -> StyleBoxFlat:
	var style = StyleBoxFlat.new()
	style.bg_color = Color(0.025, 0.035, 0.055, alpha)
	style.border_color = Color(0.45, 0.55, 0.65, 0.3)
	style.set_border_width_all(1)
	style.set_corner_radius_all(5)
	style.content_margin_left = 7
	style.content_margin_right = 7
	style.content_margin_top = 4
	style.content_margin_bottom = 4
	return style

func _label(text: String, color: Color) -> Label:
	var label = Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_color_override("font_color", color)
	label.add_color_override("font_color_shadow", Color(0, 0, 0, 0.9))
	label.add_constant_override("shadow_offset_x", 0)
	label.add_constant_override("shadow_offset_y", 0)
	if font != null:
		label.add_font_override("font", font)
	return label

func _create_attributes() -> void:
	stats_hud = Control.new()
	stats_hud.name = "LocalPlayerAttributes"
	stats_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(stats_hud)
	for player in range(4):
		var box = VBoxContainer.new()
		box.name = "Player%dAttributes" % (player + 1)
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_constant_override("separation", 2)
		stats_hud.add_child(box)
		var title = _label("本人属性 · 等待玩家槽位", Color("aab5c4"))
		box.add_child(title)
		var list = GridContainer.new()
		list.columns = 1
		list.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_child(list)
		var panel = {"box": box, "list": list, "title": title, "rows": [], "icons": [], "cells": []}
		for i in range(19):
			var row = HBoxContainer.new()
			row.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_constant_override("separation", 7)
			list.add_child(row)
			var icon = TextureRect.new()
			icon.rect_min_size = Vector2(24, 24)
			icon.expand = true
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_child(icon)
			var cell = _label("", Color.white)
			cell.valign = Label.VALIGN_CENTER
			cell.rect_min_size.x = 48
			row.add_child(cell)
			panel.rows.append(row)
			panel.icons.append(icon)
			panel.cells.append(cell)
		stats_panels.append(panel)
	# Keep primary-panel references for internal diagnostics.
	stats_title = stats_panels[0].title
	stats_rows = stats_panels[0].rows
	stats_icons = stats_panels[0].icons
	stats_cells = stats_panels[0].cells
	refresh_attributes([])

func refresh_attributes(entries: Array, player_count: int = 0) -> void:
	stats_entries = entries
	stats_player_count = max(entries.size(), player_count)
	for slot in range(stats_panels.size()):
		var panel = stats_panels[slot]
		panel.box.visible = slot < max(1, entries.size())
		var values = []
		if slot < entries.size():
			var entry = entries[slot]
			var player = int(entry.player)
			panel.title.text = ("本人 P%d" if entries.size() == 1 else "P%d 属性") % (player + 1)
			panel.title.add_color_override("font_color", COLORS[player])
			values = entry["values"]
		else:
			panel.title.text = "本人属性 · 等待玩家槽位"
			panel.title.add_color_override("font_color", Color("aab5c4"))
		for i in range(panel.cells.size()):
			panel.rows[i].visible = i < values.size()
			if i < values.size():
				var field = values[i]
				var key = str(field.get("key", ""))
				var path = STAT_ICONS[key] if STAT_ICONS.has(key) else ""
				panel.icons[i].texture = load(path) if path != "" and ResourceLoader.exists(path) else null
				panel.icons[i].visible = panel.icons[i].texture != null
				# Icon + value only (no stat-name text); percent sign kept so
				# "%" stats remain unambiguous.
				panel.cells[i].text = "%s%s" % [number(field.value), field.suffix]
				var color = Color("76ff76") if float(field.value) > 0 else Color("ff6666") if float(field.value) < 0 else Color.white
				if key == "stat_evolution":
					# 进化值：负数=变异路线（绿），正数=科技路线（蓝），0 白色。
					if float(field.value) < 0:
						color = Color("6abe30")
					elif float(field.value) > 0:
						color = Color("5b6ee1")
					else:
						color = Color.white
				elif key == "stat_curse" and float(field.value) == 0.0:
					color = Color("ca61ff")
				panel.cells[i].add_color_override("font_color", color)
	_layout()

func _create_report() -> void:
	report = PanelContainer.new()
	report.name = "PausedDamageReport"
	report.add_stylebox_override("panel", _style(0.96))
	add_child(report)
	var box = VBoxContainer.new()
	report.add_child(box)
	report_title = _label("暂停伤害明细", Color("dbe8f3"))
	box.add_child(report_title)
	var header = HBoxContainer.new()
	box.add_child(header)
	for player in range(4):
		var button = _button("P%d" % (player + 1))
		button.connect("pressed", self, "_select_player", [player])
		header.add_child(button)
		buttons.append(button)
	var close = _button("关闭")
	close.connect("pressed", self, "_close_report")
	header.add_child(close)
	report_text = RichTextLabel.new()
	report_text.rect_min_size = Vector2(440, 290)
	report_text.bbcode_enabled = false
	report_text.scroll_active = true
	if font != null:
		report_text.add_font_override("normal_font", font)
	box.add_child(report_text)
	box.add_child(_label("仅在战斗暂停时可查看；奖励、宝箱和商店中隐藏。", Color("9ba8b7")))

func _button(text: String) -> Button:
	var button = Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE
	if font != null:
		button.add_font_override("font", font)
	return button

func refresh(value: Dictionary, combat: bool, is_paused: bool, message: String) -> void:
	state = value
	allowed = combat
	paused = is_paused
	if not allowed or not paused:
		report_open = false
	var damage_on = BO_SETTINGS.gate(self, "ENABLE_DAMAGE_METER")
	var attributes_on = BO_SETTINGS.gate(self, "ENABLE_PLAYER_ATTRIBUTES")
	hud.visible = allowed and enabled and damage_on
	stats_hud.visible = allowed and enabled and stats_enabled and attributes_on
	report.visible = allowed and enabled and paused and report_open and damage_on
	var rows = value.get("rows", [])
	for player in range(4):
		var entry = {}
		for row in rows:
			if int(row.player) == player:
				entry = row
		for cell in cells[player]:
			cell.visible = not entry.empty()
		buttons[player].visible = not entry.empty()
		if not entry.empty():
			cells[player][1].text = "—" if entry.get("pending", false) else number(float(entry.dps))
			cells[player][2].text = "—" if entry.get("pending", false) else number(int(entry.wave))
			cells[player][3].text = "—" if entry.get("pending", false) else number(int(entry.run))
	status.text = message
	status.visible = message != ""
	_layout()
	if report.visible:
		_refresh_report()

func _layout() -> void:
	if hud == null or report == null:
		return
	var view = get_viewport().get_visible_rect().size
	var automatic = automatic_scale(view, OS.window_size)
	var factor = [0.85, 1.0, 1.2][scale_mode] * automatic * 0.92
	var stats_factor = factor * [0.9, 1.12, 1.3, 1.5][stats_scale_mode]
	var visible_rows = 0
	for panel in stats_panels:
		var count = 0
		for row in panel.rows:
			if row.visible:
				count += 1
		visible_rows = max(visible_rows, count)
	var multiple = stats_player_count >= 3
	var clearance = _native_hud_clearance(view) if multiple else Vector2(152, 12)
	var top_margin = clearance.x
	var bottom_margin = clearance.y
	var available_height = max(1.0, view.y - top_margin - bottom_margin)
	stats_stacked = stats_entries.size() >= 3
	if stats_stacked:
		# P1/P3 share the left side vertically; P2/P4 share the right side.
		# A lone P2 in a three-player run retains its normal single stat column.
		for slot in range(stats_panels.size()):
			stats_panels[slot].list.columns = 1 if stats_entries.size() == 3 and slot == 1 else 2
		var half_rows = int(ceil(visible_rows / 2.0))
		var required_height = max(2 * (20 + half_rows * 24) + 12, 20 + visible_rows * 24 if stats_entries.size() == 3 else 0)
		stats_factor = min(stats_factor, available_height / max(1.0, required_height))
	else:
		var compact = multiple and available_height < (23 + visible_rows * 26) * stats_factor
		if multiple and stats_entries.size() == 1:
			# A single local online player has the whole side to themselves.
			# Fit one column first, retaining a readable 14px minimum; use two
			# columns only when the HUD leaves too little vertical space.
			var single_factor = min(stats_factor, available_height / max(1.0, 23.0 + visible_rows * 26.0))
			var screen_scale = min(1.0, min(OS.window_size.x / max(1.0, view.x), OS.window_size.y / max(1.0, view.y)))
			compact = int(round(16 * single_factor)) * screen_scale < 14
			if not compact:
				stats_factor = single_factor
		for panel in stats_panels:
			panel.list.columns = 2 if compact else 1
		var display_rows = int(ceil(visible_rows / 2.0)) if compact else visible_rows
		stats_factor = min(stats_factor, max(0.5, available_height / max(1.0, 23.0 + display_rows * 26.0)))
	for panel in stats_panels:
		panel.list.add_constant_override("hseparation", int(round(12 * stats_factor)))
	_apply_text_sizes(factor, stats_factor)
	hud.rect_scale = Vector2.ONE
	hud.rect_size = hud.get_combined_minimum_size()
	var size = hud.rect_size
	var position = Vector2((view.x - size.x) / 2.0, view.y - size.y - 20)
	if position_mode == 1:
		position = Vector2(10, (view.y - size.y) / 2.0)
	elif position_mode == 2:
		position = Vector2(view.x - size.x - 10, (view.y - size.y) / 2.0)
	elif position_mode == 3:
		position = Vector2((view.x - size.x) / 2.0, 108)
	if custom_position != null:
		position = custom_position
	var max_x = max(0.0, view.x - size.x)
	var max_y = max(0.0, view.y - size.y)
	hud.rect_position = Vector2(clamp(position.x, 0.0, max_x), clamp(position.y, 0.0, max_y)).round()
	stats_hud.rect_size = view
	# All local slots stay visible. Alternate left/right, then grow inward.
	# Three/four-player vanilla HUDs also occupy the bottom corners.
	var widths = [0.0, 0.0]
	for slot in range(stats_panels.size()):
		var panel = stats_panels[slot]
		if not panel.box.visible:
			continue
		panel.box.rect_size = panel.box.get_combined_minimum_size()
		panel.box.rect_scale = Vector2.ONE
		var stats_size = panel.box.rect_size
		var side = slot % 2
		var stats_position = Vector2(18 + widths[side], view.y - stats_size.y - bottom_margin)
		if stats_entries.size() > 1:
			if side == 1:
				stats_position.x = view.x - stats_size.x - 18 - widths[side]
		else:
			if stats_position_mode == 1:
				stats_position.x = view.x - stats_size.x - 18
			elif stats_position_mode == 2:
				stats_position = Vector2(view.x - stats_size.x - 18, 160)
			elif stats_position_mode == 3:
				stats_position = Vector2(18, 160)
		if stats_stacked:
			stats_position.x = 18 if side == 0 else view.x - stats_size.x - 18
			if slot < 2:
				stats_position.y = top_margin
				if stats_entries.size() == 3 and slot == 1:
					stats_position.y += max(0, (available_height - stats_size.y) / 2.0)
		widths[side] += stats_size.x + 16
		if Rect2(stats_position, stats_size).intersects(Rect2(hud.rect_position, size)):
			stats_position.y = max(108, hud.rect_position.y - stats_size.y - 8)
		panel.box.rect_position = Vector2(max(0, stats_position.x), max(0, stats_position.y)).round()
	report.rect_size = report.get_combined_minimum_size()
	report.rect_position = Vector2(max(0, view.x - report.rect_size.x - 12), max(0, (view.y - report.rect_size.y) / 2))

func _native_hud_clearance(view: Vector2) -> Vector2:
	# Total run size matters even when six666 gives this machine only one slot.
	# Read actual HUD bounds so companion mods' extra status bars are included.
	var clearance = Vector2(108, 108)
	var scene = get_tree().current_scene
	if not is_instance_valid(scene):
		return clearance
	for player in range(4):
		var box = scene.get_node_or_null("UI/HUD/LifeContainerP%d" % (player + 1))
		if not (box is Control) or not box.is_visible_in_tree():
			continue
		var bounds = box.get_global_rect()
		if player < 2:
			clearance.x = max(clearance.x, bounds.end.y + 12)
		else:
			clearance.y = max(clearance.y, view.y - bounds.position.y + 12)
	return clearance

func _apply_text_sizes(factor: float, stats_factor: float) -> void:
	# Rasterize at the target size instead of stretching a small glyph texture.
	var damage_size = int(round(16 * factor))
	var stat_size = int(round(16 * stats_factor))
	if damage_font != null and damage_size != applied_damage_size:
		applied_damage_size = damage_size
		damage_font.size = damage_size
		for label in grid.get_children():
			label.add_font_override("font", damage_font)
		status.add_font_override("font", damage_font)
		grid.add_constant_override("hseparation", int(round(7 * factor)))
		for row in cells:
			for column in range(4):
				row[column].rect_min_size.x = round((24 if column == 0 else 62) * factor)
	if stats_font != null and (stat_size != applied_stats_size or applied_stacked != stats_stacked):
		applied_stacked = stats_stacked
		applied_stats_size = stat_size
		stats_font.size = stat_size
		for panel in stats_panels:
			panel.title.add_font_override("font", stats_font)
			panel.box.add_constant_override("separation", int(round(2 * stats_factor)))
			panel.list.add_constant_override("vseparation", int(round(2 * stats_factor)))
			for i in range(panel.cells.size()):
				panel.cells[i].add_font_override("font", stats_font)
				panel.cells[i].rect_min_size.x = round(48 * stats_factor)
				panel.icons[i].rect_min_size = Vector2.ONE * round((22 if stats_stacked else 24) * stats_factor)
				panel.rows[i].add_constant_override("separation", int(round(7 * stats_factor)))

static func automatic_scale(view: Vector2, window: Vector2) -> float:
	# Godot may expose either a stretched 720p viewport or native resolution.
	var reference = max(view.y, min(window.y, view.y * 1.35))
	return clamp(pow(reference / 720.0, 0.55), 1.0, 1.65)

func _select_player(player: int) -> void:
	selected = player
	_refresh_report()

func _close_report() -> void:
	report_open = false
	report.hide()

func _refresh_report() -> void:
	var rows = state.get("rows", [])
	var team = 0
	for row in rows:
		team += int(row.wave)
	var output = "玩家      DPS        本波         本局        本波占比\n"
	for row in rows:
		output += "P%d     %s     %s     %s     %.1f%%\n" % [row.player + 1, number(row.dps), number(row.wave), number(row.run), 100.0 * row.wave / max(1, team)]
	output += "\nP%d 来源明细（本波 / 本局）\n" % (selected + 1)
	for row in rows:
		if row.player != selected:
			continue
		var sources = row.get("sources", [])
		if sources.empty():
			output += "暂无来源明细（联机中等待房主同步）\n"
		for item in sources:
			output += "%s · %s   %s / %s\n" % [item.group, item.name, number(item.wave), number(item.run)]
	report_title.text = "第 %d 波 · 本波平均 DPS · %.1f 秒" % [state.get("wave", 1), state.get("elapsed", 0.0)]
	if report_text.text != output:
		var previous_scroll = report_text.get_v_scroll().value
		report_text.text = output
		report_text.get_v_scroll().value = previous_scroll

func _on_hud_gui_input(event: InputEvent) -> void:
	if not BO_SETTINGS.gate(self, "ENABLE_DAMAGE_METER"):
		return
	if event is InputEventMouseButton and event.button_index == BUTTON_LEFT:
		if event.pressed:
			dragging = true
			drag_offset = hud.get_global_mouse_position() - hud.rect_position
			hud.accept_event()
		else:
			if dragging:
				dragging = false
				_save_position()
				hud.accept_event()
	elif event is InputEventMouseMotion and dragging:
		var view = get_viewport().get_visible_rect().size
		var size = hud.rect_size
		var mouse = hud.get_global_mouse_position()
		custom_position = Vector2(
			clamp(mouse.x - drag_offset.x, 0.0, max(0.0, view.x - size.x)),
			clamp(mouse.y - drag_offset.y, 0.0, max(0.0, view.y - size.y))
		)
		hud.rect_position = custom_position.round()
		hud.accept_event()


func _load_position() -> void:
	custom_position = null
	if not File.new().file_exists(POSITION_FILE):
		return
	var file = File.new()
	if file.open(POSITION_FILE, File.READ) != OK:
		return
	var parsed = JSON.parse(file.get_as_text())
	file.close()
	if parsed.error != OK or typeof(parsed.result) != TYPE_DICTIONARY:
		return
	var data = parsed.result
	if not (typeof(data.get("x")) in [TYPE_INT, TYPE_REAL] and typeof(data.get("y")) in [TYPE_INT, TYPE_REAL]):
		return
	custom_position = Vector2(float(data.x), float(data.y))


func _save_position() -> void:
	if custom_position == null:
		return
	var dir = Directory.new()
	dir.make_dir_recursive("user://coop_plus")
	var file = File.new()
	if file.open(POSITION_FILE, File.WRITE) != OK:
		return
	file.store_string(JSON.print({"x": custom_position.x, "y": custom_position.y}))
	file.close()


static func number(value) -> String:
	var amount = float(value)
	if amount >= 1000000000:
		return "%.2fB" % (amount / 1000000000.0)
	if amount >= 1000000:
		return "%.2fM" % (amount / 1000000.0)
	if amount >= 1000:
		return "%.1fK" % (amount / 1000.0)
	return "%.0f" % amount

