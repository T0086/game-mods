using System;
using System.Collections.Generic;
using Godot;
using MegaCrit.Sts2.Core.Logging;

namespace MultiplayerSlots;

/// <summary>
/// 槽位面板：暂停菜单里点「多人存档槽」打开。
/// 一行一个槽：名字 / 第几幕 / 时间 / 人数 / 角色 —— 右边「载入」「删除」。
/// 顶部两个动作：把当前局另存为新槽、把当前局写回当前槽。
/// </summary>
internal static class SlotsPanel
{
    private static CanvasLayer _layer;
    private static VBoxContainer _list;
    private static Label _hint;

    public static void Toggle(Node parent)
    {
        if (_layer != null && GodotObject.IsInstanceValid(_layer))
        {
            _layer.QueueFree();
            _layer = null;
            return;
        }

        var layer = new CanvasLayer();
        layer.Layer = 120;
        parent.AddChild(layer);
        _layer = layer;

        // 半透明黑底：不然面板上的字直接压在暂停菜单上，看不清
        var backdrop = new ColorRect();
        backdrop.Color = new Color(0f, 0f, 0f, 0.78f);
        backdrop.SetAnchorsPreset(Control.LayoutPreset.FullRect);
        backdrop.MouseFilter = Control.MouseFilterEnum.Stop;
        layer.AddChild(backdrop);

        var theme = FindTheme(parent);
        var panel = new PanelContainer();
        var style = new StyleBoxFlat();
        style.BgColor = new Color(0.10f, 0.12f, 0.14f, 0.98f);
        style.SetCornerRadiusAll(8);
        style.SetContentMarginAll(14);
        panel.AddThemeStyleboxOverride("panel", style);
        if (theme != null)
        {
            panel.Theme = theme;
        }

        panel.SetAnchorsPreset(Control.LayoutPreset.TopLeft);
        panel.Position = new Vector2(420, 90);
        panel.CustomMinimumSize = new Vector2(1080, 700);
        layer.AddChild(panel);

        var box = new VBoxContainer();
        box.AddThemeConstantOverride("separation", 8);
        panel.AddChild(box);

        var title = new Label();
        title.Text = "多人存档槽";
        box.AddChild(title);

        var actions = new HBoxContainer();
        box.AddChild(actions);

        var saveNew = new Button();
        saveNew.Text = "把当前局存成新槽";
        saveNew.Pressed += () =>
        {
            string id = "slot-" + DateTime.Now.ToString("MMdd-HHmmss");
            if (SlotBank.Capture(id, id, -1, 0, string.Empty))
            {
                SetHint($"已存为新槽 {id}");
            }
            else
            {
                SetHint("存失败：看日志（多半是当前没有多人存档）");
            }

            Refresh();
        };
        actions.AddChild(saveNew);

        var saveHere = new Button();
        saveHere.Text = "写回当前槽";
        saveHere.Pressed += () =>
        {
            string id = SlotBank.ActiveSlotId;
            SetHint(SlotBank.Capture(id, id, -1, 0, string.Empty) ? $"已写回 {id}" : "写回失败：看日志");
            Refresh();
        };
        actions.AddChild(saveHere);

        var backup = new Button();
        backup.Text = "备份当前存档";
        backup.Pressed += () =>
        {
            int n = SlotBank.BackupCurrent();
            SetHint(n > 0 ? $"已把当前存档备份 {n} 份到 mods-storage（不会被云同步动）" : "备份失败：没有可备份的存档，看日志");
            Refresh();
        };
        actions.AddChild(backup);

        var close = new Button();
        close.Text = "关闭";
        close.Pressed += () =>
        {
            if (_layer != null && GodotObject.IsInstanceValid(_layer))
            {
                _layer.QueueFree();
                _layer = null;
            }
        };
        actions.AddChild(close);

        _hint = new Label();
        _hint.Text = $"当前槽：{SlotBank.ActiveSlotId}　存档目录：{SlotBank.RootDir ?? "（没找到）"}";
        box.AddChild(_hint);

        var scroll = new ScrollContainer();
        scroll.CustomMinimumSize = new Vector2(1060, 560);
        box.AddChild(scroll);

        _list = new VBoxContainer();
        _list.CustomMinimumSize = new Vector2(1040, 0);
        scroll.AddChild(_list);

        Refresh();
        Log.Info("[MultiplayerSlots] 槽位面板已打开");
    }

    private static void Refresh()
    {
        if (_list == null || !GodotObject.IsInstanceValid(_list))
        {
            return;
        }

        foreach (Node child in _list.GetChildren())
        {
            child.QueueFree();
        }

        List<SlotMeta> slots = SlotBank.List();
        if (slots.Count == 0)
        {
            var empty = new Label();
            empty.Text = "还没有槽。先玩一局多人、或在上面点「把当前局存成新槽」。";
            _list.AddChild(empty);
            return;
        }

        foreach (SlotMeta slot in slots)
        {
            var row = new HBoxContainer();
            row.AddThemeConstantOverride("separation", 10);

            var label = new Label();
            string mark = slot.Id == SlotBank.ActiveSlotId ? "★ " : "　";
            string actText = slot.ActIndex >= 0 ? $"第 {slot.ActIndex + 1} 幕" : "第 ? 幕";
            string peopleText = slot.PlayerCount > 0 ? $"{slot.PlayerCount} 人" : "人数未知";
            label.Text = $"{mark}{slot.Name}　{actText}　{slot.SavedAt}　{peopleText}　{slot.Players}";
            label.CustomMinimumSize = new Vector2(760, 0);
            row.AddChild(label);

            string id = slot.Id;
            var load = new Button();
            load.Text = "载入";
            load.Pressed += () =>
            {
                SetHint(SlotBank.LoadInto(id)
                    ? $"已把 {id} 盖回当前存档：回主菜单点「继续」就是这一局"
                    : $"载入 {id} 失败，看日志");
                Refresh();
            };
            row.AddChild(load);

            var del = new Button();
            del.Text = "删除";
            del.Pressed += () =>
            {
                SetHint(SlotBank.Delete(id) ? $"已删除 {id}" : $"删除 {id} 失败");
                Refresh();
            };
            row.AddChild(del);

            _list.AddChild(row);
        }
    }

    private static void SetHint(string text)
    {
        if (_hint != null && GodotObject.IsInstanceValid(_hint))
        {
            _hint.Text = text;
        }

        Log.Info("[MultiplayerSlots] " + text);
    }

    private static Theme FindTheme(Node from)
    {
        try
        {
            Node node = from;
            while (node != null)
            {
                if (node is Control control && control.Theme != null)
                {
                    return control.Theme;
                }

                node = node.GetParent();
            }

            return ThemeDB.GetProjectTheme();
        }
        catch (Exception)
        {
            return null;
        }
    }
}
