# =============================================================================
# SEER*Explorer incidence trends by stage at diagnosis
# Source: https://seer.cancer.gov/statistics-network/explorer/
#
# Same endpoint as fetch_seer.R (source/content_writers/render_region_5.php),
# compared by stage instead of age: SEER Incidence, Recent Trends, observed
# (not delay-adjusted) rates, age-adjusted to the 2000 U.S. standard, all
# races. One request per site x age range.
#
# Stage is SEER Combined Summary Stage: Localized (confined to the organ of
# origin), Regional (spread to nearby tissue or lymph nodes), Distant
# (metastasized), Unstaged. All sites combined and leukemia have no stage.
#
# Output: seer_incidence_stage.csv
#   year, site_code, site, sex, age_range_code, age_range, stage_code, stage,
#   rate, rate_lcl, rate_ucl, count
# =============================================================================

library(dplyr)

out_file <- file.path(
  if (basename(getwd()) == "comparison") "." else "comparison",
  "seer_incidence_stage.csv"
)
base <- "https://seer.cancer.gov/statistics-network/explorer/source/content_writers/"

# site code -> sex requested (1 both, 2 male, 3 female), as in fetch_seer.R
sites <- c(
  "55" = 3, "66" = 2, "47" = 1, "20" = 1, "53" = 1, "71" = 1, "86" = 1,
  "72" = 1, "58" = 3, "40" = 1, "80" = 1, "35" = 1, "3" = 1, "57" = 3
)
ages <- c(1, 9, 141, 157)          # All ages, <50, 50-64, 65+
stages <- c(101, 104, 105, 106, 107)  # All, Localized, Regional, Distant, Unstaged

fmt <- jsonlite::fromJSON(paste0(base, "get_var_formats.php"))$VariableFormats
lab <- function(field, code) {
  x <- fmt[[field]][[as.character(code)]]
  if (is.list(x)) x <- unlist(x)[1]
  if (is.null(x)) NA_character_ else as.character(x)
}

get_one <- function(site, sex, age) {
  q <- c(
    list(site = site, data_type = 1, graph_type = 2, compareBy = "stage",
         rate_type = 1, sex = sex, race = 1, age_range = age, advopt_precision = 1,
         advopt_show_ci = "on", hdn_view = 0),
    setNames(as.list(stages), paste0("chk_stage_", stages))
  )
  res <- httr::GET(paste0(base, "render_region_5.php"), query = q,
                   httr::user_agent("Mozilla/5.0 (compatible; data-fetch)"), httr::timeout(60))
  httr::stop_for_status(res)
  j <- jsonlite::fromJSON(httr::content(res, as = "text", encoding = "UTF-8"))
  if (is.character(j)) j <- jsonlite::fromJSON(j)
  key_order <- j$info$`key-order`
  fields <- j$info$`data-fields`
  bind_rows(lapply(names(j$data), function(k) {
    parts <- setNames(as.list(strsplit(k, "_")[[1]]), key_order)
    m <- j$data[[k]]$data_series
    if (is.null(m) || !length(m)) return(NULL)
    df <- as.data.frame(m, stringsAsFactors = FALSE)
    names(df) <- fields[seq_len(ncol(df))]
    tibble(
      year = as.integer(df$year),
      site_code = parts$site, site = lab("site", parts$site),
      sex = lab("sex", parts$sex),
      age_range_code = parts$age_range, age_range = lab("age_range", parts$age_range),
      stage_code = parts$stage, stage = lab("stage", parts$stage),
      rate = suppressWarnings(as.numeric(df$rate)),
      rate_lcl = suppressWarnings(as.numeric(df$rate_lower_ci)),
      rate_ucl = suppressWarnings(as.numeric(df$rate_upper_ci)),
      count = suppressWarnings(as.numeric(df$count))
    )
  }))
}

out <- list()
for (s in names(sites)) {
  for (a in ages) {
    message("SEER stage: site ", s, " (", lab("site", s), "), ", lab("age_range", a))
    out[[length(out) + 1]] <- get_one(s, sites[[s]], a)
    Sys.sleep(0.5)
  }
}
out <- bind_rows(out) %>% distinct()
stopifnot(nrow(out) > 0)
# The endpoint should honour age_range; stop if it returned other ages instead.
stopifnot(all(out$age_range_code %in% as.character(ages)))

write.csv(out, out_file, row.names = FALSE)
message("wrote ", nrow(out), " rows to ", out_file, " (", min(out$year), "-", max(out$year), ")")
print(out %>% count(site, age_range, stage) %>% tidyr::pivot_wider(names_from = stage, values_from = n), n = 80)
