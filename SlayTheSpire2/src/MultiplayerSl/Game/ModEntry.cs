using System;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes.Screens.PauseMenu;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;

namespace MultiplayerSl;

/// <summary>
/// mod 入口：逐个补丁类安装（一个挂不上不影响其它）。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "MultiplayerSl";
    public const string Version = "1.0.0";

    public static void Initialize()
    {
        try
        {
            // 早于游戏读档：上次登记过还原就先盖回去
            Snapshots.ApplyPendingRestore();
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 启动还原失败：" + ex);
        }

        int ok = 0;
        int bad = 0;
        try
        {
            var harmony = new Harmony(ModId);
            foreach (Type type in typeof(ModEntry).Assembly.GetTypes())
            {
                if (!type.IsClass || type.GetCustomAttributes(typeof(HarmonyPatch), true).Length == 0)
                {
                    continue;
                }

                try
                {
                    harmony.CreateClassProcessor(type).Patch();
                    ok++;
                    Log.Info($"[MultiplayerSl] 补丁已挂：{type.Name}");
                }
                catch (Exception ex)
                {
                    bad++;
                    Log.Error($"[MultiplayerSl] 补丁挂不上：{type.Name} —— {ex.Message}");
                }
            }

            Log.Info($"[MultiplayerSl] 已加载 v{Version}：补丁 {ok} 成功 / {bad} 失败");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 初始化失败：" + ex);
        }
    }
}

/// <summary>两次存档重载都要挂：自动存档走 (AbstractRoom)，保存并退出走 (SerializableRun, bool)。</summary>
[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(AbstractRoom) })]
internal static class SnapshotAfterRoomSave
{
    private static void Postfix(Task __result)
    {
        __result?.ContinueWith(_ => Snapshots.Take("自动存档后"));
    }
}

[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(SerializableRun), typeof(bool) })]
internal static class SnapshotAfterSerializableSave
{
    private static void Postfix(Task __result)
    {
        __result?.ContinueWith(_ => Snapshots.Take("写出存档后"));
    }
}

/// <summary>暂停菜单里加一个按钮。</summary>
[HarmonyPatch(typeof(NPauseMenu), "_Ready")]
internal static class PauseMenuButton
{
    private static readonly AccessTools.FieldRef<NPauseMenu, Control> ContainerRef =
        AccessTools.FieldRefAccess<NPauseMenu, Control>("_buttonContainer");

    private static void Postfix(NPauseMenu __instance)
    {
        try
        {
            if (__instance.HasNode("MultiplayerSlButton"))
            {
                return;
            }

            Control container = ContainerRef(__instance);
            if (container == null)
            {
                Log.Info("[MultiplayerSl] 暂停菜单里没找到按钮容器");
                return;
            }

            var button = new Button();
            button.Name = "MultiplayerSlButton";
            button.Text = "SL：回到进房间前";
            button.CustomMinimumSize = new Vector2(0, 56);
            button.Theme = __instance.Theme;
            button.Pressed += () =>
            {
                try
                {
                    Log.Info("[MultiplayerSl] 按钮被按下");
                    Snapshots.MarkPendingRestore();
                    Traverse.Create(__instance).Method("OnSaveAndQuitButtonPressed").GetValue();
                }
                catch (Exception ex)
                {
                    Log.Error("[MultiplayerSl] SL 按钮出错：" + ex);
                }
            };

            container.AddChild(button);
            Log.Info("[MultiplayerSl] 暂停菜单已加「SL：回到进房间前」");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 挂 SL 按钮出错：" + ex);
        }
    }
}
