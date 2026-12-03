# Builds counties_2023.json, the county outlines for the dashboard's county
# map (Cancer_Incidence_Dashboard.qmd). Run once; the output is committed.
#
# Source: U.S. Census Bureau cartographic boundary file, 2023, 1:20,000,000
# (cb_2023_us_county_20m). 2023 geography matches State Cancer Profiles: the
# nine Connecticut planning regions (09110-09190) and Chugach / Copper River,
# AK (02063 / 02066). 50 states and DC only; coordinates rounded to 3 decimals.
suppressPackageStartupMessages(library(sf))

url <- "https://www2.census.gov/geo/tiger/GENZ2023/shp/cb_2023_us_county_20m.zip"
tmp <- tempfile(fileext = ".zip")
download.file(url, tmp, mode = "wb", quiet = TRUE)
dir <- tempfile(); unzip(tmp, exdir = dir)
shp <- st_read(file.path(dir, "cb_2023_us_county_20m.shp"), quiet = TRUE)

keep <- sprintf("%02d", c(1:56))
keep <- setdiff(keep, c("03", "07", "14", "43", "52"))  # unused FIPS codes
shp <- shp[shp$STATEFP %in% keep, "GEOID"]
shp <- st_transform(shp, 4326)

out <- "counties_2023.json"
if (file.exists(out)) invisible(file.remove(out))
# Not RFC7946: that rewinds outer rings counter-clockwise, which d3-geo
# (Plotly's map engine) reads as "everything except the county". The
# shapefile's clockwise outer rings are kept as they are.
st_write(shp, out, driver = "GeoJSON", quiet = TRUE,
         layer_options = c("COORDINATE_PRECISION=3", "ID_FIELD=GEOID"))
writeLines(as.character(jsonlite::minify(readLines(out, warn = FALSE))), out, useBytes = TRUE)
cat(nrow(shp), "counties written to", out, sprintf("(%.0f KB)\n", file.size(out) / 1024))
