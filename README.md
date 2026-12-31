# Android 11–16 ADB 跨服迁移手游大体积资源指南 & Agent Skill

> **已完整实测通过**：Android 16（Samsung Galaxy Tab S10+ / `SM-X828U`）上将《明日方舟：终末地》v1.7.2（`versionCode=71`）官服 **32 GB `VFS` 资源（1,301 个文件）**在仅剩 **18 GB 可用空间**的情况下，零报错安全迁移至 B 服，**B 服免重新下载直接进入游戏**。

本仓库同时提供：
1. **可直接照做的实战经验文档**（本文 + [终末地目录结构与实测记录](./skills/android-game-adb-migrate/references/endfield-cn-layout.md)）
2. **参数化迁移脚本**（[Android 端 Shell 脚本](./skills/android-game-adb-migrate/scripts/migrate_android_game_data.sh) + [Windows PowerShell 启动器](./skills/android-game-adb-migrate/scripts/run_migrate.ps1)），内置《终末地》官服↔B服双向预设，也支持传参复用到其他手游
3. **标准 Agent Skill**（[`skills/android-game-adb-migrate/SKILL.md`](./skills/android-game-adb-migrate/SKILL.md)），可直接导入 Antigravity / Claude Code / Codex 让 AI 自动完成检查、搬运与权限审计

---

## 一、为什么高版本安卓（Android 11–16）直接 `mv` 很容易翻车？

很多人参考“把官服文件夹剪切到 B 服”的教程，在较新安卓系统上用 ADB 或电脑操作时会踩中下面 **4 个底层坑**：

### 坑 1：跨包名 `mv` 并不是“秒级剪切”，会触发 `EXDEV` 撑爆存储！
- 在 Android 11–16 的 F2FS + FUSE 存储架构下，每个 `/sdcard/Android/data/<包名>` 目录都带有独立的 **Project Quota ID（项目配额 ID）**。
- **实测对比（200 MB 文件）**：
  - 同包名内 `mv`：耗时 **18 ms**，inode 不变（真正的原子重命名）。
  - 跨包名 `mv`（如 `com.hypergryph.endfield` → `com.hypergryph.endfield.bilibili`）：耗时 **292 ms**，inode 改变——底层 `rename(2)` 返回 `EXDEV`，`mv` 自动退化为**完整复制再删除**！
- **后果**：如果剩余空间小于游戏资源体积（例如剩余 18 GB vs 资源 32 GB），直接对整个 `VFS/` 目录执行 `mv` 会先递归复制全部 32 GB 再删源文件，**中途直接把存储撑爆到 100% 失败**。
- **解法**：**逐文件搬运**（单文件 `cp` 到 `.adb_tmp` → 校验精确字节数 → `chmod 666` → 同包内原子 `mv` → 再次校验字节数 → 删除源文件）。全过程额外占用的峰值空间仅为**单个最大文件**（终末地最大单文件 1.61 GB），且断线可安全续传、永不丢源文件。

### 坑 2：ADB 写入文件的属主是 `shell`（`660`/`2770`），目标 App 直接读会 `EACCES`！
- Android 11+ 中，普通 App 通过 `/mnt/pass_through/0/emulated/Android/data` 直接走底层 F2FS 权限访问自己的数据目录。
- 通过 `adb shell`（UID `2000`）创建或复制进目标包目录的文件，默认属主是 `shell:ext_data_rw`，权限为 `0660`（文件）/ `2770`（目录），`other` 权限位全为 `0`。
- 目标游戏 App（例如 `u0_a461`）**并不在 `ext_data_rw` 组中**，因此打开 `shell` 写入的文件会直接报权限拒绝，表现为游戏“识别不到已搬运资源，依然要求重新下载 32 GB”。
- **解法**：对所有由 `shell` 新建的子目录执行 `chmod 2777`，对所有写入的文件执行 `chmod 666`。
  - **安全性说明**：包名根目录 `/sdcard/Android/data/<目标包名>` 仍由目标 App 独占（`u0_aXXX:ext_data_rw`，`drwxrws---`），其他第三方应用无法穿过外层目录，因此内部放开 `other` 读写权限既安全又能保证目标 App 拥有完整读写删权限。

### 坑 3：目标客户端未启动过，或首次启动残留了未完成的下载任务
- 仅安装 APK 只会生成空的 `/Android/data/<目标包名>`（`notLaunched=true`），还没有 `files/` 和渠道原生配置。必须先**启动一次目标客户端**，停在登录或提示下载界面（**不要点下载**），再强行停止两个进程。
- 部分游戏（包括《终末地》）在首次进入登录/资源检查界面时会自动拉起初始更新任务，在 `files/HGGameUpdate/HGDownload/` 下留下 `.downloading` 断点记录。搬运完整资源后需清理该残留下载目录，避免更新器误判继续续传。

### 坑 4：Android `mksh` 32 位整数溢出 & Windows PowerShell 引号剥离
- Android `/system/bin/sh`（`mksh`）的 `$((...))` 是 **32 位有符号整数**（上限 2 GB），统计 32 GB 文件大小会溢出；大小校验必须使用字符串比对（`[ "$tmp_sz" != "$src_sz" ]`），总体积用 `du -sh`。
- 在 Windows PowerShell 中直接把带多层引号的脚本塞进 `adb shell "..."` 容易被剥离引号或受 CRLF 换行影响；务必将 **LF 换行**的脚本 `adb push` 到 `/data/local/tmp/` 再执行。

---

## 二、快速上手

> **警告：迁移完成并在目标客户端正常进入游戏前，千万不要卸载源客户端！**（安卓卸载 App 会同步清空其 `Android/data` 目录）

### 前置条件
1. 两个客户端均已安装，且**版本号完全一致**（如官服与 B 服同为 `1.7.2` / `versionCode=71`）。
2. 目标客户端（如 B 服）已**打开过一次**，停在登录或资源下载提示界面（**不要点下载**），然后退出。
3. 设备已开启 **USB 调试（ADB）**并授权当前电脑；剩余存储空间大于**单个最大资源文件**（终末地约需 ≥ 3 GB 缓冲即可，无需 32 GB 双倍空间）。

### 方式 A：Windows PowerShell 一键运行（推荐）

以《终末地》**官服 → B 服**为例（反向 B 服 → 官服只需把预设改为 `endfield-bili-to-off`）：

```powershell
# 1. 先做只读预检（不修改任何文件，检查版本、目录、可用空间与索引一致性）
powershell -ExecutionPolicy Bypass -File .\skills\android-game-adb-migrate\scripts\run_migrate.ps1 -Preset endfield-off-to-bili -DryRun

# 2. 预检无误后正式执行搬运（32 GB 在 Android 16 FUSE 下约耗时 5–8 分钟）
powershell -ExecutionPolicy Bypass -File .\skills\android-game-adb-migrate\scripts\run_migrate.ps1 -Preset endfield-off-to-bili
```

如果 `adb.exe` 不在 `PATH` 中，可显式传入 `-AdbPath`：

```powershell
powershell -ExecutionPolicy Bypass -File .\skills\android-game-adb-migrate\scripts\run_migrate.ps1 `
  -AdbPath "D:\tools\platform-tools\adb.exe" `
  -Preset endfield-off-to-bili
```

### 方式 B：macOS / Linux 手动推送运行

```bash
adb push ./skills/android-game-adb-migrate/scripts/migrate_android_game_data.sh /data/local/tmp/migrate_android_game_data.sh

# 1. 预检
adb shell "sh /data/local/tmp/migrate_android_game_data.sh --preset endfield-off-to-bili --dry-run"

# 2. 正式搬运
adb shell "sh /data/local/tmp/migrate_android_game_data.sh --preset endfield-off-to-bili"

# 3. 清理临时脚本
adb shell "rm -f /data/local/tmp/migrate_android_game_data.sh"
```

### 方式 C：复用到其他安卓手游（通用参数）

先通过 `adb shell "du -sh /sdcard/Android/data/<源包名>/files/*"` 找出占 90% 以上空间的核心资源目录（避开 SDK、账号配置、日志与缓存），再传参运行：

```bash
adb shell "sh /data/local/tmp/migrate_android_game_data.sh \
  --src-pkg com.example.game \
  --dst-pkg com.example.game.bilibili \
  --move-dirs 'AssetBundles,Audio' \
  --copy-files 'manifest.json' \
  --clean-dst 'DownloadCache' \
  --mode move \
  --dry-run"
```

> 若设备剩余空间充裕（大于资源总体积），可传 `--mode copy` 保留源文件作为完整备份。

---

## 三、《明日方舟：终末地》目录处理对照表

详细的逐目录用途、字节对比实测数据与排错表见 [`references/endfield-cn-layout.md`](./skills/android-game-adb-migrate/references/endfield-cn-layout.md)。简要速查如下：

- **逐文件迁移（核心资产）**：`files/VFS/`（约 32 GB，26 个子目录，1,301 个 `.blc`/`.chk` 文件）
- **复制（保留官服原文件）**：`index_initial.json`（若目标已有且一致则保留原生文件）、`pref_initial.json`、`index_main.json`、`pref_main.json`（共约 620 KB）
- **清理目标中断任务**：`files/HGGameUpdate/HGDownload/`
- **保持独立、不要搬运**：`ClientData/`（含账号 UID 配置）、`geetest/`、`il2cpp/`、`Graphics/`、`Logs/`、`Temp/`、`vulkan_pso_cache.bin`、`cache/`

> 提示：官服（鹰角通行证）与 B 服（B 站账号）**角色存档互不互通**，搬运仅用于复用本地客户端资源包、省去重下几十 GB 的时间与流量。

---

## 四、作为 Agent Skill 安装使用

如果你想让 AI Agent（Antigravity / Claude Code / Codex / Gemini CLI）在以后直接自动执行这套检查、搬运与权限审计流程，只需将 [`skills/android-game-adb-migrate/`](./skills/android-game-adb-migrate/) 复制到你的全局或项目 Skills 目录即可：

| Agent CLI | 全局安装路径 | 项目级路径 |
| :--- | :--- | :--- |
| **Antigravity** | `~/.gemini/config/skills/android-game-adb-migrate/` | `.agents/skills/android-game-adb-migrate/` |
| **Claude Code** | `~/.claude/skills/android-game-adb-migrate/` | `.claude/skills/android-game-adb-migrate/` |
| **Codex** | `~/.agents/skills/android-game-adb-migrate/` | `.agents/skills/android-game-adb-migrate/` |

---

## 五、仓库结构

```text
android-endfield-adb-migrate/
├── README.md                                                    # 实战经验文档与原理总结
├── LICENSE                                                      # MIT License
└── skills/
    └── android-game-adb-migrate/
        ├── SKILL.md                                             # 标准 Agent Skill 指令
        ├── scripts/
        │   ├── migrate_android_game_data.sh                     # Android 端通用搬运与权限审计脚本
        │   └── run_migrate.ps1                                  # Windows PowerShell 封装启动器
        └── references/
            └── endfield-cn-layout.md                            # 《终末地》目录详解、实测记录与排错表
```
