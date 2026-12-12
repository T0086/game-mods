using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes.Screens.PauseMenu;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;

namespace MultiplayerSlots;

[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "MultiplayerSlots";
    public const string Version = "0.1.0";

    public static void Initialize()
    {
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
                    Log.Info($"[MultiplayerSlots] 补丁已挂：{type.Name}");
                }
                catch (Exception ex)
                {
                    bad++;
                    Log.Error($"[MultiplayerSlots] 补丁挂不上：{type.Name} —— {ex.Message}");
                }
            }

            Log.Info($"[MultiplayerSlots] 已加载 v{Version}：补丁 {ok} 成功 / {bad} 失败");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 初始化失败：" + ex);
        }
    }
}

/// <summary>
/// 每次写出多人存档（SaveRun(SerializableRun, isMultiplayer=true)）之后，
/// 把文件抓进当前槽位。单机存档不动。
/// </summary>
[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(SerializableRun), typeof(bool) })]
internal static class CaptureMultiplayerSave
{
    private static void Postfix(Task __result, SerializableRun save, bool isMultiplayer)
    {
        if (!isMultiplayer || __result == null)
        {
            return;
        }

        __result.ContinueWith(_ =>
        {
            try
            {
                int actIndex = save?.CurrentActIndex ?? 0;
                int players = save?.Players?.Count ?? 0;
                // 玩家身份不展开成角色 id（SerializablePlayer 这版没有 Character 字段），
                // 先只记人数；名字以后从槽位里手动改也不会丢。
                string names = string.Empty;

                string id = SlotBank.ActiveSlotId;
                SlotBank.Capture(id, id, actIndex, players, names);
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSlots] 抓存档出错：" + ex);
            }
        });
    }
}

/// <summary>暂停菜单里加一个入口按钮。</summary>
[HarmonyPatch(typeof(NPauseMenu), "_Ready")]
internal static class PauseMenuSlotsButton
{
    private static readonly AccessTools.FieldRef<NPauseMenu, Control> ContainerRef =
        AccessTools.FieldRefAccess<NPauseMenu, Control>("_buttonContainer");

    private static void Postfix(NPauseMenu __instance)
    {
        try
        {
            if (__instance.HasNode("MultiplayerSlotsButton"))
            {
                return;
            }

            Control container = ContainerRef(__instance);
            if (container == null)
            {
                return;
            }

            var button = new Button();
            button.Name = "MultiplayerSlotsButton";
            button.Text = "多人存档槽";
            button.CustomMinimumSize = new Vector2(0, 56);
            button.Theme = __instance.Theme;
            button.Pressed += () =>
            {
                try
                {
                    SlotsPanel.Toggle(__instance);
                }
                catch (Exception ex)
                {
                    Log.Error("[MultiplayerSlots] 打开槽位面板出错：" + ex);
                }
            };

            container.AddChild(button);
            Log.Info("[MultiplayerSlots] 暂停菜单已加「多人存档槽」按钮");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 挂按钮出错：" + ex);
        }
    }
}
