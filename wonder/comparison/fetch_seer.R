# =============================================================================
# SEER*Explorer incidence trends
# Source: https://seer.cancer.gov/statistics-network/explorer/
#
# SEER*Explorer's page is a JavaScript front end; its graphs are filled from
# source/content_writers/render_region_5.php, which takes the same form fields
# as the page (site, data_type, graph_type, compareBy, chk_<field>_<code>, ...)
# and returns JSON. Code labels come from get_var_formats.php.
#
# Pulled here: data_type 1 (SEER Incidence), graph_type 2 (Recent Trends,
# 2000-latest), rate_type 1 (observed, i.e. not delay-adjusted, to match
# U.S. Cancer Statistics / CDC WONDER), all races, all stages, compared by
# age range. Rates are age-adjusted to the 2000 U.S. standard population.
#
# Output: seer_incidence.csv
#   year, site_code, site, sex, age_range_code, age_range, rate, rate_lcl,
#   rate_ucl, count
# =============================================================================

library(dplyr)

out_file <- file.path(
  if (basename(getwd()) == "comparison") "." else "comparison",
  "seer_incidence.csv"
)
base <- "https://seer.cancer.gov/statistics-network/explorer/source/content_writers/"

# site code -> sex to request (1 both, 2 male, 3 female). Sex-specific sites
# are requested for that sex so the rate is per female/male population, as in
# U.S. Cancer Statistics.
sites <- c(
  "1" = 1, "55" = 3, "66" = 2, "47" = 1, "20" = 1, "53" = 1, "71" = 1, "86" = 1,
  "72" = 1, "58" = 3, "40" = 1, "90" = 1, "80" = 1, "35" = 1, "3" = 1, "57" = 3
)
ages <- c(1, 15, 9, 141, 157, 160, 166)  # All, <20, <50, 50-64, 65+, 65-74, 75+

fmt <- jsonlite::fromJSON(paste0(base, "get_var_formats.php"))$VariableFormats
lab <- function(field, code) {
  x <- fmt[[field]][[as.character(code)]]
  if (is.list(x)) x <- unlist(x)[1]
  if (is.null(x)) NA_character_ else as.character(x)
}

get_site <- function(site, sex) {
  q <- c(
    list(site = site, data_type = 1, graph_type = 2, compareBy = "age_range",
         rate_type = 1, sex = sex, race = 1, stage = 101, advopt_precision = 1,
         advopt_show_ci = "on", hdn_view = 0),
    setNames(as.list(ages), paste0("chk_age_range_", ages))
  )
  res <- httr::GET(paste0(base, "render_region_5.php"), query = q,
                   httr::user_agent("Mozilla/5.0 (compatible; data-fetch)"), httr::timeout(60))
  httr::stop_for_status(res)
  txt <- httr::content(res, as = "text", encoding = "UTF-8")
  j <- jsonlite::fromJSON(txt)
  if (is.character(j)) j <- jsonlite::fromJSON(j)  # body is a JSON-encoded string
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
      rate = suppressWarnings(as.numeric(df$rate)),
      rate_lcl = suppressWarnings(as.numeric(df$rate_lower_ci)),
      rate_ucl = suppressWarnings(as.numeric(df$rate_upper_ci)),
      count = suppressWarnings(as.numeric(df$count))
    )
  }))
}

out <- bind_rows(lapply(names(sites), function(s) {
  message("SEER site ", s, " (", lab("site", s), ")")
  d <- get_site(s, sites[[s]])
  Sys.sleep(0.5)
  d
}))
stopifnot(nrow(out) > 0)

write.csv(out, out_file, row.names = FALSE)
message("wrote ", nrow(out), " rows to ", out_file, " (", min(out$year), "-", max(out$year), ")")
print(out %>% count(site, sex, age_range) %>% tidyr::pivot_wider(names_from = age_range, values_from = n), n = 40)
