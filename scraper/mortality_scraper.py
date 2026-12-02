"""
CDC WONDER Cancer Mortality Scraper
===================================
Database : United States Cancer Statistics, 2018-2024 Mortality, Single Race
           (USCS, D211) -- https://wonder.cdc.gov/cancermort-v2024_SR.html
Years    : 2018-2024 (the whole database)

The mortality counterpart of cancer_scraper.py, built to give the same
breakdowns as the incidence pull so the two can be set side by side:

Geographic resolution : national + state (no county level in USCS).
Breakdowns            : every query is grouped by Cancer Sites, then by ONE
                        of: nothing (total), age band, sex, race, Hispanic
                        ethnicity -- queried separately, not cross-tabulated.
Age bands             : 0-19, 20-49, 50+, as on incidence (same five-year Age
                        Group values; each band is one filtered query).
Race                  : the incidence categories -- AIAN, Asian or Pacific
                        Islander, Black, White. The mortality form is single
                        race and lists Asian and NHOPI separately, so every
                        race is one query filtered to that race (API = Asian +
                        NHOPI, aggregated by WONDER with its own rates, CIs
                        and suppression), not grouped by Race. The race comes
                        from the file name. "More than one race" and "Not
                        Available" are not pulled (no incidence counterpart).
Ethnicity             : national grouped by Hispanic Origin (all three values,
                        so ingest.R can see how many deaths have unknown
                        ethnicity); state one query per Hispanic / Non-Hispanic.
Measures              : deaths, population, crude rate + 95% CI + SE,
                        age-adjusted rate (2000 US std) + 95% CI + SE.

Output -> raw/uscs_mortality_2018_2024/<year>/:
    {national,state}_{total,age_0to19,age_20to49,age_50plus,gender}.csv
    {national,state}_race_{aian,api,black,white}.csv
    national_ethnicity.csv, state_ethnicity_{hispanic,nonhispanic}.csv

Run (same venv as cancer_scraper.py; see scraper/README.md):
    scraper/.venv/bin/python scraper/mortality_scraper.py
    scraper/.venv/bin/python scraper/mortality_scraper.py --check --verify
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import cdc_wonder_puller  # noqa: E402

DATASET_KEY = "uscs_mortality_2018_2024"
YEARS = (2018, 2024)
LEVELS = ["national", "state"]
AGE_GROUPING = "five_year"
GROUP_BY_ALWAYS = ["Cancer Sites"]

AGE_BANDS = {
    "0to19":  ["1", "1-4", "5-9", "10-14", "15-19"],
    "20to49": ["20-24", "25-29", "30-34", "35-39", "40-44", "45-49"],
    "50plus": ["50-54", "55-59", "60-64", "65-69", "70-74", "75-79", "80-84", "85+"],
}

# Race option values per incidence category, keyed by the filename slug.
RACES = {
    "aian": ["1002-5"],
    "api": ["A", "NHOPI"],
    "black": ["2054-5"],
    "white": ["2106-3"],
}

ETHNICITIES = {"hispanic": "2135-2", "nonhispanic": "2186-5"}

EXTRA_QUERIES = [
    "state_total=State,Cancer Sites",
    "national_ethnicity=Cancer Sites,Hispanic Origin",
] + [
    f"{level}_race_{slug}={geo}Cancer Sites|Race={','.join(codes)}"
    for level, geo in (("national", ""), ("state", "State,"))
    for slug, codes in RACES.items()
] + [
    f"state_ethnicity_{slug}=State,Cancer Sites,Hispanic Origin|Hispanic Origin={code}"
    for slug, code in ETHNICITIES.items()
]

BASE_ARGS = [
    "--dataset", DATASET_KEY,
    "--years", *map(str, YEARS),
    "--levels", *LEVELS,
    "--age", AGE_GROUPING,
    "--no-race",
    *[arg for g in GROUP_BY_ALWAYS for arg in ("--group-by", g)],
    *[arg for name, vals in AGE_BANDS.items() for arg in ("--age-band", f"{name}={','.join(vals)}")],
    *[arg for q in EXTRA_QUERIES for arg in ("--extra-query", q)],
]


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else list(argv)
    return cdc_wonder_puller.main(BASE_ARGS + argv)


if __name__ == "__main__":
    sys.exit(main())
