using System;
using System.Threading.Tasks;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Multiplayer.Game.Lobby;
using MegaCrit.Sts2.Core.Nodes;
using MegaCrit.Sts2.Core.Nodes.Audio;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;

namespace MultiplayerSl;

/// <summary>
/// 多人局的即时回档：房主侧不动退出游戏，直接重建这一局。
///
/// 做法是把游戏的多人读档路径接上：
///   CleanUp → LoadRunSave → RunState.FromSerializable
///   → new LoadRunLobby(当前 NetService, 监听器, save) → SetUpSavedMultiplayer → LoadRun
/// 监听器由我们自己实现（默认直接放行开始），因为房主就是发起者。
///
/// 这是实验路径：失败会打日志并退回「保存并退出 + 下次启动还原」，
/// 不动除当前这一局之外的任何存档。
/// </summary>
internal static class MpRestart
{
    private static bool _running;

    public static bool CanDoInstant => SavePaths.SavesDir != null;

    public static async Task<bool> RestartFromDisk()
    {
        if (_running)
        {
            Log.Info("[MultiplayerSl] 多人重载已在跑，忽略这次");
            return false;
        }

        _running = true;
        try
        {
            RunManager run = RunManager.Instance;
            if (run == null || !run.IsInProgress)
            {
                Log.Info("[MultiplayerSl] 没有进行中的局，无法即时回档");
                return false;
            }

            INetGameService net = run.NetService;
            if (net == null)
            {
                Log.Info("[MultiplayerSl] 没有联机服务，按单人处理");
                return false;
            }

            Log.Info($"[MultiplayerSl] 多人即时回档开始（net={net.Type}）");

            // 读档必须在 CleanUp 之前。
            // CleanUp(true) 会把 RunManager 清成「没有局」的状态，之后 SaveManager.LoadRunSave()
            // 会走单人路径去读 current_run.save——实测读进来的是单人铁甲战士那份，
            // 塞进 SetUpSavedMultiplayer 就报 "Local player not found in player collection"。
            // 还没清场时读，它才按联机局去找 current_run_mp.save。
            ReadSaveResult<SerializableRun> result = SaveManager.Instance.LoadRunSave();
            if (!result.Success || result.SaveData == null)
            {
                Log.Error($"[MultiplayerSl] 读存档失败：{result.Status}");
                await NGame.Instance.ReturnToMainMenuAfterRun();
                return false;
            }

            SerializableRun save = result.SaveData;
            RunState state = RunState.FromSerializable(save);

            int savePlayers = save.Players?.Count ?? 0;
            Log.Info($"[MultiplayerSl] 存档读入：{savePlayers} 个玩家");

            // 防护：这是多人的即时回档，读到的存档必须至少有 2 个玩家。
            // 之前读到单人存档（1 人）还往下走，SetUpSavedMultiplayer 抛异常之前
            // 已经把错存档写回正式位置，把好档覆盖了。
            if (savePlayers < 2)
            {
                Log.Error($"[MultiplayerSl] 读到的存档只有 {savePlayers} 个玩家，不是多人局存档——"
                    + "LoadRunSave() 走了单人路径。中止，不写任何文件");
                DumpSaveManagerMethods();
                return false;
            }

            try
            {
                NRunMusicController.Instance?.StopMusic();
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSl] 停音乐失败：" + ex.Message);
            }

            run.CleanUp(true);

            var listener = new HostLobbyListener();
            var lobby = new LoadRunLobby(net, listener, save);
            Log.Info("[MultiplayerSl] 已建 LoadRunLobby，调 SetUpSavedMultiplayer");

            await run.SetUpSavedMultiplayer(state, lobby);
            Log.Info("[MultiplayerSl] SetUpSavedMultiplayer 完成");

            NGame.Instance.ReactionContainer.InitializeNetworking(net);
            await NGame.Instance.LoadRun(state, save.PreFinishedRoom);
            Log.Info("[MultiplayerSl] 多人即时回档完成");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 多人即时回档失败：" + ex);
            try
            {
                RunManager.Instance?.CleanUp(true);
            }
            catch (Exception)
            {
                // 清理失败也只能让它去
            }

            try
            {
                await NGame.Instance.ReturnToMainMenuAfterRun();
            }
            catch (Exception)
            {
                // 同上
            }

            return false;
        }
        finally
        {
            _running = false;
        }
    }

    /// <summary>
    /// 把 SaveManager / SavePaths 里跟读档、路径有关的方法打到日志里。
    /// 目的是搞清楚为什么 LoadRunSave() 在游戏内调时读的是单人的 current_run.save，
    /// 而不是多人的 current_run_mp.save——摸清了才能改成按路径直接读。
    /// </summary>
    private static void DumpSaveManagerMethods()
    {
        try
        {
            Type[] types = { typeof(SaveManager), typeof(SavePaths) };
            foreach (Type t in types)
            {
                if (t == null)
                {
                    continue;
                }

                Log.Info($"[MultiplayerSl] === {t.FullName} 的方法 ===");
                System.Reflection.MethodInfo[] ms = t.GetMethods(
                    System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic
                    | System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Static);
                foreach (System.Reflection.MethodInfo m in ms)
                {
                    string n = m.Name;
                    if (n.IndexOf("Load", StringComparison.Ordinal) < 0
                        && n.IndexOf("Read", StringComparison.Ordinal) < 0
                        && n.IndexOf("Save", StringComparison.Ordinal) < 0
                        && n.IndexOf("Path", StringComparison.Ordinal) < 0)
                    {
                        continue;
                    }

                    var ps = new System.Text.StringBuilder();
                    foreach (System.Reflection.ParameterInfo p in m.GetParameters())
                    {
                        if (ps.Length > 0)
                        {
                            ps.Append(", ");
                        }

                        ps.Append(p.ParameterType.Name).Append(' ').Append(p.Name);
                    }

                    Log.Info($"    {m.ReturnType.Name} {n}({ps})");
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 转储方法出错：" + ex.Message);
        }
    }
}

/// <summary>
/// 房主侧的加载监听器：不等别人 ready，能开始就开始。
/// 加入者会由游戏自己的联机栈按 lobby 状态重新连线。
/// </summary>
internal sealed class HostLobbyListener : ILoadRunLobbyListener
{
    public void PlayerConnected(LoadRunLobbyPlayer player)
    {
        Log.Info("[MultiplayerSl] lobby：玩家连上 " + player);
    }

    public void RemotePlayerDisconnected(ulong playerId)
    {
        Log.Info($"[MultiplayerSl] lobby：远端玩家断开 {playerId}");
    }

    public Task<bool> ShouldAllowRunToBegin()
    {
        Log.Info("[MultiplayerSl] lobby：允许开始");
        return Task.FromResult(true);
    }

    public void BeginRun()
    {
        Log.Info("[MultiplayerSl] lobby：开始这一局");
    }

    public void PlayerReadyChanged(ulong playerId)
    {
        Log.Info($"[MultiplayerSl] lobby：ready 变化 {playerId}");
    }

    public void LocalPlayerDisconnected(NetErrorInfo error)
    {
        Log.Error($"[MultiplayerSl] lobby：本地掉线 {error}");
    }
}
