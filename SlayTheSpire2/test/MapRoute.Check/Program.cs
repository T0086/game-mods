using System;
using System.Collections.Generic;
using System.Linq;
using MapRoute.Core;

// 对照组：穷举所有路径打分，跟动态规划的结果逐条比对。
// 两边算法独立——穷举不看 DP 的中间状态，DP 不枚举路径。
//
// 用法：MapRoute.Check [seed数] [行数]
//   行数越多路径越多，穷举会触发上限；截断的图只验「DP 给的路径合法」，不验最优性
//   （拿被截断的穷举去比最优性是错的——第一版就是这么假失败的）。

int seeds = args.Length > 0 ? int.Parse(args[0]) : 300;
int pointRows = args.Length > 1 ? int.Parse(args[1]) : 10;
const int cap = 400000;

// 每个种子试几组条件（含「最少」和字典序组合）
var statPool = new[]
{
    StatKind.Rest, StatKind.Shop, StatKind.Elite, StatKind.Monster, StatKind.Unknown,
};

int failures = 0;
int skipped = 0;
int combos = 0;
int maxPaths = 0;
long totalPaths = 0;
int maxOptimalEdges = 0;

Console.WriteLine($"== 自测：{seeds} 张合成地图（7 列 / {pointRows} 行点 / Boss 在 {pointRows + 1} 行）==");

for (int seed = 1; seed <= seeds; seed++)
{
    var rng = new Random(seed);
    MapGraph graph = SyntheticMap.Build(rng, pointRows);
    List<List<MapNode>> paths = SyntheticMap.EnumeratePaths(graph, cap, out bool truncated);
    maxPaths = Math.Max(maxPaths, paths.Count);
    totalPaths += paths.Count;
    if (truncated) skipped++;

    var criteriaSets = new List<RouteCriterion[]>
    {
        new[] { new RouteCriterion(StatKind.Rest, Direction.Max) },
        new[] { new RouteCriterion(StatKind.Elite, Direction.Max) },
        new[] { new RouteCriterion(StatKind.Shop, Direction.Max) },
        new[] { new RouteCriterion(StatKind.Monster, Direction.Max) },
        new[] { new RouteCriterion(StatKind.Unknown, Direction.Max) },
        new[] { new RouteCriterion(StatKind.Elite, Direction.Min) },
        new[] { new RouteCriterion(StatKind.Monster, Direction.Min) },
        new[]
        {
            new RouteCriterion(StatKind.Rest, Direction.Max),
            new RouteCriterion(StatKind.Elite, Direction.Max),
        },
        new[]
        {
            new RouteCriterion(StatKind.Rest, Direction.Max),
            new RouteCriterion(StatKind.Elite, Direction.Min),
            new RouteCriterion(StatKind.Monster, Direction.Min),
        },
        new[]
        {
            // 顺序反过来，结果应当可以不同——字典序真的按顺序走
            new RouteCriterion(StatKind.Elite, Direction.Max),
            new RouteCriterion(StatKind.Rest, Direction.Max),
        },
    };

    foreach (var criteria in criteriaSets)
    {
        combos++;
        OptimalRoutes opt = RouteFinder.SolveOptimal(graph, criteria);

        if (!truncated)
        {
            var scored = paths
                .Select(p => (Path: p, Score: RouteFinder.ScorePath(graph, criteria, p)))
                .ToList();
            int[] oracle = scored.Select(x => x.Score)
                                 .Aggregate((a, b) => RouteFinder.Compare(a, b) >= 0 ? a : b);

            if (RouteFinder.Compare(opt.Score ?? Array.Empty<int>(), oracle) != 0)
            {
                Console.WriteLine($"SCORE MISMATCH seed={seed} [{string.Join(">", criteria.Select(c => c.Label))}] " +
                                  $"dp=({string.Join(",", opt.Score ?? Array.Empty<int>())}) oracle=({string.Join(",", oracle)})");
                failures++;
                continue;
            }

            var oracleEdges = new HashSet<(MapNode, MapNode)>();
            foreach (var x in scored.Where(x => RouteFinder.Compare(x.Score, oracle) == 0))
                for (int i = 1; i < x.Path.Count; i++)
                    oracleEdges.Add((x.Path[i - 1], x.Path[i]));

            if (!opt.Edges.SetEquals(oracleEdges))
            {
                var missing = oracleEdges.Except(opt.Edges).ToList();
                var extra = opt.Edges.Except(oracleEdges).ToList();
                Console.WriteLine($"EDGE MISMATCH seed={seed} [{string.Join(">", criteria.Select(c => c.Label))}] " +
                                  $"missing={missing.Count} extra={extra.Count}" +
                                  (missing.Count > 0 ? $" 例:缺 {missing[0].Item1}->{missing[0].Item2}" : "") +
                                  (extra.Count > 0 ? $" 例:多 {extra[0].Item1}->{extra[0].Item2}" : ""));
                failures++;
                continue;
            }
            maxOptimalEdges = Math.Max(maxOptimalEdges, opt.Edges.Count);
        }

        // 代表性路线也要合法、分数对得上
        var path = opt.BestPath;
        if (path.Count < 2 || path[0] != graph.Start || path[^1] != graph.Terminal)
        {
            Console.WriteLine($"BAD PATH seed={seed} [{criteria[0].Label}]");
            failures++;
            continue;
        }
        bool edgesOk = true;
        for (int i = 1; i < path.Count; i++)
            if (!path[i - 1].Children.Contains(path[i])) edgesOk = false;
        if (!edgesOk)
        {
            Console.WriteLine($"BAD EDGE seed={seed} [{criteria[0].Label}]");
            failures++;
            continue;
        }
        int[] pathScore = RouteFinder.ScorePath(graph, criteria, path);
        if (RouteFinder.Compare(pathScore, opt.Score) != 0)
        {
            Console.WriteLine($"SCORE DRIFT seed={seed} [{string.Join(">", criteria.Select(c => c.Label))}]");
            failures++;
        }
    }
}

Console.WriteLine($"跑了 {combos} 组条件；路径条数：平均 {totalPaths / seeds}，最多 {maxPaths}；穷举被截断的图 {skipped} 张");
Console.WriteLine($"单组条件的「最优边」最多 {maxOptimalEdges} 条");
if (failures == 0)
{
    Console.WriteLine("全部通过：DP 与穷举在最优化上一致；所有并列最优路线的边集合也逐条一致。");
}
else
{
    Console.WriteLine($"失败 {failures} 处。");
}

// 打一张样例地图 + 两组条件对照，便于人眼核对
Console.WriteLine($"\n== 样例地图（seed=7 / {pointRows} 行点）==");
MapGraph sample = SyntheticMap.Build(new Random(7), pointRows);
for (int row = 0; row <= sample.RowCount; row++)
{
    string cells = string.Concat(Enumerable.Range(0, 7).Select(c =>
    {
        MapNode n = sample.All.FirstOrDefault(x => x.Col == c && x.Row == row);
        if (n == null) return "  .  ";
        string k = n.Kind switch
        {
            PointKind.Rest => "火",
            PointKind.Shop => "商",
            PointKind.Elite => "精",
            PointKind.Treasure => "宝",
            PointKind.Monster => "怪",
            PointKind.Unknown => "?",
            PointKind.Boss => "B",
            PointKind.Ancient => "A",
            _ => " ",
        };
        return $" {k}{c}  ";
    }));
    Console.WriteLine($"r{row,2}: {cells}");
}
Console.WriteLine($"后置商店阈值：行号 >= {RouteFinder.LateThreshold(sample)}");
foreach (var criteria in new[]
{
    new[] { new RouteCriterion(StatKind.Rest, Direction.Max) },
    new[] { new RouteCriterion(StatKind.Rest, Direction.Max), new RouteCriterion(StatKind.Elite, Direction.Max) },
    new[] { new RouteCriterion(StatKind.Elite, Direction.Min), new RouteCriterion(StatKind.Rest, Direction.Max) },
})
{
    OptimalRoutes opt = RouteFinder.SolveOptimal(sample, criteria);
    var counts = RouteFinder.CountByKind(opt.BestPath);
    Console.WriteLine($"  {opt}  代表路线实际: " +
                      string.Join(" ", counts.Select(kv => $"{kv.Key}={kv.Value}")));
}

Environment.ExitCode = failures == 0 ? 0 : 1;
