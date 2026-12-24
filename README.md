# Game Mods — 空游的游戏 mod 合集

> **代码与文档：空游**
> **想法与需求：T0086**

一个仓库放几个游戏的小 mod。每个游戏一个文件夹，每个 mod 一条 release。

| 游戏 | Mod | 最新版本 | 说明 |
|---|---|---|---|
| Slay the Spire 2 | [Map Route Helper](SlayTheSpire2/) | `SlayTheSpire2-MapRoute-v0.5.0` | 地图上按条件画出所有并列最优路线；顺带把商人删牌降到 25、商店两个特权 |
| Slay the Spire 2 | [Wish Roulette](SlayTheSpire2/src/WishRoulette/) | `SlayTheSpire2-WishRoulette-v1.0.1`（prerelease，多人未验） | 火堆许愿轮盘：选一张心愿牌、交钱/花血/扣血上限提概率，没中给安慰奖并攒愿力；三档牌池 |
| Monster Hunter Wilds | [Item Box Fill](MonsterHunterWilds/ItemBoxFill/) | `MonsterHunterWilds-ItemBoxFill-v1.0.0` | 把道具箱里的药品/弹药/调和原料补到上限；怪物素材不动 |
| Brotato | [Coop Plus](Brotato/CoopPlus/) | `Brotato-CoopPlus-v0.2.0` | 联机增强：修手柄选「机械化」、商品推荐给队友、库存物品赠送同步、箱子全队共享 |

## 下载哪个

按 tag 前缀认游戏，前缀是**游戏全名**：

```
SlayTheSpire2-...      → 杀戮尖塔 2
MonsterHunterWilds-... → 怪物猎人：荒野
Brotato-...            → Brotato
```

release 附件（zip）文件名与 tag 同名，解开就能装。每条 mod 线的「最新」由各自的 tag 维护，不靠 GitHub 那个全局 Latest 徽章——所以直接看 tag，别看徽章。

## 安装（各 mod 的细节看各自 README）

- **Slay the Spire 2**：解压到 `游戏目录\mods\<mod id>\`，用 Steam 启动，游戏里同意「装 mod 风险」提示。见 [说明](SlayTheSpire2/README.md#装给别人不需要他们编译不需要装别的东西)
- **Monster Hunter Wilds**：解压覆盖到游戏根目录（`reframework\autorun\` 下），需要先装 REFramework。见 [说明](MonsterHunterWilds/ItemBoxFill/README.md#安装)
- **Brotato**：把 zip 放进 Steam 工坊已订阅 mod 的目录（推荐 `steamapps\workshop\content\1942280\3741034628\coopplus.zip`），并停用 `Potato-BetterOnline.zip`；需要 `six666-BrotatoOnline`。见 [说明](Brotato/CoopPlus/README.md#安装)

## 目录

```
SlayTheSpire2/            C# mod（net9.0，Harmony 补丁游戏托管程序集）
  src/MapRoute/           算法 + 游戏侧接线
  test/MapRoute.Check/    穷举对照组
  build.ps1               编译 + 部署
MonsterHunterWilds/
  ItemBoxFill/            REFramework Lua 脚本
    reframework/autorun/MHWS_ItemBoxFill.lua
Brotato/
  CoopPlus/               Brotato ModLoader mod（GDScript）
    mods-unpacked/Brotato-CoopPlus/
      manifest.json / mod_main.gd / extensions/ / ui/ / global/
    build.py              打包成 dist/Brotato-CoopPlus-v<版本>.zip
    install.ps1           装到 Steam 工坊目录 / 停用旧版
```

## 约定

- 代码、文档署名 **空游**；想法与需求署名 **T0086**
- tag 规则：`<游戏全名><无空格>-<Mod名>-v<版本>`，例如 `MonsterHunterWilds-ItemBoxFill-v1.0.0`
- 附件命名与 tag 一致
- 只放我们自己写的代码与素材；别人的东西不搬进来
