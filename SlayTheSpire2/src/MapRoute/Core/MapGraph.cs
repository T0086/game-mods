using System;
using System.Collections.Generic;
using System.Linq;

namespace MapRoute.Core;

/// <summary>节点类型：与游戏 MapPointType 一一对应。</summary>
public enum PointKind
{
    Unknown = 0,
    Shop,
    Treasure,
    Rest,
    Monster,
    Elite,
    Boss,
    Ancient,
}

/// <summary>地图节点（列、行、类型、子节点）。</summary>
public sealed class MapNode
{
    public readonly int Col;
    public readonly int Row;
    public PointKind Kind;
    public readonly List<MapNode> Children = new List<MapNode>();

    public MapNode(int col, int row, PointKind kind)
    {
        Col = col;
        Row = row;
        Kind = kind;
    }

    public override string ToString() => $"[{Col},{Row},{Kind}]";
}

/// <summary>一张地图的图结构。从 Start 出发，到 Boss（或 SecondBoss）结束。</summary>
public sealed class MapGraph
{
    public MapNode Start;
    public MapNode Boss;
    public MapNode SecondBoss; // 双 Boss 模式才有

    public readonly List<MapNode> All = new List<MapNode>();

    public int RowCount => Boss.Row;

    public IEnumerable<MapNode> InRow(int row) => All.Where(n => n.Row == row);

    public void Add(MapNode n) => All.Add(n);

    /// <summary>终点：有第二 Boss 就走到第二 Boss。</summary>
    public MapNode Terminal => SecondBoss ?? Boss;
}
