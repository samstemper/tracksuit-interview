#!/usr/bin/env Rscript

steps <- c(
  "scripts/flag_outcome_anomalies.R",
  "scripts/build_share_of_search_panels.R",
  "scripts/correlational_analysis.R",
  "scripts/shock_event_study_analysis.R",
  "scripts/find_shock_chart_examples.R",
  "scripts/build_website_data.R"
)

for (step in steps) {
  message("Running ", step)
  status <- system2("Rscript", step)
  if (!identical(status, 0L)) {
    stop("Step failed: ", step, call. = FALSE)
  }
}

message("Website outputs are refreshed in docs/.")
