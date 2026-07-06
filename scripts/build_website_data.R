#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(dplyr)
  library(jsonlite)
  library(lubridate)
  library(readr)
  library(tidyr)
})

as_numeric_column <- function(value) {
  if (is.character(value)) {
    parse_number(value)
  } else {
    as.numeric(value)
  }
}

stars_for_p <- function(p_value) {
  case_when(
    is.na(p_value) ~ "",
    p_value < 0.001 ~ "***",
    p_value < 0.01 ~ "**",
    p_value < 0.05 ~ "*",
    p_value < 0.1 ~ "+",
    TRUE ~ ""
  )
}

clean_records <- function(data) {
  data %>%
    mutate(across(where(is.factor), as.character)) %>%
    as.data.frame()
}

out_dir <- "docs/data"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

panel_long <- read_csv("data/processed/share_of_search_outcome_panel.csv", show_col_types = FALSE) %>%
  mutate(
    wave_date = as.Date(wave_date),
    percentage_1 = as_numeric_column(percentage_1),
    share_of_search = as_numeric_column(share_of_search)
  )

panel_wide <- panel_long %>%
  select(category_name, brand_name, wave_date, std_question, percentage_1, share_of_search) %>%
  pivot_wider(names_from = std_question, values_from = percentage_1) %>%
  arrange(category_name, brand_name, wave_date)

months <- panel_wide %>%
  distinct(wave_date) %>%
  arrange(wave_date) %>%
  mutate(month = as.character(wave_date))

brand_category_lookup <- panel_wide %>%
  group_by(category_name, brand_name) %>%
  summarise(
    first_observed_month = min(wave_date, na.rm = TRUE),
    last_observed_month = max(wave_date, na.rm = TRUE),
    observed_months = n_distinct(wave_date),
    .groups = "drop"
  ) %>%
  arrange(first_observed_month, category_name, brand_name) %>%
  mutate(
    pair_id = row_number(),
    pair_label = paste(brand_name, category_name, sep = " | "),
    first_observed_month = as.character(first_observed_month),
    last_observed_month = as.character(last_observed_month)
  )

panel_records <- panel_wide %>%
  inner_join(brand_category_lookup, by = c("category_name", "brand_name")) %>%
  transmute(
    pair_id,
    category = category_name,
    brand = brand_name,
    month = as.character(wave_date),
    share = share_of_search,
    awareness = PROMPTED_AWARENESS,
    consideration = CONSIDERATION,
    preference = PREFERENCE
  )

summary_stats <- list(
  categories = n_distinct(panel_wide$category_name),
  brands = n_distinct(panel_wide$brand_name),
  brand_categories = n_distinct(paste(panel_wide$category_name, panel_wide$brand_name)),
  months = n_distinct(panel_wide$wave_date),
  first_month = as.character(min(panel_wide$wave_date, na.rm = TRUE)),
  latest_month = as.character(max(panel_wide$wave_date, na.rm = TRUE)),
  panel_rows = nrow(panel_long)
)

outcome_labels <- c(
  "PROMPTED_AWARENESS" = "Prompted awareness",
  "CONSIDERATION" = "Consideration",
  "PREFERENCE" = "Preference"
)

outcome_order <- c("Prompted awareness", "Consideration", "Preference")

panel_for_correlations <- panel_long %>%
  mutate(
    outcome_label = factor(recode(std_question, !!!outcome_labels), levels = outcome_order)
  )

smoothing_months <- 6
latest_month <- max(panel_for_correlations$wave_date, na.rm = TRUE)
static_start_month <- latest_month %m-% months(smoothing_months - 1)
prior_end_month <- latest_month %m-% months(12)
prior_start_month <- prior_end_month %m-% months(smoothing_months - 1)

average_window <- function(data, start_month, end_month, prefix) {
  data %>%
    filter(wave_date >= start_month, wave_date <= end_month) %>%
    group_by(category_name, brand_name, std_question, outcome_label) %>%
    summarise(
      "{prefix}_percentage" := mean(percentage_1, na.rm = TRUE),
      "{prefix}_share_of_search" := mean(share_of_search, na.rm = TRUE),
      "{prefix}_n_months" := n_distinct(wave_date),
      .groups = "drop"
    )
}

static_data <- panel_for_correlations %>%
  average_window(static_start_month, latest_month, "avg") %>%
  rename(
    percentage = avg_percentage,
    share = avg_share_of_search,
    n_months = avg_n_months
  ) %>%
  filter(!is.na(percentage), !is.na(share), share > 0) %>%
  mutate(log_share = log(share))

prior_window <- panel_for_correlations %>%
  average_window(prior_start_month, prior_end_month, "prior")

latest_window <- panel_for_correlations %>%
  average_window(static_start_month, latest_month, "latest")

dynamic_data <- prior_window %>%
  inner_join(
    latest_window,
    by = c("category_name", "brand_name", "std_question", "outcome_label")
  ) %>%
  mutate(
    change_share = latest_share_of_search - prior_share_of_search,
    change_log_share = log(latest_share_of_search) - log(prior_share_of_search),
    change_percentage = latest_percentage - prior_percentage
  ) %>%
  filter(is.finite(change_log_share), !is.na(change_percentage))

make_line <- function(data, x_col, y_col, transform_x = identity, n = 80) {
  if (nrow(data) < 3) {
    return(tibble(x = numeric(), y = numeric()))
  }
  x <- data[[x_col]]
  y <- data[[y_col]]
  valid <- is.finite(x) & is.finite(y)
  x <- x[valid]
  y <- y[valid]
  if (length(x) < 3 || length(unique(x)) < 2) {
    return(tibble(x = numeric(), y = numeric()))
  }
  fit <- lm(y ~ x)
  x_grid <- seq(min(x), max(x), length.out = n)
  tibble(
    x = transform_x(x_grid),
    y = as.numeric(predict(fit, newdata = data.frame(x = x_grid)))
  )
}

static_coefficients <- read_csv("analysis/correlations/static_regression_coefficients.csv", show_col_types = FALSE) %>%
  mutate(stars = stars_for_p(p_value))

dynamic_coefficients <- read_csv("analysis/correlations/dynamic_regression_coefficients.csv", show_col_types = FALSE) %>%
  mutate(stars = stars_for_p(p_value))

static_scatter <- static_data %>%
  transmute(
    outcome = as.character(outcome_label),
    category = category_name,
    brand = brand_name,
    x = share,
    y = percentage,
    n_months
  )

dynamic_scatter <- dynamic_data %>%
  transmute(
    outcome = as.character(outcome_label),
    category = category_name,
    brand = brand_name,
    x = change_log_share,
    raw_share_change = change_share,
    y = change_percentage,
    prior_share = prior_share_of_search,
    latest_share = latest_share_of_search,
    prior_percentage,
    latest_percentage
  )

static_lines <- static_data %>%
  group_by(outcome_label) %>%
  group_modify(~ make_line(.x, "log_share", "percentage", exp)) %>%
  ungroup() %>%
  transmute(outcome = as.character(outcome_label), x, y)

dynamic_lines <- dynamic_data %>%
  group_by(outcome_label) %>%
  group_modify(~ make_line(.x, "change_log_share", "change_percentage")) %>%
  ungroup() %>%
  transmute(outcome = as.character(outcome_label), x, y)

raw_trends <- read_csv("data/google_trends/google_trends_monthly_long.csv", show_col_types = FALSE) %>%
  mutate(month = as.Date(month))

normalization_category <- "Cafes"
normalization_raw <- raw_trends %>%
  filter(raw_category_name == normalization_category) %>%
  group_by(request_id, chunk_index, term, term_role, month) %>%
  summarise(interest = mean(interest, na.rm = TRUE), .groups = "drop") %>%
  arrange(chunk_index, term, month) %>%
  mutate(month = as.character(month))

normalization_terms <- normalization_raw %>%
  distinct(request_id, chunk_index, term, term_role) %>%
  arrange(chunk_index, desc(term_role == "bridge"), term)

shocks <- read_csv("analysis/shocks/detected_shocks.csv", show_col_types = FALSE) %>%
  mutate(shock_month = as.Date(shock_month)) %>%
  arrange(desc(abs(log_share_change))) %>%
  mutate(
    shock_month = as.character(shock_month),
    direction = if_else(log_share_change >= 0, "Positive", "Negative")
  )

shock_did <- read_csv("analysis/shocks/stacked_event_study_did_estimates.csv", show_col_types = FALSE)

shock_coefficients <- read_csv("analysis/shocks/stacked_event_study_coefficients.csv", show_col_types = FALSE) %>%
  transmute(
    direction = shock_direction,
    outcome = variable_label,
    relative_month,
    estimate,
    conf_low,
    conf_high
  )

stacked_panel <- read_csv("analysis/shocks/stacked_event_study_panel.csv", show_col_types = FALSE) %>%
  mutate(wave_date = as.Date(wave_date))

example_index <- read_csv("analysis/shocks/chart_examples/plotted_shock_examples.csv", show_col_types = FALSE)
case_study_id <- example_index %>%
  filter(shock_direction == "Positive shock") %>%
  arrange(desc(presentation_score)) %>%
  slice(1) %>%
  pull(shock_id)

case_study_meta <- shocks %>%
  filter(shock_id == case_study_id) %>%
  slice(1)

case_study <- stacked_panel %>%
  filter(shock_id == case_study_id) %>%
  select(
    shock_id,
    category_name,
    brand_name,
    treated,
    relative_month,
    share_of_search,
    PROMPTED_AWARENESS,
    CONSIDERATION,
    PREFERENCE
  ) %>%
  pivot_longer(
    cols = c(share_of_search, PROMPTED_AWARENESS, CONSIDERATION, PREFERENCE),
    names_to = "variable",
    values_to = "value"
  ) %>%
  mutate(
    outcome = recode(
      variable,
      "share_of_search" = "Share of search",
      "PROMPTED_AWARENESS" = "Prompted awareness",
      "CONSIDERATION" = "Consideration",
      "PREFERENCE" = "Preference"
    ),
    group = if_else(treated == 1, "Treated", "Control average")
  ) %>%
  group_by(relative_month, outcome, group) %>%
  summarise(value = mean(value, na.rm = TRUE), .groups = "drop")

shock_examples <- example_index %>%
  arrange(desc(presentation_score)) %>%
  transmute(
    shock_id,
    direction = shock_direction,
    category = category_name,
    brand = brand_name,
    shock_month = as.character(as.Date(shock_month)),
    log_share_change,
    percent_change = percent_change_in_six_month_average_share,
    controls = n_controls,
    did_share_of_search,
    did_prompted_awareness,
    did_consideration,
    did_preference,
    output_path = gsub("^analysis/", "../analysis/", output_path)
  )

anomaly_summary <- list(
  leading_flags = nrow(read_csv("data/quality/leading_zero_outcome_anomalies.csv", show_col_types = FALSE)),
  trailing_flags = nrow(read_csv("data/quality/trailing_zero_outcome_anomalies.csv", show_col_types = FALSE)),
  dropped_rows = nrow(read_csv("data/processed/dropped_anomalous_outcome_rows.csv", show_col_types = FALSE))
)

site_data <- list(
  generated_at = as.character(Sys.time()),
  summary = summary_stats,
  anomaly_summary = anomaly_summary,
  windows = list(
    static_start = as.character(static_start_month),
    latest = as.character(latest_month),
    prior_start = as.character(prior_start_month),
    prior_end = as.character(prior_end_month)
  ),
  outcomes = outcome_order,
  months = months$month,
  brand_categories = clean_records(brand_category_lookup),
  panel = clean_records(panel_records),
  correlations = list(
    static = list(
      points = clean_records(static_scatter),
      lines = clean_records(static_lines),
      coefficients = clean_records(static_coefficients)
    ),
    dynamic = list(
      points = clean_records(dynamic_scatter),
      lines = clean_records(dynamic_lines),
      coefficients = clean_records(dynamic_coefficients)
    )
  ),
  normalization = list(
    category = normalization_category,
    terms = clean_records(normalization_terms),
    raw = clean_records(normalization_raw)
  ),
  shocks = list(
    detected = clean_records(shocks),
    did = clean_records(shock_did),
    coefficients = clean_records(shock_coefficients),
    examples = clean_records(shock_examples),
    case_study_meta = clean_records(case_study_meta),
    case_study = clean_records(case_study)
  )
)

write_json(
  site_data,
  file.path(out_dir, "site_data.json"),
  dataframe = "rows",
  auto_unbox = TRUE,
  digits = 8,
  na = "null",
  pretty = TRUE
)

cat("Wrote ", file.path(out_dir, "site_data.json"), "\n", sep = "")
cat("Panel brand-categories: ", summary_stats$brand_categories, "\n", sep = "")
cat("Static points: ", nrow(static_scatter), "\n", sep = "")
cat("Dynamic points: ", nrow(dynamic_scatter), "\n", sep = "")
cat("Shocks: ", nrow(shocks), "\n", sep = "")
