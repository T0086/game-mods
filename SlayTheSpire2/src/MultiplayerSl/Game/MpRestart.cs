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
            try
            {
                NRunMusicController.Instance?.StopMusic();
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSl] 停音乐失败：" + ex.Message);
            }

            run.CleanUp(true);

            ReadSaveResult<SerializableRun> result = SaveManager.Instance.LoadRunSave();
            if (!result.Success || result.SaveData == null)
            {
                Log.Error($"[MultiplayerSl] 读存档失败：{result.Status}");
                await NGame.Instance.ReturnToMainMenuAfterRun();
                return false;
            }

            SerializableRun save = result.SaveData;
            RunState state = RunState.FromSerializable(save);
            Log.Info($"[MultiplayerSl] 存档读入：{save.Players?.Count ?? 0} 个玩家");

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
