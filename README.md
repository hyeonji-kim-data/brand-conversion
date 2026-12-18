# Comparing the Pre-Black Friday Rise in Conversion Across Product Categories with Linear Mixed-Effects Models

Did every kind of product sell better before Black Friday, or only a few? Using 20 weeks of clickstream data from an online cosmetics store, this project compares how much conversion rose in the week before Black Friday across six product categories, and checks whether apparent category differences come from brand size or price instead.

**Found that conversion was higher in the week before Black Friday in all six categories (+2.2 to +3.4 percentage points), with no clear difference between categories, and that differences in usual conversion between categories were partly associated with price.**

- **Tools:** SQL (BigQuery), Python (pandas, NumPy, statsmodels, matplotlib)
- **Methods:** linear mixed-effects models with brand-level random intercepts and time slopes; likelihood-ratio tests; pairwise comparisons with Holm-adjusted p-values; sensitivity analyses
- **Portfolio page:** [link](https://hyeonji-kim-data.github.io/brand.html)

## Goal

1. Does usual conversion differ across product categories?
2. Does the rise in conversion in the week before Black Friday differ across categories?
3. Do any category differences remain after accounting for brand size and price level?

## Data

Public [eCommerce Events History in Cosmetics Shop](https://www.kaggle.com/datasets/mkechinov/ecommerce-events-history-in-cosmetics-shop) dataset (Kaggle; collected by Open CDP), provided by REES46 Marketing Platform. The raw files are not included here; download the five monthly CSVs and load them into BigQuery as described in [How to run](#how-to-run). The processed table built from them, `data/brand_week_category.csv`, is included.

| File | Size | Use in this project |
| --- | --- | --- |
| `2019-Oct.csv` to `2020-Feb.csv` | 20,692,840 rows × 9 (all five files) | Raw events: view, cart, remove from cart, purchase, with time, product, category code, brand, price, and user |
| `brand_week_category.csv` | 1,700 × 14 | Analysis table: one row per brand per week with viewers, buyers, category, and price level |

- **Cleaning:** removed 1,109,098 exact duplicate rows and 124 rows with negative prices, leaving 19,583,618 events.
- **Unit:** one brand in one week (weeks start on Monday). Only full 7-day weeks are used (2019-10-07 to 2020-02-17, 20 weeks).
- **Outcome:** weekly view-to-purchase conversion: users who viewed the brand, and of those, users who bought from the brand after viewing in the same week. Modeled as an empirical logit, log((buyers + 0.5) / (viewers − buyers + 0.5)).
- **Sample:** 85 brands present in all 20 weeks with at least 100 viewers every week (1,700 brand-weeks), to keep weekly rates stable.
- **Categories:** brands were first assigned by what they sell, then checked against the product category codes each brand was most often viewed under. Brands sharing codes with clearly classified brands were placed in the same category. This gave six categories of 7 to 19 brands; 9 brands without sufficient evidence were kept in the model as "Other" but excluded from comparisons.
- **Brand size and price:** size is the log of a brand's average weekly viewers; price is the log of the median price of its viewed products (each product's average price first, then the median across products). Both are centered on the brand average.

## Analysis

| Step | Where | What it does |
| --- | --- | --- |
| A–B | `sql/category_pipeline.sql` | Combine and clean the monthly tables, build the brand-week panel, compare inclusion thresholds |
| C | `sql/category_pipeline.sql` | Check each brand's most-viewed category codes, map brands to categories, compute price level, export the analysis table |
| 1–4 | notebook | Check the data, build variables, count observations per category, compare brand size and price by category, plot weekly conversion |
| 5–6 | notebook | Fit and compare the three models, check residuals |
| 7–8 | notebook | Estimate category baselines and rises in percentage points, compare all category pairs |
| 9–10 | notebook | Sensitivity analyses and summary |

- **Models:** each brand has its own random intercept and time slope, `(1 + time | brand)`.
  - **C0:** `logit(conversion) ~ time + pre_BF + BF + category`
  - **C1:** C0 + `category × pre_BF` (a separate pre-Black Friday rise for each category)
  - **C2:** C1 + `size + size × pre_BF + price + price × pre_BF`

  `pre_BF` and `BF` equal 1 only in the week before Black Friday (week of 2019-11-18) and the Black Friday week (week of 2019-11-25). The reference category is Nail polish & gel, the category with the most brands. Models are compared with ML and reported with REML (statsmodels `MixedLM`).
- **Testing:** a likelihood-ratio test of whether the pre-Black Friday rise differs across categories, then all 15 category pairs compared on baseline conversion and on the rise, with Holm-adjusted p-values (Benjamini–Hochberg as a reference).
- **Reading the estimates:** category estimates are for a brand of average size and price, at the week's point in the 20-week trend, converted from logit to percentage points. 95% confidence intervals for the rise in percentage points come from 10,000 simulations of the model estimates (seed 42), so they reflect uncertainty in both the usual rate and the rise; intervals for pairwise differences are Wald intervals on the logit scale. Intervals are not adjusted for multiple comparisons.
- **Sensitivity analysis:** merging the two nail categories, random intercepts only, excluding 14 traffic-spike or zero-purchase weeks, and replacing the straight-line time trend with weekly effects.
- **Interpretation:** this is observational data without discount or promotion records, so results describe patterns, not causes.

## Results

### 1. Observations and weekly pattern (steps 3–4)

| Category | Brands | Brand-weeks | Median brand price |
| --- | --- | --- | --- |
| Nail polish & gel | 19 | 380 | 5.5 |
| Tools & supplies | 18 | 360 | 8.1 |
| Skin care & makeup | 12 | 240 | 6.6 |
| Brows, lashes & waxing | 10 | 200 | 6.9 |
| Hair care & color | 10 | 200 | 9.0 |
| Nail art & decor | 7 | 140 | 1.6 |
| Other (not compared) | 9 | 180 | 4.2 |

No category had fewer than 5 brands. Every category, including Other, had its highest pooled conversion in the week before Black Friday.

<img src="outputs/main/fig2_weekly_conversion_by_category.png" width="650" alt="Weekly conversion by category, peaking in the week before Black Friday">

### 2. Rise before Black Friday by category (steps 5, 7)

<img src="outputs/main/fig4_category_lift.png" width="650" alt="Rise in conversion before Black Friday by product category">

| Category | Usual conversion | Rise before Black Friday | 95% CI of the rise |
| --- | --- | --- | --- |
| Nail polish & gel | 6.3% | +2.8 pp | 1.6 to 4.2 |
| Tools & supplies | 6.1% | +3.3 pp | 2.0 to 5.0 |
| Skin care & makeup | 5.3% | +2.9 pp | 1.5 to 4.6 |
| Brows, lashes & waxing | 6.7% | +3.0 pp | 1.4 to 5.1 |
| Hair care & color | 4.3% | +3.4 pp | 2.0 to 5.2 |
| Nail art & decor | 4.8% | +2.2 pp | 0.7 to 4.3 |

Estimates from C2, for a brand of average size and price. Every interval is above zero. The overall test found no clear difference in the rise across categories (C2: LR = 4.7, df = 6, p = 0.58; C1: p = 0.66).

### 3. Price and usual conversion (step 5)

| Model | AIC (ML) |
| --- | --- |
| C0: category baselines | 1277.0 |
| C1: + category-specific rise | 1284.9 |
| C2: + size and price | 1230.0 |

- Adding size and price improved the fit (C1 vs. C2: LR = 62.9, df = 4, p < 0.001).
- Brands with higher prices tended to have lower usual conversion: outside the week before Black Friday, a brand with twice the price had about 0.74 times the odds of conversion (95% CI 0.70 to 0.80; log-price coefficient −0.43). Brand size showed no clear relationship (0.00, 95% CI −0.09 to 0.10), and neither size nor price clearly changed the pre-Black Friday rise.
- After accounting for price, Nail art & decor's estimated usual conversion fell from 7.8% to 4.8%, and Tools & supplies' rose from 4.4% to 6.1%.

### 4. Pairwise comparisons (step 8)

| Comparison | Pairs | Unadjusted p < 0.05 | Holm-adjusted p < 0.05 |
| --- | --- | --- | --- |
| Usual conversion | 15 | 3 (all involving Hair care & color) | 0 |
| Rise before Black Friday | 15 | 0 | 0 |

Hair care & color tended to have lower usual conversion than Nail polish & gel, Brows, lashes & waxing, and Tools & supplies (unadjusted p = 0.009 to 0.018), but none of these remained significant after Holm adjustment.

### 5. Sensitivity analysis (step 9)

| Setting | Result |
| --- | --- |
| Nail polish & gel and Nail art & decor merged into Nail | Same conclusion (overall test p = 0.59; 0 of 10 pairs after Holm adjustment) |
| Random intercepts only | Category rises nearly unchanged |
| Excluding 14 traffic-spike or zero-purchase weeks | Category rises nearly unchanged |
| Weekly effects instead of a straight-line trend | Differences from the reference nearly unchanged (overall test p = 0.68) |

## Decision implications and limitations

**Proposals**

1. **Timing:** plan pre-Black Friday campaigns and stock across the whole store rather than for particular categories, since the rise appeared in every category with a similar size. Checking whether the pattern repeats in other years would strengthen this.
2. **Comparison:** take price into account when comparing category performance; categories with cheaper products can look better simply because of price.

**Limitations**

- Category assignment involved judgment; two category versions gave the same conclusion, but misclassified brands could blur differences.
- Each category had 7 to 19 brands, so intervals are wide. No significant difference means the data could not separate the categories, not that they are the same.
- Conversion was modeled as an empirical logit in a linear model; a binomial mixed-effects model on purchase counts would be more direct.
- The data has no discount or promotion information, so it cannot show what drove the rise, and the results come from one store in one season.

## How to run

1. Download the five monthly CSVs from Kaggle and load them into BigQuery as `ecommerce.2019_oct`, `ecommerce.2019_nov`, `ecommerce.2019_dec`, `ecommerce.2020_jan`, and `ecommerce.2020_feb`.
2. Run `sql/category_pipeline.sql` from top to bottom, then save the last query in step C-5 as `data/brand_week_category.csv`. (The file is already included, so this step is optional.)
3. `pip install -r requirements.txt` (tested on Python 3.15.2).
4. Run `brand_category_analysis.ipynb`. Outputs are saved to `outputs/main/`; set `CATEGORY_SCHEME = "nail"` to run the merged-nail version into `outputs/nail/`.

## Repository structure

```
brand-conversion/
├── README.md
├── requirements.txt
├── brand_category_analysis.ipynb   # analysis notebook
├── sql/
│   └── category_pipeline.sql       # BigQuery: cleaning, brand-week panel, categories, price
├── data/
│   └── brand_week_category.csv     # analysis table, created by the SQL
└── outputs/
    ├── main/                       # figures, tables, and summary.txt (6 categories)
    └── nail/                       # same for the merged-nail version
```


## References

Kechinov, M. eCommerce Events History in Cosmetics Shop [Data set]. Kaggle. https://www.kaggle.com/datasets/mkechinov/ecommerce-events-history-in-cosmetics-shop

Holm, S. (1979). A simple sequentially rejective multiple test procedure. *Scandinavian Journal of Statistics, 6*(2), 65–70.

Benjamini, Y., & Hochberg, Y. (1995). Controlling the false discovery rate: A practical and powerful approach to multiple testing. *Journal of the Royal Statistical Society: Series B, 57*(1), 289–300.
