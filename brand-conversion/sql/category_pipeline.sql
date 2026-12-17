-- =====================================================================
-- [A. Combine and clean]
-- =====================================================================

-- ---------------------------------------------------------------------
-- A-1. Combine the five monthly external tables into one table (total)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.total` AS
SELECT * FROM `ecommerce.2019_oct`
UNION ALL SELECT * FROM `ecommerce.2019_nov`
UNION ALL SELECT * FROM `ecommerce.2019_dec`
UNION ALL SELECT * FROM `ecommerce.2020_jan`
UNION ALL SELECT * FROM `ecommerce.2020_feb`;


-- ---------------------------------------------------------------------
-- A-2. Build the cleaned table
--      - Remove exact duplicate rows (1,109,098 rows)
--      - Drop rows with negative prices (124 rows after deduplication)
--      - Keep rows with a price of 0
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.clean` AS
SELECT DISTINCT *
FROM `ecommerce.total`
WHERE price >= 0
  AND event_type IN ('view', 'cart', 'remove_from_cart', 'purchase');

-- Check: 19,583,618 rows means the result matches the earlier run
SELECT COUNT(*) AS clean_rows FROM `ecommerce.clean`;


-- =====================================================================
-- [B. Brand × week panel]
-- =====================================================================

-- ---------------------------------------------------------------------
-- B-1. Check week coverage
--      Count how many days fall into each Monday-starting week
--      Weeks with n_days ≠ 7 (the first and last weeks) are partial and are excluded
-- ---------------------------------------------------------------------
SELECT
  DATE_TRUNC(DATE(event_time), WEEK(MONDAY)) AS week_start,
  COUNT(DISTINCT DATE(event_time))           AS n_days,
  COUNT(*)                                   AS n_rows
FROM `ecommerce.clean`
GROUP BY week_start
ORDER BY week_start;


-- ---------------------------------------------------------------------
-- B-2. Build the brand × week panel
--      One row = one brand in one week
--      - view_users     : users who viewed the brand's products that week
--      - purchase_users : users who viewed the brand's products and then bought from the same brand in the same week
--        (same "this order" rule as the funnel analysis: only purchases after a view are counted)
--      - The cart step is left out, simplifying the funnel to view → purchase
--      - Only full 7-day weeks are kept
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.brand_week_panel` AS
WITH events AS (
  SELECT
    DATE_TRUNC(DATE(event_time), WEEK(MONDAY)) AS week_start,
    DATE(event_time)                           AS event_date,
    brand,
    user_id,
    event_type,
    event_time
  FROM `ecommerce.clean`
  WHERE brand IS NOT NULL                       -- drop rows with no brand
    AND event_type IN ('view', 'purchase')
),
full_weeks AS (                                 -- full 7-day weeks only
  SELECT week_start
  FROM events
  GROUP BY week_start
  HAVING COUNT(DISTINCT event_date) = 7
),
first_view AS (                                 -- first view time per brand, week and user
  SELECT week_start, brand, user_id, MIN(event_time) AS t_view
  FROM events
  WHERE event_type = 'view'
    AND week_start IN (SELECT week_start FROM full_weeks)
  GROUP BY week_start, brand, user_id
),
first_purchase AS (                             -- first purchase after that first view, same week and brand
  SELECT e.week_start, e.brand, e.user_id, MIN(e.event_time) AS t_purchase
  FROM events AS e
  JOIN first_view AS v USING (week_start, brand, user_id)
  WHERE e.event_type = 'purchase'
    AND e.event_time >= v.t_view
  GROUP BY e.week_start, e.brand, e.user_id
)
SELECT
  v.week_start,
  v.brand,
  COUNT(*)         AS view_users,
  COUNT(p.user_id) AS purchase_users,
  ROUND(SAFE_DIVIDE(COUNT(p.user_id), COUNT(*)), 6) AS conv_rate
FROM first_view AS v
LEFT JOIN first_purchase AS p USING (week_start, brand, user_id)
GROUP BY v.week_start, v.brand;

-- Check: number of weeks, brands and rows
SELECT
  COUNT(DISTINCT week_start) AS n_weeks,
  COUNT(DISTINCT brand)      AS n_brands,
  COUNT(*)                   AS n_rows,
  MIN(week_start)            AS first_week,
  MAX(week_start)            AS last_week
FROM `ecommerce.brand_week_panel`;


-- ---------------------------------------------------------------------
-- B-3. Compare inclusion thresholds
--      Count, for each threshold N, the brands that appear in every week and have
--      at least N viewers even in their smallest week → choose a threshold that keeps 30+ brands
-- ---------------------------------------------------------------------
WITH brand_summary AS (
  SELECT
    brand,
    COUNT(*)        AS n_weeks,
    MIN(view_users) AS min_weekly_viewers,
    SUM(view_users) AS total_viewers
  FROM `ecommerce.brand_week_panel`
  GROUP BY brand
),
total_weeks AS (
  SELECT COUNT(DISTINCT week_start) AS n FROM `ecommerce.brand_week_panel`
)
SELECT
  threshold                             AS min_weekly_viewers,
  COUNT(*)                              AS n_brands,
  SUM(total_viewers)                    AS viewers_covered
FROM brand_summary
CROSS JOIN UNNEST([30, 50, 100, 200, 300]) AS threshold
WHERE n_weeks = (SELECT n FROM total_weeks)     -- brands present in every week only
  AND min_weekly_viewers >= threshold
GROUP BY threshold
ORDER BY threshold;


-- ---------------------------------------------------------------------
-- B-4. Build the table of analyzed brands (85 brands × 20 weeks)
--      - Inclusion: brands present in all 20 weeks with at least 100 viewers even in their smallest week
--        (from B-3: a practical threshold that reduces sampling error while keeping 85 brands)
--      - week_index      : first week = 0, next week = 1, ... (time-trend variable)
--      - bf_week         : 1 for the week containing Black Friday (2019-11-29)
--      - month           : for robustness checks (e.g., excluding October)
--      - emp_logit       : empirical logit log((purchases + 0.5) / (views − purchases + 0.5))
--                          0.5 is added so the value exists even when conversion is 0
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.brand_week_model` AS
WITH total_weeks AS (
  SELECT COUNT(DISTINCT week_start) AS n, MIN(week_start) AS first_week
  FROM `ecommerce.brand_week_panel`
),
eligible_brands AS (
  SELECT brand
  FROM `ecommerce.brand_week_panel`
  GROUP BY brand
  HAVING COUNT(*) = (SELECT n FROM total_weeks)
     AND MIN(view_users) >= 100                 -- inclusion threshold: 100 viewers
)
SELECT
  p.brand,
  p.week_start,
  DATE_DIFF(p.week_start, (SELECT first_week FROM total_weeks), WEEK) AS week_index,
  IF(p.week_start = DATE '2019-11-25', 1, 0)                         AS bf_week,
  FORMAT_DATE('%Y-%m', p.week_start)                                 AS month,
  p.view_users,
  p.purchase_users,
  p.conv_rate,
  LN((p.purchase_users + 0.5) / (p.view_users - p.purchase_users + 0.5)) AS emp_logit
FROM `ecommerce.brand_week_panel` AS p
JOIN eligible_brands USING (brand)
ORDER BY p.brand, p.week_start;


-- =====================================================================
-- [C. Brand categories and price level]
-- =====================================================================

-- ---------------------------------------------------------------------
-- C-1. Each brand's main product category codes (evidence for the classification)
--      Category names (category_code) are almost always missing, so numeric codes (category_id) are used as evidence
--      - For each brand, find the top 3 category_ids by number of viewers and their share
--      - Codes shared by clearly identifiable brands serve as anchors;
--        brands that share an anchor code are assigned to the same category (reflected in C-2)
-- ---------------------------------------------------------------------
WITH views AS (
  SELECT brand, category_id, COUNT(DISTINCT user_id) AS viewers
  FROM `ecommerce.clean`
  WHERE event_type = 'view'
    AND brand IN (SELECT DISTINCT brand FROM `ecommerce.brand_week_model`)
  GROUP BY brand, category_id
)
SELECT
  brand,
  category_id,
  viewers,
  ROUND(viewers / SUM(viewers) OVER (PARTITION BY brand), 3) AS share
FROM views
QUALIFY ROW_NUMBER() OVER (PARTITION BY brand ORDER BY viewers DESC) <= 3
ORDER BY brand, viewers DESC;


-- ---------------------------------------------------------------------
-- C-2. Brand → category mapping table
--      - category_main : 6 categories + Other (main analysis)
--      - category_nail : Nail polish & gel and Nail art & decor merged into Nail (5 categories + Other)
--      - Other         : 9 brands that could not be classified (no shared code, or unclear evidence)
--                        kept in the model but left out of category comparisons
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.brand_category` AS
SELECT brand, category_main, category_nail
FROM UNNEST([
  STRUCT<brand STRING, category_main STRING, category_nail STRING>
  ('airnails', 'Other', 'Other'),
  ('ardell', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('art-visage', 'Skin care & makeup', 'Skin care & makeup'),
  ('artex', 'Nail polish & gel', 'Nail'),
  ('beautix', 'Nail polish & gel', 'Nail'),
  ('beauty-free', 'Nail polish & gel', 'Nail'),
  ('bioaqua', 'Skin care & makeup', 'Skin care & makeup'),
  ('bluesky', 'Nail polish & gel', 'Nail'),
  ('bodyton', 'Skin care & makeup', 'Skin care & makeup'),
  ('bpw.style', 'Nail art & decor', 'Nail'),
  ('browxenna', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('cnd', 'Nail polish & gel', 'Nail'),
  ('concept', 'Hair care & color', 'Hair care & color'),
  ('cosmoprofi', 'Tools & supplies', 'Tools & supplies'),
  ('de.lux', 'Nail art & decor', 'Nail'),
  ('depilflax', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('dizao', 'Skin care & makeup', 'Skin care & makeup'),
  ('domix', 'Other', 'Other'),
  ('emil', 'Tools & supplies', 'Tools & supplies'),
  ('entity', 'Nail polish & gel', 'Nail'),
  ('estel', 'Hair care & color', 'Hair care & color'),
  ('f.o.x', 'Nail polish & gel', 'Nail'),
  ('farmavita', 'Hair care & color', 'Hair care & color'),
  ('farmstay', 'Skin care & makeup', 'Skin care & makeup'),
  ('freedecor', 'Nail art & decor', 'Nail'),
  ('grattol', 'Nail polish & gel', 'Nail'),
  ('happyfons', 'Other', 'Other'),
  ('haruyama', 'Nail polish & gel', 'Nail'),
  ('igrobeauty', 'Tools & supplies', 'Tools & supplies'),
  ('ingarden', 'Other', 'Other'),
  ('insight', 'Hair care & color', 'Hair care & color'),
  ('irisk', 'Nail polish & gel', 'Nail'),
  ('italwax', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('jaguar', 'Tools & supplies', 'Tools & supplies'),
  ('jas', 'Other', 'Other'),
  ('jessnail', 'Tools & supplies', 'Tools & supplies'),
  ('kaaral', 'Hair care & color', 'Hair care & color'),
  ('kapous', 'Hair care & color', 'Hair care & color'),
  ('kaypro', 'Hair care & color', 'Hair care & color'),
  ('kinetics', 'Nail polish & gel', 'Nail'),
  ('kiss', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('konad', 'Nail art & decor', 'Nail'),
  ('kosmekka', 'Tools & supplies', 'Tools & supplies'),
  ('lador', 'Hair care & color', 'Hair care & color'),
  ('levissime', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('levrana', 'Skin care & makeup', 'Skin care & makeup'),
  ('lianail', 'Nail polish & gel', 'Nail'),
  ('limoni', 'Skin care & makeup', 'Skin care & makeup'),
  ('lovely', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('marathon', 'Tools & supplies', 'Tools & supplies'),
  ('markell', 'Skin care & makeup', 'Skin care & makeup'),
  ('masura', 'Nail polish & gel', 'Nail'),
  ('matrix', 'Hair care & color', 'Hair care & color'),
  ('max', 'Tools & supplies', 'Tools & supplies'),
  ('metzger', 'Tools & supplies', 'Tools & supplies'),
  ('milv', 'Nail art & decor', 'Nail'),
  ('missha', 'Skin care & makeup', 'Skin care & makeup'),
  ('nagaraku', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('nitrimax', 'Tools & supplies', 'Tools & supplies'),
  ('oniq', 'Nail art & decor', 'Nail'),
  ('orly', 'Nail polish & gel', 'Nail'),
  ('pnb', 'Nail polish & gel', 'Nail'),
  ('polarus', 'Tools & supplies', 'Tools & supplies'),
  ('pole', 'Other', 'Other'),
  ('refectocil', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('rosi', 'Nail polish & gel', 'Nail'),
  ('roubloff', 'Other', 'Other'),
  ('runail', 'Nail polish & gel', 'Nail'),
  ('severina', 'Other', 'Other'),
  ('shary', 'Skin care & makeup', 'Skin care & makeup'),
  ('shik', 'Skin care & makeup', 'Skin care & makeup'),
  ('skinlite', 'Skin care & makeup', 'Skin care & makeup'),
  ('smart', 'Tools & supplies', 'Tools & supplies'),
  ('solomeya', 'Tools & supplies', 'Tools & supplies'),
  ('sophin', 'Other', 'Other'),
  ('staleks', 'Tools & supplies', 'Tools & supplies'),
  ('strong', 'Tools & supplies', 'Tools & supplies'),
  ('sunuv', 'Tools & supplies', 'Tools & supplies'),
  ('swarovski', 'Nail art & decor', 'Nail'),
  ('thuya', 'Brows, lashes & waxing', 'Brows, lashes & waxing'),
  ('uno', 'Nail polish & gel', 'Nail'),
  ('uskusi', 'Nail polish & gel', 'Nail'),
  ('yoko', 'Tools & supplies', 'Tools & supplies'),
  ('zeitun', 'Hair care & color', 'Hair care & color'),
  ('zinger', 'Tools & supplies', 'Tools & supplies')
]);

-- Check: all 85 brands are mapped (missing_brands should be 0)
SELECT
  (SELECT COUNT(*) FROM `ecommerce.brand_category`) AS mapped_brands,
  (SELECT COUNT(DISTINCT brand) FROM `ecommerce.brand_week_model`
   WHERE brand NOT IN (SELECT brand FROM `ecommerce.brand_category`)) AS missing_brands;


-- ---------------------------------------------------------------------
-- C-3. Brand price level (used to check whether category differences are really price differences)
--      - Only products viewed during the analysis period (20 full weeks)
--      - Average each product's price first, then take the median across the brand's products
--        (computed per product so that one heavily viewed product does not drive the price level)
--      - Products with a price of 0 are excluded
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.brand_price` AS
WITH product_price AS (
  SELECT brand, product_id, AVG(price) AS price
  FROM `ecommerce.clean`
  WHERE event_type = 'view'
    AND price > 0
    AND DATE_TRUNC(DATE(event_time), WEEK(MONDAY))
        IN (SELECT DISTINCT week_start FROM `ecommerce.brand_week_model`)
    AND brand IN (SELECT DISTINCT brand FROM `ecommerce.brand_week_model`)
  GROUP BY brand, product_id
)
SELECT
  brand,
  COUNT(*)                                   AS n_products,
  APPROX_QUANTILES(price, 100)[OFFSET(50)]   AS median_price,
  ROUND(AVG(price), 2)                       AS mean_price
FROM product_price
GROUP BY brand;


-- ---------------------------------------------------------------------
-- C-4. Final analysis table (one row = one brand in one week)
--      Adds category and price level to brand_week_model from B-4
--      - pre_bf_week : 1 for the week before Black Friday (week of 2019-11-18)
--      - bf_week     : 1 for the week containing Black Friday (2019-11-29)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE `ecommerce.brand_week_category` AS
SELECT
  m.brand,
  c.category_main,
  c.category_nail,
  m.week_start,
  m.week_index,
  IF(m.week_start = DATE '2019-11-18', 1, 0) AS pre_bf_week,
  m.bf_week,
  m.month,
  m.view_users,
  m.purchase_users,
  m.conv_rate,
  m.emp_logit,
  p.median_price,
  p.n_products
FROM `ecommerce.brand_week_model` AS m
JOIN `ecommerce.brand_category`   AS c USING (brand)
JOIN `ecommerce.brand_price`      AS p USING (brand)
ORDER BY m.brand, m.week_start;


-- ---------------------------------------------------------------------
-- C-5. Checks and export
-- ---------------------------------------------------------------------

-- (1) Overall check: 85 brands, 20 weeks, 1,700 rows, 85 rows each for the pre-BF week and the BF week
SELECT
  COUNT(DISTINCT brand)      AS n_brands,
  COUNT(DISTINCT week_start) AS n_weeks,
  COUNT(*)                   AS n_rows,
  SUM(pre_bf_week)           AS pre_bf_rows,
  SUM(bf_week)               AS bf_rows,
  COUNTIF(median_price IS NULL) AS missing_price
FROM `ecommerce.brand_week_category`;

-- (2) Observations per category (obs = brands × 20 weeks)
--     Check that no category has fewer than 5 brands
SELECT
  category_main,
  COUNT(DISTINCT brand)                               AS n_brands,
  COUNT(*)                                            AS obs,
  SUM(view_users)                                     AS viewers,
  SUM(purchase_users)                                 AS buyers,
  SUM(IF(pre_bf_week = 1, purchase_users, 0))         AS buyers_pre_bf_week,
  COUNTIF(purchase_users = 0)                         AS zero_purchase_weeks,
  ROUND(SAFE_DIVIDE(SUM(purchase_users), SUM(view_users)), 4) AS conv_rate
FROM `ecommerce.brand_week_category`
GROUP BY category_main
ORDER BY obs DESC;

-- (3) Brand size and price level by category (how much category is mixed up with size and price)
WITH brand_level AS (
  SELECT
    brand,
    ANY_VALUE(category_main) AS category_main,
    AVG(view_users)          AS avg_weekly_viewers,
    ANY_VALUE(median_price)  AS median_price
  FROM `ecommerce.brand_week_category`
  GROUP BY brand
)
SELECT
  category_main,
  COUNT(*)                                                    AS n_brands,
  ROUND(APPROX_QUANTILES(avg_weekly_viewers, 100)[OFFSET(50)]) AS median_weekly_viewers,
  ROUND(APPROX_QUANTILES(median_price, 100)[OFFSET(50)], 2)    AS median_brand_price
FROM brand_level
GROUP BY category_main
ORDER BY n_brands DESC;

-- (4) Full data for Python → save as brand_week_category.csv
SELECT *
FROM `ecommerce.brand_week_category`
ORDER BY brand, week_start;
