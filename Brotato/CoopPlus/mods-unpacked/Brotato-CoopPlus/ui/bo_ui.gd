extends Reference

# Shared UI helpers for CoopPlus's runtime-built dialogs (the recipient's
# shop-offer dialog and the sender's target picker).
#
# Brotato ships no project-wide default theme: `project.godot` has no [gui]
# section, and every scene root sets `theme = base_theme.tres` explicitly. A
# Control created with new() and parented to /root therefore inherits nothing and
# falls back to Godot's built-in font -- which carries no CJK glyphs, so Chinese
# text renders as blank space while digits still show. The game's own font
# resources embed a Noto Sans fallback chain (SC/TC/KR/JP) via fallback/0..3, so
# borrowing the theme and those fonts restores both the native look and the CJK
# coverage.
#
# Sizes matter too: base_theme's default font is the 40px menu face, which
# overflows these compact panels. Vanilla uses the 22/26px faces for in-panel
# content, so body text and buttons are set explicitly.

const THEME_PATH := "res://resources/themes/base_theme.tres"
const FONT_TITLE_PATH := "res://resources/fonts/actual/base/font_26_outline.tres"
const FONT_BODY_PATH := "res://resources/fonts/actual/base/font_22.tres"
const FONT_BUTTON_PATH := "res://resources/fonts/actual/base/font_26.tres"
const FONT_SMALL_PATH := "res://resources/fonts/actual/base/font_smallest_text.tres"

const PANEL_SIZE := Vector2(520, 0)
const BUTTON_HEIGHT := 40


# Assign the game theme so the panel and everything under it pick up vanilla's
# button/panel styleboxes and the CJK-capable font chain.
static func apply_game_theme(control: Control) -> void:
        var game_theme = load(THEME_PATH)
        if game_theme != null:
                control.theme = game_theme


static func title_font():
        return load(FONT_TITLE_PATH)


static func body_font():
        return load(FONT_BODY_PATH)


static func button_font():
        return load(FONT_BUTTON_PATH)


static func small_font():
        return load(FONT_SMALL_PATH)


static func style_title(label: Label) -> void:
        label.align = Label.ALIGN_CENTER
        label.autowrap = true
        label.add_font_override("font", title_font())


static func style_body(label: Label) -> void:
        label.align = Label.ALIGN_CENTER
        label.autowrap = true
        label.add_font_override("font", body_font())


static func style_small(label: Label) -> void:
        label.align = Label.ALIGN_CENTER
        label.autowrap = true
        label.add_font_override("font", small_font())


static func style_button(button: Button) -> void:
        button.rect_min_size = Vector2(0, BUTTON_HEIGHT)
        button.add_font_override("font", button_font())


# Build the shared chrome: a dimmed full-screen backdrop with a centered panel
# that the game theme is applied to. Returns [root, column]; `root` starts hidden
# and `column` is the VBox the dialog fills with its own content.
static func build_dialog_frame(host: Control, layer_name: String, layer_index: int) -> Array:
        var layer := CanvasLayer.new()
        layer.name = layer_name
        layer.layer = layer_index
        host.add_child(layer)

        var root := Control.new()
        root.name = layer_name + "Root"
        root.anchor_right = 1.0
        root.anchor_bottom = 1.0
        root.mouse_filter = Control.MOUSE_FILTER_STOP
        root.visible = false
        layer.add_child(root)

        var dim := ColorRect.new()
        dim.name = "Dim"
        dim.anchor_right = 1.0
        dim.anchor_bottom = 1.0
        # Matches vanilla's modal backdrop (popin.tscn uses ~0.86 black).
        dim.color = Color(0, 0, 0, 0.8)
        dim.mouse_filter = Control.MOUSE_FILTER_STOP
        root.add_child(dim)

        var center := CenterContainer.new()
        center.name = "Center"
        center.anchor_right = 1.0
        center.anchor_bottom = 1.0
        center.mouse_filter = Control.MOUSE_FILTER_IGNORE
        root.add_child(center)

        var panel := PanelContainer.new()
        panel.name = "Panel"
        panel.rect_min_size = PANEL_SIZE
        apply_game_theme(panel)
        center.add_child(panel)

        var margin := MarginContainer.new()
        margin.add_constant_override("margin_left", 28)
        margin.add_constant_override("margin_right", 28)
        margin.add_constant_override("margin_top", 20)
        margin.add_constant_override("margin_bottom", 20)
        panel.add_child(margin)

        var column := VBoxContainer.new()
        column.name = "Content"
        column.add_constant_override("separation", 10)
        margin.add_child(column)

        return [root, column]
