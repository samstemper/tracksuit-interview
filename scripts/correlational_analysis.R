#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(broom)
  library(dplyr)
  library(fixest)
  library(ggplot2)
  library(lubridate)
  library(readr)
  library(scales)
  library(tidyr)
})

as_numeric_column <- function(value) {
  if (is.character(value)) {
    parse_number(value)
  } else {
    as.numeric(value)
  }
}

input_path <- "data/processed/share_of_search_outcome_panel.csv"
out_dir <- "analysis/correlations"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

static_plot_path <- file.path(out_dir, "static_share_of_search_scatter.png")
dynamic_plot_path <- file.path(out_dir, "dynamic_share_of_search_scatter.png")
static_coefficients_path <- file.path(out_dir, "static_regression_coefficients.csv")
dynamic_coefficients_path <- file.path(out_dir, "dynamic_regression_coefficients.csv")
dynamic_periods_path <- file.path(out_dir, "dynamic_periods.csv")
smoothing_months <- 6

outcome_labels <- c(
  "PROMPTED_AWARENESS" = "Prompted awareness",
  "CONSIDERATION" = "Consideration",
  "PREFERENCE" = "Preference"
)

outcome_order <- c(
  "Prompted awareness",
  "Consideration",
  "Preference"
)

feols_slope <- function(data, y_col, x_col, cluster_col) {
  model_data <- data %>%
    select(
      y = all_of(y_col),
      x = all_of(x_col),
      cluster = all_of(cluster_col)
    ) %>%
    filter(!is.na(y), !is.na(x), !is.na(cluster))

  n <- nrow(model_data)
  g <- n_distinct(model_data$cluster)
  if (n < 3 || g < 2 || sd(model_data$x) == 0) {
    return(tibble(
      estimate = NA_real_,
      std_error = NA_real_,
      statistic = NA_real_,
      p_value = NA_real_,
      n = n,
      n_clusters = g
    ))
  }

  fit <- feols(y ~ x, data = model_data, cluster = ~cluster)
  coefficient_table <- coeftable(fit)

  tibble(
    estimate = coefficient_table["x", "Estimate"],
    std_error = coefficient_table["x", "Std. Error"],
    statistic = coefficient_table["x", "t value"],
    p_value = coefficient_table["x", "Pr(>|t|)"],
    n = n,
    n_clusters = g
  )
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

format_coefficient_label <- function(estimate, std_error, p_value) {
  paste0(
    "b = ",
    number(estimate, accuracy = 0.001),
    stars_for_p(p_value),
    "\n(",
    number(std_error, accuracy = 0.001),
    ")"
  )
}

panel <- read_csv(input_path, show_col_types = FALSE) %>%
  mutate(
    wave_date = as.Date(wave_date),
    weight_1 = as_numeric_column(weight_1),
    percentage_1 = as_numeric_column(percentage_1),
    outcome_label = factor(
      recode(std_question, !!!outcome_labels),
      levels = outcome_order
    )
  )

latest_month <- max(panel$wave_date, na.rm = TRUE)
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

static_data <- panel %>%
  average_window(static_start_month, latest_month, "avg") %>%
  rename(
    percentage_1 = avg_percentage,
    share_of_search = avg_share_of_search,
    n_months = avg_n_months
  ) %>%
  filter(
    !is.na(percentage_1),
    !is.na(share_of_search)
  )

static_model_data <- static_data %>%
  mutate(log_share_of_search = log(share_of_search)) %>%
  filter(is.finite(log_share_of_search))

static_coefficients <- static_data %>%
  group_by(std_question, outcome_label) %>%
  group_modify(~ feols_slope(
    mutate(.x, log_share_of_search = log(share_of_search)) %>%
      filter(is.finite(log_share_of_search)),
    "percentage_1",
    "log_share_of_search",
    "category_name"
  )) %>%
  ungroup() %>%
  mutate(
    analysis = "static_six_month_average",
    window_start = static_start_month,
    window_end = latest_month,
    label = format_coefficient_label(estimate, std_error, p_value)
  )

static_annotations <- static_data %>%
  distinct(std_question, outcome_label) %>%
  mutate(x = -Inf, y = Inf) %>%
  left_join(
    select(static_coefficients, std_question, label),
    by = "std_question"
  )

static_plot <- ggplot(static_data, aes(x = share_of_search, y = percentage_1)) +
  geom_point(alpha = 0.45, size = 1.5, color = "#2B6CB0") +
  geom_smooth(
    data = static_model_data,
    method = "lm",
    formula = y ~ log(x),
    se = FALSE,
    color = "#C2410C",
    linewidth = 0.8
  ) +
  geom_label(
    data = static_annotations,
    aes(x = x, y = y, label = label),
    inherit.aes = FALSE,
    hjust = 0,
    vjust = 1,
    linewidth = 0,
    fill = "white",
    alpha = 0.9,
    size = 3.2
  ) +
  facet_wrap(~ outcome_label, nrow = 1) +
  scale_x_continuous(labels = percent_format(accuracy = 1)) +
  scale_y_continuous(labels = percent_format(accuracy = 1)) +
  labs(
    title = "Static Relationship Between Smoothed Share of Search and Brand Outcomes",
    subtitle = paste0(
      "Six-month averages from ",
      format(static_start_month, "%B %Y"),
      " to ",
      format(latest_month, "%B %Y")
    ),
    x = "Six-month average share of search",
    y = "Six-month average outcome percentage",
    caption = "Fitted line and label use outcome ~ log(share of search); x-axis remains in raw share units. Standard errors are category-clustered. + p<0.10, * p<0.05, ** p<0.01, *** p<0.001."
  ) +
  theme_minimal(base_size = 12) +
  theme(
    panel.grid.minor = element_blank(),
    strip.text = element_text(face = "bold"),
    plot.title = element_text(face = "bold")
  )

dynamic_periods <- tibble(
  comparison = "latest_six_month_average_vs_same_window_one_year_earlier",
  prior_start = prior_start_month,
  prior_end = prior_end_month,
  latest_start = static_start_month,
  latest_end = latest_month
)

prior_window <- panel %>%
  average_window(prior_start_month, prior_end_month, "prior")

latest_window <- panel %>%
  average_window(static_start_month, latest_month, "latest")

dynamic_data <- prior_window %>%
  inner_join(
    latest_window,
    by = c("category_name", "brand_name", "std_question", "outcome_label")
  ) %>%
  mutate(
    change_share_of_search = latest_share_of_search - prior_share_of_search,
    change_log_share_of_search = log(latest_share_of_search) - log(prior_share_of_search),
    change_percentage = latest_percentage - prior_percentage
  ) %>%
  filter(is.finite(change_log_share_of_search), !is.na(change_percentage)) 

dynamic_coefficients <- dynamic_data %>%
  group_by(std_question, outcome_label) %>%
  group_modify(~ feols_slope(
    .x,
    "change_percentage",
    "change_log_share_of_search",
    "category_name"
  )) %>%
  ungroup() %>%
  mutate(
    analysis = "six_month_average_year_over_year_change",
    prior_start = prior_start_month,
    prior_end = prior_end_month,
    latest_start = static_start_month,
    latest_end = latest_month,
    label = format_coefficient_label(estimate, std_error, p_value)
  )

dynamic_annotations <- dynamic_data %>%
  distinct(std_question, outcome_label) %>%
  mutate(x = -Inf, y = Inf) %>%
  left_join(
    select(dynamic_coefficients, std_question, label),
    by = "std_question"
  )

dynamic_plot <- ggplot(dynamic_data, aes(x = change_log_share_of_search, y = change_percentage)) +
  geom_hline(yintercept = 0, color = "grey80", linewidth = 0.4) +
  geom_vline(xintercept = 0, color = "grey80", linewidth = 0.4) +
  geom_point(alpha = 0.35, size = 1.25, color = "#2F855A") +
  geom_smooth(method = "lm", se = FALSE, color = "#C2410C", linewidth = 0.8) +
  geom_label(
    data = dynamic_annotations,
    aes(x = x, y = y, label = label),
    inherit.aes = FALSE,
    hjust = 0,
    vjust = 1,
    linewidth = 0,
    fill = "white",
    alpha = 0.9,
    size = 3.2
  ) +
  facet_wrap(~ outcome_label, nrow = 1) +
  scale_x_continuous(
    breaks = c(log(0.5), 0, log(2)),
    labels = function(values) percent(exp(values) - 1, accuracy = 1)
  ) +
  scale_y_continuous(labels = percent_format(accuracy = 1)) +
  labs(
    title = "Year-Over-Year Change in Smoothed Share of Search and Brand Outcomes",
    subtitle = paste0(
      "Latest six-month average (",
      format(static_start_month, "%b %Y"),
      "-",
      format(latest_month, "%b %Y"),
      ") minus one-year-prior average (",
      format(prior_start_month, "%b %Y"),
      "-",
      format(prior_end_month, "%b %Y"),
      ")"
    ),
    x = "Change in six-month average share of search (log ratio)",
    y = "Change in six-month average outcome percentage",
    caption = "Fitted line and label use outcome change ~ change in log(share of search). Standard errors are category-clustered. + p<0.10, * p<0.05, ** p<0.01, *** p<0.001."
  ) +
  theme_minimal(base_size = 12) +
  theme(
    panel.grid.minor = element_blank(),
    strip.text = element_text(face = "bold"),
    plot.title = element_text(face = "bold")
  )

ggsave(static_plot_path, static_plot, width = 12, height = 5.5, dpi = 300)
ggsave(dynamic_plot_path, dynamic_plot, width = 12, height = 5.5, dpi = 300)

write_csv(static_coefficients, static_coefficients_path)
write_csv(dynamic_coefficients, dynamic_coefficients_path)
write_csv(dynamic_periods, dynamic_periods_path)

cat("Latest static month: ", as.character(latest_month), "\n", sep = "")
cat("Static smoothing window: ", as.character(static_start_month), " to ", as.character(latest_month), "\n", sep = "")
cat("Dynamic prior window: ", as.character(prior_start_month), " to ", as.character(prior_end_month), "\n", sep = "")
cat("Dynamic latest window: ", as.character(static_start_month), " to ", as.character(latest_month), "\n", sep = "")
cat("Static observations: ", nrow(static_data), "\n", sep = "")
cat("Dynamic observations: ", nrow(dynamic_data), "\n", sep = "")
cat("Wrote ", static_plot_path, "\n", sep = "")
cat("Wrote ", dynamic_plot_path, "\n", sep = "")
cat("Wrote ", static_coefficients_path, "\n", sep = "")
cat("Wrote ", dynamic_coefficients_path, "\n", sep = "")
cat("Wrote ", dynamic_periods_path, "\n", sep = "")
