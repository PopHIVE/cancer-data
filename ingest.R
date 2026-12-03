# =============================================================================
# CDC WONDER Cancer Incidence and Mortality Data Ingestion
# Sources: CDC WONDER, United States Cancer Statistics (USCS)
#   - Incidence, 1999-2022, database D205 (https://wonder.cdc.gov/cancer-v2022.html)
#   - Mortality, 2018-2024, Single Race, database D211
#     (https://wonder.cdc.gov/cancermort-v2024_SR.html)
#
# CDC WONDER has no API for sub-national data. The exports are produced by the
# Selenium scrapers in this repository (scraper/cancer_scraper.py and
# scraper/mortality_scraper.py), one CSV per year x geography level x
# breakdown, each grouped by Cancer Sites, under raw/<database key>/<year>/.
# A dataset is reprocessed only when its raw files change. Years are whichever
# year folders raw/ holds. The two datasets are processed the same way, each
# into its own file (DATASETS below).
#
# Geography: national and state only (USCS in WONDER has no county level).
#            National rows are CDC's own national queries and live in the
#            state files under geography "00".
#
# Rows vary exactly one of age band, sex, or race_ethnicity (the others are
# "Overall"), and every row is one node of the USCS cancer-site hierarchy:
# parent and child sites both appear, so never sum across cancer_site.
#
# Complementary suppression: CDC suppresses each cell with fewer than 16 cases
# (or deaths), but the breakdowns come from separate queries, and the
# published table adds up along four directions (sexes, age bands and
# ethnicities sum to the total; child sites sum to their parent site; states
# sum to the national row; races sum to at most the total). A lone suppressed
# cell could then be worked out by subtraction, or from a combination of sums.
# gauss_suppress_year() below runs secondary suppression by Gaussian
# elimination (SSBtools / GaussSuppression, as in PopHIVE/crisis-text-line) on
# each year's table, so no CDC-suppressed count can be worked out from the
# published cells. Each year takes ~2-7 minutes, run in parallel across years
# (one worker per core; set CANCER_SUPPRESSION_WORKERS to change). It reruns
# only when the raw files change.
# =============================================================================

library(dplyr)
library(purrr)
library(vroom)

# Age bands, one raw file per band. WONDER's cancer databases only offer
# five-year age groups, so the bands are 0-19 / 20-49 / 50+; each band is its
# own query, so counts, rates, CIs and suppression are CDC's own for the band.
AGE_BANDS <- c("0to19" = "0-19", "20to49" = "20-49", "50plus" = "50+")

# Race categories by the slug in the mortality file names. The mortality form
# is single race and has no combined Asian or Pacific Islander value, so the
# scraper pulls each category as its own filtered query (API = Asian + Native
# Hawaiian or Other Pacific Islander) to match the incidence categories.
RACE_SLUGS <- c(
  aian = "American Indian or Alaska Native",
  api = "Asian or Pacific Islander",
  black = "Black or African American",
  white = "White"
)

# One entry per WONDER database. Everything that differs between them:
#   raw_dir             raw folder written by the dataset's scraper
#   state_field         process.json field holding the processed raw state
#   output              standardized file written
#   prefix              output column prefix
#   count_raw/count_name  the count column's raw header / output name
#   state_code_col      raw header of the state FIPS column
#   race_files          "grouped": national_race.csv and state_race_*.csv with
#                       a Race column; "by_category": {level}_race_<slug>.csv,
#                       one category each, no Race column (RACE_SLUGS)
#   min_national_count  cancer sites published: at least this many U.S. cases
#                       (deaths) in every year. A parent site always has more
#                       than its children, so the kept sites form a closed top
#                       of the site tree; the dropped sites still count toward
#                       their parents' totals.
#   eth_unpublished     whether "Unknown or Missing" ethnicity (not published,
#                       no denominator) is non-zero, so Hispanic + Not
#                       Hispanic is at most the total rather than exactly it.
#                       0 in every incidence cell of 2010-2022; ~0.25% of
#                       cancer deaths.
# Race and ethnicity are published at national level only, to limit the
# secondary suppression the linked totals force (see gauss_suppress_year()).
DATASETS <- list(
  incidence = list(
    raw_dir = "raw/uscs_incidence_1999_2022",
    state_field = "raw_state",
    output = "standard/data_state.csv.gz",
    prefix = "cancer_incidence_",
    count_raw = "Count",
    count_name = "cases",
    state_code_col = "States Code",
    race_files = "grouped",
    min_national_count = 2500,
    eth_unpublished = FALSE
  ),
  mortality = list(
    raw_dir = "raw/uscs_mortality_2018_2024",
    state_field = "raw_state_mortality",
    output = "standard/data_state_mortality.csv.gz",
    prefix = "cancer_mortality_",
    count_raw = "Deaths",
    count_name = "deaths",
    state_code_col = "State Code",
    race_files = "by_category",
    min_national_count = 1000,
    eth_unpublished = TRUE
  )
)

# The USCS site recode hierarchy as WONDER displays it on the incidence form:
# parent code -> codes of its direct children. A fixed schema constant (it is
# not in the exports in a form that can be parsed: "Other Leukemias"
# 35041-35043 contains 35013 and 35023), checked against the data on every
# run by check_additivity(), which stops if a site is missing from it or a
# parent stops equalling the sum of its children. Breast in situ is not part
# of "All Invasive Cancer Sites". The mortality hierarchy is this one with
# some nodes absent (no in situ, no Kaposi sarcoma, fewer subsites); see
# prune_tree().
SITE_TREE <- list(
  "0" = c("20010-20100", "21010-21130", "22010-22060", "23000", "24000", "25010-25020", "26000",
          "27010-27070", "28010-28040", "29010-29040", "30000", "31010-31040", "32010-32020",
          "33011-33042", "34000", "35011-35043", "36010", "36020", "37000"),
  "20010-20100" = c("20010", "20020", "20030", "20040", "20050", "20060", "20070", "20080", "20090", "20100"),
  "21010-21130" = c("21010", "21020", "21030", "21041-21052", "21060", "21071-21072", "21080", "21090",
                    "21100", "21110", "21120", "21130"),
  "21041-21052" = c("21041-21049", "21051-21052"),
  "21041-21049" = c("21041", "21042", "21043", "21044", "21045", "21046", "21047", "21048", "21049"),
  "21051-21052" = c("21051", "21052"),
  "21071-21072" = c("21071", "21072"),
  "22010-22060" = c("22010", "22020", "22030", "22050", "22060"),
  "25010-25020" = c("25010", "25020"),
  "26000" = c("26000-Female", "26000-Male"),
  "27010-27070" = c("27010", "27020", "27030", "27040", "27050", "27060", "27070"),
  "28010-28040" = c("28010", "28020", "28030", "28040"),
  "29010-29040" = c("29010", "29020", "29030", "29040"),
  "31010-31040" = c("31010", "31040"),
  "32010-32020" = c("32010", "32020"),
  "33011-33042" = c("33011-33012", "33041-33042"),
  "33011-33012" = c("33011", "33012"),
  "33041-33042" = c("33041", "33042"),
  "35011-35043" = c("35011", "35012", "35021", "35022", "35041-35043"),
  "35041-35043" = c("35013", "35023", "35031", "35041", "35043"),
  "Breast-InSitu" = c("Breast-InSitu-Female", "Breast-InSitu-Male")
)

# SITE_TREE restricted to the site codes a database has. A child that is
# absent is dropped, and a parent with no children left becomes a leaf. A
# site whose parent is absent drops out of the tree, so check_additivity()
# reports it as unknown, and a parent that keeps only some of its children
# fails the additivity check.
prune_tree <- function(tree, codes) {
  tree <- tree[names(tree) %in% codes]
  tree <- lapply(tree, function(children) children[children %in% codes])
  tree[lengths(tree) > 0]
}

# -----------------------------------------------------------------------------
# Reading the exports
# -----------------------------------------------------------------------------

# Two independent missingness markers in a value cell:
#   Suppressed      confidentiality suppression, any cell representing fewer
#                   than 16 cases/deaths. Occurs in the count and the rates.
#   Not Applicable  no population denominator. Occurs in Population and the
#   Not Available   rates.
# Missing cells are written as NA (as in cdc_wonder_natality, so a bundle's
# as.numeric() pivot cannot pick up a sentinel); the flags say why.
SUPPRESSED_MARKER <- "Suppressed"
MISSING_DENOM_MARKERS <- c("Not Applicable", "Not Available")
NATIONAL_GEOGRAPHY <- "00"

# WONDER's "Invalid Value(s)" site: records with an invalid site code.
INVALID_SITE_CODE <- "99999"

# Category values dropped: none has a population denominator (so no rate),
# and "Other Races and Unknown combined" mixes real races with unknowns.
DROP_CATEGORIES <- c("Not Available", "Other Races and Unknown combined", "Unknown or Missing")

# Output name (without the prefix; "count" becomes count_name) -> raw header.
# Standard errors are not published but take part in the flags.
raw_value_cols <- function(ds) {
  c(
    count = ds$count_raw,
    population = "Population",
    crude_rate = "Crude Rate",
    crude_rate_lcl = "Crude Rate Lower 95% Confidence Interval",
    crude_rate_ucl = "Crude Rate Upper 95% Confidence Interval",
    crude_rate_se = "Crude Rate Standard Error",
    age_adj_rate = "Age-Adjusted Rate",
    age_adj_rate_lcl = "Age-Adjusted Rate Lower 95% Confidence Interval",
    age_adj_rate_ucl = "Age-Adjusted Rate Upper 95% Confidence Interval",
    age_adj_rate_se = "Age-Adjusted Rate Standard Error"
  )
}
PUBLISHED <- c(
  "count", "population", "crude_rate", "crude_rate_lcl", "crude_rate_ucl",
  "age_adj_rate", "age_adj_rate_lcl", "age_adj_rate_ucl"
)
# Blanked on a complementary-suppressed row. Population stays: CDC publishes
# it on suppressed rows too, and without the count it reveals nothing.
SUPPRESS_COLS <- setdiff(PUBLISHED, "population")

to_num <- function(x) {
  suppressWarnings(as.numeric(ifelse(x %in% c(SUPPRESSED_MARKER, MISSING_DENOM_MARKERS), NA, x)))
}
is_suppressed <- function(x) x %in% SUPPRESSED_MARKER
is_missing_denom <- function(x) x %in% MISSING_DENOM_MARKERS
any_cell <- function(df, cols, pred) Reduce(`|`, lapply(df[cols], pred))

# A cell that is neither numeric nor a known marker would become an unflagged
# NA. Stop rather than publish it.
stop_unknown_values <- function(df, path, raw_cols) {
  vals <- unique(unlist(df[unname(raw_cols)], use.names = FALSE))
  unknown <- vals[
    is.na(vals) |
      (is.na(suppressWarnings(as.numeric(vals))) &
        !(vals %in% c(SUPPRESSED_MARKER, MISSING_DENOM_MARKERS)))
  ]
  if (length(unknown)) {
    stop(
      "Unrecognized value(s) in the numeric cells of ", path, ": ",
      paste(ifelse(is.na(unknown), "<blank>", unknown), collapse = ", "),
      ". Extend SUPPRESSED_MARKER or MISSING_DENOM_MARKERS to classify them.",
      call. = FALSE
    )
  }
}

clean_ethnicity_label <- function(x) ifelse(x == "Non-Hispanic", "Not Hispanic", x)

# Every WONDER export ends with a metadata block (query parameters, citation,
# caveats) after a line containing only "---". Cut the file there so vroom
# stays strict about the data section.
read_wonder_csv <- function(path) {
  lines <- readLines(path, warn = FALSE)
  sep <- which(trimws(lines) == '"---"')
  if (!length(sep)) {
    stop(path, " has no '---' separator line, so its data section cannot be ",
         "delimited from its footer -- a truncated download, or not a WONDER export.")
  }
  vroom::vroom(
    I(lines[seq_len(sep[1] - 1)]),
    delim = ",", col_types = vroom::cols(.default = "c"), show_col_types = FALSE
  )
}

# Reads one raw export and standardizes it to long format for one dimension
# (age, sex or race_ethnicity; the other two "Overall"), keyed by cancer site.
# Columns are found by header name, since national files have no geography
# columns and total/age-band files have no category column.
#   margin    -- which breakdown the file is ("total", "age", "sex", "race",
#                "ethnicity"); used by complementary suppression, not written
#   cat_col   -- raw header holding the category, or NULL when the whole file
#                is one category (totals, age bands, mortality race files)
#   cat_value -- the category for a NULL cat_col
read_category <- function(path, ds, dim, margin, time_val, cat_col = NULL, cat_value = "Overall",
                          map_fn = identity) {
  df <- read_wonder_csv(path)
  raw_cols <- raw_value_cols(ds)

  df$geography <- if (ds$state_code_col %in% names(df)) df[[ds$state_code_col]] else NATIONAL_GEOGRAPHY

  missing_cols <- setdiff(c("Cancer Sites", "Cancer Sites Code", unname(raw_cols), cat_col), names(df))
  if (length(missing_cols)) {
    stop(path, " lacks column(s): ", paste(missing_cols, collapse = ", "),
         ". The export layout changed, or this is not the query the file name claims.")
  }

  df <- df %>% filter(
    !is.na(.data[["Cancer Sites Code"]]), !is.na(geography),
    .data[["Cancer Sites Code"]] != INVALID_SITE_CODE
  )
  if (!is.null(cat_col)) df <- df %>% filter(!(.data[[cat_col]] %in% DROP_CATEGORIES))

  # A sex-specific site crossed with the other sex (Cervix Uteri x Male, ...)
  # is "Not Applicable" in every cell, count included: structurally empty, not
  # missing data. Dropped.
  all_na <- Reduce(`&`, lapply(df[unname(raw_cols)], function(x) x %in% "Not Applicable"))
  df <- df[!all_na, ]

  stop_unknown_values(df, path, raw_cols)

  out <- tibble(
    geography = df$geography,
    time = time_val,
    cancer_site = trimws(df[["Cancer Sites"]]),
    cancer_site_code = df[["Cancer Sites Code"]],
    margin = margin,
    suppressed_flag = as.integer(any_cell(df, unname(raw_cols), is_suppressed)),
    missing_denom_flag = as.integer(any_cell(df, unname(raw_cols), is_missing_denom))
  )
  for (nm in PUBLISHED) out[[nm]] <- to_num(df[[raw_cols[[nm]]]])
  out[[dim]] <- if (is.null(cat_col)) cat_value else map_fn(trimws(df[[cat_col]]))
  for (other in setdiff(c("age", "sex", "race_ethnicity"), dim)) out[[other]] <- "Overall"
  out
}

# All files for one year: national + state, total + age bands + sex + race +
# ethnicity. A missing fixed-name file is an error, not a thinner table. State
# ethnicity (and incidence state race) are one file per category (WONDER fails
# on the single large query), so those are globbed; run the scraper's
# `--check --verify` to confirm none is missing.
read_year <- function(year_dir, ds) {
  time_val <- sprintf("%s-12-31", basename(year_dir))
  f <- function(name) {
    p <- file.path(year_dir, paste0(name, ".csv"))
    if (!file.exists(p)) stop("Missing raw file ", name, ".csv in ", year_dir)
    p
  }
  glob <- function(prefix) {
    p <- list.files(year_dir, pattern = sprintf("^%s_.*\\.csv$", prefix), full.names = TRUE)
    if (!length(p)) stop("No ", prefix, "_*.csv files in ", year_dir)
    p
  }
  read <- function(...) read_category(..., ds = ds, time_val = time_val)

  parts <- list()
  for (level in c("national", "state")) {
    parts[[length(parts) + 1]] <- read(f(paste0(level, "_total")), dim = "age", margin = "total")
    for (band in names(AGE_BANDS)) {
      parts[[length(parts) + 1]] <- read(
        f(sprintf("%s_age_%s", level, band)), dim = "age", margin = "age", cat_value = AGE_BANDS[[band]]
      )
    }
    parts[[length(parts) + 1]] <- read(f(paste0(level, "_gender")), dim = "sex", margin = "sex", cat_col = "Sex")
    if (ds$race_files == "grouped") {
      race_files <- if (level == "national") f("national_race") else glob("state_race")
      parts[[length(parts) + 1]] <- map_dfr(
        race_files, function(p) read(p, dim = "race_ethnicity", margin = "race", cat_col = "Race")
      )
    } else {
      parts[[length(parts) + 1]] <- map_dfr(names(RACE_SLUGS), function(slug) {
        read(f(sprintf("%s_race_%s", level, slug)), dim = "race_ethnicity", margin = "race",
             cat_value = RACE_SLUGS[[slug]])
      })
    }
    eth_files <- if (level == "national") f("national_ethnicity") else glob("state_ethnicity")
    parts[[length(parts) + 1]] <- map_dfr(eth_files, function(p) {
      read(p, dim = "race_ethnicity", margin = "ethnicity", cat_col = "Ethnicity",
           map_fn = clean_ethnicity_label)
    })
  }
  bind_rows(parts)
}

# -----------------------------------------------------------------------------
# Complementary suppression
# -----------------------------------------------------------------------------

# Every published sum in the table, as one "line" per total: a total row and
# the part rows that add up to it. Used by check_additivity() to confirm the
# sums gauss_suppress_year() assumes.
#   demographic  per geography/time/site: the total row and the rows of one
#                breakdown (age bands, sexes, races or ethnicities)
#   site         per geography/time/demographic cell: a parent site and its
#                child sites (site_tree)
#   geography    per time/site/demographic cell: the national row and the
#                state rows
# Returns line, id (row index into d), is_total and type. A line with no
# total row (none occur, but a partial pull could make one) is left out.
build_lines <- function(d, site_tree) {
  d$id <- seq_len(nrow(d))
  cell <- c("age", "sex", "race_ethnicity")
  out <- list()
  add <- function(totals, parts, by, type) {
    totals <- totals %>% select(all_of(by), id) %>% mutate(line = paste(type, row_number()))
    parts <- parts %>% select(all_of(by), id) %>% inner_join(select(totals, all_of(by), line), by = by)
    out[[length(out) + 1]] <<- bind_rows(
      tibble(line = totals$line, id = totals$id, is_total = TRUE),
      tibble(line = parts$line, id = parts$id, is_total = FALSE)
    ) %>% mutate(type = type)
  }

  for (m in c("age", "sex", "race", "ethnicity")) {
    add(filter(d, margin == "total"), filter(d, margin == m),
        c("geography", "time", "cancer_site_code"), m)
  }
  edges <- tibble(parent = rep(names(site_tree), lengths(site_tree)), child = unlist(site_tree))
  add(
    d %>% filter(cancer_site_code %in% edges$parent) %>% rename(parent = cancer_site_code),
    d %>% inner_join(edges, by = c(cancer_site_code = "child")),
    c("geography", "time", cell, "parent"), "site"
  )
  add(filter(d, geography == NATIONAL_GEOGRAPHY), filter(d, geography != NATIONAL_GEOGRAPHY),
      c("time", "cancer_site_code", cell), "geography")

  lines <- bind_rows(out)
  lines$line <- match(lines$line, unique(lines$line))
  lines
}

# The suppression below is only sound if the sums really hold. Where nothing
# in a line is suppressed, the parts must equal the total exactly, or (races,
# which leave out unknown categories, and ethnicities when eth_unpublished)
# be at most the total. Stops otherwise: SITE_TREE is out of date, or the
# export changed.
check_additivity <- function(d, lines, site_tree, eth_unpublished) {
  unknown_sites <- setdiff(unique(d$cancer_site_code), c(names(site_tree), unlist(site_tree)))
  if (length(unknown_sites)) {
    stop("Cancer site code(s) not in SITE_TREE: ", paste(unknown_sites, collapse = ", "))
  }
  inexact <- c("race", if (eth_unpublished) "ethnicity")
  per_line <- function(x) as.vector(rowsum(as.numeric(x), lines$line, reorder = TRUE))
  n <- d$count[lines$id]
  any_sup <- per_line(d$suppressed_flag[lines$id] == 1) > 0
  total <- per_line(ifelse(lines$is_total, n, 0))
  parts <- per_line(ifelse(lines$is_total, 0, n))
  type <- lines$type[match(seq_along(total), lines$line)]
  bad <- tibble(type, total, parts)[!any_sup, ] %>%
    filter(if_else(type %in% inexact, parts > total, parts != total))
  if (nrow(bad)) {
    stop(nrow(bad), " fully published sums do not add up (",
         paste(names(table(bad$type)), table(bad$type), sep = ": ", collapse = ", "),
         "); the suppression model in gauss_suppress_year() would not be sound.")
  }
}

# Secondary suppression for one year by Gaussian elimination
# (SSBtools::GaussSuppression, re-exported by GaussSuppression).
#
# The published cells are sums of the unpublished full cross-tabulation, the
# "inner cells": state x leaf cancer site x age band x sex x race x ethnicity.
# Race gets one extra inner level for the races that are not published
# ("Other Races and Unknown combined" on incidence; "More than one race" and
# "Not Available" on mortality), so the published races sum to less than the
# total, as in the data. Ethnicity gets one only when eth_unpublished: on
# incidence WONDER's "Unknown or Missing" ethnicity is 0 in every cell of
# 2010-2022, so Hispanic + Not Hispanic is an exact sum, and modelling it as
# exact errs toward suppressing more if that ever changes.
# x has one row per inner cell and one column per published cell (row i of d),
# with x[inner, cell] = 1 when the inner cell adds into the published cell:
# its state or the nation, its leaf site or any ancestor in site_tree, and the
# Overall cell, its age band, its sex, its race and its ethnicity.
#   - Sex-specific sites only get inner cells for the sex they exist for
#     (leaf_sex: "<site code> <sex>" pairs, taken from the full pull before
#     any site is dropped, since dropped sites still add into their parents).
#   - Sites and state race/ethnicity cells that are not published have no
#     column; their inner cells still add into the published totals above.
#   - A published zero tells everyone that every inner cell under it is zero,
#     so those inner cells are removed before the elimination.
# GaussSuppression then suppresses further cells until no CDC-suppressed cell
# is a linear combination of published cells. Candidates are tried largest
# first, so big totals and national cells are kept published where possible.
# Singleton handling is off: the inner-cell counts are unknown.
#
# Takes and returns plain vectors (not d), and uses only base R, Matrix and
# GaussSuppression, so it runs unchanged on a parallel worker.
gauss_suppress_year <- function(geography, site, age, sex, race_ethnicity, margin,
                                count, suppressed, site_tree, leaf_sex, age_bands,
                                eth_unpublished) {
  parent_of <- setNames(rep(names(site_tree), lengths(site_tree)), unlist(site_tree))
  leaves <- setdiff(unique(c(names(site_tree), unlist(site_tree))), names(site_tree))
  ancestors <- lapply(leaves, function(l) {
    a <- l
    while (!is.na(parent_of[a[length(a)]])) a <- c(a, parent_of[[a[length(a)]]])
    a
  })
  names(ancestors) <- leaves

  pub_key <- paste(geography, site, age, sex, race_ethnicity, sep = "|")
  states <- sort(unique(geography[geography != "00"]))
  races <- c(sort(unique(race_ethnicity[margin == "race"])), ".unpublished")
  eths <- c(sort(unique(race_ethnicity[margin == "ethnicity"])), if (eth_unpublished) ".unpublished")

  inner <- expand.grid(
    eth = eths, race = races, sex = c("Female", "Male"), age = age_bands,
    leaf = leaves, state = states, stringsAsFactors = FALSE
  )
  inner <- inner[paste(inner$leaf, inner$sex) %in% leaf_sex, ]

  demographic_cells <- list(
    c("Overall", "Overall", "Overall"),
    list(inner$age, "Overall", "Overall"),
    list("Overall", inner$sex, "Overall"),
    list("Overall", "Overall", ifelse(inner$race == ".unpublished", NA, inner$race)),
    list("Overall", "Overall", ifelse(inner$eth == ".unpublished", NA, inner$eth))
  )
  rows <- cols <- list()
  for (geo in list(inner$state, "00")) {
    for (depth in seq_len(max(lengths(ancestors)))) {
      site_at <- vapply(ancestors[inner$leaf], function(a) if (length(a) >= depth) a[[depth]] else NA_character_, "")
      for (dc in demographic_cells) {
        j <- match(paste(geo, site_at, dc[[1]], dc[[2]], dc[[3]], sep = "|"), pub_key)
        ok <- !is.na(j) & !is.na(site_at) & !is.na(dc[[3]])
        rows[[length(rows) + 1]] <- which(ok)
        cols[[length(cols) + 1]] <- j[ok]
      }
    }
  }
  x <- Matrix::sparseMatrix(
    i = unlist(rows), j = unlist(cols), x = 1, dims = c(nrow(inner), length(count))
  )

  published_zero <- which(!suppressed & count %in% 0)
  x <- x[Matrix::rowSums(x[, published_zero, drop = FALSE]) == 0, , drop = FALSE]

  secondary <- GaussSuppression::GaussSuppression(
    x,
    candidates = order(-ifelse(suppressed, 0, count)),
    primary = which(suppressed),
    singletonMethod = "none",
    printInc = FALSE, whenEmptySuppressed = NULL, whenEmptyUnsuppressed = NULL
  )
  seq_along(count) %in% secondary
}

# Runs gauss_suppress_year() on every year, in parallel, and blanks the
# secondary-suppressed cells. Years are independent: nothing is summed across
# them.
suppress_all_years <- function(d, leaf_sex, site_tree, ds, label) {
  years <- split(seq_len(nrow(d)), d$time)
  # The worker gets gauss_suppress_year as an argument: a closure's enclosing
  # environment is not sent to the workers when it is the global environment
  # (as when this script is run with Rscript), so it could not be found there.
  run_year <- function(i, d, suppress_fn, site_tree, leaf_sex, age_bands, eth_unpublished) {
    suppress_fn(
      d$geography[i], d$cancer_site_code[i], d$age[i], d$sex[i], d$race_ethnicity[i],
      d$margin[i], d$count[i], d$suppressed_flag[i] == 1,
      site_tree, leaf_sex, age_bands, eth_unpublished
    )
  }
  args <- list(suppress_fn = gauss_suppress_year, site_tree = site_tree, leaf_sex = leaf_sex,
               age_bands = unname(AGE_BANDS), eth_unpublished = ds$eth_unpublished)
  workers <- as.integer(Sys.getenv("CANCER_SUPPRESSION_WORKERS", parallel::detectCores()))
  workers <- max(1L, min(length(years), workers, na.rm = TRUE))
  started <- Sys.time()
  if (workers > 1) {
    cl <- parallel::makeCluster(workers)
    secondary <- tryCatch(
      do.call(parallel::parLapplyLB, c(list(
        cl, years, run_year,
        d = d[c("geography", "cancer_site_code", "age", "sex", "race_ethnicity", "margin",
                "count", "suppressed_flag")]
      ), args)),
      finally = parallel::stopCluster(cl)
    )
  } else {
    secondary <- do.call(lapply, c(list(years, run_year, d = d), args))
  }
  added <- logical(nrow(d))
  for (y in names(years)) added[years[[y]]] <- secondary[[y]]
  if (any(added & d$suppressed_flag == 1)) stop("GaussSuppression returned a primary cell as secondary")

  message(
    label, ": ", sum(d$suppressed_flag), " cells suppressed by CDC, ",
    sum(added), " more by GaussSuppression (", length(years), " years, ", workers, " workers, ",
    round(as.numeric(difftime(Sys.time(), started, units = "mins"))), " min)"
  )
  d[added, SUPPRESS_COLS] <- NA
  d$suppressed_flag[added] <- 1L
  d
}

# Builds one dataset's standardized table from its year folders.
build_dataset <- function(year_dirs, ds, label) {
  d <- map_dfr(year_dirs, read_year, ds = ds)

  dups <- d %>%
    count(geography, time, cancer_site_code, age, sex, race_ethnicity) %>%
    filter(n > 1)
  if (nrow(dups)) stop(nrow(dups), " duplicate geography/time/site/demographic keys")

  site_tree <- prune_tree(SITE_TREE, unique(d$cancer_site_code))
  lines <- build_lines(d, site_tree)
  check_additivity(d, lines, site_tree, ds$eth_unpublished)
  # Sites to publish and sex-specific sites, from the full pull.
  national_min <- d %>%
    filter(geography == NATIONAL_GEOGRAPHY, margin == "total") %>%
    group_by(cancer_site_code) %>%
    summarise(min_count = min(count), .groups = "drop")
  keep_sites <- national_min$cancer_site_code[
    !is.na(national_min$min_count) & national_min$min_count >= ds$min_national_count
  ]
  leaf_sex <- unique(paste(d$cancer_site_code, d$sex)[d$margin == "sex"])

  d <- d %>%
    filter(
      cancer_site_code %in% keep_sites,
      geography == NATIONAL_GEOGRAPHY | !(margin %in% c("race", "ethnicity"))
    )
  message(label, ": publishing ", length(keep_sites), " of ", nrow(national_min),
          " cancer sites (at least ", ds$min_national_count, " U.S. ", ds$count_name, " every year)")

  d <- suppress_all_years(d, leaf_sex, site_tree, ds, label)

  value_names <- setNames(
    c(PUBLISHED, "suppressed_flag", "missing_denom_flag"),
    paste0(ds$prefix, c(ds$count_name, PUBLISHED[-1], "suppressed_flag", "missing_denom_flag"))
  )
  d %>%
    select(geography, time, cancer_site, cancer_site_code, age, sex, race_ethnicity, all_of(value_names)) %>%
    arrange(geography, time, cancer_site_code, age, sex, race_ethnicity)
}


# -----------------------------------------------------------------------------
# 1. Initialize process record and check raw/ for changes
# -----------------------------------------------------------------------------
process <- if (!file.exists("process.json")) list() else dcf::dcf_process_record()

# A dataset is rebuilt when any of its raw files is added, removed or changed
# (md5 of every CSV under its raw folder, keyed by relative path).
raw_files <- function(ds) {
  sort(list.files(ds$raw_dir, pattern = "\\.csv$", recursive = TRUE, full.names = TRUE))
}
raw_states <- lapply(DATASETS, function(ds) {
  files <- raw_files(ds)
  if (!length(files)) stop("No raw CSV files under ", ds$raw_dir, "; run the scraper first (scraper/README.md)")
  list(hash = as.list(tools::md5sum(files)))
})
changed <- names(DATASETS)[!map2_lgl(
  DATASETS, raw_states, function(ds, state) identical(process[[ds$state_field]], state)
)]

for (name in changed) {
  ds <- DATASETS[[name]]
  label <- sprintf("wonder-cancer (%s)", name)
  year_dirs <- sort(list.dirs(ds$raw_dir, recursive = FALSE))
  year_dirs <- year_dirs[grepl("^[0-9]{4}$", basename(year_dirs))]

  # ---------------------------------------------------------------------------
  # 2. Build the standardized table
  # ---------------------------------------------------------------------------
  data_state <- build_dataset(year_dirs, ds, label)

  # ---------------------------------------------------------------------------
  # 3. Write standardized output
  # ---------------------------------------------------------------------------
  vroom::vroom_write(data_state, ds$output, delim = ",")
  message(
    label, ": ", basename(ds$output), " - ", nrow(data_state), " rows, ",
    n_distinct(data_state$geography), " geographies, ",
    n_distinct(data_state$cancer_site_code), " cancer sites, ",
    min(data_state$time), " to ", max(data_state$time)
  )

  # ---------------------------------------------------------------------------
  # 4. Record processed state
  # ---------------------------------------------------------------------------
  process[[ds$state_field]] <- raw_states[[name]]
  dcf::dcf_process_record(updated = process)
}