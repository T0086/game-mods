# Wish Roulette（杀戮尖塔 2 · 火堆许愿轮盘）

> **代码与文档：空游**
> **想法与需求：KJ**

火堆上多一个「许愿」入口：选一张心愿牌，交钱 / 花血 / 扣血上限去提高中奖率；
中了当场给一条只有这张牌的奖励，没中就吃安慰奖、并累积愿力。

多人局里每人各算各的（心愿、愿力、投入都是本地的），不共享。

## 现在的状态

`v0.6.3`，**单人核心链路已实机跑通，多人未验**。

实机确认（2026-12-12，v0.5.1 / v0.6.1，单人）：

| 环节 | 证据 |
|---|---|
| 启动加载 | `已加载 v0.6.1：补丁 5 个成功 / 0 个失败` |
| 火堆入口 | 日志 `按钮图标用 CARD.JACKPOT（大奖）的立绘`、`许愿按钮 rect=1221.5,231.4 170x210` |
| 面板与选牌 | 日志 `心愿改成 CARD.DOMINATE`；面板显示「心愿：主宰」，两列牌表带稀有度标签 |
| 抽一次（没中） | 日志 `没中（15%）→ 下次半价，愿力 10，发安慰牌` |
| 当场奖励 | 游戏原生「搜刮! · 将一张牌添加到你的牌组」界面，可跳过 |
| 层级处理 | 奖励界面弹出时自己的面板与按钮自动收起，跳过关闭后恢复 |
| 状态落盘 | 存档目录下生成 `wishroulette.state`，内容 `1|CARD.PERFECTED_STRIKE|10|1|0|0`（netId、心愿、愿力、半价、无色、其他角色） |
| SL 文件往返 | 启动时按标记把快照盖回存档，前后哈希一致、标记被删除 |

未验：投钱/付血/扣上限的实际扣减与概率联动（本轮误点成抽奖，该火堆已用掉）、抽中路径、多人局、读档后心愿是否恢复。

- [x] 火堆入口按钮 + 选心愿牌（当前角色卡池，按名字排序）
- [x] 投钱（+10%/份，最多 4 份，半价时 25 否则 50）、付血（10% 最大生命，+15%）、扣血上限（-3，+25%）
- [x] 基础 15%，封顶 85%
- [x] 中了：`RewardsCmd.OfferCustom` 立刻弹一条该牌的奖励（原版奖励不动）
- [x] 没中：卡池随机牌（按稀有度权重，可跳过）+ 半价 / 回血 5% 随机一个 + 愿力 +10
- [x] 心愿状态落盘：存档目录旁的 `wishroulette.state`，进火堆读回
- [x] SL 第一层：每场战斗前自动拍存档快照；F8 手动拍、F9 盖回去（见下）
- [x] 火堆入口按钮：实机能显示、能点开面板（v0.5.1 实机确认）；样式/位置在 v0.5.5 收尾
- [ ] 多人房验证（奖励是各端本地生成的，同步只同步「谁拿了什么」，所以要求全员同版本）
- [ ] 「一按就回到战斗前」的自动重载（现在只换文件，要手动回主菜单继续）
- [x] 跨角色 / 无色牌扩池：无色 100 金、其他角色 150 金，每局各解锁一次（已编译，未实机）
- [ ] 轮盘动画（现在是文字面板）

## 数值

| 项 | 值 |
|---|---|
| 基础中奖率 | 15% |
| 上限 | 85% |
| 投钱 | +10% / 份，最多 4 份 |
| 投钱单价 | 50 金（半价 25） |
| 付血 | 当前最大生命 10%，+15% |
| 扣血上限 | -3 点，+25% |
| 没中愿力 | +10%（最多 70%） |
| 安慰奖 | 卡池随机牌（可跳过）+ 半价 / 回血 5% 随机 |
| 无色牌解锁 | 100 金 / 局 |
| 其他角色解锁 | 150 金 / 局 |

这些都在 `Core/WishMath.cs` 里，纯逻辑、不引用游戏 dll，配了离线测试：

```powershell
dotnet run --project test\WishRoulette.Check
```

（概率边界、愿力累积、半价、命中分布 2 万次抽样、安慰奖可达性）

## 多人局内 SL（存档快照）

做法在文件层，不碰游戏的同步：

- 每场战斗开始前自动把 `current_run.save` / `current_run_mp.save` 复制到 `saves\wishroulette-snap\`
- **F8** 手动拍一张，**F9** 把最近那张盖回存档
- 盖回去之后内存不会自己倒带：**回主菜单点「继续」才读得到**；多人房需要房主重开、大家读同一份

**为什么不做「一键回到战斗前」**：游戏没有暴露「重载当前局」的接口，能调的 `RunManager.Abandon()` 会把这一局标记成放弃、存档直接废掉。所以第一版是「快照 + 手动继续」，自动重载要另找路子。

## 编译 / 部署

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build-wish.ps1
```

- 游戏开着时 dll 被占用，先退游戏
- 部署目标：`E:\SteamLibrary\steamapps\common\Slay the Spire 2\mods\WishRoulette\`
- 需要 .NET SDK 9+（本机在 `C:\Users\Administrator\.dotnet`，用户级）

## 反编译确认的接口（sts2.dll，游戏 v0.111.1）

| 用途 | 接口 |
|---|---|
| 本地玩家 | `LocalContext.GetMe(IRunState)`（`NetId` 由游戏维护） |
| 角色卡池 | `Player.Character.CardPool.AllCards`（`card.Title` 已是本地化后的 string） |
| 火堆 UI 节点 | `NRestSiteRoom`：`%ChoicesContainer` / `%ChoicesScreen` / `%ProceedButton` |
| 追加奖励 | `new CardReward(cards, CardCreationSource.Other, player, CardCreationOptions.ForRoom(player, RoomType.Monster))` |
| 当场发奖励 | `RewardsCmd.OfferCustom(player, List<Reward>)`（走游戏的同步与跳过逻辑） |
| 随机安慰牌 | `CardFactory.CreateForReward(player, 1, options)`（稀有度权重由游戏决定） |
| 扣钱 | `PlayerCmd.LoseGold(amount, player, GoldLossType.Spent)` |
| 改血 | `CreatureCmd.SetCurrentHp(creature, amount)`；血上限没公开 setter，暂用反射改 `_maxHp` |

## 边界

- 只改本地玩家的许愿与奖励，不碰别人的局内状态
- 多人下奖励内容各端本地生成，所以**必须全员装同一个版本**；不同版本会分叉
- 血上限那一项用的是反射写字段，绕过游戏的变更事件——单机能用，多人还没验
