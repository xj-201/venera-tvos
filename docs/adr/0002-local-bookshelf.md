# ADR 0002：无账号收藏夹源的本地书架（UserDefaults 耐久镜像 + LAN 备份）

- 状态：Accepted（已按产品负责人要求修订文档边界）
- 日期：2026-12-25
- 分支：`favorites`
- 关联修改：`Sources/VeneraCore/Services/LocalBookshelfStore.swift`、`LocalBookshelfDurableStore.swift`、`Sources/VeneraCore/Models/LocalBookshelfBackup.swift`、`LANCompanionServer.swift`、`LANCompanionPageRenderer.swift`、`BookshelfViewModel.swift`、`ComicDetailViewModel.swift`
- 关联文档：`README.md`、`docs/ARCHITECTURE.md`、`docs/SOURCE_COMPATIBILITY.md`、`docs/TESTING.md`、`docs/LOCAL_BOOKSHELF_TEST_PLAN.md`

---

## 1. 背景

此前架构约束写的是「无跨源本地书架」：书架只展示各漫画源账号绑定的远程收藏夹。对于**没有声明 `ComicSource.favorites` 的源**（以及不愿/无法登录账号的场景），用户在详情页没有可用的收藏入口，也无法把漫画保存在书架里。

同时 tvOS 的存储约束是：

- 只有 `Library/Caches` 可写，但系统可能在存储紧张时清理；
- 全 app 仅 `UserDefaults` 有 500 KB 持久存储额度（`Library/Documents`、`Application Support` 不可写）；
- 之前评估过的 `NSUbiquitousKeyValueStore` 需要 iCloud entitlement 与 Apple ID 能力，且会在设备未登录 iCloud / 重签包缺少能力时静默失效。

## 2. 决策

1. **允许本地书架**：对「已启用且 `favorites == nil` 的源」，每个源在「本地书架」中占用一个文件夹；`favorites != nil` 的源保持原有远程账号书架行为不变。
   - 该能力是 app 层数据管理，不改变 `.js` 插件协议，也不新增离线漫画下载。
2. **两层持久化**：
   - 快路径：`Caches/VeneraTV/local_bookshelf.json`，保存完整 `Comic` 快照；
   - 耐久镜像：`UserDefaults` 中每个源一个 key（`venera.localBookshelf.v1.<sourceKey>`），**只保存 ID 列表**，预算 300 KB（留出 500 KB 总额度给其他偏好设置），超限拒绝新增/导入并提示。
3. **恢复与补水**：缓存被系统清理后从镜像恢复为占位条目（标题 = id、封面为空），再由源 `loadComicInfo` 渐进补水并写回缓存；双向 `updatedAt` 合并以较新一侧为准并自愈较旧一侧；损坏缓存有镜像则恢复，无镜像则抛 `persistenceError`。
4. **LAN 备份**：扫码页新增导出/导入卡片，`GET /api/local-bookshelf/export`、`POST /api/local-bookshelf/import`（合并/替换），沿用一次性 token 鉴权；备份只含 `version / exportedAt / folders{sourceKey, ids}`，不含标题/封面/标签/凭据。
5. **删除级联**：删除漫画源时清理其本地文件夹、`UserDefaults` 镜像 key 与 `FavoriteStatusStore` 标记。
6. **文档同步**：移除 README / ARCHITECTURE / SOURCE_COMPATIBILITY / MODIFICATION_PLAN / COORDINATION 中「禁止跨源本地书架」的限制；测试证据不再强制要求 CI，本地实际执行（命令 + 输出）与 CI 记录同等有效。

## 3. 备选方案与放弃原因

| 方案 | 放弃原因 |
|---|---|
| iCloud KVS（`NSUbiquitousKeyValueStore`） | 需要 iCloud entitlement / 签名能力与用户登录 iCloud，未满足时静默失效；且云端同步超出「本地防清理」需求 |
| CloudKit / iCloud Drive | 计入用户 iCloud 存储、需容器与 iCloud 能力，对几百字节 ID 来说过重 |
| 仅 `Caches` 文件 | 系统清理后收藏全部丢失，无法证明可靠性 |
| 仅 `UserDefaults` 存完整快照 | 500 KB 共享额度易触顶；只存 ID 并以源补水更省空间 |

## 4. 后果

- 正面：无 `favorites` 的源终于可在详情页收藏并从书架浏览；缓存清理后可恢复；可通过手机浏览器导出/导入 JSON 备份；不依赖 iCloud/签名能力。
- 代价：
  - 清理缓存后首次打开本地书架会有短暂的占位状态，补水需要逐个 `loadComicInfo`（进度受源可用性影响）；
  - `UserDefaults` 与其他偏好共享 500 KB，已用 300 KB 预算守卫，但仍需关注其他偏好增长；
  - 卸载 App 会清空 `UserDefaults`（本地数据丢失；需用户主动通过 LAN 导出备份）。
- 自动化覆盖：25 个相关用例（Store/持久化/并发 19、LAN 路由 5、渲染契约 1），全部为自动化；证据状态以实际执行记录为准（详见 `docs/LOCAL_BOOKSHELF_TEST_PLAN.md`）。
