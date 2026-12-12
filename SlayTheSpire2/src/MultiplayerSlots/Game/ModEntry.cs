using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes.Screens.MainMenu;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;

namespace MultiplayerSlots;

[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "MultiplayerSlots";
    public const string Version = "0.2.0";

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
                // 记参与玩家：NetId + 角色（方便在一排槽里认出是哪一局、跟谁打的）
                string names = string.Empty;
                if (save?.Players != null)
                {
                    names = string.Join(" / ", save.Players.Select(p =>
                        (p?.NetId.ToString() ?? "?") + ":" + (p?.CharacterId?.Entry ?? "?")));
                }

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

/// <summary>
/// 主菜单「多人模式」里多一个入口：直接在「载入多人存档」按钮所在的那一列加一个按钮。
/// </summary>
[HarmonyPatch(typeof(NMultiplayerSubmenu), "_Ready")]
internal static class MultiplayerSubmenuSlotsButton
{
    private static readonly AccessTools.FieldRef<NMultiplayerSubmenu, Node> LoadButtonRef =
        AccessTools.FieldRefAccess<NMultiplayerSubmenu, Node>("_loadButton");

    private static void Postfix(NMultiplayerSubmenu __instance)
    {
        try
        {
            if (__instance.HasNode("MultiplayerSlotsButton"))
            {
                return;
            }

            Node load = LoadButtonRef(__instance);
            Node container = load?.GetParent();
            if (container == null)
            {
                Log.Info("[MultiplayerSlots] 多人子菜单里没找到按钮容器");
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
            Log.Info("[MultiplayerSlots] 多人模式菜单已加「多人存档槽」");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 挂菜单按钮出错：" + ex);
        }
    }
}
