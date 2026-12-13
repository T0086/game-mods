using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.Relics;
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
/// 排除已经拿到的、用完的、以及不可交易的（事件专属遗物）。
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

        try
        {
            foreach (RelicModel relic in ModelDb.AllRelics)
            {
                if (relic == null || relic.Owner == player)
                {
                    continue;
                }

                if (relic.IsUsedUp)
                {
                    continue;
                }

                string title = SafeTitle(relic);
                if (string.IsNullOrEmpty(title))
                {
                    continue;
                }

                result.Add(new WishRelicOption
                {
                    Id = relic.Id.ToString(),
                    Title = title,
                    Tag = RarityTag(relic.Rarity),
                    Model = relic,
                });
            }
        }
        catch (Exception ex)
        {
            Godot.GD.PrintErr("[WishRoulette] build relic pool failed: " + ex.Message);
        }

        // 稀有度 → 名字（和卡牌一致的排法）
        result.Sort((a, b) =>
        {
            int ra = RarityRank(a.Model), rb = RarityRank(b.Model);
            if (ra != rb)
            {
                return ra.CompareTo(rb);
            }

            return string.Compare(a.Title, b.Title, StringComparison.CurrentCulture);
        });
        return result;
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
