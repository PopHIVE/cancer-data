# =============================================================================
# Epic Research "Adult Cancer Incidence" data tracker scraper
# Source: https://www.epicresearch.org/data-tracker/cancer-rates/
#
# The tracker is a Next.js page. Its chart data are not fetched by the browser
# from an API; they are embedded in the page's React Server Components payload
# (self.__next_f.push([...]) script strings) as a `"rows":[{...}, ...]` array,
# one object per quarter, with one key per series, e.g.
#   all_cancers_1834          rate of new cancer diagnoses, ages 18-34
#   all_advanced_cases_4554   rate of new advanced cancer diagnoses, ages 45-54
#   breast_cancers            (no age suffix = ages 18-85+)
# Rates are per 100,000 patients with an in-person encounter in the quarter.
#
# Every cancer-type page carries the same rows array, but the pages are read
# one by one anyway and de-duplicated, in case that ever changes.
#
# Output: epic_research_cancer_rates.csv (long format)
#   quarter_start, cancer_type, measure, age, value, series_key
# =============================================================================

library(dplyr)

out_file <- file.path(
  if (basename(getwd()) == "comparison") "." else "comparison",
  "epic_research_cancer_rates.csv"
)

pages <- c(
  all        = "https://www.epicresearch.org/data-tracker/cancer-rates/",
  breast     = "https://www.epicresearch.org/data-tracker/cancer-rates/breast/",
  cervical   = "https://www.epicresearch.org/data-tracker/cancer-rates/cervical/",
  colorectal = "https://www.epicresearch.org/data-tracker/cancer-rates/colorectal/",
  lung       = "https://www.epicresearch.org/data-tracker/cancer-rates/lung/",
  prostate   = "https://www.epicresearch.org/data-tracker/cancer-rates/prostate/"
)

# Pull every `"rows":[...]` array out of the RSC payload. The payload is a
# JavaScript string literal, so quotes arrive escaped (\"); find the array
# start in the escaped text, walk brackets to its end, then unescape.
extract_rows <- function(html) {
  starts <- gregexpr('\\"rows\\":[', html, fixed = TRUE)[[1]]
  if (starts[1] < 0) return(list())
  lapply(starts, function(s) {
    i <- s + nchar('\\"rows\\":')
    depth <- 0
    chars <- strsplit(substr(html, i, min(nchar(html), i + 5e6)), "")[[1]]
    end <- NA
    for (k in seq_along(chars)) {
      if (chars[k] == "[") depth <- depth + 1
      if (chars[k] == "]") { depth <- depth - 1; if (depth == 0) { end <- k; break } }
    }
    txt <- paste(chars[seq_len(end)], collapse = "")
    # The array is text inside a JS string literal: decode it as a JSON
    # string first (undoes \" and \\), then parse the result as JSON.
    jsonlite::fromJSON(jsonlite::fromJSON(paste0('"', txt, '"')))
  })
}

fetch_page <- function(url) {
  res <- httr::GET(url, httr::user_agent("Mozilla/5.0 (compatible; data-scraper)"), httr::timeout(60))
  httr::stop_for_status(res)
  httr::content(res, as = "text", encoding = "UTF-8")
}

all_rows <- list()
for (nm in names(pages)) {
  message("fetching ", pages[[nm]])
  for (r in extract_rows(fetch_page(pages[[nm]]))) {
    if (is.data.frame(r) && nrow(r)) all_rows[[length(all_rows) + 1]] <- r
  }
  Sys.sleep(1)
}
stopifnot(length(all_rows) > 0)

wide <- bind_rows(all_rows) %>% distinct()
date_col <- intersect(c("date", "Date", "quarter", "x", "period", "startDate"), names(wide))
if (!length(date_col)) {
  # fall back to the first non-numeric column
  date_col <- names(wide)[!vapply(wide, is.numeric, TRUE)][1]
}
stopifnot(!is.na(date_col))
text_cols <- names(wide)[!vapply(wide, is.numeric, TRUE)]
message("date column: ", date_col[1], "; other text columns dropped: ",
        paste(setdiff(text_cols, date_col[1]), collapse = ", "))
print(head(wide[text_cols], 3))
wide <- wide[c(date_col[1], setdiff(names(wide), text_cols))]

age_codes <- c("1834" = "18-34", "3544" = "35-44", "4554" = "45-54", "5564" = "55-64",
               "6574" = "65-74", "7584" = "75-84", "85" = "85+")

long <- wide %>%
  rename(quarter_start = all_of(date_col[1])) %>%
  mutate(quarter_start = as.Date(substr(as.character(quarter_start), 1, 10))) %>%
  tidyr::pivot_longer(-quarter_start, names_to = "series_key", values_to = "value") %>%
  filter(!is.na(value)) %>%
  mutate(
    age_code = sub("^.*_(\\d+)$", "\\1", series_key),
    has_age = grepl("_\\d+$", series_key),
    stem = if_else(has_age, sub("_\\d+$", "", series_key), series_key),
    age = if_else(has_age, unname(age_codes[age_code]), "18-85+"),
    cancer_type = sub("_.*$", "", stem),
    measure = sub("^[a-z]+_", "", stem)
  ) %>%
  # keep only the incidence series the tracker shows (also drops screenings
  # and pre-cancers, which share the payload)
  filter(measure %in% c("cancers", "advanced_cases"), !is.na(age)) %>%
  mutate(
    cancer_type = recode(cancer_type, all = "All cancers"),
    measure = recode(measure, cancers = "New cancer diagnoses", advanced_cases = "New advanced cancer diagnoses")
  ) %>%
  group_by(quarter_start, series_key) %>% slice(1) %>% ungroup() %>%
  select(quarter_start, cancer_type, measure, age, value, series_key) %>%
  arrange(cancer_type, measure, age, quarter_start)

write.csv(long, out_file, row.names = FALSE)
message("wrote ", nrow(long), " rows to ", out_file, " (", min(long$quarter_start), " to ", max(long$quarter_start), ")")
print(long %>% count(cancer_type, measure))
