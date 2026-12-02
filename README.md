# Money Manager Ex for iOS

<p align="center">
  <img src="./MMEX/Assets.xcassets/AppIcon.appiconset/mmex_green.png" width="120" alt="Money Manager Ex for iOS icon" />
</p>

<p align="center">
  <strong>Secure personal finance on iPhone with local, MMEX-compatible data.</strong>
</p>

<p align="center">
  Track accounts, transactions, categories, budgets, and reports while keeping your database under your control.
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/money-manager-ex/id6683300571">China mainland App Store</a>
  ·
  <a href="https://testflight.apple.com/join/SYakQaAv">Join TestFlight</a>
  ·
  <a href="./docs/app-store-release-assets.md">View App Store asset pack</a>
</p>

## Why Money Manager Ex for iOS

Money Manager Ex for iOS (MMEX4iOS) is the mobile companion to the Money Manager Ex ecosystem on desktop and Android. It is designed for people who want practical finance tracking without giving up control of their data.

### Highlights

- **Private by default** — manage your finances with local storage and support for AES-256 encrypted databases.
- **MMEX-compatible workflow** — work with the same data model used by [MMEX Desktop](https://github.com/moneymanagerex/moneymanagerex) and [MMEX Android](https://github.com/moneymanagerex/android-money-manager-ex/).
- **Useful day-to-day finance tools** — record regular, split, and transfer transactions; manage accounts, categories, payees, and more.
- **Clear insights** — review balances, trends, and recent activity with SwiftUI-based dashboards and charts.
- **Your choice of storage** — create a local database without a file picker, or use Files to open or save a database elsewhere.

## Screenshots

The repository now includes a fresh screenshot set captured from the current simulator build, plus a generated marketing set for GitHub Pages and App Store planning.

> These screenshots are generated from a real app run with sample data. Final App Store submission still benefits from a human review pass for copy, localization, and exact device-target compliance. See [docs/app-store-release-assets.md](./docs/app-store-release-assets.md) for the full capture and asset plan.

<p align="center">
  <img src="./docs/assets/app-store/01-overview.png" width="230" alt="Overview screenshot" />
  <img src="./docs/assets/app-store/02-journal.png" width="230" alt="Journal screenshot" />
  <img src="./docs/assets/app-store/03-insights.png" width="230" alt="Insights screenshot" />
</p>

<p align="center">
  <img src="./docs/assets/app-store/04-entry.png" width="230" alt="Entry screenshot" />
  <img src="./docs/assets/app-store/05-manage.png" width="230" alt="Manage screenshot" />
  <img src="./docs/assets/app-store/06-start.png" width="230" alt="Start screenshot" />
</p>

<p align="center">
  <img src="./docs/assets/app-store/07-settings.png" width="230" alt="Settings screenshot" />
</p>

### Screenshot sources

- Fresh raw captures: [Screenshots/2026-refresh/raw/](./Screenshots/2026-refresh/raw/)
- Generated marketing set: [docs/assets/app-store/](./docs/assets/app-store/)
- Large-display App Store exports (iPhone 17 Pro Max): [docs/assets/app-store/6.9-inch/](./docs/assets/app-store/6.9-inch/)
- Generator script: [scripts/generate_app_store_screenshots.py](./scripts/generate_app_store_screenshots.py)
- Screenshot-mode app entry: [ContentView.swift](./MMEX/App/ContentView.swift)

### Planned next screenshot sequence

For the next App Store recapture, the recommended order is:

1. Overview hero
2. Journal / recent activity
3. Insights / charts
4. Transaction entry
5. Manage / organization
6. Database ownership and onboarding
7. Settings / personalization

## Features

### Core finance management

- Regular transactions
- Split transactions
- Transfer transactions
- Accounts and currencies
- Payees and categories
- Budgets, tags, reports, and attachments

### User experience

- SwiftUI-based interface
- Charts for reports and financial insights
- Theme and preference settings
- Multi-language support

### Security and compatibility

- AES-256 encrypted database support
- MMEX data model compatibility
- Files-based database workflow

### Getting started

Choose **Get Started**, select a base currency, and create your first account. Common categories and the currency list are included; no sample transactions are added. To record a transaction, select or create a payee in the entry screen.

By default, the database is stored locally in the app's folder in Files under **On My iPhone/iPad**. It is not automatically synced. Copy it to a safe location for backup before deleting the app. You can instead choose a filename and save location during setup, or open an existing MMEX database from Files. The `.mmb` extension is added automatically.

Experimental manual PocketBase synchronization is available under **Manage → PocketBase**. Back up the database before syncing and review the synchronization report: unsupported data and deletions are not synchronized. The backend checks a server record before updating it, but that check and update are not atomic; stop other clients while syncing to avoid overwriting concurrent edits.
The progress display shows separate table and per-table record progress for each phase, not overall completion. Local processing counts include sync baselines and remain uncommitted until the local transaction succeeds. Synchronization errors and reports can be copied; saved credentials are not added to the copied text. References are checked across both databases before writing, and accounts are created before their transactions. Transfers with missing destination accounts block synchronization and identify the missing account.
For transaction status, number, notes and update/deletion timestamps, it represents local NULL text as an empty string on PocketBase, as desktop does for comparison, without changing unchanged local values. Other NULL fields and integer writes outside the JavaScript safe-integer range are rejected before server writes.
Database metadata (`INFOTABLE_V1`), including the base currency, is not synchronized until its identity and setting semantics are defined.
The experimental backend can copy new split-transaction groups and synchronize one-sided changes to existing groups with an unchanged membership and complete common baseline. Server updates use atomic batches; local imports use a database transaction. Unsupported split groups and transactions with linked investment, attachment, tag, or custom-field data are skipped and reported while other eligible records synchronize.
For ordinary records with the same ID and conflicting changes, review both complete records and choose local, server, or skip. The selected version replaces the entire other record; choices are rejected if the reviewed data or database session changes. Skipped records and their dependents remain unsynchronized. Different account or payee IDs with the same name are skipped rather than merged; rename one before retrying. Split-group conflicts and deletions still block synchronization.

New databases use a default name such as `MMEX-2026-11-13-213451.mmb`, based on local creation time. If that name already exists, a numeric suffix keeps the existing file intact.

Use **Recent Databases** on the welcome screen or under **Manage** to reopen one of the ten most recently opened files. Swipe left to remove an entry; this does not delete the file. If a file has moved or access has expired, choose it again in Files. Encrypted files still require their password.

Swipe a recent database and choose **Rename** to set a display name without changing the file. When entering a transaction, search or create accounts, payees and categories from their selectors, use an offered payee category if appropriate, or choose **Save and Add Another** to continue with the same account.

### PocketBase integration test

The opt-in test in [PocketBaseSyncTests.swift](./MMEXTests/PocketBaseSyncTests.swift) writes records to a local PocketBase instance. Use a disposable instance initialized with the PocketMMEX schema, never an instance containing real data. Set `POCKETBASE_TEST_URL` (an `http://127.0.0.1` URL), `POCKETBASE_TEST_IDENTITY`, and `POCKETBASE_TEST_PASSWORD` in the Xcode test scheme environment. Without these values the integration test is skipped.

## App Store release assets

Use [docs/app-store-release-assets.md](./docs/app-store-release-assets.md) for:

- App Store metadata copy
- Screenshot ordering and positioning
- App preview storyboard
- Localization starter copy
- Screenshot regeneration notes

## Tech stack

- [SwiftUI](https://developer.apple.com/xcode/swiftui/)
- [Swift Charts](https://developer.apple.com/documentation/charts) for reports and insights
- [SQLite.swift](https://github.com/stephencelis/SQLite.swift) for the current ORM and data access layer
- [MMEX Data Model](https://github.com/moneymanagerex/database) for cross-platform data compatibility
- [SQLite3MultipleCiphers](https://github.com/utelle/SQLite3MultipleCiphers) for encrypted database support

## Architecture

- [Architecture and MVVM roadmap](./docs/architecture.md)
- [SQLite.swift to GRDB migration plan](./docs/sqlite-to-grdb-migration.md)

## Build

### Requirements

- Xcode
- Optional: iPhone or iPad device for on-device validation

### Dependencies

- [SQLite.swift manual installation guide](https://github.com/stephencelis/SQLite.swift?tab=readme-ov-file#manual)
- [Amplitude-iOS](https://github.com/amplitude/Amplitude-iOS) manual installation

### Local build flow

1. Clone this repository.
2. Set up the required manual dependencies.
3. Open the Xcode project.
4. Build and run the app.

## Contributing

This project is still evolving, and contributions are welcome across development, design, testing, and localization.

- **Developers** — improve product flows, data handling, and platform quality.
- **Designers** — help refine visual polish, onboarding, and finance workflows.
- **Beta testers** — join via [TestFlight](https://testflight.apple.com/join/SYakQaAv).
- **Translators** — contribute on [Crowdin](https://crowdin.com/project/iosmmex).

## Inspiration

- [Dime](https://github.com/rarfell/dimeApp)
