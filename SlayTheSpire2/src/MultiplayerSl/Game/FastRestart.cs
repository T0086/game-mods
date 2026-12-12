using System;
using System.Threading.Tasks;
using Godot;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Multiplayer;
using MegaCrit.Sts2.Core.Nodes;
using MegaCrit.Sts2.Core.Nodes.Audio;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;

namespace MultiplayerSl;

/// <summary>
/// 在内存里重新载入存档，做到「一按就回房间前」。
/// 做法参考 QuickRestart（Steam 创意工坊，QuickRestart.dll）：
/// 清理当前房间 → 读存档 → RunState.FromSerializable → SetUpSaved* → NGame.LoadRun。
/// 代码是我们自己按这些游戏接口写的。
///
/// 目前只走单人路径；多人局的 SetUpSavedMultiplayer 需要一个 LoadRunLobby 对象，
/// 还没接上，先退回「退出后重启」。
/// </summary>
internal static class FastRestart
{
    private static bool _running;

    public static bool CanDoInstant => SavePaths.SavesDir != null;

    public static async Task<bool> RestartFromDisk()
    {
        if (_running)
        {
            Log.Info("[MultiplayerSl] 已经在重启中，忽略这次");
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

            Log.Info("[MultiplayerSl] 开始即时回档：清理当前房间");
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
            Log.Info("[MultiplayerSl] 存档已读入，准备重载这一局");

            await run.SetUpSavedSingleplayer(state, save);
            try
            {
                SfxCmd.Play(state.Players[0].Character.CharacterTransitionSfx, 1f);
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSl] 播转场音失败：" + ex.Message);
            }

            NGame.Instance.ReactionContainer.InitializeNetworking(new NetSingleplayerGameService());
            await NGame.Instance.LoadRun(state, save.PreFinishedRoom);
            Log.Info("[MultiplayerSl] 即时回档完成");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 即时回档失败：" + ex);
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
