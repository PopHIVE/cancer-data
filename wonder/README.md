# pophive_cancer_data

Cancer data from CDC WONDER's United States Cancer Statistics (USCS)
databases, national and state, by cancer site and one of age band, sex, or
(national only) race or Hispanic ethnicity:

| file | database | years |
| --- | --- | --- |
| `standard/data_state.csv.gz` | new invasive cancer cases, USCS incidence ([D205](https://wonder.cdc.gov/cancer-v2022.html)) | 2010–2022 |
| `standard/data_state_mortality.csv.gz` | deaths with cancer as the underlying cause, USCS mortality, single race ([D211](https://wonder.cdc.gov/cancermort-v2024_SR.html)) | 2018–2024 |

County data are not available from these databases.

This is a dcf data source project, initialized following the pattern of
`dcf::dcf_add_source`, and laid out like
[wonder-scraper-drowning](https://github.com/PopHIVE/wonder-scraper-drowning):

- `scraper/`: reproducible CDC WONDER pulls into `raw/` (see
  [scraper/README.md](scraper/README.md)): `cancer_scraper.py` for
  incidence, `mortality_scraper.py` for mortality
- `ingest.R`: `raw/` -> `standard/`, including the secondary suppression
- `measure_info.json`: measure and source documentation

```R
dcf_check()
dcf_process()
```

`ingest.R` rebuilds a dataset only when its raw files change (md5 of every
CSV under its raw folder, stored in `process.json` as `raw_state` for
incidence and `raw_state_mortality` for mortality).

CDC replaces each database with every annual USCS release (new URL and code),
so a new release needs the scraper's `form_config.json` updated first, and a
new raw folder name in `DATASETS` in `ingest.R`.

## Output

Both files have the same layout, with the value columns prefixed
`cancer_incidence_` or `cancer_mortality_`: `geography` (state FIPS; `00` =
national), `time` (`YYYY-12-31`), `cancer_site`, `cancer_site_code`, `age`
(`0-19`/`20-49`/`50+`/`Overall`), `sex`, `race_ethnicity`, the count
(`cancer_incidence_cases` / `cancer_mortality_deaths`), `_population`,
`_crude_rate[_lcl|_ucl]`, `_age_adj_rate[_lcl|_ucl]`, `_suppressed_flag`,
`_missing_denom_flag`. Missing values are `NA`, and the two flags say why.

- Each row varies exactly one of age / sex / race_ethnicity; the others are
  `Overall`. Race and ethnicity rows are national only.
- Cancer sites: only sites with a minimum number of U.S. cases or deaths in
  every year (`min_national_count` in `DATASETS`): 2,500 cases for incidence
  (74 of WONDER's 104 sites for 2010–2022), 1,000 deaths for mortality (60 of
  83 sites for 2018–2024). The dropped rare sites still count toward their
  parent sites' totals.
- Parent and child cancer sites both appear: never sum across `cancer_site`.
  The mortality hierarchy is the incidence one with some nodes absent (no in
  situ breast, no Kaposi sarcoma, fewer subsites); the code is pruned to the
  sites each database has.
- Race and Hispanic ethnicity levels share `race_ethnicity` but overlap (every
  race includes Hispanic people): never sum across `race_ethnicity`.
- Race categories are the same in both files: American Indian or Alaska
  Native, Asian or Pacific Islander, Black or African American, White. The
  mortality database is single race and lists Asian and Native Hawaiian or
  Other Pacific Islander separately; the scraper queries them together, so the
  Asian or Pacific Islander row's rates and suppression are CDC's own.
- `_missing_denom_flag = 1` where CDC reports no population (in both files,
  only some zero-count age 0-19 rows).
- Dropped: `Other Races and Unknown combined` (incidence), `More than one race`
  and `Not Available` race (mortality, not pulled), `Unknown or Missing`
  ethnicity (no denominator), WONDER's `Invalid Value(s)` site, and the all-`Not
  Applicable` rows of sex-specific sites crossed with the other sex.

## Suppression

CDC suppresses every cell with fewer than 16 cases or deaths. Because the
breakdowns are separate queries, the published table adds up in several
directions within each year: sexes and age bands sum to the total, races to at
most the total, Hispanic/Not Hispanic to the total (incidence, where unknown
ethnicity is always 0) or at most the total (mortality), child sites to their
parent site, and the 51 states to the national row. A suppressed count could
then be worked out from published cells.

`ingest.R` runs secondary suppression by Gaussian elimination
(`GaussSuppression`, as in PopHIVE/crisis-text-line) on each year of each
dataset: the published cells are modelled as sums of the unpublished
cross-tabulation (state x leaf site x age band x sex x race x ethnicity,
including the unpublished sites, races and state race/ethnicity cells), and
further cells are suppressed until no CDC-suppressed cell is a linear
combination of published ones. Larger cells are kept published first.
Secondary-suppressed rows have the count, rates and CIs removed (population is
kept, as CDC does) and `_suppressed_flag = 1`, the same as CDC-suppressed rows.
`check_additivity()` stops the run if any of the sums stops holding (e.g. a new
site in the hierarchy).

The site cutoff and national-only race/ethnicity are there to limit how much
the linked totals force to be suppressed. Incidence 2010–2022: 50,561 cells
(16.9%) suppressed by CDC, 34,325 (11.5%) more by the secondary suppression,
mostly state age bands. Mortality 2018–2024: 34,354 cells (26.4%) suppressed by
CDC, 15,337 (11.8%) more, again mostly state age bands. Every all-sites total
is published in both. Female Breast state rows are often suppressed while
"Male and Female Breast" is published: male breast counts are under 16 in
most states, and the larger combined total is the one kept.

The suppression guarantees no exact recovery; it does not widen the interval
two or more suppressed cells can be narrowed to. Each year takes 2–7 minutes
and years run in parallel (one worker per core; set
`CANCER_SUPPRESSION_WORKERS` to change): ~7 minutes for incidence with 13
workers, ~3 minutes for mortality.
