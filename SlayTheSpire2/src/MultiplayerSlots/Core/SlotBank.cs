using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using MegaCrit.Sts2.Core.Logging;
using Steamworks;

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

    /// <summary>存档里只有 SteamID64；这一项是抓槽当时问 Steam 要到的昵称，存成 id=昵称;id=昵称。</summary>
    public string Names { get; set; }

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
                // 下划线开头的是内部目录（_prev 兜底备份、_previous 旧版遗留），不是槽，
                // 不能列到面板上，否则会多出一个同名槽。
                if (Path.GetFileName(dir).StartsWith("_", StringComparison.Ordinal))
                {
                    continue;
                }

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
                        // 老槽没记玩家：顺手从槽里的存档补一次，补上了就写回 meta，
                        // 免得每次开面板都重算，界面也能立刻显示真实角色。
                        bool dirty = false;
                        if (string.IsNullOrWhiteSpace(meta.Players))
                        {
                            string fromSave = ReadPlayersFromSave(Path.Combine(dir, RunFile));
                            if (!string.IsNullOrWhiteSpace(fromSave))
                            {
                                meta.Players = fromSave;
                                dirty = true;
                            }
                        }

                        // 昵称同理：抓槽那会儿可能没连上 Steam，开面板时补一次
                        if (string.IsNullOrWhiteSpace(meta.Names) && !string.IsNullOrWhiteSpace(meta.Players))
                        {
                            string names = ResolveDisplayNames(meta.Players);
                            if (!string.IsNullOrWhiteSpace(names))
                            {
                                meta.Names = names;
                                dirty = true;
                            }
                        }

                        if (dirty)
                        {
                            try
                            {
                                File.WriteAllText(metaPath, JsonSerializer.Serialize(meta, Json));
                            }
                            catch (Exception)
                            {
                            }
                        }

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

    /// <summary>
    /// 抠存档里 rng 的 up_front 计数器。它是一局内单调递增的，
    /// 新开一局会从 0 重新数 —— 拿它当「是不是同一局」的判据。
    /// </summary>
    private static int ReadRngCounter(string path)
    {
        try
        {
            if (path == null || !File.Exists(path))
            {
                return -1;
            }

            using JsonDocument doc = JsonDocument.Parse(File.ReadAllText(path));
            if (!doc.RootElement.TryGetProperty("rng", out JsonElement rng) ||
                !rng.TryGetProperty("rngs", out JsonElement rngs) ||
                !rngs.TryGetProperty("up_front", out JsonElement upFront) ||
                !upFront.TryGetProperty("counter", out JsonElement counter))
            {
                return -1;
            }

            return counter.TryGetInt32(out int v) ? v : -1;
        }
        catch (Exception)
        {
            return -1;
        }
    }

    /// <summary>
    /// 开了新的一局时，把当前槽里的旧局**先另存出去**，再让新局占用当前槽。
    /// 不这么做的话，新建 B 局会把 A 直接冲掉——用户以为 A 被挂起了，其实没了。
    ///
    /// 判据用两条，任一成立就算新局：
    ///   1. 角色组合变了（同角色的两局测不出来，所以光靠它不够）
    ///   2. rng 的 up_front 计数器明显回退（新局从小的数重新数）
    /// </summary>
    public static void ArchiveActiveIfNewRun(string currentPlayers)
    {
        try
        {
            if (SavesDir == null || RootDir == null)
            {
                return;
            }

            string id = ActiveSlotId;
            string slotDir = Path.Combine(RootDir, id);
            string slotSave = Path.Combine(slotDir, RunFile);
            string live = Path.Combine(SavesDir, RunFile);
            if (!File.Exists(slotSave) || !File.Exists(live))
            {
                return;
            }

            string metaPath = Path.Combine(slotDir, "meta.json");
            SlotMeta meta = null;
            if (File.Exists(metaPath))
            {
                try
                {
                    meta = JsonSerializer.Deserialize<SlotMeta>(File.ReadAllText(metaPath), Json);
                }
                catch (Exception)
                {
                    meta = null;
                }
            }

            // 判据 1：角色组合变了（排序后比，免得两个玩家顺序不同就误判）
            bool playersChanged = false;
            if (!string.IsNullOrWhiteSpace(meta?.Players) && !string.IsNullOrWhiteSpace(currentPlayers))
            {
                playersChanged = SortPlayers(meta.Players) != SortPlayers(currentPlayers);
            }

            // 判据 2：rng 计数器回退
            int oldCounter = ReadRngCounter(slotSave);
            int newCounter = ReadRngCounter(live);
            bool rngDropped = oldCounter > 0 && newCounter >= 0 && newCounter * 2 < oldCounter;

            Log.Info($"[MultiplayerSlots] 开局判定：角色变={playersChanged}（{meta?.Players} → {currentPlayers}）" +
                     $" rng={oldCounter}→{newCounter} 回退={rngDropped}");

            // 给覆盖留一条退路：不管判没判出来，先把旧槽内容复制一份存着
            try
            {
                string prevDir = Path.Combine(RootDir, "_prev");
                Directory.CreateDirectory(prevDir);
                File.Copy(slotSave, Path.Combine(prevDir, RunFile), true);
                if (File.Exists(metaPath))
                {
                    File.Copy(metaPath, Path.Combine(prevDir, "meta.json"), true);
                }
            }
            catch (Exception)
            {
            }

            if (!playersChanged && !rngDropped)
            {
                return;
            }

            string archId = "slot-" + DateTime.Now.ToString("MMdd-HHmmss");
            string archDir = Path.Combine(RootDir, archId);
            if (Directory.Exists(archDir))
            {
                return;
            }

            Directory.CreateDirectory(archDir);
            File.Copy(slotSave, Path.Combine(archDir, RunFile), true);

            meta ??= new SlotMeta { Id = id, Name = id };
            meta.Id = archId;
            meta.Name = archId;
            meta.SavedAt = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
            File.WriteAllText(Path.Combine(archDir, "meta.json"), JsonSerializer.Serialize(meta, Json));

            Log.Info($"[MultiplayerSlots] 检测到新的一局：旧局已另存为 {archId}，当前槽 {id} 让给新局");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 另存旧局失败：" + ex.Message);
        }
    }

    /// <summary>角色组合排序后再比，免得「A+B」和「B+A」被当成两局。</summary>
    private static string SortPlayers(string players)
    {
        if (string.IsNullOrWhiteSpace(players))
        {
            return string.Empty;
        }

        var parts = new List<string>(players.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries));
        parts.Sort(StringComparer.Ordinal);
        return string.Join("/", parts);
    }

    /// <summary>
    /// 把一份存档同时写进所有 Steam 云镜像。
    ///
    /// 为什么需要：游戏启动头一件事是「拿云端覆盖本地」（日志里的 Syncing cloud save files），
    /// 只改本地的话，下次启动立刻被云端盖回去——踩了三次才定位到。
    /// Steam 云的本地镜像就是 userdata\&lt;账号&gt;\2868840\remote\...\saves\，改它等于改云端。
    /// </summary>
    private static int CopyToCloudSaves(string sourceFile)
    {
        int done = 0;
        try
        {
            string steam = null;
            try
            {
                steam = Microsoft.Win32.Registry.GetValue(
                    @"HKEY_CURRENT_USER\Software\Valve\Steam", "SteamPath", null) as string;
            }
            catch (Exception)
            {
                steam = null;
            }

            if (string.IsNullOrEmpty(steam) || !Directory.Exists(steam))
            {
                return 0;
            }

            string userdata = Path.Combine(steam, "userdata");
            if (!Directory.Exists(userdata))
            {
                return 0;
            }

            foreach (string account in Directory.GetDirectories(userdata))
            {
                string remote = Path.Combine(account, "2868840", "remote", "modded", "profile1", "saves", RunFile);
                if (!File.Exists(remote))
                {
                    continue;
                }

                try
                {
                    File.Copy(sourceFile, remote, true);
                    done++;
                    Log.Info($"[MultiplayerSlots] 云端镜像已更新：{remote}");
                }
                catch (Exception ex)
                {
                    Log.Warn($"[MultiplayerSlots] 云端镜像写不进去（{remote}）：{ex.Message}");
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 同步云端失败：" + ex.Message);
        }

        return done;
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

            // 调用方没给玩家信息就从存档里读：槽必须自己说清它是哪一局
            if (string.IsNullOrWhiteSpace(players))
            {
                players = ReadPlayersFromSave(dst);
            }

            var meta = new SlotMeta
            {
                Id = id,
                Name = name ?? id,
                SavedAt = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"),
                ActIndex = actIndex,
                PlayerCount = playerCount,
                Players = players,
                Names = ResolveDisplayNames(players),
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

    /// <summary>
    /// 游戏跑着的时候直接覆盖 current_run_mp.save 是没用的：它退出/存档时会把内存里
    /// 那一局再写回去，等于把你刚切的档顶掉。所以「载入」只写一个标记，
    /// 由下次启动时、游戏读档之前来真正执行。
    /// </summary>
    public static string PendingFile
    {
        get
        {
            string root = RootDir;
            return root == null ? null : Path.Combine(root, "pending.txt");
        }
    }

    /// <summary>
    /// 点「载入」：当场把那个槽的文件贴到生效位置，并把当前槽改成它。
    ///
    /// 为什么不在启动时做：mod 的 Initialize 跑起来时，游戏已经把档读进内存了。
    /// 那时再改磁盘，游戏内存里还是旧局，随后它又把旧局写回磁盘——踩过两次。
    /// 所以改成「当场贴」：点完直接退出游戏（别存档），下次启动读到的就是这一份。
    /// </summary>
    public static bool MarkPending(string id)
    {
        try
        {
            string f = PendingFile;
            string root = RootDir;
            string saves = SavesDir;
            if (f == null || root == null || saves == null)
            {
                return false;
            }

            string slotSave = Path.Combine(root, id, RunFile);
            if (!File.Exists(slotSave))
            {
                Log.Error($"[MultiplayerSlots] 槽 {id} 里没有存档文件，载入取消");
                return false;
            }

            Directory.CreateDirectory(Path.GetDirectoryName(f));
            File.WriteAllText(f, id);
            SetActiveSlot(id);

            // 当场贴到生效位置
            string live = Path.Combine(saves, RunFile);
            File.Copy(slotSave, live, true);
            Log.Info($"[MultiplayerSlots] 已把槽 {id} 贴到生效位置（{new FileInfo(live).Length} 字节）");

            // 云端那份也要贴：游戏启动第一件事就是「拿云端覆盖本地」，
            // 只改本地等于没改。Steam 云的本地镜像在 userdata\<账号>\2868840\remote\ 下。
            int cloud = CopyToCloudSaves(slotSave);
            Log.Info(cloud > 0
                ? $"[MultiplayerSlots] 已同步到 {cloud} 份云端存档镜像"
                : "[MultiplayerSlots] 没找到云端镜像（Steam 云可能没开），只改了本地");
            Log.Info($"[MultiplayerSlots] 现在退出游戏（别在游戏里存档），下次启动就是这一局");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 写待应用标记失败：" + ex.Message);
            return false;
        }
    }

    /// <summary>
    /// 取「这次启动该用哪个槽」：pending.txt 优先，读过就把它转成 active 并删掉标记。
    /// 没有 pending 就退回 active。
    /// </summary>
    private static string TakePendingOrActive()
    {
        try
        {
            string f = PendingFile;
            if (f != null && File.Exists(f))
            {
                string target = File.ReadAllText(f).Trim();
                string root = RootDir;
                if (target.Length > 0 && root != null && Directory.Exists(Path.Combine(root, target)))
                {
                    Log.Info($"[MultiplayerSlots] 启动按载入标记切到 {target}");
                    SetActiveSlot(target);
                    try
                    {
                        File.Delete(f);
                    }
                    catch (Exception)
                    {
                    }

                    return target;
                }

                Log.Warn($"[MultiplayerSlots] 载入标记指向的槽 {target} 不存在，忽略");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 读载入标记失败：" + ex.Message);
        }

        return ActiveSlotId;
    }

    /// <summary>
    /// 启动时调用（早于游戏读档）：让「当前槽」和磁盘上生效的那份一致。
    /// 优先看 pending.txt（用户点过「载入」的目标槽）：那个才是他的本意。
    /// 以前这里只读 active.txt，而「载入」只写 pending.txt，两边不通——
    /// 点了载入、重启，还是原来那局。踩过一次，记在这儿。
    /// </summary>
    public static void ApplyPending()
    {
        try
        {
            string id = TakePendingOrActive();
            if (string.IsNullOrEmpty(id))
            {
                Log.Info("[MultiplayerSlots] 没有当前槽，跳过启动切换");
                return;
            }

            string root = RootDir;
            string saves = SavesDir;
            if (root == null || saves == null)
            {
                Log.Warn($"[MultiplayerSlots] 启动切换跳过：root={root ?? "null"} saves={saves ?? "null"}");
                return;
            }

            string src = Path.Combine(root, id, RunFile);
            string dst = Path.Combine(saves, RunFile);
            if (!File.Exists(src))
            {
                Log.Warn($"[MultiplayerSlots] 启动切换跳过：槽 {id} 里没有存档文件");
                return;
            }

            if (File.Exists(dst) && SameBytes(src, dst))
            {
                Log.Info($"[MultiplayerSlots] 启动检查：生效存档已经是槽 {id}，不用动");
                return;
            }

            File.Copy(src, dst, true);
            Log.Info($"[MultiplayerSlots] 启动时已把槽 {id} 盖回生效位置");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 启动切换出错：" + ex);
        }
    }

    /// <summary>两个文件内容是否一样（先比长度，再逐块比）。</summary>
    private static bool SameBytes(string a, string b)
    {
        try
        {
            var fa = new FileInfo(a);
            var fb = new FileInfo(b);
            if (fa.Length != fb.Length)
            {
                return false;
            }

            using FileStream sa = File.OpenRead(a);
            using FileStream sb = File.OpenRead(b);
            var ba = new byte[8192];
            var bb = new byte[8192];
            while (true)
            {
                int na = sa.Read(ba, 0, ba.Length);
                int nb = sb.Read(bb, 0, bb.Length);
                if (na != nb)
                {
                    return false;
                }

                if (na == 0)
                {
                    return true;
                }

                for (int i = 0; i < na; i++)
                {
                    if (ba[i] != bb[i])
                    {
                        return false;
                    }
                }
            }
        }
        catch (Exception)
        {
            return false;
        }
    }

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

    /// <summary>
    /// 从存档里读「谁在哪一局」：players[].character_id + net_id，拼成 CLASS:netId。
    /// 槽位不记这个，面板就只能显示玩家 id，看不出这槽存的是不是你以为的那局——
    /// 「战士局」里躺着一个君猎，就是这么来的。
    /// </summary>
    public static string ReadPlayersFromSave(string path)
    {
        try
        {
            if (path == null || !File.Exists(path))
            {
                return string.Empty;
            }

            using JsonDocument doc = JsonDocument.Parse(File.ReadAllText(path));
            if (!doc.RootElement.TryGetProperty("players", out JsonElement arr) ||
                arr.ValueKind != JsonValueKind.Array)
            {
                return string.Empty;
            }

            var parts = new List<string>();
            foreach (JsonElement p in arr.EnumerateArray())
            {
                if (p.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                string cls = p.TryGetProperty("character_id", out JsonElement c) ? (c.GetString() ?? string.Empty) : string.Empty;
                int dot = cls.LastIndexOf('.');
                if (dot >= 0)
                {
                    cls = cls.Substring(dot + 1);
                }

                if (cls.Length == 0)
                {
                    continue;
                }

                string id = string.Empty;
                if (p.TryGetProperty("net_id", out JsonElement n))
                {
                    id = n.ValueKind == JsonValueKind.Number ? n.ToString() : (n.GetString() ?? string.Empty);
                }

                parts.Add(cls + ":" + id);
            }

            return string.Join("/", parts);
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 读存档玩家失败：" + ex.Message);
            return string.Empty;
        }
    }

    /// <summary>
    /// 「角色:netId/角色:netId」→「netId=昵称;netId=昵称」。
    /// 存档里只有 SteamID64，昵称要问 Steam 要。自己用 GetPersonaName，
    /// 别人用 GetFriendPersonaName（非好友会返回 [unknown]，那时就当没拿到）。
    /// </summary>
    public static string ResolveDisplayNames(string players)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(players))
            {
                return string.Empty;
            }

            ulong self = 0;
            try
            {
                self = SteamUser.GetSteamID().m_SteamID;
            }
            catch (Exception)
            {
                self = 0;
            }

            var list = new List<string>();
            foreach (string piece in players.Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries))
            {
                int sep = piece.LastIndexOf(':');
                if (sep < 0 || sep >= piece.Length - 1)
                {
                    continue;
                }

                string idText = piece.Substring(sep + 1).Trim();
                if (!ulong.TryParse(idText, out ulong id))
                {
                    continue;
                }

                string name = null;
                try
                {
                    name = self != 0 && id == self
                        ? SteamFriends.GetPersonaName()
                        : SteamFriends.GetFriendPersonaName(new CSteamID(id));
                }
                catch (Exception)
                {
                    name = null;
                }

                if (string.IsNullOrEmpty(name) || name == "[unknown]")
                {
                    continue;
                }

                list.Add(idText + "=" + name);
            }

            return string.Join(";", list);
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 取 Steam 昵称失败：" + ex.Message);
            return string.Empty;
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
