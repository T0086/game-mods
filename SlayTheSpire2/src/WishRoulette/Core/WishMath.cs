using System;

namespace WishRoulette.Core;

/// <summary>
/// 许愿轮盘的全部数值与判定，**不引用游戏 dll**，可以在离线测试里穷举验证。
/// 游戏侧只负责「取投入 → 调这里 → 发奖励」。
/// </summary>
public static class WishMath
{
    /// <summary>不投任何东西时的基础中奖率（百分比）。</summary>
    public const int BaseChance = 15;

    /// <summary>中奖率上限。留 15 的缺口，避免「必中」把抽奖变成买牌。</summary>
    public const int CapChance = 85;

    /// <summary>投钱一次的加值。</summary>
    public const int GoldBonus = 10;

    /// <summary>投钱最多叠几次（50 金 × 4 = +40%）。</summary>
    public const int MaxGoldStacks = 4;

    /// <summary>一次投钱的价格。</summary>
    public const int GoldCost = 50;

    /// <summary>付血一次扣当前最大生命的百分比。</summary>
    public const int HpCostPercent = 10;

    /// <summary>付血一次的加值。</summary>
    public const int HpBonus = 15;

    /// <summary>扣血上限一次扣多少点。</summary>
    public const int MaxHpCost = 3;

    /// <summary>扣血上限一次的加值。</summary>
    public const int MaxHpBonus = 25;

    /// <summary>每没中一次涨多少愿力。</summary>
    public const int PityStep = 10;

    /// <summary>愿力能攒到多高（等于上限减基础，保证加上去也不会超过上限）。</summary>
    public const int MaxPity = CapChance - BaseChance;

    /// <summary>安慰奖的种类。</summary>
    public enum Consolation
    {
        /// <summary>下次抽奖半价。</summary>
        HalfPrice,

        /// <summary>立刻回 5% 最大生命。</summary>
        Heal,
    }

    /// <summary>安慰奖回血的百分比。</summary>
    public const int HealPercent = 5;

    /// <summary>解锁无色牌池要多少钱（每局一次）。</summary>
    public const int ColorlessUnlock = 100;

    /// <summary>解锁其他角色池要多少钱（每局一次）。</summary>
    public const int OthersUnlock = 75;

    /// <summary>每局第一次解锁遗物池要多少钱。</summary>
    public const int RelicUnlock = 50;

    /// <summary>
    /// 这一次的中奖率。所有分量都夹在 [0, CapChance] 里，调用方不需要再夹。
    /// </summary>
    /// <param name="goldStacks">投了几份钱（0..MaxGoldStacks，超出的部分不计）。</param>
    /// <param name="payHp">是否付了血。</param>
    /// <param name="payMaxHp">是否扣了血上限。</param>
    /// <param name="pity">已累积的愿力（0..MaxPity）。</param>
    public static int Chance(int goldStacks, bool payHp, bool payMaxHp, int pity)
    {
        return Chance(BaseChance, goldStacks, payHp, payMaxHp, pity);
    }

    /// <summary>同上，但基础值由调用方给（心愿牌稀有度决定）。</summary>
    public static int Chance(int baseChance, int goldStacks, bool payHp, bool payMaxHp, int pity)
    {
        int stacks = Math.Clamp(goldStacks, 0, MaxGoldStacks);
        int value = Math.Clamp(baseChance, 0, CapChance)
                    + stacks * GoldBonus
                    + (payHp ? HpBonus : 0)
                    + (payMaxHp ? MaxHpBonus : 0)
                    + Math.Clamp(pity, 0, MaxPity);
        return Math.Clamp(value, 0, CapChance);
    }

    /// <summary>这一次要付多少钱（半价状态下一半，向上取整到 5 的倍数）。</summary>
    public static int GoldPrice(bool halfPriceNext)
    {
        if (!halfPriceNext)
        {
            return GoldCost;
        }

        const int half = GoldCost / 2;
        return half - (half % 5);
    }

    /// <summary>按百分比命中判定。rng 由调用方给，保证多人下可以复现。</summary>
    public static bool Hit(int chancePercent, Random rng)
    {
        if (rng == null)
        {
            throw new ArgumentNullException(nameof(rng));
        }

        return rng.Next(100) < Math.Clamp(chancePercent, 0, 100);
    }

    /// <summary>没中之后的新愿力。</summary>
    public static int AfterMiss(int pity) => Math.Clamp(pity + PityStep, 0, MaxPity);

    /// <summary>中了之后愿力清零（这一注兑现了）。</summary>
    public static int AfterHit(int pity) => 0;

    /// <summary>没中时随机给一个安慰奖种类。</summary>
    public static Consolation PickConsolation(Random rng)
    {
        if (rng == null)
        {
            throw new ArgumentNullException(nameof(rng));
        }

        return rng.Next(2) == 0 ? Consolation.HalfPrice : Consolation.Heal;
    }
}
