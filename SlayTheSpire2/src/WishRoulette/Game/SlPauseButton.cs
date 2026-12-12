using System;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Nodes.Screens.PauseMenu;
using MegaCrit.Sts2.Core.Saves.Managers;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Saves;

namespace WishRoulette.Game;

/// <summary>
/// 多人局内 SL：
///   - 每次游戏自动存档（进房间、战斗结束都会存）之后，顺手拍一张快照 —— 用户不用点任何东西；
///   - 暂停菜单里只留一个按钮「SL：回到进房间前」，点了就走「保存并退出」，但在存档写完之后
///     立刻用快照覆盖存档文件，于是主菜单点「继续」读到的就是快照那一局。
///
/// 为什么用「存档后覆盖」这条：调用 SaveRun 是 async，postfix 拿到的是 Task，
/// 用 ContinueWith 等它真正写完再覆盖，避免和游戏自己的写入打架。
/// </summary>
internal static class SlAutoSnapshot
{
    private static bool _restoreAfterNextSave;

    public static void MarkRestoreAfterNextSave()
    {
        _restoreAfterNextSave = true;
        Log.Info("[WishRoulette] SL：下一次存档写完后会用快照覆盖（主菜单点「继续」就是那一刻）");
    }

    public static void AfterSaveWritten(string reason)
    {
        try
        {
            if (_restoreAfterNextSave)
            {
                _restoreAfterNextSave = false;
                int n = SaveSnapshot.RestoreLatest();
                Log.Info($"[WishRoulette] SL：已覆盖存档（{reason}，{n} 个文件）→ 回主菜单点「继续」");
                return;
            }

            int copied = SaveSnapshot.Snapshot(reason);
            if (copied > 0)
            {
                Log.Info($"[WishRoulette] SL：自动快照（{reason}，{copied} 个文件）");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL：存档后处理出错：" + ex);
        }
    }
}

/// <summary>每次自动存档写完 → 拍快照（或按标记覆盖）。</summary>
[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(AbstractRoom) })]
internal static class AutoSnapshotAfterSave
{
    private static void Postfix(Task __result)
    {
        if (__result == null)
        {
            return;
        }

        __result.ContinueWith(_ => SlAutoSnapshot.AfterSaveWritten("自动存档后"));
    }
}

/// <summary>
/// 真正把字节写进磁盘的是这个重载（退出/保存并退出走的就是它）。
/// 只挂 (AbstractRoom) 那个的话，「保存并退出」之后覆盖根本不会发生——
/// 实机上按了四次按钮，存档一次都没被还原，就是漏了这个。
/// </summary>
[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(SerializableRun), typeof(bool) })]
internal static class AutoSnapshotAfterSerializableSave
{
    private static void Postfix(Task __result)
    {
        if (__result == null)
        {
            return;
        }

        __result.ContinueWith(_ => SlAutoSnapshot.AfterSaveWritten("写出存档后"));
    }
}

/// <summary>暂停菜单里加一个按钮。</summary>
[HarmonyPatch(typeof(NPauseMenu), "_Ready")]
internal static class PauseMenuSlButton
{
    private static readonly AccessTools.FieldRef<NPauseMenu, Control> ContainerRef =
        AccessTools.FieldRefAccess<NPauseMenu, Control>("_buttonContainer");

    private static void Postfix(NPauseMenu __instance)
    {
        try
        {
            if (__instance.HasNode("WishRouletteSlButton"))
            {
                return;
            }

            Control container = ContainerRef(__instance);
            if (container == null)
            {
                Log.Info("[WishRoulette] 暂停菜单里没找到按钮容器，这次不挂 SL 按钮");
                return;
            }

            var button = new Button();
            button.Name = "WishRouletteSlButton";
            button.Text = "SL：回到进房间前";
            button.CustomMinimumSize = new Vector2(0, 56);
            button.Theme = __instance.Theme;
            button.Pressed += () =>
            {
                try
                {
                    Log.Info("[WishRoulette] SL：按钮被按下，保存并退出后会把存档还原到最近一次快照");
                    // 两条路都铺上：
                    //   1) 登记「下次启动还原」——这条已验证可用，退出后点「继续」就是快照那一刻
                    //   2) 也标记「下次存档后覆盖」——如果游戏在这次保存里还会再写一次，就能当场生效
                    SaveSnapshot.MarkRestorePending();
                    SlAutoSnapshot.MarkRestoreAfterNextSave();
                    Traverse.Create(__instance)
                        .Method("OnSaveAndQuitButtonPressed")
                        .GetValue();
                }
                catch (Exception ex)
                {
                    Log.Error("[WishRoulette] SL 按钮出错：" + ex);
                }
            };

            container.AddChild(button);
            Log.Info("[WishRoulette] 暂停菜单已加「SL：回到进房间前」按钮");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 挂 SL 按钮出错：" + ex);
        }
    }
}
