using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using MegaCrit.Sts2.Core.Logging;

namespace MultiplayerSlots;

/// <summary>一个槽位的元信息。存在槽目录的 meta.json。</summary>
internal sealed class SlotMeta
{
    public string Id { get; set; }
    public string Name { get; set; }
    public string SavedAt { get; set; }
    public int ActIndex { get; set; }
    public int PlayerCount { get; set; }
    public string Players { get; set; }
    public long FileBytes { get; set; }
    public string Sha256 { get; set; }
}

/// <summary>
/// 存档槽的落地层：每个槽一个目录，里面是 current_run_mp.save + meta.json。
/// 目录：&lt;saves&gt;\multiplayerslots\&lt;id&gt;\
/// </summary>
internal static class SlotBank
{
    private const string RunFile = "current_run_mp.save";
    private static readonly JsonSerializerOptions Json = new JsonSerializerOptions { WriteIndented = true };

    public static string SavesDir => Paths.SavesDir;

    /// <summary>
    /// 槽目录放在 saves **之外**：saves 里只有游戏自己的 current_run*.save，
    /// 那些会被 Steam 云同步覆盖/删除；槽是我们自己的备份，不能被云碰。
    /// </summary>
    public static string RootDir
    {
        get
        {
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            if (string.IsNullOrEmpty(appData))
            {
                return null;
            }

            return Path.Combine(appData, "SlayTheSpire2", "mods-storage", "MultiplayerSlots");
        }
    }

    /// <summary>当前正在玩的那一局写进哪个槽（空＝还没指定，自动落到 auto 槽）。</summary>
    public static string ActiveSlotFile
    {
        get
        {
            string root = RootDir;
            return root == null ? null : Path.Combine(root, "active.txt");
        }
    }

    public static string ActiveSlotId
    {
        get
        {
            try
            {
                string f = ActiveSlotFile;
                if (f != null && File.Exists(f))
                {
                    string id = File.ReadAllText(f).Trim();
                    if (id.Length > 0)
                    {
                        return id;
                    }
                }
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSlots] 读 active 槽失败：" + ex.Message);
            }

            return "auto";
        }
    }

    public static void SetActiveSlot(string id)
    {
        try
        {
            string root = RootDir;
            if (root == null)
            {
                return;
            }

            Directory.CreateDirectory(root);
            File.WriteAllText(ActiveSlotFile, id ?? "auto");
            Log.Info($"[MultiplayerSlots] 当前槽位 → {id}");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 写 active 槽失败：" + ex.Message);
        }
    }

    public static List<SlotMeta> List()
    {
        var list = new List<SlotMeta>();
        try
        {
            string root = RootDir;
            if (root == null || !Directory.Exists(root))
            {
                return list;
            }

            foreach (string dir in Directory.GetDirectories(root))
            {
                string metaPath = Path.Combine(dir, "meta.json");
                if (!File.Exists(metaPath))
                {
                    continue;
                }

                try
                {
                    SlotMeta meta = JsonSerializer.Deserialize<SlotMeta>(File.ReadAllText(metaPath), Json);
                    if (meta != null)
                    {
                        list.Add(meta);
                    }
                }
                catch (Exception ex)
                {
                    Log.Error($"[MultiplayerSlots] 读槽 {Path.GetFileName(dir)} 的 meta 失败：{ex.Message}");
                }
            }

            list.Sort((a, b) => string.CompareOrdinal(b.SavedAt ?? string.Empty, a.SavedAt ?? string.Empty));
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 列槽失败：" + ex);
        }

        return list;
    }

    /// <summary>把当前 multiplayer 存档抓进某个槽（默认 active 槽）。</summary>
    public static bool Capture(string id, string name, int actIndex, int playerCount, string players)
    {
        try
        {
            string saves = SavesDir;
            string root = RootDir;
            if (saves == null || root == null)
            {
                Log.Info("[MultiplayerSlots] 找不到存档目录，抓不了槽");
                return false;
            }

            string src = Path.Combine(saves, RunFile);
            if (!File.Exists(src))
            {
                Log.Info("[MultiplayerSlots] 当前没有多人存档文件，跳过");
                return false;
            }

            string dir = Path.Combine(root, id);
            Directory.CreateDirectory(dir);
            string dst = Path.Combine(dir, RunFile);
            File.Copy(src, dst, true);

            if (actIndex < 0)
            {
                // 手动存槽时调用方手里没有 SerializableRun，就直接从存档 JSON 里抠
                (int infoAct, int infoPlayers) = ReadSaveInfo(dst);
                actIndex = infoAct;
                playerCount = infoPlayers > 0 ? infoPlayers : playerCount;
            }

            var meta = new SlotMeta
            {
                Id = id,
                Name = name ?? id,
                SavedAt = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"),
                ActIndex = actIndex,
                PlayerCount = playerCount,
                Players = players,
                FileBytes = new FileInfo(dst).Length,
                Sha256 = Sha256Of(dst),
            };
            File.WriteAllText(Path.Combine(dir, "meta.json"), JsonSerializer.Serialize(meta, Json));

            Log.Info($"[MultiplayerSlots] 存档写进槽 {id}（第 {actIndex + 1} 幕，{playerCount} 人，{meta.FileBytes} 字节）");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 抓槽出错：" + ex);
            return false;
        }
    }

    /// <summary>把某个槽盖回当前 multiplayer 存档。游戏下次读档就是那个槽。</summary>
    public static bool LoadInto(string id)
    {
        try
        {
            string saves = SavesDir;
            string root = RootDir;
            if (saves == null || root == null)
            {
                return false;
            }

            string src = Path.Combine(root, id, RunFile);
            if (!File.Exists(src))
            {
                Log.Info($"[MultiplayerSlots] 槽 {id} 里没有存档文件");
                return false;
            }

            string dst = Path.Combine(saves, RunFile);
            if (File.Exists(dst))
            {
                string backup = dst + ".before-slot-load";
                File.Copy(dst, backup, true);
            }

            File.Copy(src, dst, true);
            SetActiveSlot(id);
            Log.Info($"[MultiplayerSlots] 已把槽 {id} 盖回当前多人存档，回主菜单点「继续」就是这个槽");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 载入槽出错：" + ex);
            return false;
        }
    }

    public static bool Delete(string id)
    {
        try
        {
            string root = RootDir;
            if (root == null)
            {
                return false;
            }

            string dir = Path.Combine(root, id);
            if (!Directory.Exists(dir))
            {
                return false;
            }

            Directory.Delete(dir, true);
            Log.Info($"[MultiplayerSlots] 已删除槽 {id}");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 删槽出错：" + ex.Message);
            return false;
        }
    }


    /// <summary>
    /// 从存档 JSON 里抠「第几幕 / 几个玩家」。存档是 camelCase（currentActIndex / netId），
    /// 所以用不区分大小写的正则捞，不能按 PascalCase 名字找。
    /// </summary>
    private static (int Act, int Players) ReadSaveInfo(string path)
    {
        try
        {
            string text = File.ReadAllText(path);
            int act = 0;
            System.Text.RegularExpressions.Match m = System.Text.RegularExpressions.Regex.Match(
                text, "\"currentActIndex\"\\s*:\\s*(-?\\d+)",
                System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            if (m.Success)
            {
                int.TryParse(m.Groups[1].Value, out act);
            }

            int players = System.Text.RegularExpressions.Regex.Matches(
                text, "\"netId\"\\s*:", System.Text.RegularExpressions.RegexOptions.IgnoreCase).Count;

            // 抠不到就给 -1（未知），别假装是第 1 幕 0 人
            return (m.Success ? act : -1, players);
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 读存档信息失败：" + ex.Message);
            return (-1, -1);
        }
    }


    /// <summary>把当前的单人/多人存档各拷一份到 mods-storage（带时间戳），防丢。</summary>
    public static int BackupCurrent()
    {
        try
        {
            string saves = SavesDir;
            string root = RootDir;
            if (saves == null || root == null)
            {
                return 0;
            }

            string dir = Path.Combine(root, "backups");
            Directory.CreateDirectory(dir);
            string stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
            int copied = 0;
            foreach (string name in new[] { "current_run.save", "current_run_mp.save" })
            {
                string src = Path.Combine(saves, name);
                if (!File.Exists(src))
                {
                    continue;
                }

                string dst = Path.Combine(dir, stamp + "-" + name);
                File.Copy(src, dst, true);
                copied++;
                Log.Info($"[MultiplayerSlots] 备份 {name} → {dst}");
            }

            return copied;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 备份出错：" + ex);
            return 0;
        }
    }

    private static string Sha256Of(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            using var sha = System.Security.Cryptography.SHA256.Create();
            byte[] hash = sha.ComputeHash(stream);
            return Convert.ToHexString(hash).ToLowerInvariant();
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 算哈希失败：" + ex.Message);
            return string.Empty;
        }
    }
}
