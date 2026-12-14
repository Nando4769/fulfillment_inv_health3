CREATE SCHEMA IF NOT EXISTS inventory_health;

DROP TABLE IF EXISTS inventory_health.fc_inventory_snapshot;

CREATE TABLE inventory_health.fc_inventory_snapshot AS
WITH sku_seed AS (
    SELECT
        gs AS id,
        'SKU-' || LPAD((1000 + gs)::TEXT, 5, '0') AS sku_id,
        CASE (gs % 5)
            WHEN 0 THEN 'Paper & Print'
            WHEN 1 THEN 'Ink & Toner'
            WHEN 2 THEN 'Breakroom & Janitorial'
            WHEN 3 THEN 'Packaging & Shipping'
            ELSE 'Workspace & Tech'
        END AS category,
        CASE (gs % 5)
            WHEN 0 THEN 'Flow Rack - Aisle ' || (10 + (gs % 12))
            WHEN 1 THEN 'Secure Cage - Bay ' || (1 + (gs % 8))
            WHEN 2 THEN 'Bulk Pallet - Aisle ' || (30 + (gs % 15))
            WHEN 3 THEN 'High-Bay - Aisle ' || (45 + (gs % 10))
            ELSE 'Oversize Zone - Aisle ' || (57 + (gs % 3)) -- Aisles 57-59
        END AS warehouse_location,
        CASE (gs % 6)
            WHEN 0 THEN 'Apex Paper & Pulp Co.'
            WHEN 1 THEN 'Vanguard Imaging Supply'
            WHEN 2 THEN 'Pacific JanSan Distributors'
            WHEN 3 THEN 'WestCoast Corrugated Packaging'
            WHEN 4 THEN 'ErgoTech Commercial Imports'
            ELSE 'Metro Office Wholesale'
        END AS supplier_name,
        -- Deterministic pseudo-random values (0.0 to 1.0) per SKU
        ABS(HASHTEXT('price_' || gs)) / 2147483647.0 AS r_price,
        ABS(HASHTEXT('demand_' || gs)) / 2147483647.0 AS r_demand,
        ABS(HASHTEXT('spike_' || gs)) / 2147483647.0 AS r_spike,
        ABS(HASHTEXT('stock_' || gs)) / 2147483647.0 AS r_stock,
        ABS(HASHTEXT('lt_' || gs)) / 2147483647.0 AS r_lt,
        ABS(HASHTEXT('shrink_' || gs)) / 2147483647.0 AS r_shrink
    FROM generate_series(1, 250) AS gs
),
enriched_skus AS (
    SELECT
        sku_id,
        category,
        -- Realistic item descriptions
        CASE category
            WHEN 'Paper & Print' THEN '8.5x11 Multipurpose Copy Paper (10-Ream Case) #' || id
            WHEN 'Ink & Toner' THEN 'High-Yield Black Laser Toner Cartridge #' || id
            WHEN 'Breakroom & Janitorial' THEN 'Purified Bottled Water / Facility Bulk Pack #' || id
            WHEN 'Packaging & Shipping' THEN 'Heavy-Duty Corrugated Shipping Cartons (25/Bdl) #' || id
            ELSE 'Commercial Ergonomic Task / Desk Accessory #' || id
        END AS item_description,
        warehouse_location,
        supplier_name,
        -- Unit price & ~36% gross margin cost
        ROUND((18 + r_price * 240)::NUMERIC, 2) AS unit_price,
        ROUND(((18 + r_price * 240) * 0.64)::NUMERIC, 2) AS unit_cost,
        -- Baseline daily demand (units/day)
        ROUND((2 + r_demand * 38)::NUMERIC, 1) AS baseline_daily_demand,
        -- Trailing 14-day actual daily demand (includes realistic demand surges on ~18% of SKUs)
        ROUND(
            ((2 + r_demand * 38) * CASE WHEN r_spike > 0.82 THEN 1.45 ELSE (0.88 + r_spike * 0.25) END)::NUMERIC,
            1
        ) AS trailing_14d_daily_demand,
        -- Quoted vs. Actual Supplier Lead Time (days)
        (4 + FLOOR(r_lt * 11))::INT AS quoted_lead_time_days,
        (4 + FLOOR(r_lt * 11) + CASE WHEN r_lt > 0.78 THEN (3 + FLOOR(r_lt * 6))::INT ELSE 0 END)::INT AS actual_last_lead_time_days,
        -- System On-Hand units (creates mix of Stockouts, Near-Misses, Healthy, and Excess)
        CASE
            WHEN r_stock < 0.08 THEN 0 -- ~8% active stockouts
            WHEN r_stock < 0.28 THEN GREATEST(2, FLOOR((2 + r_demand * 38) * (2 + r_stock * 18)))::INT -- ~20% near-miss low stock
            WHEN r_stock > 0.80 THEN FLOOR((2 + r_demand * 38) * (45 + r_stock * 50))::INT -- ~20% excess stock
            ELSE FLOOR((2 + r_demand * 38) * (14 + r_stock * 22))::INT -- ~52% healthy
        END AS system_on_hand,
        -- Recent cycle-count discrepancy (negative = phantom inventory missing from bin)
        CASE
            WHEN r_shrink > 0.85 THEN -1 * GREATEST(3, FLOOR((2 + r_demand * 38) * 2.5))::INT
            ELSE 0
        END AS last_cycle_count_variance,
        -- Open Purchase Order qty currently in transit
        CASE
            WHEN r_stock < 0.35 THEN FLOOR((2 + r_demand * 38) * 14)::INT
            ELSE 0
        END AS open_po_qty
    FROM sku_seed
)
SELECT
    sku_id,
    item_description,
    category,
    warehouse_location,
    supplier_name,
    unit_price,
    unit_cost,
    baseline_daily_demand,
    trailing_14d_daily_demand,
    system_on_hand,
    last_cycle_count_variance,
    -- Effective usable stock after accounting for unadjusted cycle-count shrink
    GREATEST(0, system_on_hand + last_cycle_count_variance) AS physical_est_on_hand,
    open_po_qty,
    quoted_lead_time_days,
    actual_last_lead_time_days,
    -- System Reorder Point (based on baseline demand * quoted lead time + 3-day safety buffer)
    CEIL(baseline_daily_demand * (quoted_lead_time_days + 3))::INT AS system_reorder_point
FROM enriched_skus;

select category, count(*) as sku_count, sum(system_on_hand) as total_system_units
from inventory_health.fc_inventory_snapshot
group by category 
order by category;

CREATE OR REPLACE VIEW inventory_health.vw_stockout_triage AS
with metrics as (
	select 
		sku_id, 
		category,
		warehouse_location, 
		supplier_name, 
		unit_price, 
		unit_cost, 
		system_on_hand, 
		physical_est_on_hand, 
		quoted_lead_time_days,
		last_cycle_count_variance,
		trailing_14d_daily_demand,
		
		--1. system days of supply
		round(system_on_hand / trailing_14d_daily_demand,1) as system_days_of_supply,
		
		--2. true days of supply 
		round(physical_est_on_hand / trailing_14d_daily_demand,1) as true_days_of_supply,
		
		--3 lead time buffer
		round((physical_est_on_hand / trailing_14d_daily_demand) - quoted_lead_time_days,1) as lead_time_buffer_days,
		
		--4. demand change % 
		round(((((trailing_14d_daily_demand - baseline_daily_demand) / baseline_daily_demand))*100),1) as demand_change_pct,
		
		--5. supplier lead time slippage 
		round((actual_last_lead_time_days - quoted_lead_time_days),1) as supplier_lead_time_slippage,
		
		--6. physical inventory value at cost 
		round(physical_est_on_hand*unit_cost,1) as inventory_value_cost
		
	from inventory_health.fc_inventory_snapshot
)

select 
*, 

case 
	when physical_est_on_hand <= 0 then '1. Stockout (critical)'
	when true_days_of_supply <= quoted_lead_time_days then '2. Near Miss (at risk)'
	when true_days_of_supply >= 40 then '3. Excess/ Slow-Moving'
	else '4. Healthy'
end as Health_Status,

case 
	when physical_est_on_hand > 0 and true_days_of_supply > quoted_lead_time_days then 'No stockout risk'
	when last_cycle_count_variance < 0 and system_days_of_supply > quoted_lead_time_days then 'Phantom Inventory'
	when supplier_lead_time_slippage >=3 then 'supplier_delay'
	when demand_change_pct >= 30 then 'Demand Spike'
	else 'Stale Reorder Point / Under-Ordered'
end as Root_Cause,

CASE 
    WHEN (physical_est_on_hand <= 0 OR true_days_of_supply <= quoted_lead_time_days) 
         AND last_cycle_count_variance < 0 THEN 'Cycle Count & Adjust WMS'
    WHEN physical_est_on_hand <= 0 THEN 'Release Emergency PO ASAP'
    WHEN true_days_of_supply <= quoted_lead_time_days AND supplier_lead_time_slippage >= 3 THEN 'Expedite Open PO / Escalate Vendor'
    WHEN true_days_of_supply <= quoted_lead_time_days AND demand_change_pct >= 30 THEN 'Raise Safety Stock & ROP'
    WHEN true_days_of_supply <= quoted_lead_time_days THEN 'Trigger Replenishment PO'
    WHEN true_days_of_supply >= 40 THEN 'Hold Reorders / Reallocate Excess'
    ELSE 'Monitor / No Action'
END AS recommended_action,
case 
	when physical_est_on_hand <= 0 or true_days_of_supply <= quoted_lead_time_days
	then trailing_14d_daily_demand * unit_price
	else  0 
end as daily_revenue_at_risk 




from metrics
order by daily_revenue_at_risk desc, true_days_of_supply asc ;  


select 
	Health_Status, 
	Root_Cause,
	Recommended_Action,
	COUNT(*) as sku_count,
	ROUND(SUM(daily_revenue_at_risk),2) as total_daily_rev_at_risk,
	ROUND(SUM(inventory_value_cost),2) as total_inventory_cost
from inventory_health.vw_stockout_triage 
group by 
	Health_Status, 
	Root_Cause,
	Recommended_Action
order by 
	Health_Status asc ,
	sku_count desc; 

SELECT * FROM inventory_health.vw_stockout_triage;

