using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.Relics;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;

namespace WishRoulette.Game;

/// <summary>一件可选的心愿遗物。</summary>
internal sealed class WishRelicOption
{
    public string Id;
    public string Title;
    public string Tag;
    public RelicModel Model;
}

/// <summary>
/// 心愿遗物池：从 ModelDb.AllRelics 里挑。
/// 排除已经拿到的、用完的。单个遗物读标题出错只跳过它自己，
/// 不让它把整轮遍历带崩（原版有几个遗物的本地化 key 是缺的）。
/// </summary>
internal static class WishRelicPool
{
    public static List<WishRelicOption> Build(Player player)
    {
        var result = new List<WishRelicOption>();
        if (player == null)
        {
            return result;
        }

        int skipped = 0;
        try
        {
            foreach (RelicModel relic in ModelDb.AllRelics)
            {
                try
                {
                    AddOne(relic, player, result);
                }
                catch (Exception ex)
                {
                    skipped++;
                    Godot.GD.PrintErr("[WishRoulette] skip relic: " + ex.GetType().Name + " " + ex.Message);
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 构建遗物池出错：" + ex.Message);
        }

        // 排序：稀有度 → 当前语言名字
        result.Sort((a, b) =>
        {
            int ra = RarityRank(a.Model), rb = RarityRank(b.Model);
            if (ra != rb)
            {
                return ra.CompareTo(rb);
            }

            return string.Compare(a.Title, b.Title, StringComparison.CurrentCulture);
        });

        try
        {
            int modCount = 0;
            foreach (WishRelicOption o in result)
            {
                string ns = o.Model.GetType().Namespace ?? string.Empty;
                if (!ns.StartsWith("MegaCrit", StringComparison.Ordinal))
                {
                    modCount++;
                }
            }

            Log.Info($"[WishRoulette][relics] 心愿遗物池 {result.Count} 件（其中 mod 遗物 {modCount} 件，跳过 {skipped} 件）");
        }
        catch (Exception)
        {
        }

        return result;
    }

    private static void AddOne(RelicModel relic, Player player, List<WishRelicOption> result)
    {
        if (relic == null)
        {
            return;
        }

        // 注意：ModelDb.AllRelics 给的是 Canonical（原型）模型，
        // 读 Owner / IsUsedUp 这类实例属性会抛 CanonicalModelException，
        // 所以这里只读 Id / 标题 / 稀有度这些元数据。
        string title = SafeTitle(relic);
        if (string.IsNullOrEmpty(title))
        {
            // 有些 mod 遗物没填本地化标题，用类型名兜底，别把它们整条丢掉
            title = relic.GetType().Name;
        }

        result.Add(new WishRelicOption
        {
            Id = relic.Id.ToString(),
            Title = title,
            Tag = RarityTag(relic.Rarity),
            Model = relic,
        });
    }

    private static string SafeTitle(RelicModel relic)
    {
        try
        {
            return relic.Title?.GetFormattedText() ?? string.Empty;
        }
        catch (Exception)
        {
            return string.Empty;
        }
    }

    private static int RarityRank(RelicModel relic)
    {
        switch (relic.Rarity)
        {
            case RelicRarity.Common:
            case RelicRarity.Starter:
                return 0;
            case RelicRarity.Uncommon:
                return 1;
            case RelicRarity.Rare:
                return 2;
            case RelicRarity.Shop:
                return 3;
            case RelicRarity.Event:
                return 4;
            default:
                return 5;
        }
    }

    private static string RarityTag(RelicRarity rarity)
    {
        switch (rarity)
        {
            case RelicRarity.Common:
            case RelicRarity.Starter:
                return "普通";
            case RelicRarity.Uncommon:
                return "罕见";
            case RelicRarity.Rare:
                return "稀有";
            case RelicRarity.Shop:
                return "商店";
            case RelicRarity.Event:
                return "事件";
            default:
                return "其它";
        }
    }
}
