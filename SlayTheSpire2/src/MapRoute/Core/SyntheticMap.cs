using System;
using System.Collections.Generic;
using System.Linq;

namespace MapRoute.Core;

/// <summary>
/// 照 StandardActMap.GenerateMap 的规则造一张合成地图，只用于离线自测。
/// 规则来源（2026-11-26 反编译 sts2.dll 确认）：
///   宽 7 列；起点 (col,0) 连到第 1 行全部节点；7 条路径各自从第 1 行随机列往上走，每步 col 变化 -1/0/+1；
///   不允许交叉（HasInvalidCrossover）；最后一行全部 RestSite，倒数第 7 行 Treasure，第 1 行 Monster。
/// </summary>
public static class SyntheticMap
{
    public static MapGraph Build(Random rng, int pointRows = 16, int width = 7)
    {
        var graph = new MapGraph();
        var grid = new MapNode[width, pointRows + 2];

        MapNode GetOrCreate(int col, int row)
        {
            if (col < 0 || col >= width || row < 0 || row > pointRows + 1) return null;
            MapNode n = grid[col, row];
            if (n != null) return n;
            n = new MapNode(col, row, PointKind.Unknown);
            grid[col, row] = n;
            graph.Add(n);
            return n;
        }

        MapNode start = GetOrCreate(width / 2, 0);
        start.Kind = PointKind.Ancient;
        graph.Start = start;
        MapNode boss = GetOrCreate(width / 2, pointRows + 1);
        boss.Kind = PointKind.Boss;
        graph.Boss = boss;

        bool HasInvalidCrossover(MapNode current, int targetCol)
        {
            int d = targetCol - current.Col;
            if (d == 0) return false;
            MapNode side = grid[targetCol, current.Row];
            if (side == null) return false;
            foreach (MapNode child in side.Children)
                if (child.Col - side.Col == -d) return true;
            return false;
        }

        var starts = new List<MapNode>();
        for (int i = 0; i < width; i++)
        {
            MapNode p = GetOrCreate(rng.Next(width), 1);
            if (i == 1)
            {
                int guard = 0;
                while (starts.Contains(p) && guard++ < 100)
                    p = GetOrCreate(rng.Next(width), 1);
            }
            starts.Add(p);

            MapNode cur = p;
            while (cur.Row < pointRows)
            {
                var options = new List<int> { -1, 0, 1 };
                // Fisher-Yates 打乱
                for (int k = options.Count - 1; k > 0; k--)
                {
                    int j = rng.Next(k + 1);
                    (options[k], options[j]) = (options[j], options[k]);
                }
                MapNode next = null;
                foreach (int dx in options)
                {
                    int col = Math.Max(0, Math.Min(width - 1, cur.Col + dx));
                    if (HasInvalidCrossover(cur, col)) continue;
                    next = GetOrCreate(col, cur.Row + 1);
                    break;
                }
                if (next == null) next = GetOrCreate(cur.Col, cur.Row + 1);
                cur.Children.Add(next);
                cur = next;
            }
        }

        // 最后一行的点都连到 Boss
        for (int c = 0; c < width; c++)
        {
            MapNode n = grid[c, pointRows];
            if (n != null) n.Children.Add(boss);
        }
        // 起点连到第 1 行全部点
        for (int c = 0; c < width; c++)
        {
            MapNode n = grid[c, 1];
            if (n != null) start.Children.Add(n);
        }

        // 固定行
        for (int c = 0; c < width; c++)
        {
            if (grid[c, pointRows] != null) grid[c, pointRows].Kind = PointKind.Rest;
            if (grid[c, pointRows - 6] != null) grid[c, pointRows - 6].Kind = PointKind.Treasure;
            if (grid[c, 1] != null) grid[c, 1].Kind = PointKind.Monster;
        }
        // 其余随机（不追求和游戏分布一致，只要能造出各种路径）
        var pool = new[] { PointKind.Monster, PointKind.Monster, PointKind.Unknown, PointKind.Shop, PointKind.Elite, PointKind.Rest };
        foreach (MapNode n in graph.All)
        {
            if (n.Kind != PointKind.Unknown) continue;
            n.Kind = pool[rng.Next(pool.Length)];
        }
        return graph;
    }

    /// <summary>枚举 Start → 终点 的全部路径（穷举对照组用）。</summary>
    public static List<List<MapNode>> EnumeratePaths(MapGraph graph, int cap, out bool truncated)
    {
        var all = new List<List<MapNode>>();
        var stack = new List<MapNode>();
        bool cut = false;

        void Dfs(MapNode node)
        {
            if (all.Count >= cap) { cut = true; return; }
            stack.Add(node);
            if (node == graph.Terminal)
            {
                all.Add(new List<MapNode>(stack));
            }
            else
            {
                foreach (MapNode child in node.Children)
                {
                    Dfs(child);
                    if (cut) { stack.RemoveAt(stack.Count - 1); return; }
                }
            }
            stack.RemoveAt(stack.Count - 1);
        }

        Dfs(graph.Start);
        truncated = cut;
        return all;
    }
}
