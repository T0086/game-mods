# Multiplayer Save Slots（多人存档槽）

代码：空游　想法与需求：T0086

给《杀戮尖塔 2》多人局做多档存档：把当前这一局的多人存档按「槽」保存、列出、载入、删除。

> 功能面参考了 jadistanbelly 的 [MultiplayerSaveSlots](https://www.nexusmods.com/slaythespire2/mods/887)（v0.2.2）。
> 本 mod 是独立实现：只看了它的功能划分与命名思路，没有复制它的代码，也没有打包它的文件。
> 它在本作 0.111.1 上会崩（引用了已删除的 `LobbyPlayer` 类型），所以另写了一份。

## 装法

```
<游戏根>\mods\MultiplayerSlots\
    MultiplayerSlots.dll
    MultiplayerSlots.json
```

## 用

**主菜单 → 多人模式**，右侧多一张卡「多人存档槽」（和「创建 / 加入」同一套原生皮肤），点开是槽位面板：

| 按钮 | 作用 |
|---|---|
| 把当前局存成新槽 | 复制当前 `current_run_mp.save` 到 `saves\multiplayerslots\slot-<月日-时分秒>\` |
| 写回当前槽 | 把当前存档再写一次到「当前槽」（★ 标出来的那个） |
| 载入 | 把该槽的文件盖回 `current_run_mp.save`，原文件留一份 `.before-slot-load` 备份 |
| 删除 | 删掉整个槽目录 |

**槽里存了什么**：`current_run_mp.save` + `meta.json`（时间、幕数、人数、参与玩家 `netId:角色`、字节数、sha256）。

**自动入槽**：多人局每次写出存档（进房间 / 战斗结束 / 保存并退出）都会自动写进「当前槽」，槽名存在 `multiplayerslots\active.txt`。

## 已知限制

- **手动存槽时的幕数/人数可能是「未知」**：这时调用方手里没有 `SerializableRun`，只能从存档 JSON 里抠；抠不到就显示「第 ? 幕 / 人数未知」，不编数字。真实多人局的自动入槽走内存数据，是准的。
- **多人局内自动入槽这条路径还没在真实多人局里验过**（需要两个客户端）。
- 槽是「整份存档」级别的，没有做玩家名单的兼容性校验（原 mod 有 campaign 元数据修复，这里没做）。
- 按钮在**主菜单**，局内没有再放入口——按 T0086 的要求，槽位管理只在外面做。

## 反编译确认过的接口

| 用途 | 接口 |
|---|---|
| 存档目录 | `%APPDATA%\SlayTheSpire2\steam\<id>\{modded,vanilla}\profile*\saves` |
| 多人存档文件名 | `RunSaveManager.multiplayerRunSaveFileName` = `current_run_mp.save` |
| 写出存档 | `RunSaveManager.SaveRun(SerializableRun, bool isMultiplayer)` |
| 多人子菜单 | `NMultiplayerSubmenu`，按钮容器 `ButtonContainer`，子按钮 `NSubmenuButton`（`_title` / `_description` / `%Lock`） |
| 存档字段 | `SerializableRun.CurrentActIndex`、`.Players[].NetId`、`.Players[].CharacterId` |
