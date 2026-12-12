using System;
using System.IO;
using System.Linq;
using System.Text;
using HarmonyLib;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// F6：把当前心愿相关的所有状态写进日志。
/// 目的是让「有问题」这件事变成一段可以直接贴给我的文字，而不是靠我猜。
/// </summary>
internal static class WishDebugDump
{
    public static void Dump()
    {
        var sb = new StringBuilder();
        sb.AppendLine("[WishRoulette] ===== 状态快照（F6）=====");

        Player me = null;
        try
        {
            me = LocalContext.GetMe(Shared.CurrentRun);
        }
        catch (Exception ex)
        {
            sb.AppendLine($"  取本地玩家失败：{ex.GetType().Name}: {ex.Message}");
        }

        // 多人相关的底细：单机 / 房主 / 客户端、几个玩家、各自 netId 与角色
        try
        {
            var run = Shared.CurrentRun as MegaCrit.Sts2.Core.Runs.RunState;
            if (run != null)
            {
                sb.AppendLine($"  网络类型：{MegaCrit.Sts2.Core.Runs.RunManager.Instance?.NetService?.Type}");
                sb.AppendLine($"  玩家数：{run.Players?.Count ?? 0}");
                if (run.Players != null)
                {
                    foreach (Player p in run.Players)
                    {
                        sb.AppendLine($"    玩家 net={p?.NetId} 角色={p?.Character?.Id}");
                    }
                }
            }
        }
        catch (Exception ex)
        {
            sb.AppendLine($"  网络信息出错：{ex.GetType().Name}: {ex.Message}");
        }

        if (me == null)
        {
            sb.AppendLine("  本地玩家：拿不到（还没进局，或 LocalContext.NetId 为空）");
        }
        else
        {
            WishState state = WishStore.For(me);
            sb.AppendLine($"  玩家 net={me.NetId} 角色={me.Character?.Id} 金币={me.Gold} " +
                          $"生命={me.Creature?.CurrentHp}/{me.Creature?.MaxHp}");
            sb.AppendLine($"  心愿={Blank(state.WishedCardId)} 愿力={state.Pity} 半价={state.HalfPriceNext} " +
                          $"本火堆已抽={state.RolledThisRestSite}");
            sb.AppendLine($"  投钱份数={state.GoldStacks} 付血={state.PayHp} 扣血上限={state.PayMaxHp}");
            sb.AppendLine($"  概率={Core.WishMath.Chance(state.GoldStacks, state.PayHp, state.PayMaxHp, state.Pity)}%");
            sb.AppendLine($"  已解锁：无色={state.UnlockedColorless} 其他角色={state.UnlockedOthers}");
        }

        try
        {
            string saves = WishPersistence.SavesDir;
            sb.AppendLine($"  存档目录：{saves ?? "（没找到）"}");
            string dir = SaveSnapshot.Dir;
            if (dir != null && Directory.Exists(dir))
            {
                string[] snaps = Directory.GetFiles(dir, "*.snap")
                    .Select(Path.GetFileName).ToArray();
                sb.AppendLine($"  快照：{snaps.Length} 个（{string.Join(", ", snaps)}）" +
                              (File.Exists(Path.Combine(dir, "restore.pending")) ? "　有 restore.pending 待还原" : string.Empty));
            }
            else
            {
                sb.AppendLine("  快照：还没有");
            }

            string stateFile = saves == null ? null : Path.Combine(saves, "wishroulette.state");
            if (stateFile != null && File.Exists(stateFile))
            {
                sb.AppendLine($"  状态文件：{stateFile}（{new FileInfo(stateFile).Length} B）");
            }
        }
        catch (Exception ex)
        {
            sb.AppendLine($"  目录信息出错：{ex.GetType().Name}: {ex.Message}");
        }

        foreach (string line in sb.ToString().TrimEnd().Split('\n'))
        {
            Log.Info(line.TrimEnd('\r'));
        }
    }

    private static string Blank(string s) => string.IsNullOrEmpty(s) ? "（未选）" : s;
}
