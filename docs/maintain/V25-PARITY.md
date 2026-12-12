# v2.5 → v3.9.63 功能对照清单

基准：酷安 v2.5 原版（`去广告v2.5.zip`，46 个功能点）。
本清单逐项核对，标出「保留 / 增强 / 新增 / 已补回 / 无」。

## 一、脚本命令

| 脚本 | v2.5 | v3.9.63 | 结论 |
|---|---|---|---|
| adblock.sh | 14 个命令 | 38 个 | 仅 `probe` 曾丢失，**本版已补回** |
| guard.sh | daemon/ensure/log/status | 相同 | 保留 |
| learn.sh | 含 learnall/scanone/unlearnall | 曾缺 3 个 | `learnall`/`unlearnall` **本版已补回**；`scanone` 原 UI 未使用，未补 |
| skip.sh | apply/find/log/pkg/routine/status/stop | 相同 + daemon | 保留并增强 |
| stats.sh | daemon/days/harvest/reset/skipadd/skipdays/status | 相同 | 保留 |

## 二、界面功能入口

| v2.5 功能 | 状态 |
|---|---|
| 拦截统计（累计/今日/7天柱状图） | 保留，另修历史被清空的 bug |
| 快捷预设（国内/强力/按品牌/恢复默认） | 保留，改为 轻量/均衡/强力/按品牌 **+ 恢复默认（本版补回）** |
| 规则来源 | 保留，源从 14 → 28，默认启用与镜像顺序沿用 XGuard |
| 下载线路测速（记住最快） | **曾丢失，本版已补回**（`probe` + `good_first`） |
| 测试域名 | 保留 |
| 应用广告监控 | 保留；**批量拦截高置信 / 批量拦截全部 / 撤销全部学习（本版补回）** |
| 开屏广告自动跳过 | 保留（另加 daemon） |
| 排除的应用 | 保留 |
| 白名单 / 自定义黑名单 | 保留 |
| 强制拦截（只让位手动白名单） | 保留 |

## 三、v3.9.x 新增（v2.5 没有）

自定义规则链接 · 从其他模块导入 · 开屏缓存锁定 · 实时域名观察 · 系统广告与隐私组件（XSOF）·
本地广告路径锁定 · 组件上传拦截 · 一键自检 · 反馈报告 · 规则回滚 · 临时暂停 ·
冲突检测 · 白名单手动层 · 按源轮流截断 · 自定义源摘要编号

## 四、已知差异（非缺失）

| 项 | 说明 |
|---|---|
| `hagezi`（Pro Mini） | 现为 `hagezi_pro`（完整 Pro，更激进、更大），非降级 |
| `pause` 语义 | v2.5 的 pause 会卸载挂载；现在 pause 只写干净 hosts（轻量），
真卸载用 `suspend`。这是为修「切应用就一轮挂载风暴」做的改进 |
| `scanone` | 原 UI 未调用，未补，需要时可用 `learn.sh scanall` |
| 挂载方式 | 只做 bind → overlay 兜底，没有 XGuard 的 ZN/APatch hfr 自动选 |

## 五、本版（v3.9.63）补回清单

1. `learn.sh learnall` / `unlearnall`（批量拦截、撤销全部）
2. UI：批量拦截高置信 / 批量拦截全部 / 撤销全部学习
3. `adblock.sh probe` + `probe_one` + `remember_good` + `good_first`（测速并优先最快线路）
4. UI：测试下载线路（在「规则来源」折叠区内）
5. UI：恢复默认预设（`pDef`）

## 六、回归

custom 77 · install 25 · system 50 · daemon 25 · splash 40 · ui 55 —— 全 0 失败。
