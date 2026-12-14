# Fulfillment Center Inventory Health Project

**End-to-End Supply Chain Analytics Pipeline (PostgreSQL + Tableau Public)**

An operational inventory triage system and executive dashboard designed to monitor 250 commercial office and facility SKUs, flag imminent stockouts before shelves hit zero, quantify daily revenue exposure, and surface excess working capital.

---

## Operational Motivation & Industry Context

This project was directly inspired by floor-level bottlenecks I observed while working in fulfillment operations at **Staples Inc.’s Fulfillment Center**, across both **Fulfillment Center Intern** (receiving, wave/lean, bulk, breakback, inventory control, and shipping) and **Operations Specialist Lead** roles.

In high-volume distribution environments, standard ERP reports often treat inventory health as a binary metric (*in stock* vs. *out of stock*). On the warehouse floor, that lack of granularity creates four recurring operational bottlenecks:

1. **Phantom Inventory (System vs. Physical Bin Variances):** Warehouse Management Systems (WMS) frequently show positive on-hand balances that prevent automated reorders, even when physical bins are empty due to unrecorded shrink, mis-picks, or receiving discrepancies.
2. **Lead-Time Blind Spots (Near-Miss Stockouts):** A SKU with 4 days of physical supply looks "in stock" on a basic report—but if the vendor’s quoted lead time is 12 days and no open PO is inbound, a stockout is already mathematically locked in unless a buyer intervenes immediately.
3. **One-Size-Fits-All Exception Lists:** Dumping every low-stock item into a single report forces buyers and inventory control teams to manually investigate whether an item is running low due to a vendor shipment delay, a sudden demand velocity spike, or a stale reorder point (ROP).
4. **Simultaneous Stockouts & Trapped Working Capital:** While fast-moving replenishment items stock out, slow-moving or over-ordered bulk SKUs tie up millions of dollars in carrying cost and prime warehouse slotting space.

To solve these issues, I engineered a custom 250-SKU dataset modeled on office and facility fulfillment operations (`Packaging & Shipping`, `Ink & Toner`, `Workspace & Tech`, `Breakroom & Janitorial`, and `Paper & Print`) and built a SQL-to-Tableau triage engine that separates true physical availability from system noise and routes every exception to a specific operational owner.

---

## Architecture & Tech Stack

```text
┌─────────────────────────────┐      ┌──────────────────────────────────┐      ┌─────────────────────────────┐
│   PostgreSQL (Data Layer)   │      │   SQL Triage Engine (View)       │      │   Tableau Public (BI Layer) │
│                             │      │                                  │      │                             │
│ • schema: inventory_health  │ ───► │ • vw_stockout_triage             │ ───► │ • 4 Executive KPI Cards     │
│ • fc_inventory_snapshot     │      │ • True Days of Supply (DOS)      │      │ • Category Capital Chart    │
│   (250 SKUs, slotting, ROP, │      │ • Root-Cause Classification      │      │ • Root-Cause Exposure Chart │
│    cycle variance, vendor   │      │ • 1-to-1 Action Routing          │      │ • Interactive SKU Queue     │
│    slippage, demand spikes) │      │ • QA Aggregation Audit           │      │   (Click-to-Filter Enabled) │
└─────────────────────────────┘      └──────────────────────────────────┘      └─────────────────────────────┘
```

* **Database & Data Engineering:** PostgreSQL (managed via DBeaver)
* **Analytical Logic:** Common Table Expressions (`WITH`), multi-tier conditional `CASE` statements, operator-precedence filtering, and aggregate QA validation queries
* **Data Visualization & BI:** Tableau Public Desktop (calculated fields, fixed-size container layout, custom urgency sorting, and interactive cross-filtering)

---

## Key Findings & Executive Metrics

Across the 250-SKU fulfillment catalog ($16.27M total inventory value on hand), the triage pipeline surfaced the following operational snapshot:

| KPI / Segment | Metric | Operational Impact |
| :--- | :--- | :--- |
| **Catalog In-Stock Rate** | **90.8%** | 227 of 250 SKUs hold physical inventory on hand (`> 0` units) |
| **1. Stockout (Critical)** | **23 SKUs (9.2%)** | **$82,865.38 / day** in active lost revenue ($0 inventory on hand) |
| **2. Near Miss (At Risk)** | **48 SKUs (19.2%)** | **$142,700.59 / day** in revenue exposure caught *before* hitting zero |
| **Total Daily Revenue at Risk** | **$225,565.96 / day** | Combined daily revenue exposure across **71 at-risk & stocked-out SKUs** |
| **3. Excess / Slow-Moving** | **58 SKUs (23.2%)** | **$10,337,884.70** in working capital tied up (`>= 40` Days of Supply) |
| **4. Healthy Coverage** | **121 SKUs (48.4%)** | **$5,526,908.40** operating within target safety-stock and lead-time bands |

### Primary Analytical Takeaways
* **84% of Revenue Risk Stems from Controllable Replenishment & Vendor Gaps:** Of the **$225,566/day** in total exposure across 71 SKUs, **Stale Reorder Points / Under-Ordering** drives **$94,829/day** (39 SKUs) and **Supplier Lead-Time Delays** drive **$94,616/day** (24 SKUs), while **Demand Velocity Spikes** account for **$36,121/day** (8 SKUs).
* **Phantom Inventory Intercepted Before Blind Reordering:** **11 at-risk SKUs** exhibited negative cycle-count variances alongside low stock and were automatically routed to **Inventory Control (`Cycle Count & Adjust WMS`)** so buyers verify physical bin counts before cutting emergency POs.
* **Working Capital Concentration:** **Packaging & Shipping** holds **$3,920,437** in Excess/Slow-Moving stock—accounting for **37.9%** of all excess capital across the facility and representing the primary target for PO holds and inter-warehouse reallocation.

---

## SQL Triage & Action Routing Logic

Inside `inventory_health.vw_stockout_triage`, each SKU's **True Days of Supply** is computed using physical estimated on-hand inventory (`system_on_hand + last_cycle_count_variance`) rather than raw WMS figures, then evaluated against vendor lead time and demand velocity:

| Health Status | Trigger Condition | Root Cause Diagnosis | Recommended Operational Action |
| :--- | :--- | :--- | :--- |
| **1. Stockout (critical)** | `physical_est_on_hand <= 0` | Cycle variance, supplier delay (`>= 3d`), demand spike (`>= 30%`), or stale ROP | **Cycle Count & Adjust WMS** *(if negative cycle variance)*; otherwise **Release Emergency PO ASAP** |
| **2. Near Miss (at risk)** | `true_days_of_supply <= quoted_lead_time_days` | Cycle variance, supplier delay, demand spike, or stale ROP | **Cycle Count & Adjust WMS** *(if cycle variance)*; **Expedite Open PO / Escalate Vendor**; **Raise Safety Stock & ROP**; or **Trigger Replenishment PO** |
| **3. Excess / Slow-Moving** | `true_days_of_supply >= 40` | No stockout risk (over-buffered inventory) | **Hold Reorders / Reallocate Excess** |
| **4. Healthy** | Between lead time and 40 DOS | No stockout risk | **Monitor / No Action** |

---

## Dashboard Design & Interactivity

The Tableau Public dashboard (`Fulfillment Center Inventory Health & Stockout Triage`) follows a three-tier top-down operational layout:

1. **Executive KPI Strip (Top Row):** Displays Daily Revenue at Risk (`$225,565.96`), At-Risk SKUs (`71`), Catalog In-Stock Rate (`90.8%`), and Excess Capital Tied Up (`$10,337,884.70`).
2. **Diagnostic Breakdown (Middle Row):**
   * *Inventory Health by Category:* Horizontal stacked bar chart highlighting working capital distribution and excess stock concentration across all five warehouse categories.
   * *Root Cause of Exposure:* Ranked horizontal bar chart splitting daily revenue risk between active Stockouts (red) and preventable Near-Misses (amber).
3. **SKU Triage Action Queue (Bottom Row):** Full-width exception table sorted by daily revenue impact within each urgency tier, listing SKU ID, Category, Supplier Name, Root Cause, Recommended Action, Physical On-Hand, True DOS, Quoted Lead Time, and Daily Revenue at Risk.
4. **Interactive Click-Filtering:** Clicking any category bar or root-cause segment dynamically filters the top KPI cards and drills the bottom SKU Action Queue down to the exact items requiring buyer or inventory-control intervention.

![Dashboard Preview](assets/dashboard_preview.png)

---

## Repository Structure

```text
fc-inventory-health-stockout-triage/
├── assets/
│   └── dashboard_preview.png          # Full-screen export of the Tableau Public dashboard
├── data/
│   └── fc_stockout_triage.csv         # Clean 250-SKU dataset exported from PostgreSQL view
├── sql/
│   ├── 01_schema_and_seed.sql         # Creates inventory_health schema & populates 250 SKUs
│   └── 02_vw_stockout_triage.sql      # Analytical triage view & QA aggregation audit query
└── README.md                          # Project documentation and analytical findings
```

---

## How to Reproduce

1. **Database Setup:** Execute `sql/01_schema_and_seed.sql` in PostgreSQL to create the `inventory_health` schema and populate `fc_inventory_snapshot` with all 250 SKUs.
2. **Build Triage View & Verify QA:** Run `sql/02_vw_stockout_triage.sql` to build `inventory_health.vw_stockout_triage` and execute the `GROUP BY` audit query to verify 100% catalog coverage (250 SKUs, zero `NULL` classifications).
3. **Visualize in Tableau:** Connect Tableau Public Desktop to `data/fc_stockout_triage.csv` (or open the published workbook on Tableau Public) to explore category-level capital exposure and filter SKU-level replenishment actions.