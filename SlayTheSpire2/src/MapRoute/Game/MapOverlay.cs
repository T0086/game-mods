using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using Godot;
using MapRoute.Core;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Nodes.Screens.Map;

namespace MapRoute.Game;

/// <summary>
/// 地图上的线路高亮 + 图例底下那排筛选按钮。
///
/// 画法（不去自己画线）：游戏在 SetMap 里把每条连接线做成 TextureRect 存进私有字段 _paths
/// （键是 (父坐标, 子坐标)，值是这条线上的贴图列表），整幅图只建一次。
/// 我们通过反射拿到这本字典，把「属于最优路线」的那些贴图的 Modulate 改成路线颜色——
/// 线的位置、点状纹理、抖动都跟游戏自己画的一模一样，关掉时还原原色。
///
/// 筛选：5 种房间 × 最多/最少，可以同时选。多个条件之间是**字典序**：
/// 先点的优先，后面的只在前面打平时才起作用（所以按钮上会显示 1、2、3）。
/// </summary>
internal static class MapOverlay
{
    private const string RootName = "MapRouteButtons";
    private const string LegendTexturePath = "res://images/atlases/ui_atlas.sprites/map/map_legend.tres";

    private static readonly FieldInfo PathsField =
        typeof(NMapScreen).GetField("_paths", BindingFlags.NonPublic | BindingFlags.Instance);

    private sealed class StatDef
    {
        public StatKind Stat;
        public string Icon;
        public Color Color;
        /// <summary>能不能选「最少」。篝火不行：每条路只有一排节点在最后一层，而那一层全是篝火，
        /// 所以任何路线的篝火数都 ≥1，「最少篝火」等于把所有路线都选出来——铺满整张图，没意义。</summary>
        public bool CanMin;
    }

    // 顺序就是按钮从左到右的顺序
    private static readonly StatDef[] Stats =
    {
        new StatDef { Stat = StatKind.Rest, Icon = "rest", Color = new Color(1f, 0.25f, 0.25f), CanMin = false },
        new StatDef { Stat = StatKind.Shop, Icon = "shop", Color = new Color(0.30f, 1f, 0.42f), CanMin = true },
        new StatDef { Stat = StatKind.Elite, Icon = "elite", Color = new Color(0.75f, 0.35f, 1f), CanMin = true },
        new StatDef { Stat = StatKind.Monster, Icon = "monster", Color = new Color(0.30f, 0.65f, 1f), CanMin = true },
        new StatDef { Stat = StatKind.Unknown, Icon = "unknown", Color = new Color(0.25f, 0.90f, 0.85f), CanMin = true },
    };

    /// 多条件合并后只有一条线，用这个颜色
    private static readonly Color CombinedColor = new Color(1f, 0.85f, 0.30f);

    /// 已选条件，按点击先后（字典序：越靠前越优先）
    private static readonly List<RouteCriterion> Active = new List<RouteCriterion>();

    private static MapGraph _graph;
    private static Dictionary<(MapCoord, MapCoord), IReadOnlyList<TextureRect>> _paths;
    private static readonly Dictionary<TextureRect, Color> _originals = new Dictionary<TextureRect, Color>();
    private static readonly Dictionary<(StatKind, Direction), Button> _buttons = new Dictionary<(StatKind, Direction), Button>();
    private static readonly Dictionary<(StatKind, Direction), Label> _badges = new Dictionary<(StatKind, Direction), Label>();
    private static PanelContainer _root;
    private static Control _legend;

    // ---------------------------------------------------------------- 入口

    public static void OnMapShown(NMapScreen screen, MapGraph graph)
    {
        _graph = graph;
        _originals.Clear();
        _paths = ReadPaths();

        EnsureUi(screen);

        // 等一帧：SetMap 里刚建完节点，图例的位置/尺寸可能还没算好
        Callable.From(Apply).CallDeferred();
    }

    // ---------------------------------------------------------------- 计算 + 上色

    private static void Apply()
    {
        if (_legend != null && GodotObject.IsInstanceValid(_legend)) PlaceBelowLegend(_legend);
        RestoreColors();
        RefreshButtonVisuals();

        if (_graph == null || Active.Count == 0)
        {
            Log.Info("[MapRoute] 没有选中筛选条件，不画线");
            return;
        }

        var criteria = new List<RouteCriterion>(Active);
        OptimalRoutes routes = RouteFinder.SolveOptimal(_graph, criteria);
        if (routes.Edges.Count == 0)
        {
            Log.Warn("[MapRoute] 当前条件没有可行的完整路线");
            return;
        }

        Color color = criteria.Count == 1 ? ColorOf(criteria[0].Stat) : CombinedColor;
        var counts = RouteFinder.CountByKind(routes.BestPath);
        Log.Info($"[MapRoute] 筛选 [{string.Join(" > ", criteria.Select(c => c.Label))}] " +
                 $"score={routes.ScoreText} 最优边={routes.Edges.Count} 代表路线实际: " +
                 string.Join(" ", counts.Select(kv => $"{kv.Key}={kv.Value}")));

        var wanted = new Dictionary<(MapCoord, MapCoord), Color>();
        foreach ((MapNode from, MapNode to) in routes.Edges)
        {
            wanted[(new MapCoord { col = from.Col, row = from.Row }, new MapCoord { col = to.Col, row = to.Row })] = color;
        }
        Paint(wanted);
    }

    private static void Paint(Dictionary<(MapCoord, MapCoord), Color> wanted)
    {
        if (_paths == null) return;
        int painted = 0;
        foreach (var kv in wanted)
        {
            if (!_paths.TryGetValue(kv.Key, out IReadOnlyList<TextureRect> rects)) continue;
            foreach (TextureRect rect in rects)
            {
                if (rect == null || !GodotObject.IsInstanceValid(rect)) continue;
                if (!_originals.ContainsKey(rect)) _originals[rect] = rect.Modulate;
                rect.Modulate = kv.Value;
                painted++;
            }
        }
        Log.Info($"[MapRoute] 上色 {painted} 段线（命中 {wanted.Count} 条边）");
    }

    private static void RestoreColors()
    {
        if (_paths == null) return;
        foreach (var kv in _paths)
        {
            foreach (TextureRect rect in kv.Value)
            {
                if (rect == null || !GodotObject.IsInstanceValid(rect)) continue;
                if (_originals.TryGetValue(rect, out Color origin)) rect.Modulate = origin;
            }
        }
    }

    private static Dictionary<(MapCoord, MapCoord), IReadOnlyList<TextureRect>> ReadPaths()
    {
        if (PathsField == null)
        {
            Log.Error("[MapRoute] 找不到 NMapScreen._paths —— 游戏版本变了？本版不做线路高亮");
            return null;
        }
        try
        {
            return PathsField.GetValue(NMapScreen.Instance) as
                Dictionary<(MapCoord, MapCoord), IReadOnlyList<TextureRect>>;
        }
        catch (Exception ex)
        {
            Log.Error("[MapRoute] 读 _paths 失败：" + ex);
            return null;
        }
    }

    private static Color ColorOf(StatKind stat)
    {
        foreach (StatDef def in Stats)
            if (def.Stat == stat) return def.Color;
        return Colors.White;
    }

    // ---------------------------------------------------------------- 按钮

    /// <summary>图例底下那块羊皮纸 + 两排按钮：上排「最多」，下排「最少」。只建一次，换图换幕复用。</summary>
    private static void EnsureUi(NMapScreen screen)
    {
        Control legend = screen.GetNodeOrNull<Control>("%MapLegend");
        if (legend == null)
        {
            Log.Warn("[MapRoute] 没找到 %MapLegend，跳过按钮");
            return;
        }

        if (_root != null && GodotObject.IsInstanceValid(_root) && _root.GetParent() == legend)
        {
            PlaceBelowLegend(legend);
            return;
        }

        _buttons.Clear();
        _badges.Clear();
        _root = null;

        var style = new StyleBoxTexture { Texture = GD.Load<Texture2D>(LegendTexturePath) };
        style.SetContentMarginAll(12);
        _root = new PanelContainer { Name = RootName, MouseFilter = Control.MouseFilterEnum.Pass };
        _root.AddThemeStyleboxOverride("panel", style);
        legend.AddChild(_root);
        _legend = legend;
        // 面板尺寸要等布局算完才有值，尺寸一变就重新对齐
        _root.Resized += () => PlaceBelowLegend(_legend);

        var column = new VBoxContainer();
        column.AddThemeConstantOverride("separation", 4);
        _root.AddChild(column);

        // 两排按钮。下排少了「最少篝火」，两端各塞一个同宽的占位，让它和上排居中对齐
        foreach (Direction dir in new[] { Direction.Max, Direction.Min })
        {
            var row = new HBoxContainer();
            row.AddThemeConstantOverride("separation", 2);
            column.AddChild(row);
            if (dir == Direction.Min) row.AddChild(new Control { CustomMinimumSize = new Vector2(34f, 1f) });
            foreach (StatDef def in Stats)
            {
                if (dir == Direction.Min && !def.CanMin) continue;
                row.AddChild(MakeButton(def, dir));
            }
            if (dir == Direction.Min) row.AddChild(new Control { CustomMinimumSize = new Vector2(34f, 1f) });
        }

        PlaceBelowLegend(legend);
    }

    private static Button MakeButton(StatDef def, Direction dir)
    {
        var button = new Button
        {
            ToggleMode = true,
            FocusMode = Control.FocusModeEnum.None,
            CustomMinimumSize = new Vector2(34f, 34f),
            TooltipText = (dir == Direction.Max ? "最多" : "最少") + def.Stat,
            Icon = GD.Load<Texture2D>($"res://images/atlases/ui_atlas.sprites/map/icons/map_{def.Icon}.tres"),
            ExpandIcon = true,
            IconAlignment = HorizontalAlignment.Center,
        };
        button.AddThemeStyleboxOverride("normal", new StyleBoxEmpty());
        button.AddThemeStyleboxOverride("hover", BorderBox(new Color(1f, 1f, 1f, 0.22f), Colors.White));
        button.AddThemeStyleboxOverride("pressed", BorderBox(new Color(def.Color.R, def.Color.G, def.Color.B, 0.30f), def.Color));
        button.AddThemeStyleboxOverride("disabled", new StyleBoxEmpty());

        button.Toggled += pressed => OnToggle(def.Stat, dir, pressed);
        _buttons[(def.Stat, dir)] = button;

        // 优先级序号：画在按钮内侧右上角，别放外面——会被底板的边裁掉
        var badge = new Label
        {
            Text = "",
            Position = new Vector2(20f, -2f),
            MouseFilter = Control.MouseFilterEnum.Ignore,
        };
        badge.AddThemeFontSizeOverride("font_size", 13);
        badge.AddThemeColorOverride("font_color", def.Color);
        badge.AddThemeColorOverride("font_outline_color", Colors.Black);
        badge.AddThemeConstantOverride("outline_size", 4);
        button.AddChild(badge);
        _badges[(def.Stat, dir)] = badge;

        return button;
    }

    private static StyleBoxFlat BorderBox(Color fill, Color border)
    {
        var box = new StyleBoxFlat { BgColor = fill, BorderColor = border };
        box.SetBorderWidthAll(2);
        box.SetCornerRadiusAll(6);
        return box;
    }

    private static void OnToggle(StatKind stat, Direction dir, bool pressed)
    {
        if (pressed)
        {
            // 同一种房间只能选一个方向：把反方向先关掉
            foreach (Direction other in new[] { Direction.Max, Direction.Min })
            {
                if (!(other == dir) && _buttons.TryGetValue((stat, other), out Button b) && b.ButtonPressed)
                    b.SetPressedNoSignal(false);
            }
            Active.RemoveAll(c => c.Stat == stat);
            Active.Add(new RouteCriterion(stat, dir));
        }
        else
        {
            Active.RemoveAll(c => c.Stat == stat && c.Dir == dir);
        }
        Apply();
    }

    private static void RefreshButtonVisuals()
    {
        foreach (var kv in _buttons)
        {
            if (!GodotObject.IsInstanceValid(kv.Value)) continue;
            int index = Active.FindIndex(c => c.Stat == kv.Key.Item1 && c.Dir == kv.Key.Item2);
            kv.Value.SetPressedNoSignal(index >= 0);
            if (_badges.TryGetValue(kv.Key, out Label badge) && GodotObject.IsInstanceValid(badge))
                badge.Text = index >= 0 ? (index + 1).ToString() : "";
        }
    }

    private static void PlaceBelowLegend(Control legend)
    {
        if (_root == null || !GodotObject.IsInstanceValid(_root)) return;
        float bottom = 0f;
        foreach (Node child in legend.GetChildren())
        {
            if (child == _root) continue;
            if (child is Control ctl) bottom = Math.Max(bottom, ctl.Position.Y + ctl.Size.Y);
        }
        // 居中挂到图例正下方：图例是右侧那块羊皮纸，宽度拿它的 Size 算
        float width = _root.Size.X > 0f ? _root.Size.X : 180f;
        float x = Math.Max(0f, (legend.Size.X - width) * 0.5f);
        _root.Position = new Vector2(x, bottom + 8f);
    }
}
