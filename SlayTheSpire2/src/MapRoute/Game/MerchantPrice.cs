using System;
using System.IO;
using System.Text;
using HarmonyLib;
using MegaCrit.Sts2.Core.Entities.Merchant;
using MegaCrit.Sts2.Core.Logging;

namespace MapRoute.Game;

/// <summary>
/// 商人删牌更便宜。
///
/// 游戏的定价（反编译 sts2.dll，MegaCrit.Sts2.Core.Entities.Merchant.MerchantCardRemovalEntry）：
///   private static int BaseCost      => 升华「通胀」? 100 : 75
///   public  static int PriceIncrease => 升华「通胀」? 50  : 25
///   override void CalcCost() => _cost = BaseCost + PriceIncrease × 玩家已删次数
/// 界面只读 MerchantEntry.Cost（= _cost，商场里还会过一遍 Hook.ModifyMerchantPrice），
/// 悬停说明里「每次涨价 X」读的是 PriceIncrease。
///
/// 所以只改这两个属性的返回值，价格和说明文字一起变，CalcCost 不用碰。
/// 删牌条目是构造时定价，而补丁在 mod 初始化（任何一局开始前）就装好，不会漏第一次。
/// </summary>
internal static class MerchantPrice
{
    public static int BaseCost { get; private set; } = 25;
    public static int PriceIncrease { get; private set; } = 0;

    /// <summary>和地图那边共用一份配置：%APPDATA%\SlayTheSpire2\maproute.cfg</summary>
    public static string ConfigPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "SlayTheSpire2", "maproute.cfg");

    /// <summary>上一版是独立 mod，配置叫这个名字；第一次启动时搬过来，别让人白改一遍。</summary>
    private static string LegacyPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "SlayTheSpire2", "cheap_purge.cfg");

    public static void Load()
    {
        try
        {
            string dir = Path.GetDirectoryName(ConfigPath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);

            string source = null;
            bool migrated = false;
            if (File.Exists(ConfigPath)) source = ConfigPath;
            else if (File.Exists(LegacyPath)) { source = LegacyPath; migrated = true; }

            if (source == null)
            {
                File.WriteAllText(ConfigPath, DefaultText(), new UTF8Encoding(false));
                Log.Info($"[MapRoute] 没找到配置，已写出默认值：{ConfigPath}");
                return;
            }

            foreach (string raw in File.ReadAllLines(source))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string key = line.Substring(0, eq).Trim().ToLowerInvariant();
                string val = line.Substring(eq + 1).Trim();
                if (!int.TryParse(val, out int n) || n < 0)
                {
                    Log.Warn($"[MapRoute] 配置行看不懂，忽略：{raw}");
                    continue;
                }
                if (key == "base_cost") BaseCost = n;
                else if (key == "price_increase") PriceIncrease = n;
                else if (key == "flat_price") ShopExtras.FlatPrice = n;
            }

            if (migrated)
            {
                File.WriteAllText(ConfigPath, DefaultText(), new UTF8Encoding(false));
                Log.Info($"[MapRoute] 已把旧的删牌配置并入 {ConfigPath}（旧文件 {LegacyPath} 留着没动）");
            }
        }
        catch (Exception ex)
        {
            Log.Warn("[MapRoute] 读配置失败，用默认值：" + ex.Message);
        }
    }

    private static string DefaultText() =>
        "# MapRoute 配置\n" +
        "# 商人删牌价格：_cost = base_cost + price_increase × 已删次数\n" +
        "# 游戏原版：base_cost 75（升华「通胀」100）、price_increase 25（同档 50）\n" +
        "base_cost=25\n" +
        "price_increase=0\n" +
        "# 商店底部「买最贵」按钮的价格（原价高于这个数才给买）\n" +
        "flat_price=125\n";
}

/// <summary>改第一次删牌的价格（含升华「通胀」那档，一起被覆盖）。</summary>
[HarmonyPatch(typeof(MerchantCardRemovalEntry), "BaseCost", MethodType.Getter)]
internal static class MerchantBaseCostPatch
{
    private static void Postfix(ref int __result) => __result = MerchantPrice.BaseCost;
}

/// <summary>改每次删牌后的涨价幅度，悬停说明里的数字也用它。</summary>
[HarmonyPatch(typeof(MerchantCardRemovalEntry), "PriceIncrease", MethodType.Getter)]
internal static class MerchantPriceIncreasePatch
{
    private static void Postfix(ref int __result) => __result = MerchantPrice.PriceIncrease;
}
