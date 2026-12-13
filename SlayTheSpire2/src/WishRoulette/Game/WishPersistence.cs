using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// 心愿状态的落地：存到存档目录旁边的一个小文本文件里，跟着一起走。
///
/// 为什么不用游戏自己的存档机制：mod 没有注册进 SerializableRun 的入口，
/// 硬塞会碰到迁移/校验；而这只影响「本机玩家的心愿」，不影响判定结果，
/// 所以用侧文件最简单，也最不容易和游戏存档版本打架。
///
/// 定位方式：扫 %APPDATA%\SlayTheSpire2\steam\*\{modded,}\profile*\saves，
/// 取最近写过的那个（单人用 profile1，多人也是同一层）。
/// </summary>
internal static class WishPersistence
{
    private const string FileName = "wishroulette.state";

    private static string _resolvedDir;
    private static object _savedForRun;

    /// <summary>找到存档目录（带缓存）。找不到就返回 null，全部功能退化成「只在本次会话里记得」。</summary>
    public static string SavesDir
    {
        get
        {
            if (_resolvedDir != null)
            {
                return _resolvedDir.Length == 0 ? null : _resolvedDir;
            }

            _resolvedDir = FindSavesDir() ?? string.Empty;
            Log.Info($"[WishRoulette] 存档目录：{(_resolvedDir.Length == 0 ? "没找到" : _resolvedDir)}");
            return _resolvedDir.Length == 0 ? null : _resolvedDir;
        }
    }

    private static string FindSavesDir()
    {
        try
        {
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            string root = Path.Combine(appData, "SlayTheSpire2", "steam");
            if (!Directory.Exists(root))
            {
                return null;
            }

            // 真实结构：steam\<steamid>\{modded|vanilla}\profileN\saves
            // 之前用 AllDirectories + 一堆过滤去猜，猜不中（日志里「存档目录：没找到」就是这个）；
            // 现在按已知的三层摊开找，最后按写入时间取最近的一个。
            var candidates = new List<string>();
            foreach (string idDir in Directory.GetDirectories(root))
            {
                foreach (string branch in Directory.GetDirectories(idDir))
                {
                    foreach (string profile in Directory.GetDirectories(branch, "profile*"))
                    {
                        string saves = Path.Combine(profile, "saves");
                        if (Directory.Exists(saves))
                        {
                            candidates.Add(saves);
                        }
                    }
                }
            }

            return candidates
                .OrderByDescending(Directory.GetLastWriteTimeUtc)
                .FirstOrDefault();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 找存档目录出错：" + ex);
            return null;
        }
    }

    private static string FilePath => SavesDir == null ? null : Path.Combine(SavesDir, FileName);

    /// <summary>同一局只读一次；换局（run 对象变了）后允许再读。</summary>
    public static void EnsureLoaded(object run)
    {
        if (run == null || ReferenceEquals(run, _savedForRun))
        {
            return;
        }

        _savedForRun = run;
        Load();
    }

    public static void Load()
    {
        try
        {
            string path = FilePath;
            if (path == null || !File.Exists(path))
            {
                return;
            }

            int loaded = 0;
            foreach (string line in File.ReadAllLines(path, Encoding.UTF8))
            {
                string[] parts = line.Split('|');
                if (parts.Length < 4 || !ulong.TryParse(parts[0], out ulong netId))
                {
                    continue;
                }

                WishState state = WishStore.ForNetId(netId);
                state.WishedCardId = parts[1];
                int.TryParse(parts[2], out state.Pity);
                state.HalfPriceNext = parts[3] == "1";
                if (parts.Length >= 6)
                {
                    // 解锁不覆盖内存：金币回滚时，解锁跟着这一局的进度走
                    state.UnlockedOthers = parts[5] == "1";
                state.UnlockedRelics = parts.Length > 6 && parts[6] == "1";
                }

                if (parts.Length >= 7)
                {
                    state.LastRolledKey = parts[6];
                }

                if (parts.Length >= 8)
                {
                // GotWishThisRun 不跨局恢复（新局应当重新可用）
                }

                if (parts.Length >= 9 && !string.IsNullOrEmpty(parts[8]))
                {
                    foreach (string id in parts[8].Split(','))
                    {
                        if (!string.IsNullOrWhiteSpace(id))
                        {
                            state.UnlockedCharacterPools.Add(id);
                        }
                    }
                }

                loaded++;
            }

            Log.Info($"[WishRoulette] 心愿状态读回 {loaded} 条");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 读心愿状态出错：" + ex);
        }
    }


    // ---------------- 解锁跟存档走 ----------------
    // 每次写档后，把「存档文件哈希 → 当时的解锁状态」记一份。
    // 读档（含 SL 回档）后哈希回到旧值，解锁也就回到那一刻，和金币严格一致。

    private static string UnlockMapPath()
    {
        try
        {
            return Path.Combine(Path.GetDirectoryName(FilePath), "unlock-map.txt");
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static string RunSavePath()
    {
        try
        {
            string root = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SlayTheSpire2");
            if (!Directory.Exists(root))
            {
                return null;
            }

            string best = null;
            DateTime bestTime = DateTime.MinValue;
            foreach (string f in Directory.GetFiles(root, "current_run.save", SearchOption.AllDirectories))
            {
                string norm = f.Replace('\\', '/');
                bool modded = norm.Contains("/modded/");
                DateTime wt = File.GetLastWriteTimeUtc(f);
                // 优先 modded 存档；同类里取最新的那份
                if (best == null)
                {
                    best = f;
                    bestTime = wt;
                    continue;
                }

                bool bestModded = best.Replace('\\', '/').Contains("/modded/");
                if (modded && !bestModded)
                {
                    best = f;
                    bestTime = wt;
                }
                else if (modded == bestModded && wt > bestTime)
                {
                    best = f;
                    bestTime = wt;
                }
            }

            return best;
        }
        catch (Exception)
        {
        }

        return null;
    }

    private static string SaveHash()
    {
        try
        {
            string p = RunSavePath();
            if (p == null || !File.Exists(p))
            {
                return null;
            }

            using var sha = System.Security.Cryptography.SHA256.Create();
            byte[] h = sha.ComputeHash(File.ReadAllBytes(p));
            return Convert.ToHexString(h).Substring(0, 16);
        }
        catch (Exception)
        {
            return null;
        }
    }


    /// <summary>诊断：把当前存档路径 / 哈希 / 修改时间打出来，用于判断联机加入者那份存不存档。</summary>
    private static void WriteSaveDiagnostics()
    {
        try
        {
            string p = RunSavePath();
            if (p == null)
            {
                Log.Info("[WishRoulette][diag] 找不到 current_run.save");
                return;
            }

            string h = SaveHash();
            string stamp = File.GetLastWriteTimeUtc(p).ToString("yyyy-MM-dd HH:mm:ss");
            Log.Info($"[WishRoulette][diag] save={p} hash={h} mtimeUtc={stamp} size={new FileInfo(p).Length}");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette][diag] 诊断出错：" + ex.Message);
        }
    }

    /// <summary>写档后调用：把当前解锁状态挂到这份存档的哈希上。</summary>
    public static void SnapshotUnlocks(WishState s)
    {
        try
        {
            string h = SaveHash();
            string map = UnlockMapPath();
            if (h == null || map == null)
            {
                return;
            }

            var dict = new Dictionary<string, string>();
            if (File.Exists(map))
            {
                foreach (string line in File.ReadAllLines(map))
                {
                    int i = line.IndexOf('\t');
                    if (i > 0)
                    {
                        dict[line.Substring(0, i)] = line.Substring(i + 1);
                    }
                }
            }

            dict[h] = (s.UnlockedColorless ? "1" : "0") + "|" + string.Join(",", s.UnlockedCharacterPools);
            while (dict.Count > 40)
            {
                dict.Remove(dict.Keys.First());
            }

            File.WriteAllLines(map, dict.Select(kv => kv.Key + "\t" + kv.Value));
            Log.Info($"[WishRoulette] 解锁快照已记（存档 {h}，角色 {s.UnlockedCharacterPools.Count} 个）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 写解锁快照失败：" + ex.Message);
        }
    }

    /// <summary>读档 / 打开面板时调用：把解锁恢复成这份存档当时的样子。</summary>
    public static void RestoreUnlocks(WishState s)
    {
        try
        {
            WriteSaveDiagnostics();
            string h = SaveHash();
            string map = UnlockMapPath();
            if (h == null || map == null)
            {
                return;
            }

            if (!File.Exists(map))
            {
                SnapshotUnlocks(s);
                return;
            }

            foreach (string line in File.ReadAllLines(map))
            {
                int i = line.IndexOf('\t');
                if (i <= 0 || line.Substring(0, i) != h)
                {
                    continue;
                }

                string[] parts = line.Substring(i + 1).Split('|');
                s.UnlockedColorless = parts.Length > 0 && parts[0] == "1";
                s.UnlockedCharacterPools.Clear();
                if (parts.Length > 1 && parts[1].Length > 0)
                {
                    foreach (string id in parts[1].Split(','))
                    {
                        if (id.Length > 0)
                        {
                            s.UnlockedCharacterPools.Add(id);
                        }
                    }
                }

                Log.Info($"[WishRoulette] 解锁已按存档恢复（{h}）：角色 {s.UnlockedCharacterPools.Count} 个");
                return;
            }

            // 这份存档没记录过 → 说明是新的存档点，把当前解锁挂上去
            SnapshotUnlocks(s);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 恢复解锁失败：" + ex.Message);
        }
    }

    public static void Save()
    {
        try
        {
            string path = FilePath;
            if (path == null)
            {
                return;
            }

            var sb = new StringBuilder();
            foreach (KeyValuePair<ulong, WishState> pair in WishStore.All())
            {
                WishState s = pair.Value;
                sb.Append(pair.Key).Append('|')
                  .Append(s.WishedCardId ?? string.Empty).Append('|')
                  .Append(s.Pity).Append('|')
                  .Append(s.HalfPriceNext ? '1' : '0')
                  .Append('|')
                  .Append(false ? '1' : '0')
                  .Append('|')
                  .Append(s.UnlockedOthers ? '1' : '0')
                .Append('\t')
                .Append(s.UnlockedRelics ? '1' : '0')
                  .Append('|')
                  .Append(s.LastRolledKey ?? string.Empty)
                  .Append('|')
                  .Append('0')
                  .Append('|')
                  .Append(string.Empty)
                  .Append('\n');
            }

            File.WriteAllText(path, sb.ToString(), Encoding.UTF8);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 写心愿状态出错：" + ex);
        }
    }
}
