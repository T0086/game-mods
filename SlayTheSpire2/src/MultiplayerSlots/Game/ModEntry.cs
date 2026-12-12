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
    public const string Version = "0.3.0";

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
/// 主菜单「多人模式」里多一个入口：复制游戏自己的 NSubmenuButton（就是「创建 / 加入」那种卡），
/// 文案改成「多人存档槽」，点开槽位面板。复制出来的节点不会带上原按钮连到子菜单的信号。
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
            Node container = __instance.GetNodeOrNull<Control>("ButtonContainer") ?? load?.GetParent();
            if (load == null || container == null)
            {
                Log.Info("[MultiplayerSlots] 多人子菜单里没找到按钮容器");
                return;
            }

            var button = load.Duplicate() as NSubmenuButton;
            if (button == null)
            {
                Log.Info("[MultiplayerSlots] 复制 NSubmenuButton 失败");
                return;
            }

            button.Name = "MultiplayerSlotsButton";
            button.Visible = true;
            container.AddChild(button);
            _ = FixTextsNextFrame(button);
            button.Connect("Released",
                Callable.From<MegaCrit.Sts2.Core.Nodes.GodotExtensions.NClickableControl>(_ =>
                {
                    try
                    {
                        SlotsPanel.Toggle(__instance);
                    }
                    catch (Exception ex)
                    {
                        Log.Error("[MultiplayerSlots] 打开槽位面板出错：" + ex);
                    }
                }));

            Log.Info("[MultiplayerSlots] 多人模式菜单已加「多人存档槽」（原生卡样式）");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 挂菜单按钮出错：" + ex);
        }
    }

    private static async System.Threading.Tasks.Task FixTextsNextFrame(NSubmenuButton button)
    {
        try
        {
            if (button == null || !button.IsInsideTree())
            {
                return;
            }

            await button.ToSignal(button.GetTree(), SceneTree.SignalName.ProcessFrame);
            if (!GodotObject.IsInstanceValid(button))
            {
                return;
            }

            Type t = typeof(NSubmenuButton);
            if (HarmonyLib.AccessTools.Field(t, "_title")?.GetValue(button) is Label title)
            {
                title.Text = "多人存档槽";
            }

            if (HarmonyLib.AccessTools.Field(t, "_description")?.GetValue(button) is RichTextLabel desc)
            {
                desc.Text = "查看 / 载入 / 删除多人存档槽。";
            }

            if (button.GetNodeOrNull<TextureRect>("%Lock") is TextureRect lockIcon)
            {
                lockIcon.Visible = false;
            }


            Log.Info("[MultiplayerSlots] 菜单卡文案已改好");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 改菜单卡文案出错：" + ex.Message);
        }
    }
}
