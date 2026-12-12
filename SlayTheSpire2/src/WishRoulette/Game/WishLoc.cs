using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Localization;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// 火堆选项的名字和说明是按 OptionId 查 `rest_site_ui` 表的：
///   OPTION_WishRoulette.name / OPTION_WishRoulette.description
/// 我们没词条，所以界面会显示 key。这里在运行时把两条词条并进当前的 LocTable。
/// </summary>
internal static class WishLoc
{
    public const string NameText = "许愿";
    public const string DescText = "用你的一切来换取一个机会吧";

    private static bool _done;

    public static void Ensure()
    {
        if (_done)
        {
            return;
        }

        try
        {
            LocManager manager = LocManager.Instance;
            if (manager == null)
            {
                return;
            }

            Dictionary<string, LocTable> tables = ResolveTables(manager);
            if (tables == null)
            {
                Log.Info("[WishRoulette] 拿不到词条表，文案仍靠直接改节点");
                return;
            }

            var entries = new Dictionary<string, string>
            {
                ["OPTION_WishRoulette.name"] = NameText,
                ["OPTION_WishRoulette.description"] = DescText,
            };

            if (tables.TryGetValue("rest_site_ui", out LocTable table) && table != null)
            {
                table.MergeWith(entries);
                _done = true;
                Log.Info("[WishRoulette] 已把「许愿」的名字/说明并进 rest_site_ui 词条");
            }
            else
            {
                Log.Info("[WishRoulette] 词条表里没有 rest_site_ui");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 注入词条出错：" + ex.Message);
        }
    }

    /// <summary>
    /// 反编译里 tables 像是 public 字段，实际编译不过——可能是 required 自动属性
    /// （真实成员 &lt;tables&gt;k__BackingField）。字段、属性、backing field 三种都试。
    /// </summary>
    private static Dictionary<string, LocTable> ResolveTables(LocManager manager)
    {
        const System.Reflection.BindingFlags F =
            System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic |
            System.Reflection.BindingFlags.Instance;

        try
        {
            object value = typeof(LocManager).GetField("<tables>k__BackingField", F)?.GetValue(manager)
                ?? typeof(LocManager).GetProperty("tables", F)?.GetValue(manager)
                ?? typeof(LocManager).GetField("tables", F)?.GetValue(manager);

            if (value is Dictionary<string, LocTable> direct)
            {
                return direct;
            }

            foreach (System.Reflection.FieldInfo f in typeof(LocManager).GetFields(F))
            {
                if (f.Name.IndexOf("table", StringComparison.OrdinalIgnoreCase) >= 0 &&
                    f.GetValue(manager) is Dictionary<string, LocTable> dict)
                {
                    Log.Info($"[WishRoulette] 词条表在字段 {f.Name} 上");
                    return dict;
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 反射词条表出错：" + ex.Message);
        }

        return null;
    }
}
