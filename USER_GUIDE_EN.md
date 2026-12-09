# Concenter User Guide (v1.2.0)

> [简体中文](使用说明.md) ｜ **English** ｜ [Back to README](README_EN.md)

## Navigation

Concenter has five main tabs on iPhone/iPad: **Today**, **Medications**, **Curve**, **Records**, and **Me** (on Mac, organized into three sidebar groups: Daily Medications, Library & Records, and Settings). First-time users are guided through a 3-step onboarding wizard to grant notification/network permissions and optionally configure WebDAV and DeepSeek.

## Today Calendar & Check-Ins

### Adding & Editing Reminders
1. Open the **Today** tab and tap `+` → **Add Recurring Reminder**.
2. Search your local Drug Library or type a custom medication name, dosage (e.g., `1片/日`, `2片/次`, `0.5 片`, `10 mg`), and specification.
3. Choose the start date, reminder time (saved in locale-independent 24-hour format), repeat weekdays, optional end date, and local notification toggle.
4. To edit an existing reminder later, swipe right on any row and tap **Edit**, or open it from the **Medications** tab.

### Single-Day Ad-Hoc Medications
- Select any date on the calendar and tap `+` → **Add Single-Day Medication**.
- Single-day entries appear only on that date with a **Today Only** badge and will not clutter your recurring medications list.

### Check-In, Backdated Check-In, Cancellation & Lock-Screen Actions
- Tap **Check In** for today's doses, or swipe/long-press to **Backdate Check-In** with a custom time.
- Tap **Cancel** to revert a check-in (accurately restoring any deducted stock and updating concentration curves).
- Long-press a medication notification on the Lock Screen to **Mark Taken** (idempotent — duplicate taps will not double-log or double-deduct stock) or **Snooze 15 min**.

### Dynamic Island & Lock Screen Live Activity (iOS)
- When enabled in **Me → Notifications, Dynamic Island & Sync**, Concenter activates a Live Activity **1 hour before** your next enabled reminder, displaying daily progress (`Taken / Total`) and a countdown. It is a pure reminder view (tap to open the app).

## Medications, Drug Library & Stock Tracking

- The **Medications** tab provides quick-access Liquid Glass cards for **Drug Library** and **Adherence & History**, followed by your active and archived recurring schedules.
- In **Drug Library**:
  - Filter by **All / Leaflets / Curves / Low Stock** and search by name, specification, approval number, manufacturer, or code.
  - Import drugs from **CSV** or **XLSX** (with automatic deduplication), export a blank `.xlsx` template directly from the import sheet, or **Batch Import Instruction PDFs** with automatic filename matching.
  - Open any drug to view its **Instruction PDF** in-app, track **Remaining Stock** (with quick `+10`, `+30`, `-1` buttons and low-stock alerts), or generate a **Custom PK Curve** via DeepSeek.

## Concentration Curves & DeepSeek Custom Curves

- Open the **Curve** tab to view multi-dose concentration curves for any drug with `Tmax` + half-life or a DeepSeek custom curve.
- Adjust the `6–24` hour window with `+/-`, scroll horizontally across ±7 days, and tap anywhere on the chart to snap to the nearest `0.5`-hour reading.
- Tap **Customize Drug Curve (DeepSeek)** to paste or auto-extract the **Pharmacokinetics** section from an uploaded PDF leaflet, generate a JSON curve with live preview, and save it for multi-dose superposition.

## Medical Case Records

- Open the **Records** tab to add, search, tap to edit, or swipe to delete visit records.
- Use the top-right menu to **Import CSV / XLSX** or **Export Case XLSX Template**.
- Case records remain strictly on your device and are never synced to WebDAV or sent to DeepSeek.

## Notifications, Sync & DeepSeek

Under **Me → Notifications, Dynamic Island & Sync**:
- **Medication Notifications & Dynamic Island**: Toggle local notifications and 1-hour-ahead Dynamic Island reminders.
- **Drug Interaction Screening**: Automatically checks newly added drugs/schedules against currently active medications within their treatment dates via DeepSeek.
- **WebDAV Sync**: Requires HTTPS; passwords are stored in the system Keychain. Supports manual sync, read-only pull (merge or overwrite local while preserving case records), daily auto-sync, standalone `.pdf` sync in a remote `pdfs/` folder, and concurrency protection via `ETag` or `Last-Modified` + read-back verification.

## Medical Disclaimer

All schedules, notifications, stock counts, concentration curves, and AI outputs in Concenter are for personal reference only and do not constitute medical advice. Always consult your physician or pharmacist before changing any medication or dosage.
