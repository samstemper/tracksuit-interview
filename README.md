# Tracksuit Share of Search Analysis

This repository contains my technical interview analysis for Tracksuit. The task
is described in [Instructions.md](./Instructions.md): explore whether Google
Trends search data and share of search can complement Tracksuit brand-tracking
survey metrics.

The presentation site is hosted at
[tracksuitinterview.samstemper.com](https://tracksuitinterview.samstemper.com).

## What This Project Does

The analysis combines two data sources:

- Tracksuit sample brand-tracking data with monthly prompted awareness,
  consideration, and preference by brand and category.
- Google Trends data for brand search terms in Australia, converted into
  category-level share of search.

Google Trends requests are limited to small groups of search terms, so brand
interest is collected in category-specific chunks, bridged through a common
reference brand, renormalized, and converted into share of search within each
category-month.

Before analysis, the survey panel is cleaned for leading and trailing all-zero
artifacts. Flagged leading-zero prefixes are dropped before the first non-zero
month; flagged trailing-zero tails are dropped from the first all-zero tail
month onward. These patterns appear to be erroneous entries in the Tracksuit
sample data rather than genuine brand-metric movements.

## Analysis Overview

The work is organized around three questions.

1. **Static correlation**  
   Do brands with higher share of search also have higher brand metrics? This
   uses latest six-month averages and cross-sectional regressions of each brand
   metric on log share of search, with standard errors clustered by category.

2. **Dynamic correlation**  
   Do year-over-year changes in share of search correlate with year-over-year
   changes in brand metrics? This compares the latest six-month average with
   the same six-month window one year earlier.

3. **Search shocks**  
   Do large positive movements in share of search lead later brand-metric
   movement? Shocks are defined as the first brand-category month where the log
   of six-month average share of search changes by at least 0.25. The event
   study stacks treated brand-categories against same-category controls with
   complete event windows.

At a high level, share of search contains meaningful signal: it correlates with
brand metrics in levels and changes, and large positive shocks appear to lead
later brand-metric improvements. The evidence is weaker for negative shocks.

## Key Files

- [Instructions.md](./Instructions.md): original take-home prompt.
- [sample-category-data.csv](./sample-category-data.csv): Tracksuit sample
  survey data.
- [scripts/google_trends_diffusion.py](./scripts/google_trends_diffusion.py):
  Google Trends collection, search-term mapping, and request planning.
- [scripts/build_website_outputs.R](./scripts/build_website_outputs.R):
  end-to-end R pipeline for cleaning, panel construction, analysis, and website
  data.
- [docs/](./docs): static website assets for the hosted presentation.

## Reproducing Outputs

After changing data, search-term mappings, or analysis code, rebuild the
downstream outputs with:

```sh
Rscript scripts/build_website_outputs.R
```

The website reads from `docs/data/site_data.json`, which is refreshed by that
pipeline.
