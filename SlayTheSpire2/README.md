# 杀戮尖塔 2 的两个 mod

| mod | 在哪 | 做什么 | 状态 |
|---|---|---|---|
| MapRoute | `src/MapRoute/` | 地图上画所有并列最优路线 + 商人删牌便宜 | 已实机验证（v0.5.0） |
| Wish Roulette | `src/WishRoulette/` | 火堆许愿轮盘：心愿牌 + 投入提概率 + 安慰奖 + 愿力 | 单人全部实机验证（v1.1.0）；**多人未验** |
| Multiplayer Sl | `src/MultiplayerSl/` | 多人局内存档快照 + 暂停菜单「多人S&L」 | 快照与启动还原实机验证（v1.1.0）；**多人局内未验** |
| Multiplayer Slots | `src/MultiplayerSlots/` | 多人存档槽：存/列/载/删，入口在主菜单多人模式 | 存/列/载/删实机验证（v0.3.0）；**多人局自动入槽未验** |

下面这份是 MapRoute 的说明；WishRoulette 的在 [src/WishRoulette/README.md](src/WishRoulette/README.md)。

---

# MapRoute — 杀戮尖塔 2 的两件小工具

> **代码与文档：空游**
> **想法与需求：T0086**

一个 mod 两件事：

1. **地图路线**：按条件画出**所有并列最优的完整路线**（起点 → Boss）。条件可组合，按点击顺序分优先级——
   5 种房间（篝火 / 商店 / 精英 / 小怪 / 问号），每种可选「最多」或「最少」。
2. **商人删牌更便宜**：默认 **25 块、不涨价**（原版 75 起、每删一次 +25）。

## 目录

```
src\MapRoute\             mod 工程（net9.0，引用游戏目录里的 sts2.dll / GodotSharp.dll / 0Harmony.dll）
  Core\                   纯算法，不引用游戏 dll（可离线编译、离线测）
    MapGraph.cs           节点 / 图结构
    RouteFinder.cs        条件组合 + 字典序的两遍 DP；所有并列最优路线的边集合
    SyntheticMap.cs       照游戏规则造合成地图（自测用）
  Game\                   游戏侧接线
    ModEntry.cs           [ModInitializer] + Harmony 补丁 NMapScreen.SetMap
    GameMapAdapter.cs     ActMap → Core.MapGraph
    MapLogReporter.cs     网格快照 + 五种房间「最多」的结果写日志
    MapOverlay.cs         图例底下的按钮 + 线路高亮
  MapRoute.json           mod 清单（id 必须和文件夹、dll 同名）
test\MapRoute.Check\      对照组：穷举所有路径 vs DP，逐张图逐组条件比对
tools\render.py           读日志把地图画成 ASCII（核对用）
build.ps1                 编译 + 部署到游戏 mods 目录
```

## 编译 / 部署

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1
```

- 需要 .NET SDK 9 及以上。本机装在 `C:\Users\Administrator\.dotnet`（用户级，没进系统 PATH）
- 部署目标：`E:\SteamLibrary\steamapps\common\Slay the Spire 2\mods\MapRoute\`
- **游戏开着时 dll 被占用，复制会失败**：先退游戏再发版
- 游戏必须**从 Steam 启动**（`steam://rungameid/2868840`）；直接跑 exe 会报 `Steam failed to initialize / No appID found`
- 本机 NuGet 全局源是空的，工程根目录放了一份 `nuget.config` 指到 nuget.org

## 反编译确认的事实（2026-11-26，sts2.dll，ilspycmd 11.2）

- `MapPointType` = `Unassigned / Unknown / Shop / Treasure / RestSite / Monster / Elite / Boss / Ancient`
- `ActMap`：`Grid[col,row]`（protected），public 有 `GetColumnCount() / GetRowCount() / GetAllMapPoints() / GetPointsInRow(int) / GetPoint(col,row) / StartingMapPoint / BossMapPoint / SecondBossMapPoint`
  - 行 0 = 起点，行 `GetRowCount()-1` = 最后一排点，行 `GetRowCount()` = Boss；双 Boss 模式多一行
- `MapPoint`：`coord{col,row}`、`PointType`、`Children`（HashSet）、`parents`
- `StandardActMap` 生成规则：宽 7 列；7 条路径各从第 1 行随机列往上走，每步列变化 -1/0/+1，禁止交叉；最后一排全部 `RestSite`，倒数第 7 行 `Treasure`，第 1 行 `Monster`
- mod 加载：`ModManager` 扫 `游戏exe目录\mods`（递归）找 `*.json` 清单，然后加载同目录 **`<manifest.id>.dll`**
- `[ModInitializer("Initialize")]`：有它游戏就不自动 `PatchAll`，要自己 `new Harmony(id).PatchAll()`
- `RunManager.GenerateMap()` → `Hook.ModifyGeneratedMap/AfterMapGenerated` → `NMapScreen.SetMap(map, seed, clearDrawings)`
- `NMapScreen._paths`（private）：`Dictionary<(MapCoord,MapCoord), IReadOnlyList<TextureRect>>`，每条连接线是一组点状贴图；`GetLineEndpoint` 对 `NNormalMapPoint` 直接取 `Position`
- 日志：`%APPDATA%\SlayTheSpire2\logs\godot.log`（当前）+ 带时间戳的历史

## 算法

筛选条件 = `统计哪种房间 × 最多/最少`，5 种房间：篝火(RestSite) / 商店 / 精英 / 小怪(Monster) / 问号(Unknown)。

- 每个条件的贡献都是**可加的计数**（最少就是计数取负，统一成「越大越好」）
- 多个条件之间是**字典序**：`Active` 列表里先点的优先，后面的只在前面打平时才起作用
- 商店统计的是**末段商店**（行号 ≥ 总行数 2/3），也就是「后置商店」

为什么全用计数：字典序要求「加上同一份后缀后，前者的优势不被抹平」。计数是可加的半格，满足；而「取最大值」那类指标（比如原来的「最晚商店行号」）会饱和，一饱和就由后面的分量决定，两遍 DP 会把真正最优的前缀剪掉，导致漏边（16 行图 seed=102 现形）。所以 v0.3 把商店也改成了计数。

### 「所有并列最优路线」怎么求

两遍 DP：
- `down[n]` = 从 n 走到终点能拿的最好分（分量向量）
- `up[n]` = 从起点走到 n 能拿的最好分
- 边 (u→v) 在某条最优路线上 ⟺ `up[u] + down[v] == 全局最优`（逐分量相加比较）

得到的是一组**边**而不是路线列表：并列最优可能几十条，按边去重后重叠段只画一次。代表性路线直接沿这些边走，所以日志和画出来的线不会互相矛盾。

## UI

图例底下两块（挂在 `%MapLegend` 里，所以只在地图界面出现，收起图例时一起隐藏）：

- 上排「最多」：篝火 / 商店 / 精英 / 小怪 / 问号
- 下排「最少」：商店 / 精英 / 小怪 / 问号（**没有最少篝火**——最后一排全是篝火，任何路线篝火数都 ≥1，「最少篝火」等于把整张图都选出来）
- 同一时刻一种房间只能选一个方向；按钮左上角的数字是**优先级序号**（先点的优先）
- 没选任何条件时不画线

线色：

| 条件 | 颜色 |
|---|---|
| 篝火 | 红 `#FF4040` |
| 商店 | 绿 `#4DFF6B` |
| 精英 | 紫 `#BF59FF` |
| 小怪 | 蓝 `#4DA6FF` |
| 问号 | 青 `#40E0D0` |
| 多条件合并 | 金 `#FFD84D` |

实现：**不自己画线**，反射读 `NMapScreen._paths`，把命中边的贴图 `Modulate` 改成路线色；第一次改之前记下原色，关掉时还原，所以走过/没走过的灰白状态不会丢。

按钮和底板都用游戏自己的资源：底板是 `map_legend.tres` 套 `StyleBoxTexture`（和图例同一张羊皮纸），图标是 `map_{rest,shop,elite,monster,unknown}.tres`。不用文字标题（避开中文字体不确定的风险），只有序号是数字。

## 装给别人（不需要他们编译、不需要装别的东西）

1. **完全退出游戏**（mod 的 dll 在游戏开着时是锁住的）
2. 从 [Releases](https://github.com/T0086/game-mods/releases) 下载最新那条 `SlayTheSpire2-MapRoute-vX.Y.Z.zip`，解压得到 `MapRoute.dll` 和 `MapRoute.json`
3. Steam 库 → 右键游戏 → 管理 → 浏览本地文件，进 `mods\`，新建文件夹 `MapRoute`，把这两个文件放进去：
   ```
   Steam\steamapps\common\Slay the Spire 2\mods\MapRoute\
       MapRoute.dll
       MapRoute.json
   ```
4. **从 Steam 启动游戏**（直接双击 exe 会报 `No appID found`）
5. 第一次用 mod 的人会看到「装 mod 有风险」的确认界面，**必须同意**，并在 mod 列表里确认 MapRoute 是勾上的——没同意的话游戏会跳过所有 mod

不需要装 BaseLib、也不需要装 Harmony：游戏自己带 `0Harmony.dll`，本 mod 只依赖它和游戏本体。

验证装上了的三个地方：

- 地图界面图例下方出现两排筛选按钮
- 商店：删牌价格变成 25
- `%APPDATA%\SlayTheSpire2\logs\godot.log` 里有 `[MapRoute] 已加载 v…`

配置（可选）：第一次启动会生成 `%APPDATA%\SlayTheSpire2\maproute.cfg`，改完重开游戏生效。

⚠ 这个 dll 是照 2026-11-17 那版 `sts2.dll` 编的。游戏大版本更新后如果失效，需要重新编译（见下面的「编译 / 部署」）。

## 商人删牌更便宜

反编译拿到的定价逻辑（`MegaCrit.Sts2.Core.Entities.Merchant.MerchantCardRemovalEntry`）：

```csharp
private static int BaseCost      => 升华「通胀」? 100 : 75;
public  static int PriceIncrease => 升华「通胀」? 50  : 25;
public override void CalcCost()  => _cost = BaseCost + PriceIncrease * 玩家已删次数;
```

界面只读 `MerchantEntry.Cost`（= `_cost`，商场里还会过一遍 `Hook.ModifyMerchantPrice`），
悬停说明里「每次涨价 X」读的是 `PriceIncrease`。所以只要给这两个属性的 getter 挂 postfix 改返回值，
价格和说明文字就一起变，`CalcCost` 不用碰。删牌条目是构造时定价，补丁在 mod 初始化（任何一局开始前）装好，不会漏第一次。

配置：`%APPDATA%\SlayTheSpire2\maproute.cfg`（第一次启动自动生成；旧版独立 mod 的 `cheap_purge.cfg` 会被读进来然后迁到新文件）

```
base_cost=25
price_increase=0
```

自检：加载日志里会打印「PriceIncrease 读回 X」。原版这个值只会是 25 或 50，读到 0 就说明 getter 补丁生效了。

## 商店的两个特权（v0.5）

**每局一次「倾家荡产」**：钱不够也能点买不起的商品，代价是身上所有钱被清空（不是扣原价）。

- 实现只需要让「买得起」的判断放行：`MerchantEntry.EnoughGold` 的 getter 挂 postfix，return 真。
  购买流程开头是 `if (!EnoughGold && !ignoreCost) 失败`，放行之后才能走到扣钱那一步。
- 真正的扣钱在 `PlayerCmd.LoseGold` 里，内部就是 `player.Gold = max(0, Gold - amount)`——本来就夹到 0，
  所以「钱不够」自动变成「交光所有钱」，不用手算。
- 「每局一次」的标记放在 `LoseGold` 的前缀：这次要扣的比身上多 = 用了特权。这样完全不用碰
  `OnTryPurchaseWrapper` / `OnTryPurchase` 那些 async 方法（Harmony 改 async 方法很脆）。
- 副作用：特权还在时，所有商品都会显示成买得起（价格数字会变奶油色）。

**底部「最贵 125」按钮**：用固定价买下店里最贵的现货（原价必须高于 125 才给买）。

- 挂在 `NMerchantInventory.Initialize` 的 postfix，按钮自己定位在屏幕底部中间。
- 买法：`OnTryPurchaseWrapper(inventory, ignoreCost: true)` 免费买下，然后手动补一次 `LoseGold(125)`。
- 按钮上会给一句结果（「钱不够 125」「最贵才 90」「已买 150」），两秒后恢复。
- 价格在 `maproute.cfg` 的 `flat_price` 里改。

## 离线自测

```powershell
dotnet run --project test\MapRoute.Check -- 200 10    # 200 张图 × 10 组条件（含最少、含字典序组合），全部穷举比对
dotnet run --project test\MapRoute.Check -- 150 16    # 16 行点（真实行数），路径多到穷举会截断，截断的图只验路径合法
```

对照组验三件事：①DP 的最优分与穷举一致；②「所有并列最优路线」的**边集合**与穷举一致（多一条少一条都算错）；③代表性路线合法且分数自洽。

两个被对照组抓出来的 bug：

1. 单位元错：最大式指标初值给 `(0,0)`，会把「没有商店」算成「最晚商店在第 0 行」。
2. 非单调组合：`max` 主指标 + `sum` 次指标在字典序下不单调，两遍 DP 会漏边。v0.3 起全部改成可加计数。

还有一个「假失败」要注意：穷举被 40 万条上限截断时，不能拿截断结果比最优性，否则看起来像 DP 算错了。

## 状态（2026-12-04，v0.4.0）

- [x] .NET SDK、反编译、mod 加载链路
- [x] 路线算法：条件组合 + 字典序；200 张图 × 10 组条件，边集合与穷举逐条一致
- [x] 实机：v0.2 三按钮版本 T0086 截图确认可用
- [x] 商人删牌：v0.1 独立 mod 已在游戏里加载并确认 `PriceIncrease` 读回 0
- [x] **两件并进一个 mod（v0.4.0）**，独立版 CheapPurge 已从 mods 目录移除（否则两个 mod 会同时给同一对 getter 挂 postfix）
- [ ] 待确认：合并版在地图界面和商店里都正常
- [ ] 待议：铺得太满时可以加档位（只画一条 / 画全部）；「最少篝火」要的话改成「除最后一排外最少」
