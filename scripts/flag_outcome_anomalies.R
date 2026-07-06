#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(tidyr)
})

sample_path <- "sample-category-data.csv"
out_dir <- "data/quality"
flags_path <- file.path(out_dir, "leading_zero_outcome_anomalies.csv")
details_path <- file.path(out_dir, "leading_zero_outcome_anomaly_months.csv")
trailing_flags_path <- file.path(out_dir, "trailing_zero_outcome_anomalies.csv")
trailing_details_path <- file.path(out_dir, "trailing_zero_outcome_anomaly_months.csv")
prompted_awareness_first_nonzero_threshold <- 0.10
prompted_awareness_before_zero_tail_threshold <- 0.10

dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

sample_data <- read_csv(sample_path, show_col_types = FALSE) %>%
  rename_with(tolower) %>%
  mutate(
    wave_date = as.Date(wave_date),
    percentage_1 = parse_number(percentage_1)
  )

series_summary <- sample_data %>%
  arrange(category_name, brand_name, std_question, wave_date) %>%
  group_by(category_name, brand_name, std_question) %>%
  summarise(
    first_month = min(wave_date),
    last_month = max(wave_date),
    n_months = n_distinct(wave_date),
    first_nonzero_month = if (any(percentage_1 != 0)) {
      min(wave_date[percentage_1 != 0])
    } else {
      as.Date(NA)
    },
    leading_zero_months = sum(wave_date < first_nonzero_month & percentage_1 == 0),
    all_values_before_first_nonzero_are_zero = if_else(
      is.na(first_nonzero_month),
      FALSE,
      all(percentage_1[wave_date < first_nonzero_month] == 0)
    ),
    max_after_first_nonzero = if (any(percentage_1 != 0)) {
      max(percentage_1[wave_date >= first_nonzero_month], na.rm = TRUE)
    } else {
      NA_real_
    },
    value_at_first_nonzero_month = if (any(percentage_1 != 0)) {
      percentage_1[wave_date == first_nonzero_month][1]
    } else {
      NA_real_
    },
    .groups = "drop"
  )

brand_flags <- series_summary %>%
  filter(
    all_values_before_first_nonzero_are_zero,
    leading_zero_months > 0
  ) %>%
  group_by(category_name, brand_name) %>%
  summarise(
    flagged_questions = paste(sort(unique(std_question)), collapse = "|"),
    n_flagged_questions = n_distinct(std_question),
    first_nonzero_months = paste(
      sort(unique(as.character(first_nonzero_month))),
      collapse = "|"
    ),
    same_first_nonzero_month = n_distinct(first_nonzero_month) == 1,
    first_nonzero_month = if_else(
      same_first_nonzero_month,
      min(first_nonzero_month),
      as.Date(NA)
    ),
    min_leading_zero_months = min(leading_zero_months),
    max_leading_zero_months = max(leading_zero_months),
    max_prompted_awareness_after_first_nonzero = if (
      any(std_question == "PROMPTED_AWARENESS" & !is.na(max_after_first_nonzero))
    ) {
      max(
        max_after_first_nonzero[std_question == "PROMPTED_AWARENESS"],
        na.rm = TRUE
      )
    } else {
      NA_real_
    },
    prompted_awareness_at_first_nonzero_month = if (
      any(std_question == "PROMPTED_AWARENESS" & !is.na(value_at_first_nonzero_month))
    ) {
      value_at_first_nonzero_month[std_question == "PROMPTED_AWARENESS"][1]
    } else {
      NA_real_
    },
    .groups = "drop"
  ) %>%
  mutate(
    max_prompted_awareness_after_first_nonzero = if_else(
      is.infinite(max_prompted_awareness_after_first_nonzero),
      NA_real_,
      max_prompted_awareness_after_first_nonzero
    ),
    matches_primary_pattern = n_flagged_questions == 3 &
      same_first_nonzero_month &
      min_leading_zero_months >= 3 &
      prompted_awareness_at_first_nonzero_month >
        prompted_awareness_first_nonzero_threshold,
    prompted_awareness_first_nonzero_threshold =
      prompted_awareness_first_nonzero_threshold,
    long_zero_prefix = min_leading_zero_months >= 3,
    user_listed_example = case_when(
      brand_name == "Toblerone" & category_name == "Chocolate bars and blocks" ~ TRUE,
      brand_name == "Krispy Kreme" & category_name == "Cafes" ~ TRUE,
      brand_name == "Pinterest" & category_name == "Social Media Platforms" ~ TRUE,
      TRUE ~ FALSE
    )
  ) %>%
  filter(matches_primary_pattern) %>%
  arrange(first_nonzero_month, category_name, brand_name)

detail_months <- sample_data %>%
  semi_join(brand_flags, by = c("category_name", "brand_name")) %>%
  arrange(category_name, brand_name, std_question, wave_date)

outcome_wide <- sample_data %>%
  select(category_name, brand_name, wave_date, std_question, percentage_1) %>%
  pivot_wider(names_from = std_question, values_from = percentage_1) %>%
  arrange(category_name, brand_name, wave_date)

trailing_flags <- outcome_wide %>%
  group_by(category_name, brand_name) %>%
  arrange(wave_date, .by_group = TRUE) %>%
  group_modify(~ {
    data <- .x %>%
      mutate(
        all_outcomes_zero =
          !is.na(PROMPTED_AWARENESS) &
            !is.na(CONSIDERATION) &
            !is.na(PREFERENCE) &
            PROMPTED_AWARENESS == 0 &
            CONSIDERATION == 0 &
            PREFERENCE == 0
      )

    non_zero_tail_positions <- which(!data$all_outcomes_zero)
    zero_tail_start_position <- if (length(non_zero_tail_positions) == 0) {
      NA_integer_
    } else {
      max(non_zero_tail_positions) + 1L
    }

    if (
      is.na(zero_tail_start_position) ||
        zero_tail_start_position > nrow(data) ||
        zero_tail_start_position <= 1L
    ) {
      return(tibble())
    }

    tail_data <- data[zero_tail_start_position:nrow(data), ]
    prior_row <- data[zero_tail_start_position - 1L, ]
    zero_tail_months <- nrow(tail_data)
    prior_prompted_awareness <- prior_row$PROMPTED_AWARENESS[1]

    tibble(
      zero_tail_start_month = tail_data$wave_date[1],
      last_nonzero_month_before_zero_tail = prior_row$wave_date[1],
      last_month = data$wave_date[nrow(data)],
      zero_tail_months = zero_tail_months,
      prompted_awareness_before_zero_tail = prior_prompted_awareness,
      matches_trailing_pattern =
        zero_tail_months >= 3 &
          !is.na(prior_prompted_awareness) &
          prior_prompted_awareness >
            prompted_awareness_before_zero_tail_threshold,
      prompted_awareness_before_zero_tail_threshold =
        prompted_awareness_before_zero_tail_threshold
    )
  }) %>%
  ungroup() %>%
  filter(matches_trailing_pattern) %>%
  arrange(zero_tail_start_month, category_name, brand_name)

trailing_detail_months <- sample_data %>%
  inner_join(
    select(trailing_flags, category_name, brand_name, zero_tail_start_month),
    by = c("category_name", "brand_name")
  ) %>%
  filter(wave_date >= zero_tail_start_month) %>%
  arrange(category_name, brand_name, std_question, wave_date)

write_csv(brand_flags, flags_path)
write_csv(detail_months, details_path)
write_csv(trailing_flags, trailing_flags_path)
write_csv(trailing_detail_months, trailing_details_path)

cat("Wrote ", flags_path, " (", nrow(brand_flags), " flagged brand-category rows)\n", sep = "")
cat("Wrote ", details_path, " (", nrow(detail_months), " monthly rows)\n", sep = "")
cat("Wrote ", trailing_flags_path, " (", nrow(trailing_flags), " flagged brand-category rows)\n", sep = "")
cat("Wrote ", trailing_details_path, " (", nrow(trailing_detail_months), " monthly rows)\n", sep = "")
cat("User-listed examples found: ", sum(brand_flags$user_listed_example), " / 3\n", sep = "")
cat("Long zero-prefix candidates: ", sum(brand_flags$long_zero_prefix), "\n", sep = "")
