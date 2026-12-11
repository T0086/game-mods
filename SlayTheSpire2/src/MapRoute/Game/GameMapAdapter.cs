using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Map;

namespace MapRoute.Game;

/// <summary>
/// 把游戏的 ActMap 转成本工程的纯图结构（Core 里那套不依赖游戏 dll 的）。
/// 游戏侧的事实（2026-11-26 反编译确认）：
///   ActMap.Grid[col,row]，行 0 = 起点(Ancient)，行 GetRowCount()-1 = 最后一排点，行 GetRowCount() = Boss，
///   双 Boss 模式还有行 GetRowCount()+1；MapPointType 的取值是
///   Unassigned / Unknown / Shop / Treasure / RestSite / Monster / Elite / Boss / Ancient。
/// </summary>
internal static class GameMapAdapter
{
    public static Core.MapGraph FromActMap(ActMap map)
    {
        var graph = new Core.MapGraph();
        var byPoint = new Dictionary<MapPoint, Core.MapNode>();

        Core.MapNode Conv(MapPoint p)
        {
            if (p == null) return null;
            if (byPoint.TryGetValue(p, out Core.MapNode existing)) return existing;
            var node = new Core.MapNode(p.coord.col, p.coord.row, ToKind(p.PointType));
            byPoint[p] = node;
            graph.Add(node);
            // 递归建子节点：地图是 DAG，同一节点只会被建一次
            foreach (MapPoint child in p.Children)
                node.Children.Add(Conv(child));
            return node;
        }

        graph.Start = Conv(map.StartingMapPoint);
        graph.Boss = Conv(map.BossMapPoint);
        graph.SecondBoss = map.SecondBossMapPoint != null ? Conv(map.SecondBossMapPoint) : null;

        // 兜底：万一有节点没从起点链到，也补进来（只建节点不建边，不影响可达性）
        foreach (MapPoint p in map.GetAllMapPoints())
        {
            if (!byPoint.ContainsKey(p)) Conv(p);
        }

        return graph;
    }

    private static Core.PointKind ToKind(MapPointType type)
    {
        switch (type)
        {
            case MapPointType.Shop: return Core.PointKind.Shop;
            case MapPointType.Treasure: return Core.PointKind.Treasure;
            case MapPointType.RestSite: return Core.PointKind.Rest;
            case MapPointType.Monster: return Core.PointKind.Monster;
            case MapPointType.Elite: return Core.PointKind.Elite;
            case MapPointType.Boss: return Core.PointKind.Boss;
            case MapPointType.Ancient: return Core.PointKind.Ancient;
            default: return Core.PointKind.Unknown;
        }
    }

    public static char Glyph(Core.PointKind kind)
    {
        switch (kind)
        {
            case Core.PointKind.Rest: return '火';
            case Core.PointKind.Shop: return '商';
            case Core.PointKind.Elite: return '精';
            case Core.PointKind.Treasure: return '宝';
            case Core.PointKind.Monster: return '怪';
            case Core.PointKind.Boss: return 'B';
            case Core.PointKind.Ancient: return 'A';
            default: return '?';
        }
    }
}
