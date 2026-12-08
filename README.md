<div align="center">

<img src="Concenter/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Concenter" width="116" />

<h1>Concenter</h1>

**规律服药，心中有数。**

本地优先的 Apple 全平台用药管理、自定义浓度曲线模拟与 WebDAV 自动同步工具。

[使用说明](使用说明.md)｜[快速上手教程](教程.md)｜[源码仓库](https://mc.llkeys.top:9832/LeslieKeys/Concenter)

<img src="https://img.shields.io/badge/version-1.1.0%20(build%2017)-blue?style=flat-square" height="20" alt="Version">
<img src="https://img.shields.io/badge/platform-iOS%20%7C%20iPadOS%20%7C%20macOS%20%7C%20visionOS-black?style=flat-square&logo=apple&logoColor=white" height="20" alt="Platforms">
<img src="https://img.shields.io/badge/SwiftUI%20%2B%20SwiftData-F05138?style=flat-square&logo=swift&logoColor=white" height="20" alt="SwiftUI + SwiftData">
<img src="https://img.shields.io/badge/storage-Local%20First-008080?style=flat-square" height="20" alt="Local First">
<img src="https://img.shields.io/badge/sync-WebDAV%20HTTPS-4c6ef5?style=flat-square" height="20" alt="WebDAV HTTPS">

</div>

> **提示：** Concenter 仅用于个人用药信息管理与提醒，不提供诊断、处方或剂量建议。药代浓度曲线与 DeepSeek 药物相互作用提示仅供参考，不能替代医生或药师的专业判断。

---

## ✨ 简介

把用药规律留给习惯，把隐私数据留在自己手里。**Concenter** 是一款原生构建于 SwiftUI 与 SwiftData 之上的 Apple 生态用药管理应用，覆盖 **iPhone、iPad、Mac 与 Apple Vision Pro**，无任何第三方依赖。

它围绕日常真实服药场景设计：从按星期和日期区间编排计划、通过系统本机通知准时推送，到随时一键打卡、历史补打卡与误操作取消打卡，再到基于实际服药记录绘制**可自定义时间窗口的相对浓度曲线**，让每一次服药都有迹可循。

所有药品资料、计划、打卡记录与就诊病例默认保存在设备本地；你可以在应用内随时查看**本地数据量与磁盘占用**。如需多设备同步，可自行接入标准 **HTTPS WebDAV**（支持手动同步与每天定时自动同步），并可选配置 **DeepSeek API Key** 在新增药品或计划时自动筛查潜在药物相互作用。

## 🚀 核心功能

### 日历、打卡与本机通知
* **纯粹的本机通知推送**：按星期、起止日期与提醒时间创建服药计划，仅通过系统本地通知准时推送，不打扰或写入系统日历与提醒事项。
* **每日自定义临时用药（仅当日）**：在日历任意日期点击“当日用药”，可从药品库选择或手动填写仅当日生效的临时药物，支持保存并立即打卡或设置当日通知，不污染常用药列表，同样支持浓度曲线、相互作用检查与 WebDAV 同步。
* **打卡、补打卡与取消打卡**：当天支持一键打卡或按指定时间补记；历史日期可随时补打卡并选择实际服药时间；已打卡记录支持二次确认后取消（保留轻量同步标记，自动更新浓度曲线并同步取消状态到其他设备）。
* **常用药计划管理**：在“常用药”中统一查看活动与已归档计划，支持归档、取消归档与删除，已有打卡记录自动保留当时的药品与剂量快照。

### 自定义 n 小时浓度曲线
* **自由设定展示范围**：以当前时间为中心展示前后各 `n/2` 小时，支持通过加减号调整 `6–24` 小时总时长，并自动记忆你的窗口偏好。
* **简化一室口服吸收 / 消除模型**：结合实际打卡时间、可解析剂量（如 `1 片`、`0.5 片`、`1/2 片`、`半片`、`10 mg`）及药品半衰期与达峰时间进行多剂量叠加估算，自动纳入窗口前长半衰期药物的残留贡献。
* **动态可滑动图表与点击读数**：支持左右自由滑动浏览前后 7 天曲线并在横坐标最左端实时标明日期；点击图表任意位置即自动吸附到最近的 `0.5` 小时节点并高亮显示该时刻的相对浓度估算值；曲线完全在本地计算，不上传至任何 AI 服务。

### 药品库、病例与自动安全筛查
* **本地药品库与说明书 PDF**：支持手动录入、编辑与删除药品，支持批量导入 **CSV / XLSX** 药表，并可为每种药品保存本地 **PDF 说明书**。
* **DeepSeek 自动药物相互作用分析**：开启开关并配置个人 API Key 后，添加新药品或新建用药计划时自动分析与当前常用药之间的潜在相互作用；**仅用于相互作用自动筛查，不分析浓度曲线**。
* **私密就诊病例本**：记录就诊日期、时间、科室、主诉、诊断、配药名录、医院与医师，支持 CSV 批量导入与左滑删除；病例**仅保存在本机，永不参与 WebDAV 同步或 AI 请求**。

### 本地数据量统计与 WebDAV 同步
* **清晰透明的本地数据量**：在“我的 → 本地数据量”中一键查看 SwiftData 数据库（含 `-wal` / `-shm`）与说明书 PDF 目录的实际磁盘占用，以及药品、计划、打卡、病例和同步保留标记的数量统计。
* **WebDAV 双向同步、只读读取与每日自动同步**：强制要求 **HTTPS**，密码仅存于系统钥匙串；同步写入通过 `ETag` / `If-Match` 乐观并发校验并在 412 冲突时自动重拉合并重试，防止多设备并发覆盖丢失数据。支持**从 WebDAV 读取（合并到本机 / 覆盖恢复本机）**而不改写远端文件，也支持开启**每天自动同步 WebDAV**（尽力而为策略：前台按计划触发，未运行时 iOS/visionOS 请求系统后台刷新且不保证准点，macOS 及所有设备在下次打开时自动补同步）。

## 🏆 为什么选择 Concenter？

**本地优先，边界清晰。** Concenter 不绑定云端账号、不收集健康数据，所有扩展能力（WebDAV 同步与 DeepSeek 安全筛查）均由你自主配置并掌控数据流向。

| 特性 | Concenter | 常规云端提醒 / 通用待办 |
| :--- | :--- | :--- |
| **数据存储** | ✅ 默认 100% 本机 SwiftData，无强制云账号 | 通常需注册账号并托管在第三方服务器 |
| **提醒机制** | ✅ 专注本机通知推送，不污染日历或提醒事项 | 常与日历/待办混杂，管理不便 |
| **服药打卡** | ✅ 支持即时打卡、自选时间补打卡与同步取消 | 多为一次性勾选，难以补记精确时间 |
| **浓度可视化** | ✅ 本地一室模型模拟，自定义 6–24 小时居中窗口与点击吸附 0.5 小时读数 | 无药代动力学估算能力 |
| **跨设备同步** | ✅ 自托管 HTTPS WebDAV，支持每日定时自动同步 | 依赖厂商私有云或订阅服务 |
| **隐私边界** | ✅ 病例仅存本机，密码仅存钥匙串，数据量随时可查 | 权限与数据去向通常不透明 |

## 🔒 隐私与数据边界

| 数据类型 | 本机保存 | 参与 WebDAV 同步 | 发送至 DeepSeek |
| :--- | :---: | :---: | :---: |
| **药品库与说明书 PDF** | ✅ | ✅（开启同步后） | 仅在自动相互作用检查时发送药名 |
| **用药计划与服药打卡** | ✅ | ✅（开启同步后） | 仅在自动相互作用检查时发送常用药名 |
| **就诊病例记录** | ✅ | ❌ 永不同步 | ❌ 永不发送 |
| **浓度曲线估算数据** | ✅（实时计算） | ❌ | ❌ 不分析曲线 |
| **WebDAV 密码 / DeepSeek Key** | ✅（仅系统钥匙串） | ❌ | 仅作为请求鉴权头使用 |

> 若数据库意外损坏无法打开，应用会停留在恢复页面，绝不会静默清空数据；你可以在确认备份后手动选择“重试打开”或“清除本机数据并重新开始”（不影响 WebDAV 远端数据）。

## 📥 数据导入格式

<details>
<summary>📄 药品 CSV / XLSX 导入格式</summary>

* **药品 CSV**：第一行为表头，支持 UTF-8 编码，可识别以下列名（不区分大小写、空格、下划线与连字符）：
  * **名称**：`产品名称`、`通用名称`、`药品名称`、`名称`、`name`、`generic name`、`product name`、`drug name`
  * **商品名**：`商品名`、`trade name`、`brand name`
  * **批准文号**：`批准文号`、`approval number`、`approval no`
  * **生产厂商**：`公司名称中文`、`公司`、`生产厂商`、`manufacturer`、`company`
  * **剂型**：`剂型`、`dosage form`、`form`
  * **规格**：`规格`、`specification`、`strength`
  * **半衰期（小时）**：`半衰期`、`half-life`、`halflife`
  * **达峰时间（小时）**：`达峰`、`最高疗效`、`tmax`、`time to peak`
* **药品 XLSX**：读取第一个工作表，前六列依次对应：**名称、商品名、剂型、规格、半衰期、达峰时间**（支持小时、分钟、天单位自动换算，并内置解压体积与条目数安全上限）。

</details>

<details>
<summary>🩺 就诊病例 CSV 导入格式</summary>

* 在“病例”页面点击 **导入 CSV** 即可批量导入。
* 支持表头：`日期`（或 `就诊日期`）、`时间`（或 `就诊时间`）、`科室`、`主诉`、`诊断`、`配药名录`（或 `处方`、`药品`）、`医院名称`（或 `医院`）、`医师`（或 `医生`）。
* 日期列支持 `yyyy-MM-dd`、`yyyy/MM/dd`、`yyyy年M月d日`、`MM/dd/yyyy`；若存在无效日期，本次导入会整体中止并提示，避免写入脏数据。

</details>

## 🧑‍💻 开发与构建

```bash
git clone https://mc.llkeys.top:9832/LeslieKeys/Concenter.git
cd Concenter
```

使用完整 **Xcode** 打开 `Concenter.xcodeproj`（纯原生框架，无第三方 Swift Package 依赖），选择 `Concenter` scheme 及目标设备（iOS / iPadOS / macOS / visionOS）即可构建运行。

### 命令行构建

```bash
# 构建 iOS 模拟器（Debug）
xcodebuild -project Concenter.xcodeproj \
  -scheme Concenter \
  -sdk iphonesimulator \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build

# 构建 macOS（Debug）
xcodebuild -project Concenter.xcodeproj \
  -scheme Concenter \
  -sdk macosx \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO build
```

### 一键递增构建号并导出 iOS IPA

项目内置 [scripts/build_ipa.sh](scripts/build_ipa.sh)，每次执行会自动将 `CURRENT_PROJECT_VERSION` 加 1，并完成 Release 归档与 IPA 导出（输出至 `build/iOS27/Concenter.ipa`）：

```bash
./scripts/build_ipa.sh
```

> 如仅需按当前构建号重新导出而不自增版本号，可附加 `--no-bump` 参数。

<details>
<summary>⚠️ 常见构建与运行问题</summary>

* **Xcode 提示无法创建 DerivedData 目录**：请检查 **Xcode → Settings → Locations → Derived Data** 是否指向了未挂载的外置卷；可改回 `Default`，或命令行构建时传入 `-derivedDataPath /tmp/ConcenterDerivedData`。
* **未收到用药通知**：请确认应用内“用药通知”开关、单条计划的“设置本机通知”开关、计划日期范围及系统通知权限均已开启。
* **WebDAV 同步失败**：请确认地址以 `https://` 开头、远程路径正确且使用服务商要求的应用专用密码。

</details>

## 📚 相关文档

* [使用说明](使用说明.md)：按功能页面详述每项操作与配置细节。
* [快速上手教程](教程.md)：从零开始完成建药、提醒、打卡、曲线与同步配置。

<br>
<div align="center">

[Concenter 仓库](https://mc.llkeys.top:9832/LeslieKeys/Concenter) • [使用说明](使用说明.md) • [快速上手教程](教程.md)

</div>
