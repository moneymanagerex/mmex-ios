# MMEX iOS Budget — UI Integration & Workflow Proposal

Phase 1 deliverable. Status: proposal only — no source modified.
Companion document: Phase 0 source audit (Budget semantics, Desktop compatibility).

---

## 1. Navigation Audit (verified against source)

### 1.1 The five bottom tabs

Defined in `MMEX/App/ContentView.swift` (`connectedView`, compact/iPhone branch):

| Tag | Tab | Icon | Root view | Container |
| --- | --- | --- | --- | --- |
| 0 | Overview | `house.fill` | `OverviewView` | `NavigationStack` |
| 1 | Invest | `chart.line.uptrend.xyaxis` | `InvestmentView` | `NavigationStack` |
| 2 | Enter | `plus.circle` | `EnterView` | `NavigationView` |
| 3 | Manage | `folder` | `ManageView` | `NavigationView` |
| 4 | Settings | `gearshape` | `SettingsView` | `NavigationView` |

- Tab icons/labels come from `pref.theme.tab.iconText(...)`; initial tab is
  `Preference.selectedTab = 0` (`MMEX/Preference/Preference.swift:16`).
- `journalTab()` and `insightsTab()` exist in `ContentView.swift` but are
  **dead code** — they are not part of the `TabView`. Journal and Insights are
  *pushed pages*, not tabs.
- iPad (`horizontalSizeClass == .regular`) uses a `NavigationSplitView` with
  `SidebarView`: Overview (0), Investments (1), Manage (3), Settings (4), plus
  an "Enter" button that presents a sheet. Detail pane renders `TabContentView`
  (cases 0–4). Any new Budget entry point must work in both layouts.

### 1.2 Navigation / routing implementation

- There is **no central router**. Navigation is plain SwiftUI: each tab owns a
  `NavigationStack`/`NavigationView`, and pages are connected with
  `NavigationLink(destination:)`.
- Shared state lives in environment objects injected once in
  `MMEX/App/MMEXApp.swift`: `Preference`, `ViewModel` (app-wide repository
  caches), `AppContext` (selected account + date range), `JournalViewModel`.
- Page ViewModels (`OverviewViewModel`, `InsightsViewModel`,
  `JournalViewModel`, …) are `@StateObject`-owned by their page
  (see `docs/architecture.md`, "Page boundaries").

### 1.3 Does an Overview/Dashboard already exist?

Yes. `MMEX/View/Overview/OverviewView.swift` is the dashboard: header,
`FinancialSummaryCard` (net worth / income / expense), Trend chart,
`ScheduledOverviewView`, `RecentTransactionsView`. It is tab 0 on iPhone and a
sidebar entry on iPad.

### 1.4 How Insights and Manage are connected today

- **Insights** is reachable only from Overview: a
  `NavigationLink("Details") { InsightsView() }` inside the Trend section
  (`OverviewView.swift`, "Trend" header). `InsightsView` owns an
  `InsightsViewModel` (`@StateObject`) and renders four collapsible sections:
  account balances, **Budget vs Actual** (`BudgetProgressSection`), Cash Flow
  Forecast, Income vs Expense. It calls `vm.loadInsightsList(pref)`
  (which loads `budgetList`/`budgetPeriodList`,
  `MMEX/ViewModel/List/InsightsList.swift`) and
  `viewModel.loadBudget(from: vm)` (the prototype calculator).
- **Manage** (`MMEX/View/Manage/ManageView.swift`) pushes
  `BudgetPeriodListView()` and `BudgetListView()` under "Auxiliary Data"
  via `NavigationLink`. `vm.loadManageList(pref)` loads their counts.

### 1.5 Can Budget CRUD views be pushed/presented independently?

Yes, verified:

- `BudgetListView`, `BudgetPeriodListView` are thin wrappers around the
  generic `RepositoryListView` (`MMEX/View/Manage/Repository/RepositoryListView.swift`).
  They require only `@EnvironmentObject pref` and `vm` — no Manage-specific
  state — and can be pushed from any `NavigationStack` in the app.
- `RepositoryListView` already handles: group picker
  (`BudgetGroupChoice`: Period / Category / Active), search, create/edit/copy
  sheets, delete alerts, and idle "Load data" state.
- `BudgetFormView` / `BudgetPeriodFormView` are sheet forms bound to
  `BudgetData` / `BudgetPeriodData`; validation goes through
  `BudgetValidation` / `BudgetPeriodValidation` (unique period+category rule).
- `TransactionDetailView` (`MMEX/View/Manage/Transaction/TransactionDetailView.swift`)
  needs `JournalViewModel`, which `MMEXApp` injects globally — it can be
  reused for "related transactions" on a Budget screen without changes.
- Data-loading entry points already exist for any push context:
  `vm.loadBudgetList(pref)` (full load incl. category tree/path) and
  `vm.loadInsightsList(pref)`.

---

## 2. Budget Entry Point — Options Compared

### A. Insights → Budget Overview

- Precedent exists (Overview → Insights `NavigationLink`).
- Con: budget progress currently lives *inside* Insights as a widget; making
  the widget a link keeps budget two taps deep behind an analytics page, and
  risks the "expanded widget" trap unless the widget is slimmed down.
- Con: Discoverability is poor — Insights itself is already two taps deep.

### B. Overview/Dashboard → Budget Overview

- Overview is the app's dashboard (tab 0, both layouts) and already links to
  Insights via "Details".
- A budget summary card or link on Overview matches user expectations
  ("how am I doing this month?" is a dashboard question) and keeps Insights
  focused on analysis.
- Con: Overview is already dense; must be a compact element, not a new
  section wall.

### C. Another entry point (e.g., Manage)

- Manage is data administration, not consumption. Wrong home for the primary
  budget experience; only suitable for the *Manage Budget* admin entry, which
  already exists.

### Recommendation: **B — Overview → Budget Overview**, with A demoted

1. Add a compact **Budget card** (or "Budget" `NavigationLink` row) to
   `OverviewView` showing current-period progress at a glance; tapping pushes
   the full-screen `BudgetView` (Budget Overview).
2. Keep the existing `BudgetProgressSection` in Insights for now, but shrink
   it to a summary line + "Open Budget" link to the same `BudgetView`, so
   there is exactly one budget *experience* and two cheap entrances into it.
   If product prefers strictly one entry point, remove the Insights section
   entirely in a follow-up (the section is independent and deletable).
3. iPad needs no new sidebar entry: Overview is already in the sidebar, and
   the pushed page works inside the detail `NavigationStack`.

This satisfies: no sixth tab, one primary entry (Overview), Insights stays
analytical, Budget Overview is a full page, tab behavior untouched.

---

## 3. Screen Designs

### 3.1 Budget Overview (`BudgetView`, new)

Full-page, own `@StateObject BudgetViewModel` (page-owned per
`docs/architecture.md`). Layout, top to bottom:

1. **Period selector** — horizontal picker/menu over `vm.budgetPeriodList.order`
   (names `yyyy` / `yyyy-MM`); default = period containing today
   (reuse the resolution logic prototyped in
   `InsightsViewModel+Extended.loadBudget`). Selection is in-memory
   `@State`; no persistence change.
2. **Summary card** — three numbers with one overall progress bar:
   - Planned total, Actual total, Remaining.
   - **Expense and income shown separately** (native MMEX semantics:
     `BUDGETTABLE_V1.AMOUNT` sign; negative = expense). Two mini-cards:
     "Expenses: planned / actual / remaining" and "Income: planned / actual".
     Do not net them into a single figure.
   - Currency: base-currency formatter (`vm.infotableList.baseCurrencyId` +
     `vm.currencyList.info`, same pattern as `InsightsView.displayFormatter`).
3. **Category progress list** — one row per budgeted category:
   path name (`vm.categoryList.evalPath`), planned vs actual, thin progress
   bar, over-budget badge (`.over` styling already prototyped in
   `BudgetProgressItem.status`). Rows for parent categories show the subtree
   aggregate; tapping a row pushes **Category Detail**. Expandable rows can
   reveal direct children (tree range via `CategoryListTree.indexById/next`).
4. **Toolbar** — "Manage" button (trailing) pushing the Manage Budget flow
   (§3.3); pull-to-refresh re-running `vm.loadBudgetList(pref)`.

State handling: reuse `LoadState` patterns — skeleton/spinner while
`budgetIsLoading`, empty state when no budgets exist for the resolved period
(CTA → Create Budget), error state if `vm.db == nil`.

### 3.2 Category Detail (`BudgetCategoryDetailView`, new)

Pushed from a Budget Overview row; parameters: `categoryId: DataId`,
`periodId: DataId`.

- **Header**: full category path (`evalPath`), period name.
- **Numbers**: Planned (incl. subtree), Actual (incl. subtree), Remaining,
  progress bar, over-budget indicator — same sign convention (expense vs
  income determined by the budget entry's `flow`, per-category; a category may
  legitimately hold both across periods but one entry per period+category is
  enforced by `BudgetValidation`).
- **Child breakdown**: rows for direct children with their own planned/actual;
  "includes N subcategories" rollup note for deeper nesting.
- **Related transactions**: filtered list of `CHECKINGACCOUNT_V1` rows in the
  period whose `CATEGID` (or split category) is in the category subtree —
  reuse a `NavigationLink` to `TransactionDetailView` (requires only the
  globally injected `JournalViewModel`; wrap in the same binding pattern used
  by `JournalView.transactionView(_:for:)`).
- "Edit budget" button → pushes/presents the existing edit sheet for the
  matching `BudgetData` (via `BudgetRepository` + `BudgetValidation`).

Data source note: planned/actual numbers must ultimately come from
**BudgetCalculator** (Phase 0 PR3). Until then this screen can render the
existing prototype `BudgetProgressSummary` values, clearly marked as interim.

### 3.3 Manage Budget

**Reuse, don't rebuild.** Two sub-entries from Budget Overview's toolbar:

1. **Budget entries** — push the existing `BudgetListView()` unchanged.
   It already supports period/category grouping, search, create/edit/copy,
   delete, and the unique (period, category) rule via `BudgetValidation`.
   Before pushing, ensure data is loaded: `.task { await vm.loadBudgetList(pref) }`
   (the generic `RepositoryListView` shows an idle "Load data" button as a
   fallback, but the Budget flow should trigger the load itself).
2. **Budget periods** — push the existing `BudgetPeriodListView()` unchanged
   (create `yyyy` / `yyyy-MM` periods; deletion blocked while used via
   `filterUsed`).

`BudgetFormView` already covers period selection, ACTIVE toggle, hierarchical
category picker, frequency picker, signed amount ("Flow", negative = outflow)
and notes. No new persistent model, no schema change. Keep the Manage tab's
existing "Auxiliary Data" links as-is (same destinations, no duplication of
implementation).

---

## 4. User Workflows

### 4.1 First-time user, no budget

- Overview budget card shows empty state ("No budgets yet") → tap →
  BudgetView empty state: "You have no budget periods" + CTA "Add Budget
  Period", or "No budgets for <period>" + CTA "Create Budget".
- Create Budget pushes `BudgetFormView`; period picker is empty until a
  period exists → CTA guides to `BudgetPeriodListView` first (or inline hint).
- No error path beyond DB-not-connected (already handled by `ContentView`).

### 4.2 Checking monthly budget progress

- Overview card shows current `yyyy-MM` period progress; tap → BudgetView
  opens on the period containing today; period selector switches to other
  periods (pull-to-refresh reloads lists, not periods — periods change rarely).

### 4.3 Investigating an over-budget category

- Over-budget badge on Overview row → tap → Category Detail → child
  breakdown → "Related transactions" list → `TransactionDetailView` for any
  row. Back navigation returns to the same BudgetView state (period selection
  kept in BudgetViewModel/`@State` up the stack).

### 4.4 Creating a new category budget

- BudgetView toolbar "Manage" → `BudgetListView` → "+" (existing
  `RepositoryListView` create sheet) → `BudgetFormView`: pick period, category,
  frequency, signed amount → `BudgetValidation.update` (rejects duplicate
  period+category, unknown period/category) → `BudgetReload` invalidates
  caches → BudgetView reloads via `.onChange(of: vm.budgetList.state)`.

### 4.5 Editing an existing budget

- Same list, tap row → edit sheet (`RepositoryEditView`/`BudgetFormView`);
  delete via swipe/context menu with used-check. From Category Detail,
  "Edit budget" jumps directly to the entry edit (find `BudgetData` by
  (periodId, categoryId) from `vm.budgetList.data`).

### 4.6 Switching budget periods

- Period selector in BudgetView header (menu or segmented control over
  `budgetPeriodList.order`, newest first). Switching is pure UI state —
  no reload of repository caches needed. Unknown/malformed period names
  (not `yyyy`/`yyyy-MM`) are skipped for range resolution (Desktop grammar)
  but still selectable for raw entry management.

### States matrix

| Screen | Loading | Empty | Error |
| ---|---|---|---|
| Overview budget card | compact skeleton | "No budgets yet" + link | hidden when `vm.db == nil` |
| BudgetView | `ProgressView` while `budgetIsLoading` | two-tier empty (no periods / no entries) with CTAs | DB unavailable alert; load failure → retry button |
| Category Detail | inline spinner | "No transactions in this period" | same DB guard |
| Manage (reused) | existing `RepositoryListView` states | existing | existing |

---

## 5. Implementation Plan

### Now (no BudgetCalculator dependency)

| Item | Reuse | New | Notes |
|---|---|---|---|
| BudgetView shell + period selector + summary from prototype math | `BudgetProgressSection` row/card visuals, `BudgetProgressItem` presentation fields | `MMEX/View/Budget/BudgetView.swift`, `MMEX/ViewModel/BudgetViewModel.swift` | Move (not copy) the period-resolution + summary code out of `InsightsViewModel+Extended` into `BudgetViewModel`; Insights section becomes a link |
| Overview entry point | `OverviewView` layout | small budget card view | one `NavigationLink`; no tab changes |
| Manage entry | `BudgetListView`, `BudgetPeriodListView` pushed as-is | none | add `.task` load trigger in the push wrapper if needed |
| Category Detail (interim) | `TransactionDetailView`, `evalPath`, `CategoryListTree` subtree ranges | `MMEX/View/Budget/BudgetCategoryDetailView.swift` | renders prototype numbers; mark interim |

Navigation changes required: **none to `ContentView`** — all new screens are
pushed inside existing stacks (Overview stack on iPhone; detail stack on iPad).
`BudgetProgressSection` becomes a slimmed summary + link (optional removal later).

### Waiting for BudgetCalculator (Phase 0 PR3/PR4)

- Replace prototype math in `BudgetViewModel` with BudgetCalculator calls
  (Desktop-compatible planned amounts, splits, signs, currency conversion,
  FY windows). Screen layouts above are designed to be calculator-agnostic —
  they consume a summary model, not formulas.
- Year/month budget merge views (`BUDGET_OVERRIDE`, deduct-monthly) if the
  product wants Desktop-report parity.
- Financial-year period range display (depends on PR1 settings + PR2 resolver).
- Golden-file integration test surfacing Desktop-vs-iOS deltas in UI.

### Explicitly out of scope

- No sixth tab, no `ContentView` tab-list changes, no schema changes, no new
  persistent models, no CRUD replacement, no PocketBase budget sync.

---

## 6. Recommended Smallest Useful First UI Implementation

**PR-UI1: "Budget Overview page + Overview entry point."**

1. New `BudgetView` (Overview-style scroll page) with period selector and
   expense/income summary + category progress list, powered by the *existing*
   prototype computation moved out of `InsightsViewModel+Extended` (no new
   math).
2. New `BudgetCategoryDetailView` with planned/actual/remaining, child
   breakdown, and related transactions via `TransactionDetailView`.
3. Compact budget card / "Budget" link in `OverviewView`; slim
   `BudgetProgressSection` in Insights to a summary + link.
4. "Manage" toolbar button pushing existing `BudgetListView` /
   `BudgetPeriodListView` unchanged.

This ships a complete, navigable Budget feature (Overview → Detail → Manage)
with zero calculation-engine dependency, zero CRUD rework, and zero tab
changes; every subsequent BudgetCalculator PR then only swaps the data source
behind stable view models.
