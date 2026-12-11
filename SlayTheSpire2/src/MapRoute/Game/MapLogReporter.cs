using System;
using System.Collections.Generic;
using System.Linq;
using MapRoute.Core;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Map;

namespace MapRoute.Game;

/// <summary>
/// 日志：地图网格快照（离线能复现这张图）+ 五种房间各自的「最多」结果。
/// 网格快照是给 tools\render.py 读的，也是唯一能离线核对「游戏里那张图和我算的是不是同一张」的东西。
/// </summary>
internal static class MapLogReporter
{
    public static MapGraph Report(ActMap map)
    {
        // 地图还没生成时游戏用的是 NullActMap.Instance，这种空图没有起点/终点，直接跳过
        if (map == null || map is NullActMap || map.StartingMapPoint == null || map.BossMapPoint == null)
        {
            Log.Info("[MapRoute] SetMap 收到空图，跳过分析");
            return null;
        }

        MapGraph graph = GameMapAdapter.FromActMap(map);
        int width = map.GetColumnCount();
        int rows = graph.RowCount;

        Log.Info($"[MapRoute] ===== 地图分析 行数={rows} 列数={width} 起点={Coord(map.StartingMapPoint)} 终点={Coord(graph.SecondBoss != null ? map.SecondBossMapPoint : map.BossMapPoint)} =====");

        int lastRow = rows + (graph.SecondBoss != null ? 1 : 0);
        for (int row = 0; row <= lastRow; row++)
        {
            var cells = new System.Text.StringBuilder();
            for (int col = 0; col < width; col++)
            {
                MapNode n = graph.All.FirstOrDefault(x => x.Col == col && x.Row == row);
                cells.Append(n == null ? "." : GameMapAdapter.Glyph(n.Kind).ToString());
            }
            Log.Info($"[MapRoute] r{row,2} {cells}");
        }

        Log.Info($"[MapRoute] 后置商店阈值：行号 >= {RouteFinder.LateThreshold(graph)}（总行数 {rows} 的 2/3）");
        foreach (StatKind stat in Enum.GetValues(typeof(StatKind)))
        {
            var criteria = new[] { new RouteCriterion(stat, Direction.Max) };
            OptimalRoutes r = RouteFinder.SolveOptimal(graph, criteria);
            var counts = RouteFinder.CountByKind(r.BestPath);
            string detail = string.Join(" ", counts.Select(kv => $"{kv.Key}={kv.Value}"));
            Log.Info($"[MapRoute] 最多{stat}：score={r.ScoreText} 最优边={r.Edges.Count} 节点={r.Nodes.Count} 代表路线实际: {detail}");
        }
        Log.Info("[MapRoute] ===== 分析结束 =====");
        return graph;
    }

    private static string Coord(MapPoint p) => p == null ? "<null>" : $"{p.coord.col},{p.coord.row}";
}
