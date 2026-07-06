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

input_path <- "data/processed/share_of_search_outcome_panel.csv"
out_dir <- "analysis/shocks"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

threshold_counts_path <- file.path(out_dir, "shock_threshold_counts.csv")
shocks_path <- file.path(out_dir, "detected_shocks.csv")
summary_path <- file.path(out_dir, "event_time_summary.csv")
summary_plot_path <- file.path(out_dir, "shock_summary_chart.png")
stack_panel_path <- file.path(out_dir, "stacked_event_study_panel.csv")
stack_coefficients_path <- file.path(out_dir, "stacked_event_study_coefficients.csv")
stack_did_path <- file.path(out_dir, "stacked_event_study_did_estimates.csv")
stack_plot_path <- file.path(out_dir, "stacked_event_study_plot.png")

selected_threshold <- 0.25
shock_window_months <- 6
event_window <- -6:12
omitted_relative_month <- -1

outcome_labels <- c(
  "share_of_search" = "Share of search",
  "PROMPTED_AWARENESS" = "Prompted awareness",
  "CONSIDERATION" = "Consideration",
  "PREFERENCE" = "Preference"
)

variable_order <- c(
  "Share of search",
  "Prompted awareness",
  "Consideration",
  "Preference"
)

outcome_variables <- names(outcome_labels)

direction_order <- c("Positive shock", "Negative shock")

as_numeric_column <- function(value) {
  if (is.character(value)) {
    parse_number(value)
  } else {
    as.numeric(value)
  }
}

month_index <- function(value) {
  year(value) * 12 + month(value)
}

relative_month <- function(month, event_month) {
  month_index(month) - month_index(event_month)
}

safe_relative_name <- function(relative_month_value) {
  ifelse(
    relative_month_value < 0,
    paste0("rel_m", abs(relative_month_value)),
    paste0("rel_p", relative_month_value)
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

panel_long <- read_csv(input_path, show_col_types = FALSE) %>%
  mutate(
    wave_date = as.Date(wave_date),
    percentage_1 = as_numeric_column(percentage_1),
    share_of_search = as_numeric_column(share_of_search)
  )

panel <- panel_long %>%
  select(category_name, brand_name, wave_date, std_question, percentage_1, share_of_search) %>%
  pivot_wider(names_from = std_question, values_from = percentage_1) %>%
  arrange(category_name, brand_name, wave_date)

calculate_shock_candidates <- function(data) {
  rows <- vector("list", nrow(data))

  for (i in seq_len(nrow(data))) {
    event_month <- data$wave_date[i]
    prior_months <- event_month %m-% months(shock_window_months:1)
    next_months <- event_month %m+% months(0:(shock_window_months - 1))
    prior_values <- data$share_of_search[match(prior_months, data$wave_date)]
    next_values <- data$share_of_search[match(next_months, data$wave_date)]

    if (
      length(prior_values) == shock_window_months &&
        length(next_values) == shock_window_months &&
        all(!is.na(prior_values)) &&
        all(!is.na(next_values))
    ) {
      prior_avg <- mean(prior_values)
      next_avg <- mean(next_values)
      log_change <- if (prior_avg > 0 && next_avg > 0) {
        log(next_avg) - log(prior_avg)
      } else {
        NA_real_
      }
    } else {
      prior_avg <- NA_real_
      next_avg <- NA_real_
      log_change <- NA_real_
    }

    rows[[i]] <- tibble(
      category_name = data$category_name[i],
      brand_name = data$brand_name[i],
      shock_month = event_month,
      prior_share_of_search = prior_avg,
      next_share_of_search = next_avg,
      log_share_change = log_change
    )
  }

  bind_rows(rows)
}

shock_candidates <- bind_rows(lapply(
  split(panel, interaction(panel$category_name, panel$brand_name, drop = TRUE)),
  calculate_shock_candidates
)) %>%
  filter(is.finite(log_share_change))

shocks <- shock_candidates %>%
  filter(abs(log_share_change) >= selected_threshold) %>%
  arrange(category_name, brand_name, shock_month) %>%
  group_by(category_name, brand_name) %>%
  slice(1) %>%
  ungroup() %>%
  mutate(
    shock_id = row_number(),
    shock_direction = if_else(log_share_change > 0, "Positive shock", "Negative shock"),
    shock_direction = factor(shock_direction, levels = direction_order),
    selected_threshold = selected_threshold,
    percent_change_in_six_month_average_share = exp(log_share_change) - 1
  ) %>%
  select(
    shock_id,
    category_name,
    brand_name,
    shock_month,
    shock_direction,
    log_share_change,
    percent_change_in_six_month_average_share,
    prior_share_of_search,
    next_share_of_search,
    selected_threshold
  )

all_shocked_pairs <- shocks %>%
  distinct(category_name, brand_name)

never_shocked_pairs <- panel %>%
  distinct(category_name, brand_name) %>%
  anti_join(all_shocked_pairs, by = c("category_name", "brand_name"))

event_panel <- shocks %>%
  select(shock_id, category_name, brand_name, shock_month, shock_direction) %>%
  inner_join(panel, by = c("category_name", "brand_name")) %>%
  mutate(relative_month = relative_month(wave_date, shock_month)) %>%
  filter(relative_month %in% event_window) %>%
  pivot_longer(
    cols = c(share_of_search, PROMPTED_AWARENESS, CONSIDERATION, PREFERENCE),
    names_to = "variable",
    values_to = "value"
  ) %>%
  mutate(
    variable_label = factor(recode(variable, !!!outcome_labels), levels = variable_order)
  )

event_summary <- event_panel %>%
  group_by(shock_direction, variable, variable_label, relative_month) %>%
  summarise(
    n = sum(!is.na(value)),
    mean = mean(value, na.rm = TRUE),
    std_error = sd(value, na.rm = TRUE) / sqrt(n),
    ci_low = mean - 1.96 * std_error,
    ci_high = mean + 1.96 * std_error,
    .groups = "drop"
  ) %>%
  mutate(shock_direction = factor(shock_direction, levels = direction_order))

summary_plot <- ggplot(
  event_summary,
  aes(x = relative_month, y = mean, ymin = ci_low, ymax = ci_high)
) +
  geom_vline(xintercept = -0.5, color = "grey75", linewidth = 0.4) +
  geom_ribbon(alpha = 0.18, fill = "#2F855A") +
  geom_line(color = "#2F855A", linewidth = 0.8) +
  facet_grid(variable_label ~ shock_direction, scales = "free_y") +
  scale_x_continuous(breaks = seq(min(event_window), max(event_window), by = 3)) +
  scale_y_continuous(labels = label_number(accuracy = 0.01)) +
  labs(
    title = "Average Outcomes Around First Share-of-Search Shocks",
    subtitle = paste0(
      "First brand-category shock where six-month average log share changes by at least ",
      selected_threshold,
      " log points"
    ),
    x = "Months relative to shock",
    y = "Mean",
    caption = "Share-of-search and survey outcome rows are proportions. Bands are conventional 95% confidence intervals for the mean across shocks."
  ) +
  theme_minimal(base_size = 12) +
  theme(
    panel.grid.minor = element_blank(),
    strip.text = element_text(face = "bold"),
    plot.title = element_text(face = "bold")
  )

build_stack <- function(shock_row) {
  controls <- never_shocked_pairs %>%
    filter(category_name == shock_row$category_name)

  stack_brands <- bind_rows(
    tibble(
      category_name = shock_row$category_name,
      brand_name = shock_row$brand_name,
      treated = 1L
    ),
    controls %>%
      mutate(treated = 0L)
  )

  if (nrow(controls) == 0) {
    return(tibble())
  }

  stack_data <- stack_brands %>%
    inner_join(panel, by = c("category_name", "brand_name")) %>%
    mutate(
      shock_id = shock_row$shock_id,
      shock_direction = shock_row$shock_direction,
      shock_month = shock_row$shock_month,
      relative_month = relative_month(wave_date, shock_row$shock_month)
    ) %>%
    filter(relative_month %in% event_window)

  complete_units <- stack_data %>%
    group_by(category_name, brand_name, treated) %>%
    summarise(
      has_full_event_data =
        n_distinct(relative_month) == length(event_window) &&
          all(event_window %in% relative_month) &&
          all(if_all(all_of(outcome_variables), ~ !is.na(.x))),
      .groups = "drop"
    ) %>%
    filter(has_full_event_data)

  stack_data <- stack_data %>%
    semi_join(
      select(complete_units, category_name, brand_name, treated),
      by = c("category_name", "brand_name", "treated")
    )

  if (
    !any(stack_data$treated == 1L) ||
      n_distinct(stack_data$brand_name[stack_data$treated == 0L]) == 0
  ) {
    return(tibble())
  }

  stack_data
}

stacked_panel <- bind_rows(lapply(seq_len(nrow(shocks)), function(i) {
  build_stack(shocks[i, ])
})) %>%
  mutate(
    shock_direction = factor(shock_direction, levels = direction_order),
    stack_id = paste0("stack_", shock_id),
    unit_stack = paste(stack_id, category_name, brand_name, sep = "__"),
    stack_month = paste(stack_id, wave_date, sep = "__")
  )

retained_shock_ids <- stacked_panel %>%
  distinct(shock_id)

shocks <- shocks %>%
  semi_join(retained_shock_ids, by = "shock_id")

event_panel <- shocks %>%
  select(shock_id, category_name, brand_name, shock_month, shock_direction) %>%
  inner_join(panel, by = c("category_name", "brand_name")) %>%
  mutate(relative_month = relative_month(wave_date, shock_month)) %>%
  filter(relative_month %in% event_window) %>%
  pivot_longer(
    cols = all_of(outcome_variables),
    names_to = "variable",
    values_to = "value"
  ) %>%
  mutate(
    variable_label = factor(recode(variable, !!!outcome_labels), levels = variable_order)
  )

event_summary <- event_panel %>%
  group_by(shock_direction, variable, variable_label, relative_month) %>%
  summarise(
    n = sum(!is.na(value)),
    mean = mean(value, na.rm = TRUE),
    std_error = sd(value, na.rm = TRUE) / sqrt(n),
    ci_low = mean - 1.96 * std_error,
    ci_high = mean + 1.96 * std_error,
    .groups = "drop"
  ) %>%
  mutate(shock_direction = factor(shock_direction, levels = direction_order))

summary_plot <- ggplot(
  event_summary,
  aes(x = relative_month, y = mean, ymin = ci_low, ymax = ci_high)
) +
  geom_vline(xintercept = -0.5, color = "grey75", linewidth = 0.4) +
  geom_ribbon(alpha = 0.18, fill = "#2F855A") +
  geom_line(color = "#2F855A", linewidth = 0.8) +
  facet_grid(variable_label ~ shock_direction, scales = "free_y") +
  scale_x_continuous(breaks = seq(min(event_window), max(event_window), by = 3)) +
  scale_y_continuous(labels = label_number(accuracy = 0.01)) +
  labs(
    title = "Average Outcomes Around First Share-of-Search Shocks",
    subtitle = paste0(
      "First brand-category shock where six-month average log share changes by at least ",
      selected_threshold,
      " log points"
    ),
    x = "Months relative to shock",
    y = "Mean",
    caption = paste0(
      "Retained shock stacks have complete treated and control data for months ",
      min(event_window),
      " to ",
      max(event_window),
      ". Share-of-search and survey outcome rows are proportions. Bands are conventional 95% confidence intervals for the mean across shocks."
    )
  ) +
  theme_minimal(base_size = 12) +
  theme(
    panel.grid.minor = element_blank(),
    strip.text = element_text(face = "bold"),
    plot.title = element_text(face = "bold")
  )

run_event_study <- function(data, outcome_variable, direction_label) {
  model_data <- data %>%
    filter(shock_direction == direction_label) %>%
    select(
      value = all_of(outcome_variable),
      treated,
      relative_month,
      unit_stack,
      stack_month,
      stack_id
    ) %>%
    filter(!is.na(value), relative_month %in% event_window)

  if (nrow(model_data) == 0 || length(unique(model_data$treated)) < 2) {
    return(tibble())
  }

  fit <- feols(
    value ~ i(relative_month, treated, ref = omitted_relative_month) |
      unit_stack + stack_month,
    data = model_data,
    cluster = ~stack_id
  )

  coefficient_table <- as.data.frame(coeftable(fit)) %>%
    tibble::rownames_to_column("term") %>%
    filter(grepl("relative_month::", term)) %>%
    mutate(
      relative_month = as.integer(sub(".*relative_month::(-?[0-9]+):.*", "\\1", term)),
      estimate = Estimate,
      std.error = `Std. Error`,
      statistic = `t value`,
      p.value = `Pr(>|t|)`,
      conf_low = estimate - 1.96 * std.error,
      conf_high = estimate + 1.96 * std.error,
      variable = outcome_variable,
      variable_label = factor(recode(outcome_variable, !!!outcome_labels), levels = variable_order),
      shock_direction = factor(direction_label, levels = direction_order),
      n_observations = nrow(model_data),
      n_stacks = n_distinct(data$shock_id[data$shock_direction == direction_label]),
      omitted_relative_month = omitted_relative_month
    ) %>%
    select(
      shock_direction,
      variable,
      variable_label,
      relative_month,
      estimate,
      std.error,
      statistic,
      p.value,
      conf_low,
      conf_high,
      n_observations,
      n_stacks,
      omitted_relative_month
    )

  omitted_row <- tibble(
    shock_direction = factor(direction_label, levels = direction_order),
    variable = outcome_variable,
    variable_label = factor(recode(outcome_variable, !!!outcome_labels), levels = variable_order),
    relative_month = omitted_relative_month,
    estimate = 0,
    std.error = 0,
    statistic = NA_real_,
    p.value = NA_real_,
    conf_low = 0,
    conf_high = 0,
    n_observations = nrow(model_data),
    n_stacks = n_distinct(data$shock_id[data$shock_direction == direction_label]),
    omitted_relative_month = omitted_relative_month
  )

  bind_rows(coefficient_table, omitted_row) %>%
    arrange(relative_month)
}

run_did <- function(data, outcome_variable, direction_label) {
  model_data <- data %>%
    filter(shock_direction == direction_label) %>%
    select(
      value = all_of(outcome_variable),
      treated,
      relative_month,
      unit_stack,
      stack_month,
      stack_id
    ) %>%
    filter(!is.na(value), relative_month %in% event_window) %>%
    mutate(treated_post = as.integer(treated == 1L & relative_month >= 0))

  if (nrow(model_data) == 0 || length(unique(model_data$treated)) < 2) {
    return(tibble())
  }

  fit <- feols(
    value ~ treated_post | unit_stack + stack_month,
    data = model_data,
    cluster = ~stack_id
  )

  coefficient_table <- coeftable(fit)
  tibble(
    shock_direction = factor(direction_label, levels = direction_order),
    variable = outcome_variable,
    variable_label = factor(recode(outcome_variable, !!!outcome_labels), levels = variable_order),
    estimate = coefficient_table["treated_post", "Estimate"],
    std.error = coefficient_table["treated_post", "Std. Error"],
    statistic = coefficient_table["treated_post", "t value"],
    p.value = coefficient_table["treated_post", "Pr(>|t|)"],
    conf_low = estimate - 1.96 * std.error,
    conf_high = estimate + 1.96 * std.error,
    n_observations = nrow(model_data),
    n_stacks = n_distinct(data$shock_id[data$shock_direction == direction_label]),
    pre_window = paste0(min(event_window), ":-1"),
    post_window = paste0("0:", max(event_window))
  )
}

stack_coefficients <- bind_rows(lapply(direction_order, function(direction_label) {
  bind_rows(lapply(names(outcome_labels), function(outcome_variable) {
    run_event_study(stacked_panel, outcome_variable, direction_label)
  }))
}))

stack_did <- bind_rows(lapply(direction_order, function(direction_label) {
  bind_rows(lapply(names(outcome_labels), function(outcome_variable) {
    run_did(stacked_panel, outcome_variable, direction_label)
  }))
}))

treated_pre_means <- stacked_panel %>%
  filter(treated == 1L, relative_month >= min(event_window), relative_month < 0) %>%
  pivot_longer(
    cols = all_of(outcome_variables),
    names_to = "variable",
    values_to = "treated_pre_value"
  ) %>%
  group_by(shock_direction, variable) %>%
  summarise(
    treated_pre_mean = mean(treated_pre_value, na.rm = TRUE),
    .groups = "drop"
  )

stack_did <- stack_did %>%
  left_join(treated_pre_means, by = c("shock_direction", "variable")) %>%
  mutate(
    label = paste0(
      "DiD: ",
      number(estimate, accuracy = 0.001),
      " (",
      number(std.error, accuracy = 0.001),
      ")",
      stars_for_p(p.value),
      "\nPre mean: ",
      number(treated_pre_mean, accuracy = 0.001)
    )
  )

did_annotations <- stack_coefficients %>%
  distinct(shock_direction, variable, variable_label) %>%
  mutate(x = -Inf, y = Inf) %>%
  left_join(
    select(stack_did, shock_direction, variable, label),
    by = c("shock_direction", "variable")
  )

stack_plot <- ggplot(
  stack_coefficients,
  aes(x = relative_month, y = estimate, ymin = conf_low, ymax = conf_high)
) +
  geom_hline(yintercept = 0, color = "grey75", linewidth = 0.4) +
  geom_vline(xintercept = omitted_relative_month, color = "grey75", linewidth = 0.4) +
  geom_ribbon(alpha = 0.16, fill = "#C2410C") +
  geom_line(color = "#C2410C", linewidth = 0.8) +
  geom_point(color = "#C2410C", size = 1.2) +
  geom_label(
    data = did_annotations,
    aes(x = x, y = y, label = label),
    inherit.aes = FALSE,
    hjust = 0,
    vjust = 1,
    linewidth = 0,
    fill = "white",
    alpha = 0.9,
    size = 3.0
  ) +
  facet_grid(variable_label ~ shock_direction, scales = "free_y") +
  scale_x_continuous(breaks = seq(min(event_window), max(event_window), by = 3)) +
  scale_y_continuous(labels = label_number(accuracy = 0.01)) +
  labs(
    title = "Stacked Event Study Around First Share-of-Search Shocks",
    subtitle = "Treated brand compared with same-category brands that never cross the shock threshold; month -1 omitted",
    x = "Months relative to shock",
    y = "Estimated treatment effect",
    caption = "Share-of-search and survey outcome rows are proportions. Regressions include brand-by-stack and stack-by-month fixed effects. SEs are clustered by stack."
  ) +
  theme_minimal(base_size = 12) +
  theme(
    panel.grid.minor = element_blank(),
    strip.text = element_text(face = "bold"),
    plot.title = element_text(face = "bold")
  )

write_csv(shocks, shocks_path)
write_csv(event_summary, summary_path)
write_csv(stacked_panel, stack_panel_path)
write_csv(stack_coefficients, stack_coefficients_path)
write_csv(stack_did, stack_did_path)

ggsave(summary_plot_path, summary_plot, width = 12, height = 10, dpi = 300)
ggsave(stack_plot_path, stack_plot, width = 12, height = 10, dpi = 300)

cat("Selected threshold: ", selected_threshold, "\n", sep = "")
cat("Detected shocks: ", nrow(shocks), "\n", sep = "")
cat("Positive shocks: ", sum(shocks$shock_direction == "Positive shock"), "\n", sep = "")
cat("Negative shocks: ", sum(shocks$shock_direction == "Negative shock"), "\n", sep = "")
cat("Stacked rows: ", nrow(stacked_panel), "\n", sep = "")
cat("Event-study coefficient rows: ", nrow(stack_coefficients), "\n", sep = "")
cat("Wrote ", threshold_counts_path, "\n", sep = "")
cat("Wrote ", shocks_path, "\n", sep = "")
cat("Wrote ", summary_path, "\n", sep = "")
cat("Wrote ", summary_plot_path, "\n", sep = "")
cat("Wrote ", stack_panel_path, "\n", sep = "")
cat("Wrote ", stack_coefficients_path, "\n", sep = "")
cat("Wrote ", stack_did_path, "\n", sep = "")
cat("Wrote ", stack_plot_path, "\n", sep = "")
