using System;
using WishRoulette.Core;

namespace WishRoulette.Check;

/// <summary>
/// 离线对照：把 WishMath 的边界和分布跑一遍。不碰游戏，纯数值。
/// 用法：dotnet run --project test\WishRoulette.Check
/// </summary>
internal static class Program
{
    private static int _failed;

    private static void Check(string name, bool ok, string detail = "")
    {
        Console.WriteLine((ok ? "  ok   " : "  FAIL ") + name + (detail.Length > 0 ? "  " + detail : ""));
        if (!ok)
        {
            _failed++;
        }
    }

    private static int Main()
    {
        Console.WriteLine("=== 概率边界 ===");
        Check("不投任何东西 = 基础 15", WishMath.Chance(0, false, false, 0) == 15,
            WishMath.Chance(0, false, false, 0).ToString());
        Check("投满 4 份钱 = 15+40", WishMath.Chance(4, false, false, 0) == 55,
            WishMath.Chance(4, false, false, 0).ToString());
        Check("钱超过 4 份不再加", WishMath.Chance(9, false, false, 0) == 55);
        Check("全投 + 满愿力 = 封顶 85", WishMath.Chance(4, true, true, 70) == 85,
            WishMath.Chance(4, true, true, 70).ToString());
        Check("愿力超过上限也夹住（=基础+满愿力=85）", WishMath.Chance(0, false, false, 999) == 85,
            WishMath.Chance(0, false, false, 999).ToString());
        Check("负愿力夹到 0", WishMath.Chance(0, false, false, -50) == 15);

        Console.WriteLine("=== 愿力累积 ===");
        Check("没中 +10", WishMath.AfterMiss(0) == 10);
        Check("没中不超上限", WishMath.AfterMiss(WishMath.MaxPity) == WishMath.MaxPity);
        Check("中了清零", WishMath.AfterHit(70) == 0);
        int pity = 0;
        int rolls = 0;
        while (pity < WishMath.MaxPity && rolls < 100)
        {
            pity = WishMath.AfterMiss(pity);
            rolls++;
        }

        Check("愿力最多 7 次攒满", rolls == 7, rolls + " 次");

        Console.WriteLine("=== 价格 ===");
        Check("正常价 50", WishMath.GoldPrice(false) == 50);
        Check("半价 25", WishMath.GoldPrice(true) == 25);

        Console.WriteLine("=== 命中分布（每档 20000 次）===");
        foreach (int chance in new[] { 15, 25, 50, 70, 85 })
        {
            var rng = new Random(20261212 + chance);
            int hits = 0;
            const int n = 20000;
            for (int i = 0; i < n; i++)
            {
                if (WishMath.Hit(chance, rng))
                {
                    hits++;
                }
            }

            double got = hits * 100.0 / n;
            double diff = Math.Abs(got - chance);
            Check($"命中率 {chance}% 实测 {got:0.00}%（偏差 <1.5）", diff < 1.5);
        }

        Console.WriteLine("=== 安慰奖 ===");
        var rng2 = new Random(42);
        bool half = false;
        bool heal = false;
        for (int i = 0; i < 200; i++)
        {
            WishMath.Consolation c = WishMath.PickConsolation(rng2);
            half |= c == WishMath.Consolation.HalfPrice;
            heal |= c == WishMath.Consolation.Heal;
        }

        Check("半价能抽到", half);
        Check("回血能抽到", heal);
        Check("0% 永远不中", !AnyHit(0, 500));
        Check("100% 永远中都", AllHit(100, 500));

        Console.WriteLine(_failed == 0 ? "\n全部通过" : $"\n失败 {_failed} 项");
        return _failed == 0 ? 0 : 1;
    }

    private static bool AnyHit(int chance, int n)
    {
        var rng = new Random(7);
        for (int i = 0; i < n; i++)
        {
            if (WishMath.Hit(chance, rng))
            {
                return true;
            }
        }

        return false;
    }

    private static bool AllHit(int chance, int n)
    {
        var rng = new Random(7);
        for (int i = 0; i < n; i++)
        {
            if (!WishMath.Hit(chance, rng))
            {
                return false;
            }
        }

        return true;
    }
}
