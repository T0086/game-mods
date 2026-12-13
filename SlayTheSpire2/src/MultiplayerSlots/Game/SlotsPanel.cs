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

    // 表格列宽：按最长内容定死，每列都对齐，不然玩家 id 一长整行就错位
    private const int ColSlot = 150;
    private const int ColAct = 64;
    private const int ColTime = 156;
    private const int ColPlayers = 470;
    private const int ColOps = 150;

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

        var grid = new GridContainer();
        grid.Columns = 5;
        grid.AddThemeConstantOverride("h_separation", 12);
        grid.AddThemeConstantOverride("v_separation", 6);
        _list.AddChild(grid);

        // 表头
        AddCell(grid, "槽位", ColSlot, true);
        AddCell(grid, "进度", ColAct, true);
        AddCell(grid, "保存时间", ColTime, true);
        AddCell(grid, "玩家", ColPlayers, true);
        AddCell(grid, "操作", ColOps, true);

        foreach (SlotMeta slot in slots)
        {
            bool active = slot.Id == SlotBank.ActiveSlotId;
            string mark = active ? "★ " : string.Empty;
            string slotName = mark + Shorten(slot.Name, 16);

            var nameCell = AddCell(grid, slotName, ColSlot, active);
            nameCell.TooltipText = slot.Id;

            string actText = slot.ActIndex >= 0 ? $"第 {slot.ActIndex + 1} 幕" : "第 ? 幕";
            AddCell(grid, actText, ColAct, false);

            AddCell(grid, string.IsNullOrEmpty(slot.SavedAt) ? "—" : slot.SavedAt, ColTime, false);

            var playersCell = AddCell(grid, FormatPlayers(slot.Players, slot.Names, slot.PlayerCount), ColPlayers, false);
            playersCell.TooltipText = FormatPlayersFull(slot.Players, slot.Names);

            string id = slot.Id;
            var ops = new HBoxContainer();
            ops.CustomMinimumSize = new Vector2(ColOps, 0);
            ops.AddThemeConstantOverride("separation", 6);
            grid.AddChild(ops);

            var load = new Button();
            load.Text = "载入";
            load.Disabled = active;
            load.Pressed += () =>
            {
                SetHint(SlotBank.MarkPending(id)
                    ? $"已排好：关掉游戏再启动，会自动切到 {id}"
                    : $"载入 {id} 失败，看日志");
                Refresh();
            };
            ops.AddChild(load);

            var del = new Button();
            del.Text = "删除";
            del.Pressed += () =>
            {
                SetHint(SlotBank.Delete(id) ? $"已删除 {id}" : $"删除 {id} 失败");
                Refresh();
            };
            ops.AddChild(del);
        }
    }

    /// <summary>一格表格。宽度写死，这样列和列能对上；长文本自己省略，不撑破格子。</summary>
    private static Label AddCell(Container parent, string text, int width, bool strong)
    {
        var label = new Label();
        label.Text = text;
        label.CustomMinimumSize = new Vector2(width, 0);
        label.ClipText = true;                 // 超宽直接裁，不把整行推歪
        label.VerticalAlignment = VerticalAlignment.Center;
        if (strong)
        {
            label.AddThemeColorOverride("font_color", new Color(1f, 0.86f, 0.45f));
        }

        parent.AddChild(label);
        return label;
    }

    /// <summary>太长就砍头留尾加省略号。玩家 id 那种一长串用它压到一格能放下。</summary>
    private static string Shorten(string text, int max)
    {
        if (string.IsNullOrEmpty(text) || text.Length <= max)
        {
            return text ?? string.Empty;
        }

        return text.Substring(0, Math.Max(1, max - 1)) + "…";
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

    /// <summary>职业 id → 中文名。认不出来的职业原样显示，不硬编。</summary>
    private static readonly Dictionary<string, string> ClassNames =
        new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["IRONCLAD"] = "铁甲战士",
            ["SILENT"] = "静默猎手",
            ["DEFECT"] = "故障机器人",
            ["WATCHER"] = "观者",
            ["NECROBINDER"] = "缚灵者",
            ["REGENT"] = "摄政王",
        };

    /// <summary>把「职业:玩家id / ...」拆开，各自留一份。</summary>
    private static List<(string Cls, string Id)> SplitPlayers(string players)
    {
        var list = new List<(string, string)>();
        if (string.IsNullOrWhiteSpace(players))
        {
            return list;
        }

        foreach (string raw in players.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
        {
            string piece = raw.Trim();
            if (piece.Length == 0)
            {
                continue;
            }

            int sep = piece.IndexOf(':');
            if (sep > 0 && sep < piece.Length - 1)
            {
                string head = piece.Substring(0, sep);
                string tail = piece.Substring(sep + 1);
                // 老槽记的是「netId:角色」，新的是「角色:netId」。前半段全是数字就换回来，
                // 免得同一个面板上一半对一半反。
                if (IsAllDigits(head) && !IsAllDigits(tail))
                {
                    list.Add((tail, head));
                }
                else
                {
                    list.Add((head, tail));
                }
            }
            else
            {
                list.Add((piece, string.Empty));
            }
        }

        return list;
    }

    private static bool IsAllDigits(string s)
    {
        if (string.IsNullOrEmpty(s))
        {
            return false;
        }

        foreach (char c in s)
        {
            if (c < '0' || c > '9')
            {
                return false;
            }
        }

        return true;
    }

    private static string ClassName(string cls)
    {
        if (string.IsNullOrEmpty(cls))
        {
            return "未知";
        }

        // 存档和内存里都是「CHARACTER.SILENT」这种全名，只留最后一段
        int dot = cls.LastIndexOf('.');
        if (dot >= 0 && dot < cls.Length - 1)
        {
            cls = cls.Substring(dot + 1);
        }

        return ClassNames.TryGetValue(cls, out string name) ? name : cls;
    }

    /// <summary>「id=昵称;id=昵称」拆成字典。</summary>
    private static Dictionary<string, string> ParseNameMap(string names)
    {
        var map = new Dictionary<string, string>();
        if (string.IsNullOrWhiteSpace(names))
        {
            return map;
        }

        foreach (string piece in names.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
        {
            int sep = piece.IndexOf('=');
            if (sep <= 0 || sep >= piece.Length - 1)
            {
                continue;
            }

            string id = piece.Substring(0, sep).Trim();
            string name = piece.Substring(sep + 1).Trim();
            if (id.Length > 0 && name.Length > 0)
            {
                map[id] = name;
            }
        }

        return map;
    }

    /// <summary>拿不到昵称时的退路：只露 id 后四位，比一长串数字好认。</summary>
    private static string IdTail(string id)
    {
        if (string.IsNullOrEmpty(id))
        {
            return "未知";
        }

        return id.Length <= 4 ? id : "…" + id.Substring(id.Length - 4);
    }

    /// <summary>
    /// 表格里那格玩家：显示「职业：昵称」。昵称是抓槽时问 Steam 要来的；
    /// 当时没拿到（非好友/steam 没起）就退到 id 后四位，不再用「玩家N」占位。
    /// </summary>
    private static string FormatPlayers(string players, string names, int playerCount)
    {
        Dictionary<string, string> nameMap = ParseNameMap(names);
        List<(string Cls, string Id)> list = SplitPlayers(players);
        if (list.Count == 0)
        {
            return playerCount > 0 ? $"{playerCount} 人" : "—";
        }

        var shown = new List<string>();
        foreach ((string cls, string id) in list)
        {
            string who = nameMap.TryGetValue(id, out string nick) && !string.IsNullOrWhiteSpace(nick)
                ? nick
                : IdTail(id);
            shown.Add($"{ClassName(cls)}：{who}");
        }

        string text = string.Join(" / ", shown);
        if (playerCount > list.Count && playerCount > 0)
        {
            text += $" 等 {playerCount} 人";
        }

        return Shorten(text, 40);
    }

    /// <summary>悬停时看到的那份：昵称 + 真实 id 都写出来。</summary>
    private static string FormatPlayersFull(string players, string names)
    {
        Dictionary<string, string> nameMap = ParseNameMap(names);
        List<(string Cls, string Id)> list = SplitPlayers(players);
        if (list.Count == 0)
        {
            return "存档里没记玩家信息";
        }

        var lines = new List<string>();
        foreach ((string cls, string id) in list)
        {
            string nick = nameMap.TryGetValue(id, out string n) && !string.IsNullOrWhiteSpace(n) ? n : "（昵称没拿到）";
            lines.Add($"{ClassName(cls)}：{nick}（{id}）");
        }

        return string.Join("\n", lines);
    }

}
