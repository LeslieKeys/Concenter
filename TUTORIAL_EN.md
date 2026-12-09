# Concenter Quick-Start Tutorial (v1.2.0)

> [简体中文](教程.md) ｜ **English** ｜ [Back to README](README_EN.md)

This guide walks you through setting up Concenter from first launch: permissions, drug library, reminders, daily check-ins, concentration curves, and optional sync.

## Step 1: Complete First-Launch Onboarding

When you open Concenter for the first time:
1. Review the core features overview.
2. Grant **Notification** and **Network** permissions (network is only used if you configure WebDAV or DeepSeek).
3. Optionally enter your **DeepSeek API Key** and **HTTPS WebDAV** details, or tap **Skip** and configure them later under **Me → Notifications, Dynamic Island & Sync**.

## Step 2: Populate Your Drug Library (Optional)

1. Open the **Medications** tab and tap the **Drug Library** card.
2. Tap `+` to add a drug manually (fill in half-life, `Tmax`, and optional remaining stock + low-stock threshold).
3. Or tap the top-right **Import** menu to:
   - **Import CSV / XLSX** (you can also export a blank `.xlsx` template directly from the import sheet).
   - **Batch Import Instruction PDFs** to attach multiple PDF leaflets at once via automatic filename matching.

## Step 3: Create Medication Reminders

1. Open the **Today** tab and tap `+` → **Add Recurring Reminder** (or **Add Single-Day Medication** for a one-off dose).
2. Search and pick a drug from your library (or enter a custom name) and enter the dosage (e.g., `1片/日`, `10 mg`).
3. Pick the start date, reminder time, repeat weekdays, and enable **Local Notifications**, then tap **Save**.

## Step 4: Daily Check-Ins, Lock Screen & Dynamic Island

- Tap **Check In** on the **Today** tab after taking a dose (stock deducts automatically if tracked).
- On iOS, **1 hour before** your next enabled reminder, Dynamic Island and the Lock Screen will display your daily progress (`Taken / Total`) and countdown.
- When a notification arrives, you can long-press it on the Lock Screen to **Mark Taken** or **Snooze 15 min**.
- Check your 7-day / 30-day adherence rate and history anytime via **Medications → Adherence**.

## Step 5: View or Customize Concentration Curves (Optional)

1. Open the **Curve** tab and select a drug that has `Tmax` + half-life (or a custom curve) and at least one check-in.
2. Scroll left/right across ±7 days, adjust the `6–24` hour window, and tap the chart to inspect any `0.5`-hour point.
3. For complex extended-release or biphasic medications, tap **Customize Drug Curve (DeepSeek)**, extract or paste the leaflet's **Pharmacokinetics** section, preview the generated curve, and save.

## Step 6: Record Medical Visits (Optional)

1. Open the **Records** tab and tap `+` to log a visit, or use the top-right menu to import a CSV/XLSX file (or export the blank XLSX template).
2. Tap any record to edit it, or use the search bar to filter by diagnosis, department, hospital, or prescription.
3. Case records stay strictly local and are never uploaded.

## Step 7: Set Up HTTPS WebDAV Sync (Optional)

1. Open **Me → Notifications, Dynamic Island & Sync**.
2. Enter your HTTPS WebDAV URL, username, app-specific password, and remote path (e.g., `Concenter/concenter-sync.json`), then tap **Save WebDAV Settings**.
3. Tap **Sync Now** (drug PDFs sync automatically to a remote `pdfs/` folder), or enable **Daily Auto-Sync**.
