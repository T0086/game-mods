using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Runs;

namespace WishRoulette.Game;

/// <summary>心愿牌从哪个池子里挑。</summary>
internal enum WishPoolSource
{
    /// <summary>本角色卡池（免费）。</summary>
    Character,

    /// <summary>无色牌（每局第一次解锁要钱）。</summary>
    Colorless,

    /// <summary>其他角色（每局第一次解锁要钱，比无色贵）。</summary>
    Others,

    /// <summary>遗物（每局花 50 金解锁；安慰奖不含遗物）。</summary>
    Relics,
}

/// <summary>心愿牌的选取结果。</summary>
internal sealed class WishCardOption
{
    public string Id;
    public string Title;
    public CardModel Model;
    public WishPoolSource Source;

    /// <summary>稀有度标签（中文），列表里跟着牌名一起显示。</summary>
    public string Tag;

    /// <summary>这张牌属于哪个角色的池子（本角色时为空）。</summary>
    public string Owner;
}

/// <summary>
/// 从游戏模型库里取可选心愿牌。
///   Character 本角色（免费）
///   Colorless 无色池（ModelDb 里 IsColorless 的池子）
///   Others    其他角色的卡池
/// 三档都排除基础牌、状态、诅咒、任务、衍生牌——许一张打不出来的牌没有意义。
/// </summary>
internal static class WishPool
{
    public static List<WishCardOption> BuildFor(Player player, WishPoolSource source, string characterId = null)
    {
        var result = new List<WishCardOption>();
        if (player == null)
        {
            return result;
        }

        switch (source)
        {
            case WishPoolSource.Character:
                AddPool(player.Character?.CardPool, source, result);
                break;

            case WishPoolSource.Colorless:
                foreach (CardPoolModel pool in ModelDb.AllCardPools)
                {
                    if (pool != null && pool.IsColorless)
                    {
                        AddPool(pool, source, result);
                    }
                }

                break;

            case WishPoolSource.Others:
                string mine = player.Character?.Id.ToString() ?? string.Empty;
                foreach (CharacterModel character in ModelDb.AllCharacters)
                {
                    if (character == null || character.Id.ToString() == mine)
                    {
                        continue;
                    }

                    string id = character.Id.ToString();
                    if (!string.IsNullOrEmpty(characterId) && id != characterId)
                    {
                        continue;
                    }

                    AddPool(character.CardPool, source, result, CharacterName(character));
                }

                break;
        }

        // 排序：先按稀有度（普通→罕见→稀有→远古→其它），同档按当前语言的首字母
        result.Sort((a, b) =>
        {
            int ra = RarityRank(a), rb = RarityRank(b);
            if (ra != rb)
            {
                return ra.CompareTo(rb);
            }

            return string.Compare(a.Title, b.Title, System.StringComparison.CurrentCulture);
        });
        return result;
    }


    /// <summary>能选的其他角色（排除自己），带上显示名。</summary>
    public static List<(string Id, string Name)> OtherCharacters(Player player)
    {
        var list = new List<(string, string)>();
        try
        {
            string mine = player?.Character?.Id.ToString() ?? string.Empty;
            foreach (CharacterModel character in ModelDb.AllCharacters)
            {
                if (character == null)
                {
                    continue;
                }

                string id = character.Id.ToString();
                if (id == mine)
                {
                    continue;
                }

                list.Add((id, CharacterName(character)));
            }

            MegaCrit.Sts2.Core.Logging.Log.Info($"[WishRoulette] 可选其他角色 {list.Count} 个");
        }
        catch (Exception ex)
        {
            MegaCrit.Sts2.Core.Logging.Log.Error("[WishRoulette] 列其他角色出错：" + ex);
        }

        return list;
    }

    private static string CharacterName(CharacterModel character)
    {
        try
        {
            string title = character.Title?.GetFormattedText();
            if (!string.IsNullOrWhiteSpace(title) && title.IndexOf("characters", StringComparison.OrdinalIgnoreCase) < 0)
            {
                return title;
            }
        }
        catch (Exception)
        {
            // 落回 id
        }

        return character.Id.Entry;
    }

    private static int RarityRank(WishCardOption o)
    {
        if (o.Model == null)
        {
            return 9;
        }

        switch (o.Model.Rarity)
        {
            case CardRarity.Basic:
            case CardRarity.Common:
                return 0;
            case CardRarity.Uncommon:
                return 1;
            case CardRarity.Rare:
                return 2;
            case CardRarity.Ancient:
                return 3;
            default:
                return 4;
        }
    }

    private static void AddPool(CardPoolModel pool, WishPoolSource source, List<WishCardOption> into, string owner = null)
    {
        if (pool?.AllCards == null)
        {
            return;
        }

        foreach (CardModel card in pool.AllCards)
        {
            if (card == null || !IsWishable(card))
            {
                continue;
            }

            string id = card.Id.ToString();
            if (into.Exists(o => o.Id == id))
            {
                continue;       // 无色池和角色池可能有重叠，去重
            }

            into.Add(new WishCardOption
            {
                Id = id,
                Title = SafeTitle(card),
                Model = card,
                Source = source,
                Tag = RarityTag(card),
            });
        }
    }

    private static bool IsWishable(CardModel card)
    {
        switch (card.Rarity)
        {
            case CardRarity.Basic:
            case CardRarity.Status:
            case CardRarity.Curse:
            case CardRarity.Quest:
            case CardRarity.Token:
            case CardRarity.None:
                return false;
        }

        switch (card.Type)
        {
            case CardType.Status:
            case CardType.Curse:
            case CardType.Quest:
            case CardType.None:
                return false;
        }

        return true;
    }

    /// <summary>按 id 在三个池子里找牌（发奖励用）。</summary>
    public static CardModel FindCard(Player player, string id)
    {
        if (player == null || string.IsNullOrEmpty(id))
        {
            return null;
        }

        foreach (WishPoolSource source in new[]
                 {
                     WishPoolSource.Character, WishPoolSource.Colorless, WishPoolSource.Others,
                 })
        {
            foreach (WishCardOption option in BuildFor(player, source))
            {
                if (option.Id == id)
                {
                    return option.Model;
                }
            }
        }

        return null;
    }

    /// <summary>心愿牌的底概率：越稀有越难中。许一张稀有牌，本来就该比白牌难。</summary>
    public static int BaseChanceOf(CardModel card)
    {
        switch (card.Rarity)
        {
            case CardRarity.Common: return 25;
            case CardRarity.Uncommon: return 18;
            case CardRarity.Rare: return 10;
            case CardRarity.Ancient: return 6;
            case CardRarity.Event: return 15;
            default: return 15;
        }
    }

    private static string RarityTag(CardModel card)
    {
        switch (card.Rarity)
        {
            case CardRarity.Common: return "普通";
            case CardRarity.Uncommon: return "罕见";
            case CardRarity.Rare: return "稀有";
            case CardRarity.Ancient: return "远古";
            case CardRarity.Event: return "事件";
            default: return "其他";
        }
    }

    private static string SafeTitle(CardModel card)
    {
        try
        {
            return string.IsNullOrEmpty(card.Title) ? card.Id.ToString() : card.Title;
        }
        catch (Exception)
        {
            return card.Id.ToString();
        }
    }
}
