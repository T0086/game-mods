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
    public const string Version = "1.2.0";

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
                        Log.Info("[MultiplayerSl] 按钮被按下");
                        Snapshots.MarkPendingRestore();
                        Traverse.Create(__instance).Method("OnSaveAndQuitButtonPressed").GetValue();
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
                label.Text = "多人S&L";
                Log.Info("[MultiplayerSl] 按钮文案改成「多人S&L」");
            }
            else if (button.GetNodeOrNull<Label>("Label") is Label direct)
            {
                direct.Text = "多人S&L";
                Log.Info("[MultiplayerSl] 按钮文案改成「多人S&L」（直接拿 Label）");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 改按钮文案出错：" + ex.Message);
        }
    }
}
