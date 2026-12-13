# Multiplayer S&L（多人局内 SL）

代码：空游　想法与需求：T0086

给《杀戮尖塔 2》多人局做「回档」：进房间时自动拍一张存档快照，局内随时一键把这一局退回到**最近一次进房间之前**。

## 装法

```
<游戏根>\mods\MultiplayerSl\
    MultiplayerSl.dll
    MultiplayerSl.json
```

## 用

1. 右上角齿轮 → 暂停菜单最下面一个按钮：**多人S&L**
2. 点它：登记「下次启动还原」→ 游戏自己保存并退出
3. 重新进游戏（**读档之前**），mod 会把快照盖回去
4. 主菜单点「继续」→ 就是点按钮那一刻的存档

## 它是怎么工作的

- 每次写出存档（进房间 / 战斗结束 / 保存并退出）都会把 `current_run.save` 和 `current_run_mp.save` 复制到 `saves\multiplayersl-snap\`，覆盖上一张
- 按下按钮时，在快照目录写一个 `restore.pending` 标记
- mod 初始化时（早于游戏读档）看到标记，就把快照盖回存档并删掉标记

实机日志：

```
[MultiplayerSl] 按钮被按下
[MultiplayerSl] 已登记「下次启动还原」
[MultiplayerSl] 启动时已把存档还原到快照，点「继续」就是那一刻
```

## 边界

- 只保留**最近一张**快照，没有多档历史（要选档用同仓库的 MultiplayerSlots）
- 游戏没有「重载当前局」的接口，所以必须走「保存并退出 → 重启」这一圈；这是能做到的最短路径
- 多人局里房主与客户端各自持本机存档，一起回滚需要房主操作、其他人重连（游戏联机本身的限制）

## 反编译确认过的接口

| 用途 | 接口 |
|---|---|
| 自动存档 | `RunSaveManager.SaveRun(AbstractRoom?)` |
| 写出存档（保存并退出走这个） | `RunSaveManager.SaveRun(SerializableRun, bool isMultiplayer)` |
| 暂停菜单 | `NPauseMenu._buttonContainer`、`OnSaveAndQuitButtonPressed` |

## 即时回档（参考 QuickRestart 的做法）

即时回档的接口顺序参考了 Steam 创意工坊的 **QuickRestart**（作者见其工坊页）：清理当前房间 → 读存档 → `RunState.FromSerializable` → `SetUpSavedSingleplayer` → `NGame.LoadRun`。代码是按这些游戏接口自己写的，没有复制它的源码。

- 单人局：按下「快速SL」→ 快照盖回存档 → 内存里重载这一局，**不退出游戏**（实机日志：清理当前房间 → 即时回档完成 → 回到火堆房间）
- 多人局：`SetUpSavedMultiplayer` 需要一个 `LoadRunLobby` 对象，还没接上，仍退回「保存并退出 + 下次启动还原」
