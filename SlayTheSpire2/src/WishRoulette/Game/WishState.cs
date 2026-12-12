using System.Collections.Generic;
using MegaCrit.Sts2.Core.Entities.Players;

namespace WishRoulette.Game;

/// <summary>
/// 一个玩家在一局里的许愿状态。
/// 注意：现在只存在内存里，读档会丢——下一步挪进存档侧文件。
/// </summary>
internal sealed class WishState
{
    /// <summary>心愿牌的 ModelId 字符串（空 = 还没许愿）。</summary>
    public string WishedCardId = string.Empty;

    /// <summary>累积愿力（0..MaxPity）。</summary>
    public int Pity;

    /// <summary>下一次抽奖是否半价（安慰奖之一）。</summary>
    public bool HalfPriceNext;

    /// <summary>本次火堆已经抽过（每火堆一次）。</summary>
    public bool RolledThisRestSite;

    /// <summary>抽中了、但奖励还没发出去（等下一次战斗奖励结算时追加）。</summary>
    public bool PendingGrant;

    /// <summary>待发的牌（抽中那一刻就定死，避免中途被改）。</summary>
    public string PendingCardId = string.Empty;

    /// <summary>本次火堆打算投几份钱（最多 MaxGoldStacks）。</summary>
    public int GoldStacks;

    /// <summary>本次火堆是否打算付血。</summary>
    public bool PayHp;

    /// <summary>本次火堆是否打算扣血上限。</summary>
    public bool PayMaxHp;

    /// <summary>本局是否已经解锁无色牌池。</summary>
    public bool UnlockedColorless;

    /// <summary>本局是否已经解锁其他角色池。</summary>
    public bool UnlockedOthers;

    /// <summary>新火堆时清掉「这次怎么抽」的选择，心愿与愿力保留。</summary>
    public void ResetForNewRestSite()
    {
        RolledThisRestSite = false;
        GoldStacks = 0;
        PayHp = false;
        PayMaxHp = false;
    }
}

/// <summary>
/// 按玩家记状态。key 用 netId，这样多人各算各的。
/// 换局（run 对象变了）时整体清空。
/// </summary>
internal static class WishStore
{
    private static readonly Dictionary<ulong, WishState> ByPlayer = new Dictionary<ulong, WishState>();

    private static object _run;

    public static void EnsureRun(object run)
    {
        if (run == null || ReferenceEquals(run, _run))
        {
            return;
        }

        _run = run;
        ByPlayer.Clear();
    }

    public static WishState For(Player player)
    {
        EnsureRun(player?.RunState);
        ulong key = player?.NetId ?? 0UL;
        if (!ByPlayer.TryGetValue(key, out WishState state))
        {
            state = new WishState();
            ByPlayer[key] = state;
        }

        return state;
    }

    /// <summary>按 netId 直接取（读存档文件时用，不需要 Player 对象）。</summary>
    public static WishState ForNetId(ulong netId)
    {
        if (!ByPlayer.TryGetValue(netId, out WishState state))
        {
            state = new WishState();
            ByPlayer[netId] = state;
        }

        return state;
    }

    /// <summary>给持久化用的只读视图。</summary>
    public static IReadOnlyDictionary<ulong, WishState> All() => ByPlayer;

    /// <summary>新火堆：把本次的选择清掉（心愿、愿力、半价都保留）。</summary>
    public static void OnRestSiteEntered()
    {
        foreach (WishState state in ByPlayer.Values)
        {
            state.ResetForNewRestSite();
        }
    }
}
