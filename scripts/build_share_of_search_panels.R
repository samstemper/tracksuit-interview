#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(lubridate)
})

as_numeric_column <- function(value) {
  if (is.character(value)) {
    parse_number(value)
  } else {
    as.numeric(value)
  }
}

trends_path <- "data/google_trends/google_trends_monthly_long.csv"
sample_path <- "sample-category-data.csv"
anomaly_flags_path <- "data/quality/leading_zero_outcome_anomalies.csv"
trailing_anomaly_flags_path <- "data/quality/trailing_zero_outcome_anomalies.csv"
out_dir <- "data/processed"
share_path <- file.path(out_dir, "share_of_search_panel.csv")
outcome_path <- file.path(out_dir, "share_of_search_outcome_panel.csv")
diagnostics_path <- file.path(out_dir, "share_of_search_diagnostics.csv")
outcome_drop_path <- file.path(out_dir, "dropped_anomalous_outcome_rows.csv")

dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

trends <- read_csv(trends_path, show_col_types = FALSE) %>%
  mutate(
    month = as.Date(month),
    renormalized_interest = if_else(
      is.na(bridge_interest) | bridge_interest == 0,
      NA_real_,
      100 * interest / bridge_interest
    )
  )

share_panel <- trends %>%
  group_by(raw_category_name, raw_brand_name, term, month) %>%
  summarise(
    renormalized_interest = mean(renormalized_interest, na.rm = TRUE),
    raw_search_interest = mean(interest, na.rm = TRUE),
    n_source_requests = n_distinct(request_id),
    n_non_missing_reference_months = sum(!is.na(bridge_interest) & bridge_interest != 0),
    is_bridge_brand = any(term_role == "bridge"),
    bridge_brand = first(bridge_brand),
    bridge_search_term = first(bridge_search_term),
    .groups = "drop"
  ) %>%
  mutate(
    renormalized_interest = if_else(
      is.nan(renormalized_interest),
      NA_real_,
      renormalized_interest
    )
  ) %>%
  group_by(raw_category_name, month) %>%
  mutate(
    category_total_renormalized_interest = sum(
      renormalized_interest,
      na.rm = TRUE
    ),
    share_of_search = if_else(
      category_total_renormalized_interest > 0 &
        !is.na(renormalized_interest),
      renormalized_interest / category_total_renormalized_interest,
      NA_real_
    )
  ) %>%
  ungroup() %>%
  transmute(
    category_name = raw_category_name,
    brand_name = raw_brand_name,
    search_term = term,
    month,
    renormalized_interest,
    category_total_renormalized_interest,
    share_of_search,
    raw_search_interest,
    n_source_requests,
    n_non_missing_reference_months,
    is_bridge_brand,
    bridge_brand,
    bridge_search_term
  ) %>%
  arrange(category_name, brand_name, month)

sample_data <- read_csv(sample_path, show_col_types = FALSE) %>%
  rename_with(tolower) %>%
  mutate(
    wave_date = as.Date(wave_date),
    weight_1 = as_numeric_column(weight_1),
    base_weight_1 = as_numeric_column(base_weight_1),
    percentage_1 = as_numeric_column(percentage_1)
  )

if (file.exists(anomaly_flags_path)) {
  leading_anomaly_flags <- read_csv(anomaly_flags_path, show_col_types = FALSE) %>%
    filter(matches_primary_pattern) %>%
    transmute(
      category_name,
      brand_name,
      anomaly_first_nonzero_month = as.Date(first_nonzero_month)
    )
} else {
  leading_anomaly_flags <- tibble(
    category_name = character(),
    brand_name = character(),
    anomaly_first_nonzero_month = as.Date(character())
  )
}

if (file.exists(trailing_anomaly_flags_path)) {
  trailing_anomaly_flags <- read_csv(trailing_anomaly_flags_path, show_col_types = FALSE) %>%
    filter(matches_trailing_pattern) %>%
    transmute(
      category_name,
      brand_name,
      anomaly_zero_tail_start_month = as.Date(zero_tail_start_month)
    )
} else {
  trailing_anomaly_flags <- tibble(
    category_name = character(),
    brand_name = character(),
    anomaly_zero_tail_start_month = as.Date(character())
  )
}

sample_with_anomaly_flags <- sample_data %>%
  left_join(leading_anomaly_flags, by = c("category_name", "brand_name")) %>%
  left_join(trailing_anomaly_flags, by = c("category_name", "brand_name")) %>%
  mutate(
    drop_for_leading_zero_anomaly = !is.na(anomaly_first_nonzero_month) &
      wave_date < anomaly_first_nonzero_month,
    drop_for_trailing_zero_anomaly = !is.na(anomaly_zero_tail_start_month) &
      wave_date >= anomaly_zero_tail_start_month,
    drop_for_any_outcome_anomaly =
      drop_for_leading_zero_anomaly | drop_for_trailing_zero_anomaly,
    outcome_anomaly_reason = case_when(
      drop_for_leading_zero_anomaly & drop_for_trailing_zero_anomaly ~
        "leading_zero_prefix_and_trailing_zero_tail",
      drop_for_leading_zero_anomaly ~ "leading_zero_prefix",
      drop_for_trailing_zero_anomaly ~ "trailing_zero_tail",
      TRUE ~ NA_character_
    )
  )

dropped_outcome_rows <- sample_with_anomaly_flags %>%
  filter(drop_for_any_outcome_anomaly) %>%
  arrange(category_name, brand_name, wave_date, std_question)

clean_sample_data <- sample_with_anomaly_flags %>%
  filter(!drop_for_any_outcome_anomaly) %>%
  select(
    -anomaly_first_nonzero_month,
    -anomaly_zero_tail_start_month,
    -drop_for_leading_zero_anomaly,
    -drop_for_trailing_zero_anomaly,
    -drop_for_any_outcome_anomaly,
    -outcome_anomaly_reason
  )

outcome_panel <- clean_sample_data %>%
  left_join(
    share_panel,
    by = c(
      "category_name" = "category_name",
      "brand_name" = "brand_name",
      "wave_date" = "month"
    )
  ) %>%
  arrange(category_name, brand_name, wave_date, std_question)

share_diagnostics <- share_panel %>%
  group_by(category_name, month) %>%
  summarise(
    n_brands_with_search = n_distinct(brand_name[!is.na(share_of_search)]),
    share_sum = sum(share_of_search, na.rm = TRUE),
    min_share = min(share_of_search, na.rm = TRUE),
    max_share = max(share_of_search, na.rm = TRUE),
    n_missing_share = sum(is.na(share_of_search)),
    .groups = "drop"
  ) %>%
  mutate(
    min_share = if_else(is.infinite(min_share), NA_real_, min_share),
    max_share = if_else(is.infinite(max_share), NA_real_, max_share)
  )

write_csv(share_panel, share_path)
write_csv(outcome_panel, outcome_path)
write_csv(share_diagnostics, diagnostics_path)
write_csv(dropped_outcome_rows, outcome_drop_path)

cat("Wrote ", share_path, " (", nrow(share_panel), " rows)\n", sep = "")
cat("Wrote ", outcome_path, " (", nrow(outcome_panel), " rows)\n", sep = "")
cat("Wrote ", diagnostics_path, " (", nrow(share_diagnostics), " rows)\n", sep = "")
cat("Wrote ", outcome_drop_path, " (", nrow(dropped_outcome_rows), " rows)\n", sep = "")
cat("Applied leading anomaly brand-categories: ", nrow(leading_anomaly_flags), "\n", sep = "")
cat("Applied trailing anomaly brand-categories: ", nrow(trailing_anomaly_flags), "\n", sep = "")
cat(
  "Share sums by category-month range from ",
  min(share_diagnostics$share_sum, na.rm = TRUE),
  " to ",
  max(share_diagnostics$share_sum, na.rm = TRUE),
  "\n",
  sep = ""
)
cat(
  "Outcome rows with matched share_of_search: ",
  sum(!is.na(outcome_panel$share_of_search)),
  " / ",
  nrow(outcome_panel),
  "\n",
  sep = ""
)
