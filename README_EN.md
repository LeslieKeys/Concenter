<div align="center">

<img src="Concenter/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Concenter" width="116" />

<h1>Concenter</h1>

**Stay consistent with every dose, with full clarity.**

A local-first Apple ecosystem medication manager with Dynamic Island reminders, custom pharmacokinetic concentration curves, and HTTPS WebDAV sync.

[简体中文](README.md) ｜ **English**

[User Guide](USER_GUIDE_EN.md)｜[Quick-Start Tutorial](TUTORIAL_EN.md)｜[使用说明 (中文)](使用说明.md)｜[快速上手教程 (中文)](教程.md)｜[Repository](https://mc.llkeys.top:9832/LeslieKeys/Concenter)

<img src="https://img.shields.io/badge/version-1.2.0%20(build%2028)-blue?style=flat-square" height="20" alt="Version">
<img src="https://img.shields.io/badge/platform-iOS%20%7C%20iPadOS%20%7C%20macOS%20%7C%20visionOS-black?style=flat-square&logo=apple&logoColor=white" height="20" alt="Platforms">
<img src="https://img.shields.io/badge/SwiftUI%20%2B%20SwiftData-F05138?style=flat-square&logo=swift&logoColor=white" height="20" alt="SwiftUI + SwiftData">
<img src="https://img.shields.io/badge/storage-Local%20First-008080?style=flat-square" height="20" alt="Local First">
<img src="https://img.shields.io/badge/sync-WebDAV%20HTTPS-4c6ef5?style=flat-square" height="20" alt="WebDAV HTTPS">

</div>

> **Disclaimer:** Concenter is intended strictly for personal medication tracking and reminders. It does not provide medical diagnosis, prescriptions, or dosing advice. Pharmacokinetic curves and DeepSeek drug interaction alerts are for reference only and never replace professional advice from a physician or pharmacist.

---

## ✨ Overview

Keep your medication routine effortless and your health data strictly under your own control. **Concenter** is natively built with SwiftUI, SwiftData, ActivityKit, and WidgetKit for **iPhone, iPad, Mac, and Apple Vision Pro**, with zero third-party dependencies.

All drug records, schedules, intake logs, and medical visit records are stored locally on your device by default. When needed, you can connect your own **HTTPS WebDAV** server for multi-device sync (including standalone PDF instruction sync and daily auto-sync) and optionally configure a **DeepSeek API Key** for automated drug interaction screening and custom pharmacokinetic curve modeling from drug leaflets.

## 🚀 Key Features

### Today Calendar, Dynamic Island, Check-In & Local Notifications
* **Pure Local Notifications & Lock-Screen Actions**: Schedule reminders by weekday, date range, and 24-hour time without cluttering Apple Calendar or Reminders. Long-press a notification on the Lock Screen to directly **Mark Taken** or **Snooze 15 min**.
* **Dynamic Island & Lock Screen Live Activity (iOS)**: Automatically activates **1 hour before** your next scheduled dose, displaying daily progress (`Taken / Total`) and a live countdown as a pure reminder.
* **Single-Day Ad-Hoc Medications**: Add temporary one-day medications for any selected date without polluting your recurring medication list.
* **Check-In, Backdated Check-In, Cancel & Adherence History**: One-tap check-in for today, backdated check-in with custom time for past days, reversible cancellation, and 7-day / 30-day adherence statistics with consecutive streak tracking.
* **Remaining Stock & Low-Stock Alerts**: Track remaining medication count per drug; check-ins automatically deduct parsed doses (`1片/日`, `2片/次`, `半片/天`, `10 mg`, etc.), cancellations restore the exact deducted amount, and low-stock items highlight automatically.

### Concentration Curves & DeepSeek Custom PK Curves
* **Interactive Scrollable Chart**: Dedicated **Curve** tab centered on the current time with a configurable `6–24` hour window, horizontal scrolling across ±7 days, and tap-to-snap `0.5`-hour readouts.
* **One-Compartment Model + DeepSeek Custom Curves**: Computes multi-dose superposition locally from half-life and `Tmax`; for complex formulations (biphasic OROS extended-release, enteric-coated delayed-release, etc.), paste or extract the **Pharmacokinetics** section from a drug's PDF leaflet and let DeepSeek generate a normalized custom curve (strict JSON output mode) with smooth monotone cubic interpolation.

### Drug Library, PDF Leaflets, Medical Records & Privacy
* **Drug Library, Built-In PDF Viewer & Batch PDF Import**: Search by name, specification, approval number, manufacturer, or drug code; filter by All / Leaflets / Curves / Low Stock; read leaflets inside the app with `PDFKit`; batch-import multiple PDFs with automatic filename matching. Leaflets are stored via container-independent relative filenames so app updates never lose them.
* **CSV / XLSX Import & In-App Template Export**: Import drugs (with automatic deduplication) and medical case records from CSV or XLSX, and export blank `.xlsx` templates directly from the app or from `Templates/`.
* **DeepSeek Automatic Interaction Screening**: Optionally checks newly added drugs or schedules against your currently active medications within their effective treatment dates.
* **Private Medical Case Records**: Search, edit, add, delete, and import visit records. **Case records stay strictly on-device and are never synced to WebDAV or sent to DeepSeek.**
* **Liquid Glass UI & Dark Mode Icon**: Designed for iOS 26/27 Liquid Glass aesthetics and iPhone 17 / iPhone 15 Pro ergonomics, complete with a Dark Mode app icon and first-launch onboarding wizard.

### Local Storage Stats & HTTPS WebDAV Sync
* **Transparent Local Storage Inspection**: View database size, instruction PDF count/size, and record counts anytime under **Me → Local Data**.
* **Concurrency-Safe HTTPS WebDAV Sync**: Credentials are stored exclusively in the system Keychain. PDFs sync as real `.pdf` files in a `pdfs/` subfolder alongside the manifest JSON. Optimistic concurrency control uses strong `ETag` (`If-Match`), or `If-Unmodified-Since` with post-write read-back verification, and refuses blind overwrites if the server supplies no validator.

## 🔒 Privacy & Data Boundaries

| Data Type | Local Storage | WebDAV Sync | Sent to DeepSeek |
| :--- | :---: | :---: | :---: |
| **Drug Library & Instruction PDFs** | ✅ | ✅ (opt-in) | Drug name only (interaction check) or user-submitted PK excerpt (custom curve) |
| **Schedules & Intake Logs** | ✅ | ✅ (opt-in) | Active drug names only (when auto interaction check is enabled) |
| **Medical Case Records** | ✅ | ❌ Never | ❌ Never |
| **WebDAV Password / DeepSeek Key** | ✅ (Keychain only) | ❌ | Auth header only |

## 🧑‍💻 Build & Release

```bash
git clone https://mc.llkeys.top:9832/LeslieKeys/Concenter.git
cd Concenter

# Build macOS (Debug)
xcodebuild -project Concenter.xcodeproj \
  -scheme Concenter \
  -sdk macosx \
  -configuration Debug \
  -derivedDataPath /tmp/ConcenterDerivedData \
  CODE_SIGNING_ALLOWED=NO build

# Bump build number for both app & widget targets and export iOS IPA
./scripts/build_ipa.sh
```

### Automatic Bilingual Releases

- **Gitea Actions**: [.gitea/workflows/auto-release.yml](.gitea/workflows/auto-release.yml) automatically publishes a bilingual (CN + EN) Release on every push to `main`.
- **Local Hook & Script**: [scripts/create_release.sh](scripts/create_release.sh) and [.githooks/post-commit](.githooks/post-commit) can also automatically publish a bilingual Release after local commits (enable via `git config core.hooksPath .githooks`; set `SKIP_AUTO_RELEASE=1` to skip for WIP commits).

## 📚 Documentation

* [User Guide (English)](USER_GUIDE_EN.md) | [使用说明（简体中文）](使用说明.md)
* [Quick-Start Tutorial (English)](TUTORIAL_EN.md) | [快速上手教程（简体中文）](教程.md)
