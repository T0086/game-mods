using System;
using System.Collections.Generic;
using System.Linq;

namespace MapRoute.Core;

/// <summary>统计哪一种房间。</summary>
public enum StatKind
{
    /// 篝火（游戏里的 RestSite）
    Rest,
    /// 商店
    Shop,
    /// 精英
    Elite,
    /// 小怪
    Monster,
    /// 问号（游戏里的 Unknown）
    Unknown,
}

/// <summary>最多（+1）还是最少（-1）。</summary>
public enum Direction
{
    Max,
    Min,
}

/// <summary>
/// 一条筛选条件：统计哪一种房间、要最多还是最少。
/// 多个条件之间是「字典序」：列表里靠前的条件优先，后面的只在前面打平时才起作用。
/// </summary>
public readonly struct RouteCriterion
{
    public readonly StatKind Stat;
    public readonly Direction Dir;

    public RouteCriterion(StatKind stat, Direction dir)
    {
        Stat = stat;
        Dir = dir;
    }

    /// 统一成「越大越好」：要最少就是把计数取负。
    public int Sign => Dir == Direction.Max ? 1 : -1;

    public string Label
    {
        get
        {
            string stat = Stat switch
            {
                StatKind.Rest => "篝火",
                StatKind.Shop => "商店",
                StatKind.Elite => "精英",
                StatKind.Monster => "小怪",
                _ => "问号",
            };
            return (Dir == Direction.Max ? "最多" : "最少") + stat;
        }
    }

    public override string ToString() => Label;
}

/// <summary>
/// 「所有并列最优路线」的结果：最优分（每个条件一个分量）+ 属于任意一条最优路线的边集合。
/// 边集合而不是路线列表——并列最优可能几十条，重叠线段合并成集合才不会重复画。
/// </summary>
public sealed class OptimalRoutes
{
    public IReadOnlyList<RouteCriterion> Criteria;
    public int[] Score;
    public readonly HashSet<(MapNode From, MapNode To)> Edges = new HashSet<(MapNode, MapNode)>();
    public readonly HashSet<MapNode> Nodes = new HashSet<MapNode>();

    /// 某条最优路线（代表性的一条）。
    public List<MapNode> BestPath = new List<MapNode>();

    public string ScoreText => Score == null ? "null" : string.Join(",", Score);

    public override string ToString() =>
        $"[{string.Join(" > ", Criteria ?? new List<RouteCriterion>())}]: score=({ScoreText}) edges={Edges.Count}";
}

public static class RouteFinder
{
    /// <summary>「后置商店」的判定阈值：行号 ≥ 这个值算末段。默认总行数 2/3（向下取整）。</summary>
    public static int LateThreshold(MapGraph graph) => (int)Math.Floor(graph.RowCount * 2.0 / 3.0);

    /// <summary>一个节点对某条条件的贡献。只有「末段商店」是行号敏感的，其余就是 0/±1。</summary>
    public static int Contribution(MapNode node, RouteCriterion criterion, int lateThreshold)
    {
        bool hit = criterion.Stat switch
        {
            StatKind.Rest => node.Kind == PointKind.Rest,
            StatKind.Shop => node.Kind == PointKind.Shop && node.Row >= lateThreshold, // 后置商店
            StatKind.Elite => node.Kind == PointKind.Elite,
            StatKind.Monster => node.Kind == PointKind.Monster,
            StatKind.Unknown => node.Kind == PointKind.Unknown,
            _ => false,
        };
        return hit ? criterion.Sign : 0;
    }

    private static int[] Zero(int n) => new int[n];

    private static int[] Add(int[] a, int[] b)
    {
        var r = new int[a.Length];
        for (int i = 0; i < a.Length; i++) r[i] = a[i] + b[i];
        return r;
    }

    /// <summary>字典序比较：分量越大越好，第一个不相等的分量决定胜负。</summary>
    public static int Compare(int[] a, int[] b)
    {
        for (int i = 0; i < a.Length; i++)
        {
            if (a[i] != b[i]) return a[i] > b[i] ? 1 : -1;
        }
        return 0;
    }

    private static bool Same(int[] a, int[] b) => Compare(a, b) == 0;

    /// <summary>
    /// 求「所有并列最优路线」经过的边。
    ///
    /// 两遍 DP（分量都是「可加的计数」，所以整套是单调的，两遍 DP 才成立）：
    ///   down[n] = 从 n 走到终点能拿到的最好分（含 n 自己）
    ///   up[n]   = 从起点走到 n 能拿到的最好分（含 n 自己）
    /// 一条边 (u→v) 落在某条最优路线上的充要条件：合并(up[u], down[v]) == 全局最优。
    /// —— up 是最优前缀、down 是最优后缀，接起来就是一条真实路线；等于最优分，说明这条边确实在最优线路上。
    ///
    /// ⚠ 这里所有条件都必须是「可加的计数」，不能混「取最大值」那类指标（比如「最晚商店的行号」）：
    /// 字典序 + 取最大 的组合不单调，会在前缀打平时把后面的分量剪掉，导致漏边。
    /// </summary>
    public static OptimalRoutes SolveOptimal(MapGraph graph, IReadOnlyList<RouteCriterion> criteria)
    {
        var result = new OptimalRoutes { Criteria = criteria };
        if (criteria == null || criteria.Count == 0) return result;

        int k = criteria.Count;
        int thr = LateThreshold(graph);
        MapNode terminal = graph.Terminal;

        int[] Contrib(MapNode n)
        {
            var v = new int[k];
            for (int i = 0; i < k; i++) v[i] = Contribution(n, criteria[i], thr);
            return v;
        }

        // ---- 向下的 DP ----
        var down = new Dictionary<MapNode, int[]> { [terminal] = Zero(k) };
        foreach (MapNode node in graph.All.Where(n => n != terminal && n.Row < terminal.Row)
                                          .OrderByDescending(n => n.Row).ThenBy(n => n.Col))
        {
            int[] tail = null;
            foreach (MapNode child in node.Children.OrderBy(c => c.Col))
            {
                if (!down.TryGetValue(child, out int[] v)) continue;
                if (tail == null || Compare(v, tail) > 0) tail = v;
            }
            if (tail == null) continue;
            down[node] = Add(Contrib(node), tail);
        }

        // ---- 向上的 DP ----
        var up = new Dictionary<MapNode, int[]>();
        up[graph.Start] = Contrib(graph.Start);
        foreach (MapNode node in graph.All.Where(n => n.Row < terminal.Row)
                                          .OrderBy(n => n.Row).ThenBy(n => n.Col))
        {
            if (!up.TryGetValue(node, out int[] prefix)) continue;
            foreach (MapNode child in node.Children)
            {
                int[] candidate = Add(prefix, Contrib(child));
                if (!up.TryGetValue(child, out int[] cur) || Compare(candidate, cur) > 0)
                    up[child] = candidate;
            }
        }

        if (!up.TryGetValue(terminal, out int[] best))
            return result; // 没有通路

        result.Score = best;

        // ---- 挑出所有属于最优路线的边 ----
        foreach (MapNode node in graph.All)
        {
            if (!up.TryGetValue(node, out int[] prefix)) continue;
            foreach (MapNode child in node.Children)
            {
                if (!down.TryGetValue(child, out int[] suffix)) continue;
                if (!Same(Add(prefix, suffix), best)) continue;
                result.Edges.Add((node, child));
                result.Nodes.Add(node);
                result.Nodes.Add(child);
            }
        }

        result.BestPath = BestPathFromEdges(graph, result);
        return result;
    }

    /// <summary>
    /// 还原一条代表性最优路线：沿「已确认属于最优路线的边」从起点往下走。
    /// 好处是代表路线一定落在画出来的线里，日志和 UI 不会互相矛盾。
    /// </summary>
    private static List<MapNode> BestPathFromEdges(MapGraph graph, OptimalRoutes routes)
    {
        var path = new List<MapNode> { graph.Start };
        MapNode cur = graph.Start;
        int guard = 0;
        while (cur != graph.Terminal && guard++ < 512)
        {
            MapNode next = null;
            foreach (MapNode child in cur.Children.OrderBy(c => c.Col))
            {
                if (!routes.Edges.Contains((cur, child))) continue;
                next = child;
                break;
            }
            if (next == null) break;
            path.Add(next);
            cur = next;
        }
        return path;
    }

    /// <summary>
    /// 给一条现成的路径打分（与 DP 用同一套规则）。
    /// 穷举对照组用它对每条路径打分，再跟 DP 的结果比——两边算法独立，才能互相验证。
    /// </summary>
    public static int[] ScorePath(MapGraph graph, IReadOnlyList<RouteCriterion> criteria, IEnumerable<MapNode> path)
    {
        int k = criteria.Count;
        int thr = LateThreshold(graph);
        int[] acc = Zero(k);
        foreach (MapNode n in path)
        {
            if (n == graph.Terminal) continue;
            for (int i = 0; i < k; i++) acc[i] += Contribution(n, criteria[i], thr);
        }
        return acc;
    }

    /// <summary>一条路上各种房间的实际个数（给日志/UI 显示用，不参与打分）。</summary>
    public static Dictionary<StatKind, int> CountByKind(IEnumerable<MapNode> path)
    {
        var dict = new Dictionary<StatKind, int>();
        foreach (StatKind k in Enum.GetValues(typeof(StatKind))) dict[k] = 0;
        foreach (MapNode n in path)
        {
            switch (n.Kind)
            {
                case PointKind.Rest: dict[StatKind.Rest]++; break;
                case PointKind.Shop: dict[StatKind.Shop]++; break;
                case PointKind.Elite: dict[StatKind.Elite]++; break;
                case PointKind.Monster: dict[StatKind.Monster]++; break;
                case PointKind.Unknown: dict[StatKind.Unknown]++; break;
            }
        }
        return dict;
    }
}
