using System;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Nodes.Screens.MainMenu;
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
    public const string Version = "2.1.0";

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

/// <summary>
/// 暂停菜单里加一个「多人S&L」按钮：复制游戏自己的 NPauseMenuButton（和继续/设置同一套皮肤），
/// 插在「百科大全」后面，文案换掉。
/// </summary>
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

            // 「百科大全」是模板，也是插入参照：按钮要排在它后面
            Node template = null;
            int compendiumIndex = -1;
            for (int i = 0; i < container.GetChildCount(); i++)
            {
                Node child = container.GetChild(i);
                string text = child.GetNodeOrNull<Label>("Label")?.Text ?? string.Empty;
                if (text.Contains("百科") || text.Contains("Compendium", StringComparison.OrdinalIgnoreCase))
                {
                    template = child;
                    compendiumIndex = i;
                    break;
                }
            }

            if (template == null)
            {
                template = container.GetChildCount() > 2 ? container.GetChild(2) : container.GetChild(0);
                compendiumIndex = template?.GetIndex() ?? 0;
            }

            int insertAt = compendiumIndex + 1;
            var button = template?.Duplicate() as NPauseMenuButton;
            if (button == null)
            {
                Log.Info("[MultiplayerSl] 复制暂停菜单按钮失败");
                return;
            }

            button.Name = "MultiplayerSlButton";
            button.Visible = true;
            container.AddChild(button);
            int wanted = Math.Min(insertAt, container.GetChildCount() - 1);
            container.MoveChild(button, wanted);

            _ = FixTextNextFrame(button);

            button.Connect("Released",
                Callable.From<MegaCrit.Sts2.Core.Nodes.GodotExtensions.NClickableControl>(_ =>
                {
                    try
                    {
                        Log.Info("[MultiplayerSl] 快速SL 被按下");
                        int restored = Snapshots.RestoreLatest("快速SL");
                        if (restored == 0)
                        {
                            Log.Info("[MultiplayerSl] 没有快照可回，什么都没做");
                            return;
                        }

                        // 单人局：在内存里直接重载，不用退出游戏
                        if (RunManager.Instance?.NetService != null && RunManager.Instance.NetService.Type == NetGameType.Singleplayer)
                        {
                            Log.Info("[MultiplayerSl] 单人局，走即时重载");
                            System.Threading.Tasks.Task restartTask = FastRestart.RestartFromDisk();
                            return;
                        }

                        // 多人局：暂时还是老路——保存退出，下次启动盖回快照
                        Log.Info("[MultiplayerSl] 多人局暂不支持即时重载，退回「保存并退出 + 下次启动还原」");
                        AutoContinue.NextRun = true;
                        Snapshots.MarkPendingRestore();
                        Callable? quit = FindSaveAndQuitCallable(container);
                        if (quit.HasValue)
                        {
                            quit.Value.Call(button);
                        }
                        else
                        {
                            Traverse.Create(__instance).Method("OnSaveAndQuitButtonPressed").GetValue();
                        }
                    }
                    catch (Exception ex)
                    {
                        Log.Error("[MultiplayerSl] SL 按钮出错：" + ex);
                    }
                }));

            Log.Info("[MultiplayerSl] 暂停菜单已加「多人S&L」（百科大全后面，原生按钮样式）");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 挂 SL 按钮出错：" + ex);
        }
    }


    /// <summary>在暂停菜单按钮里找文本含「保存并退出」的那张，取它 Released 信号挂的回调。</summary>
    private static Callable? FindSaveAndQuitCallable(Control container)
    {
        try
        {
            for (int i = 0; i < container.GetChildCount(); i++)
            {
                Node child = container.GetChild(i);
                string text = child.GetNodeOrNull<Label>("Label")?.Text ?? string.Empty;
                if (!text.Contains("保存并退出") && !text.Contains("Save and Quit", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                foreach (var entry in child.GetSignalConnectionList("Released"))
                {
                    if (entry is Godot.Collections.Dictionary dict && dict.TryGetValue("callable", out Variant v))
                    {
                        return v.AsCallable();
                    }
                }
            }

            return null;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 找保存并退出回调出错：" + ex.Message);
            return null;
        }
    }

    private static async System.Threading.Tasks.Task FixTextNextFrame(NPauseMenuButton button)
    {
        try
        {
            if (button == null || !GodotObject.IsInstanceValid(button))
            {
                return;
            }

            await button.ToSignal(button.GetTree(), SceneTree.SignalName.ProcessFrame);
            if (!GodotObject.IsInstanceValid(button))
            {
                return;
            }

            if (HarmonyLib.AccessTools.Field(typeof(NPauseMenuButton), "_label")?.GetValue(button) is Label label)
            {
                label.Text = "快速SL";
                label.AddThemeColorOverride("font_color", new Color(0.72f, 1f, 0.72f));
                Log.Info("[MultiplayerSl] 按钮文案改成「快速SL」并转绿");
            }
            else if (button.GetNodeOrNull<Label>("Label") is Label direct)
            {
                direct.Text = "快速SL";
                direct.AddThemeColorOverride("font_color", new Color(0.72f, 1f, 0.72f));
                Log.Info("[MultiplayerSl] 按钮文案改成「快速SL」（直接拿 Label）");
            }

            button.Modulate = new Color(0.82f, 1f, 0.82f);
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 改按钮文案出错：" + ex.Message);
        }
    }
}

/// <summary>
/// 快速SL 的第二步：保存并退出来到主菜单后，自动点「继续游戏」。
/// 磁盘上的存档已经被快照盖回去了，所以这一下就是回档。
/// </summary>
internal static class AutoContinue
{
    public static bool NextRun;

    [HarmonyPatch(typeof(NMainMenu), "_Ready")]
    internal static class Hook
    {
        private static void Postfix(NMainMenu __instance)
        {
            if (!NextRun)
            {
                return;
            }

            NextRun = false;
            Log.Info("[MultiplayerSl] 回到主菜单，自动点「继续游戏」");
            _ = DelayContinue(__instance);
        }

        private static async System.Threading.Tasks.Task DelayContinue(NMainMenu menu)
        {
            try
            {
                await menu.ToSignal(menu.GetTree(), SceneTree.SignalName.ProcessFrame);
                await menu.ToSignal(menu.GetTree(), SceneTree.SignalName.ProcessFrame);
                await menu.ToSignal(menu.GetTree(), SceneTree.SignalName.ProcessFrame);
                if (!GodotObject.IsInstanceValid(menu))
                {
                    return;
                }

                Traverse.Create(menu).Method("OnContinueButtonPressed").GetValue();
                Log.Info("[MultiplayerSl] 已自动继续（读的是盖回去的存档）");
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSl] 自动继续失败：" + ex);
            }
        }
    }
}
