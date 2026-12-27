# Coop Plus — Brotato 联机增强

> **代码与文档：空游**
> **想法与需求：T0086**

基于 **Potato-BetterOnline 0.4.8** 的源码改写的 Brotato 联机增强 mod，给相互认识的朋友一起玩。
依赖：**six666-BrotatoOnline**（Steam 工坊 id `3741034628`），必须保持启用。
**不要**同时启用 Potato-BetterOnline（工坊 id `3801438069`），两套扩展会互相覆盖。

## 做什么

1. **修复手柄选不到「机械化」按钮**
   - 原因：BetterOnline 的 `coop_item_popup.gd` 重新串焦点链时只串了
     `combine / discard / 发送按钮 / cancel`，漏掉了 `UpgradeButton`
     （物品弹窗里显示「机械化（-1）」的那一栏），手柄往下/往上都会在旧按钮间打转。
   - 改法：把 `_upgrade_button` 加回焦点链，只在「可见、未禁用、可聚焦」时加入。
2. **修复商店空槽位卡方向键**
   - 买到中间某一格的物品后，那一格按钮被设为不可聚焦；原来的焦点顺序会撞上这个空格，
     手柄按方向键下不去。现在按当前可买的卡片重新串上/下焦点链，跳过空格，
     最上面接 Reroll，最下面接物品栏第一格（没有就接 Go）。
3. **手柄也能推荐商品**
   - 原来按 `T` 推荐；现在商品弹窗里的「推荐给队友」按钮也能被手柄焦点选中，
     按确认键打开队友选择框。T 键/鼠标照旧可用。
4. **商品推荐 / 物品赠送 / 材料同步**（照抄自 BetterOnline）
   - 商品推荐：聚焦未购买商品后按 T 或手柄确认，选择队友，由对方付钱并获得物品。
   - 物品赠送：在自己库存的物品/武器弹窗里选择「发送给 P#」，房主权威校验并同步给全队。
   - 飘落材料回收同步、队友定位箭头、二阶属性修复、联机底层热修复。
   - 全场景鼠标操作。
5. **箱子全队共享**
   - 任意玩家捡到普通/传奇物品箱时，主机按各玩家队列里同款箱子的数量补齐，
     谁少了就把同一个箱子补进谁的待处理队列（拾取者本人也算），
     大家各自开自己那份；走 BrotatoOnline 的主机权威队列快照同步。
   - 可在 ModOptions 的 `ENABLE_CRATE_FOR_ALL` 关掉。
6. **视角远近调节（仅本机）**
   - 战斗中鼠标滚轮上下，或手柄右摇杆上下，调节镜头远近（`0.75x`–`1.75x`）。
   - 默认 `1.0x` 是原版视角；滚轮/摇杆向上 = 更近，向下 = 更远。
   - 保留原版自动跟随/自动缩放，用户倍率叠在自动缩放之上；同一次游戏内切波不重置。
   - 开启「手动瞄准」时右摇杆用于瞄准，不参与缩放；鼠标滚轮仍可用。
   - 可在 ModOptions 的 `ENABLE_CAMERA_ZOOM` 关掉。
7. **固定视角大小（仅本机）**
   - 开启 `ENABLE_FIXED_CAMERA_ZOOM` 后为**硬锁高度**：每帧在 `_process_internal` /
     `_physics_process` / `_adjust_zoom` 里强制 `zoom` 为锁定值并跳过原版缩放调整，
     所以队友远近、死亡、存活人数变化都不会改变镜头高度。
   - 锁定值来自 ModOptions 滑块 **「固定视角缩放比例（仅本机）」**
     (`FIXED_CAMERA_ZOOM_SCALE`，`0.75x`–`1.75x`，步长 `0.05`，默认 `1.0x`)；
     调整后立即生效，鼠标滚轮/右摇杆仍可现场临时调整（不写回设置默认值）。
   - 默认关闭（保持原版自动缩放）；设置保存到 `user://coop_plus/settings.json`。
   - **锁定镜头到自己角色**：单独开关 `ENABLE_SELF_CAMERA_LOCK`（中文标签
     「锁定镜头到自己角色（仅本机）」）。开启后 `_get_alive_targets()` 只返回本机
     玩家自己的角色（按 `brotato_online_api.get_local_player_indices()` 取本机所有
     槽位，支持多副机 P1/P2/P3 各自锁自己的角色；本地多玩家则只跟本机那几名玩家），
     远程队友移动、死亡不再拖动或重新居中镜头。本机角色都死亡/找不到时回退原版
     观战视角。可与固定视角大小同时开。
8. **回合结束自动吸纳变异罐子与机械芯片**
   - 在 `clean_up_room()` 开头、原版清理房间之前处理地上剩下的 **变异罐子**
     （`mutation_consumable_fruit`）和 **机械芯片**（`meca_parts_consumable`）。
     注意：不能在 `_on_EndWaveTimer_timeout` 才做——那时 `clean_up_room` 已经跑完，
     地上的拾取物早被吸引/清掉了（v0.3.5 因此没有生效）。
   - 客户端不重复执行，统一接收主机的 `dlc_pickups` 记录。
   - 分配按原版拾取资格（对照 l4l-MoreThanEnoughPickup 的 `pickup_rules.gd`）：
     - `RunData.can_pick_up_consumable(data, player)` 必须通过；
     - 机械芯片：`is_meca_only`，或非 `is_mutant_only` 且 `stat_evolution > 0`；
     - 变异罐子：`is_mutant_only`，或非 `is_meca_only` 且 `stat_evolution < 0`；
     - 双修且 `stat_evolution != 0` 的玩家两种都能拿；未定（进化值 0）两种都不能拿。
   - 每个**符合资格的存活玩家**各得一份（同方向时都加一个；方向不同时只给对应方向
     的人；一个符合资格的都没有就留在地上不动）。
   - **不处理**机械/变异进化果实（`meca_consumable_fruit` / `mutant_consumable_fruit`，
     即加减 `stat_evolution` 的那种）：不自动吸，保持原版走上去捡。
   - 默认开启，可在 ModOptions 的 `ENABLE_SPECIAL_AUTO_COLLECT` 关掉。
   - **游戏中直接拾取也全队共享（v0.3.17）**：任意玩家在波次中直接捡起
     `mutation_consumable_fruit`（罐子）或 `meca_parts_consumable`（芯片）时，
     房主在权威侧按同一套原版方向资格（`_cp_player_eligible`）给其他存活队友
     各发一份，和箱子共享同逻辑；额外记录走 `dlc_pickups` 并带 host-cleaning
     标记，保证客户端自己槽位也会应用远程奖励。开关
     `ENABLE_SPECIAL_PICKUP_SHARE`（中文标签「直接拾取变异罐子/机械芯片全队共享（需全房一致）」），
     默认开启。旧的 v0.3.16 及以前只实现了回合结束自动吸纳，波次中手动捡不共享。
     **去重（v0.3.18）**：直接共享与回合结束自动吸纳共用 `_bo_received[玩家:id]`
     去重键；自动吸纳额外跳过 `_bo_removed` 里已处理的 id；共享补发前也检查
     `_bo_received`，避免波末竞态/延迟记录导致同一玩家拿两次。
9. **联机伤害统计与本人属性**（复刻自 `local-QuietDamageMeter`「土豆战况」0.3.6，脚本已适配进 CoopPlus）
   - 房主统计全队伤害（波均 DPS / 本波 / 本局 / 暂停来源明细），通过
     `Brotato-CoopPlus` 的 `damage_state_v1` 路由同步给客机；客机只显示房主快照。
   - **本人属性面板**：按本机槽位读取实时属性；本地多玩家显示各自属性。
     开关 `ENABLE_PLAYER_ATTRIBUTES`（中文标签「本人属性面板（仅本机）」），默认开启。
     v0.3.15 起左侧列表用 **原版「属性」面板的 19 行顺序和小图标**，但只显示
     「图标 + 数值」不附带属性名称文字；顺序：目前等级、进化、诅咒、最大生命值、
     生命再生、%生命窃取、%伤害、近战伤害、远程伤害、元素伤害、%攻击速度、%暴击率、
     工程学、范围、护甲、%闪避、%速度、幸运、收获；百分比属性数值带 `%`，
     正值绿/负值红/0 白（诅咒 0 紫）；**进化值单独着色**：负数（变异）绿 `#6abe30`，
     正数（科技）蓝 `#5b6ee1`，0 白。
   - **伤害测算面板**：战斗中显示全队伤害表，暂停时可看来源明细；商店自动隐藏。
     开关 `ENABLE_DAMAGE_METER`（中文标签「伤害测算面板（仅本机，可拖动）」），默认开启。
     面板可用**鼠标左键拖动**，位置保存到 `user://coop_plus/damage_meter.json`，下次启动记住。
   - 独立版 `QuietDamageMeter` 与 CoopPlus 同时开会重复显示，启用 CoopPlus 后应停用它。
   - **安全校验（v0.3.11）**：`attributes.sample` 调 `Utils.get_stat` 前先检查
     `RunData.players_data[slot]` 是否存在；选择界面/场景切换或本机槽位数据还没装好时
     直接跳过该槽位（面板显示等待），避免引擎在 `_VariantCall::FuncData::call`
     （偏移 `0x16f8192`）空指针崩溃。
10. **队友标记遮挡修复**
   - 玩家头顶的 P1/P2… 定位徽标画在 CanvasLayer 60；战后升级/属性选择、
     物品箱、结算、暂停、商店等面板在默认 CanvasLayer 上，之前会被徽标「穿透」。
     现在 `player_marker_overlay.gd` 只要检测到这些面板可见，或联机阶段不是
     `battle`，就隐藏标记并清空画布。
11. **队友血量/经验三档显示（仅本机）**
   - ModOptions 下拉项 `COOP_TEAMMATE_HUD_MODE`，默认「全显示」：
     1. **全显示**：原版四角 `LifeContainerP1..P4`；
     2. **缩小四角**：把远程队友的角落 HUD 缩到 68%（自己的不动）；
     3. **只在队友头上**：隐藏远程队友四角 HUD（自己的不动），在队友头顶
        P# 标记上方画等级 `Lv.X` 和血条（按本机槽位识别远程队友，支持多副机）。
   - 头顶血条从 Player 的 `current_stats/max_stats.health` 读取，等级从
     `RunData.players_data[index].current_level` 读取；即使关闭 `ENABLE_PLAYER_MARKERS`
     （P# 标记层），第三档仍会画头顶血条。
12. **变异/科技路线锁拦截（联机）**
   - `main_auto_pickup.gd` 在 `on_consumable_picked_up` 最外层校验进化果实：
     `meca_only` 角色只许科技果、`mutant_only` 只许变异果；普通角色
     |evolution| > 2 时按正负号锁路线（-3 以下只许变异果，+3 以上只许科技果）；
     双修两种都可。发现反方向果实时直接拦下，不扣/不应用奖励，果实留在地上。
   - 背景：联机时进化果可能按「击杀者」的路线掉落，其他玩家捡起时未必被原版锁拦住；
     肿瘤（`item_tumor`）只在异变复制效果时生成，不随进化值 -8 自动给，所以「-8 没肿瘤」
     本身不是丢物品。

ModOptions 开关：`ENABLE_ITEM_GIFT`、`ENABLE_SHOP_OFFER`、`ENABLE_MATERIAL_RECOVERY_SYNC`、
`ENABLE_CRATE_FOR_ALL`、`ENABLE_PLAYER_MARKERS`、`ENABLE_MOUSE_CONTROL`、
`ENABLE_CAMERA_ZOOM`、`ENABLE_FIXED_CAMERA_ZOOM`、`FIXED_CAMERA_ZOOM_SCALE`、`ENABLE_SELF_CAMERA_LOCK`、`ENABLE_SPECIAL_AUTO_COLLECT`、
`ENABLE_DAMAGE_METER`、`ENABLE_PLAYER_ATTRIBUTES`、`COOP_TEAMMATE_HUD_MODE`、`ENABLE_SPECIAL_PICKUP_SHARE`、`ENABLE_LINKED_STATS_FIX`、`ENABLE_UPSTREAM_HOTFIXES`、`VERBOSE_LOG`。

## 安装

ModLoader 在工坊模式下只读 Steam 已订阅 mod 目录里的 zip，放在 `Brotato/mods`
或新建的工坊目录都不会被加载。把 release 附件 `Brotato-CoopPlus-v0.3.19.zip`
放进任意一个已订阅工坊 mod 的目录即可，推荐放进联机本体目录：

```
<SteamLibrary>\steamapps\workshop\content\1942280\3741034628\Brotato-CoopPlus-v0.3.19.zip
```

zip 文件名带版本号便于查看；ModLoader 按 zip 内 manifest 的 mod id 识别，文件名可以改。
升级前先删掉该目录里旧的 `coopplus*.zip` / `Brotato-CoopPlus-v*.zip`，只保留一个版本
（`install.ps1` 会自动清理旧包）。

然后停用 BetterOnline：把

```
<SteamLibrary>\steamapps\workshop\content\1942280\3801438069\Potato-BetterOnline.zip
```

改名成 `Potato-BetterOnline.zip.disabled`（或直接取消订阅该工坊 mod）。
**不能让它以 `.zip` 存在**。

也可以运行 `install.ps1`：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -BrotatoDir "E:\SteamLibrary\steamapps\common\Brotato"
```

所有人要用同一版 zip（网络协议 `MOD_ID` 是 `Brotato-CoopPlus`）。

## 操作

- 推荐商品：手柄把焦点移到商品弹窗的「推荐给队友（T / 确认）」按钮按确认；或键盘按 T。
  选择队友后，对方会收到确认框，他点接受才会扣他自己的材料并把物品给他。
- 赠送库存物品：聚焦自己物品栏里的道具/武器，弹窗里选「发送给 P#」。
- 机械化：聚焦自己的武器，弹窗焦点链包含「机械化（-1）」按钮。
- 视角远近：战斗中鼠标滚轮上下，或手柄右摇杆上下；向上更近、向下更远（`0.75x`–`1.75x`）。
- 固定视角大小：ModOptions 打开 `ENABLE_FIXED_CAMERA_ZOOM`（中文标签「固定视角大小（仅本机）」），硬锁镜头高度；同一页面的「固定视角缩放比例（仅本机）」滑块 (`FIXED_CAMERA_ZOOM_SCALE`) 调 0.75x–1.75x 默认缩放。
- 锁定镜头到自己角色：单独开关 `ENABLE_SELF_CAMERA_LOCK`（中文标签「锁定镜头到自己角色（仅本机）」），按本机 local indices 过滤，支持多副机各锁自己的槽位、本地多玩家只跟本机玩家；远程队友移动/死亡不会拖动镜头。
- 回合结束自动吸纳：默认开启；在 `clean_up_room()` 清理前只处理剩余的变异罐子和机械芯片，按原版拾取资格给每个符合资格的存活玩家各一份（同方向都加、不同方向只给对应方向，未定/双修按原版规则判定）；进化果实不自动吸。开关为 `ENABLE_SPECIAL_AUTO_COLLECT`（中文标签「回合结束自动吸纳变异罐子与机械芯片（需全房一致）」）。
- 伤害测算面板 / 本人属性面板：ModOptions 同页开关 `ENABLE_DAMAGE_METER` / `ENABLE_PLAYER_ATTRIBUTES`；伤害面板用鼠标左键按住拖动，松手保存位置。

## 目录 / 构建

```
mods-unpacked/Brotato-CoopPlus/   mod 本体（ModLoader 的 mods-unpacked 结构）
  manifest.json                   name=CoopPlus, namespace=Brotato
  mod_main.gd                     注册扩展 / 节点 / 翻译
  extensions/coop_item_popup.gd   焦点链修复 + 推荐按钮可聚焦 + 物品赠送按钮
  extensions/main_box_share.gd    箱子全队共享
  extensions/coop_shop.gd         推荐/赠送连线 + 鼠标路由 + 空槽位焦点链
  extensions/my_camera_zoom.gd    鼠标滚轮/右摇杆调节视角远近
  extensions/main_auto_pickup.gd  波末自动吸纳变异罐子、机械芯片（clean_up_room 前）
  scripts/damage/                 复刻土豆战况：tracker / ledger / overlay / attributes（带开关与拖动记忆）
  extensions/run_data.gd          赠送/推荐的状态与房主校验
  extensions/{session_manager,menu_sync_manager,battle_replica_manager}.gd  上游热修复
  global/send_it_service.gd       赠送/推荐的网络协议
  global/bo_settings.gd           设置持久化
  ui/                             弹窗、toast、鼠标层
  translations/                   原文翻译文本
build.py                          打包成 dist/Brotato-CoopPlus-v0.3.19.zip
install.ps1                       安装到本机/朋友的工坊目录
```

```powershell
python build.py
```

会读取 `manifest.json` 的版本号，生成 `dist/Brotato-CoopPlus-v<版本>.zip`
（zip 内根为 `mods-unpacked/Brotato-CoopPlus/`）。

## 验证记录

- 本机启动加载：`modloader.log` 出现 `Brotato-CoopPlus loaded`、`CoopPlus ready`，无脚本报错。
- 手柄焦点链、双人联机里的推荐/赠送/箱子共享流程需要在联机对局里实机确认。
