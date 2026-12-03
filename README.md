# cancer-data

PopHIVE cancer data sources, one folder per source. Each folder runs on its
own; run its scripts from inside that folder.

| folder | source | geography | contents |
| --- | --- | --- | --- |
| [`wonder/`](wonder/README.md) | CDC WONDER, U.S. Cancer Statistics (USCS) | national, state | incidence 2010–2022 and mortality 2018–2024 by cancer site and age, sex or race/ethnicity; the cancer incidence dashboard and trends report |
| [`state-cancer-profiles/`](state-cancer-profiles/README.md) | NCI / CDC State Cancer Profiles | county, state | county incidence (5-year average) and state screening and risk factors |

The dashboard (`wonder/Cancer_Incidence_Dashboard.qmd`) reads the State Cancer
Profiles outputs from `../state-cancer-profiles/data/`.

This repo combines the former `PopHIVE/wonder-cancer` and
`PopHIVE/state-cancer-profiles` repos; both histories are kept.
