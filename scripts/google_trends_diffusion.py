#!/usr/bin/env python3
"""Collect brand-only Google Trends data with a category-level bridge brand.

This version deliberately does not send category names to Google Trends. The
category is used only as metadata for grouping brands from the Tracksuit sample.

For each category:
- choose a bridge brand, either the first alphanumeric brand or the brand with
  the highest minimum monthly interest in a prior calibration pull;
- include that bridge in every request for the category;
- compare it with up to four other brands per request;
- checkpoint raw chunks and assemble a monthly long-form output.
"""

from __future__ import annotations

import argparse
import re
import shutil
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

import pandas as pd
from pytrends.exceptions import TooManyRequestsError
from pytrends.request import TrendReq


ROOT = Path(__file__).resolve().parents[1]
INPUT_CSV = ROOT / "sample-category-data.csv"
OUT_DIR = ROOT / "data" / "google_trends"
RAW_DIR = OUT_DIR / "raw_chunks"
BRIDGE_CSV = OUT_DIR / "bridge_brand_mapping.csv"
BRIDGE_CALIBRATION_CSV = OUT_DIR / "bridge_brand_calibration_scores.csv"
BRAND_SEARCH_TERM_CSV = OUT_DIR / "brand_search_term_mapping.csv"
PLAN_CSV = OUT_DIR / "google_trends_request_plan.csv"
MONTHLY_CSV = OUT_DIR / "google_trends_monthly_long.csv"
BRIDGE_DIAGNOSTICS_CSV = OUT_DIR / "bridge_brand_diagnostics.csv"
LOG_CSV = OUT_DIR / "google_trends_collection_log.csv"

TIMEFRAME = "2020-01-01 2026-07-05"
GEO = "AU"
HL = "en-AU"
TZ = -600  # Australia/Brisbane, UTC+10. pytrends uses reversed sign convention.


@dataclass(frozen=True)
class RequestSpec:
    request_id: str
    raw_category_name: str
    bridge_brand: str
    bridge_search_term: str
    chunk_index: int
    terms: list[str]


BRAND_SEARCH_TERM_OVERRIDES: dict[str, tuple[str, str]] = {
    "Hart & Soul": ("Hart and Soul", "Use common searchable form with written-out ampersand."),
    "Ultimate": ("Ultimate Yoghurt", "Disambiguate generic word."),
    "Fruits": ("Fruits Hair", "Disambiguate generic word."),
    "Adore": ("Adore Beauty", "Disambiguate generic word."),
    "Jordans": ("Jordans Cereal", "Disambiguate generic surname/brand."),
    "Mingle": ("Mingle Seasoning", "Disambiguate generic word."),
    "Kailis Brothers (KB)": ("Kailis Brothers", "Remove internal abbreviation."),
    "Skipper (formerly Tirtyl)": ("Skipper", "Use the current brand name as the search term."),
    "Doctors (e.g. GP)": ("GP", "Replace survey example label with searchable term."),
    "Byron Bay, New South Wales": ("Byron Bay", "Remove state qualifier."),
    "Margaret River Region, Western Australia": ("Margaret River", "Remove formal region/state wording."),
    "Noosa, Queensland": ("Noosa", "Remove state qualifier."),
    "Port Douglas, Queensland": ("Port Douglas", "Remove state qualifier."),
    "Go-to-skincare": ("Go-To Skincare", "Normalize and disambiguate brand search."),
    "Go-To": ("Go-To Skincare", "Disambiguate from generic phrase."),
    "Software": ("Software Skincare", "Disambiguate from software searches."),
    "MONDAY": ("Monday Hair", "Disambiguate from weekday searches."),
    "Allpress Espresso": ("Allpress", "Use the shorter consumer search phrase."),
    "House": ("House Kitchenware", "Disambiguate generic retailer name."),
    "Kitchenware": ("Kitchenware Australia", "Disambiguate pure category/generic term."),
    "Entertainment": ("Entertainment Book", "Disambiguate generic word."),
    "Review": ("Review Clothing", "Disambiguate generic word."),
    "Cue": ("Cue Clothing", "Disambiguate generic word."),
    "Oxford": ("Oxford Shop", "Disambiguate generic word."),
    "Connor": ("Connor Clothing", "Disambiguate generic name."),
    "Freedom": ("Freedom Furniture", "Disambiguate generic word."),
    "Nine": ("Nine News", "Disambiguate media brand search."),
    "Hack": ("Triple J Hack", "Disambiguate generic word."),
    "SORTED.": ("Sorted Drinks", "Remove punctuation and disambiguate beverage brand."),
    "The Natural Confectionery Co.": (
        "Natural Confectionery Company",
        "Use common consumer search phrase.",
    ),
    "General Pants Co.": ("General Pants", "Remove company suffix."),
    "Cheek Media Co.": ("Cheek Media", "Remove company suffix."),
    "yd.": ("yd", "Remove trailing punctuation."),
    "alya skin.": ("Alya Skin", "Remove trailing punctuation and normalize case."),
    "Bed Bath N’ Table": ("Bed Bath N Table", "Normalize curly apostrophe."),
    "Arnott’s": ("Arnott's", "Normalize curly apostrophe."),
    "Summer’s Eve": ("Summer's Eve", "Normalize curly apostrophe."),
    "Double ‘D’": ("Double D", "Normalize curly quotes."),
    "Roll’d": ("Roll'd", "Normalize curly apostrophe."),
    "R.M.Williams": ("RM Williams", "Use common search form."),
    "M.J. Bale": ("MJ Bale", "Use common search form."),
    "ST. ALI": ("St Ali", "Use common search form."),
    "Kärcher": ("Karcher", "Use common non-accented search form."),
    "Avène": ("Avene", "Use common non-accented search form."),
    "Nestlé": ("Nestle", "Use common non-accented search form."),
    "Ārepa": ("Arepa", "Use common non-accented search form."),
}


def slugify(value: str) -> str:
    keep = [c.lower() if c.isalnum() else "_" for c in value]
    slug = "".join(keep).strip("_")
    while "__" in slug:
        slug = slug.replace("__", "_")
    return slug or "blank"


def alphanumeric_key(value: str) -> str:
    return re.sub(r"[^0-9a-zA-Z]+", "", value).lower()


def load_sample() -> pd.DataFrame:
    df = pd.read_csv(INPUT_CSV)
    df.columns = [c.lower() for c in df.columns]
    return df


def sorted_brands(values: Iterable[str]) -> list[str]:
    brands = sorted({v for v in values if isinstance(v, str) and alphanumeric_key(v)})
    return sorted(brands, key=lambda brand: (alphanumeric_key(brand), brand.lower()))


def search_term_for_brand(brand: str) -> str:
    search_term = BRAND_SEARCH_TERM_OVERRIDES.get(brand, (brand, ""))[0]
    if search_term != "M&M's":
        search_term = search_term.replace("&", "and")
    return search_term


def search_term_mapping_for_brand(brand: str) -> tuple[str, str]:
    override_term, override_rationale = BRAND_SEARCH_TERM_OVERRIDES.get(
        brand, (brand, "Use raw brand name as search term.")
    )
    search_term = search_term_for_brand(brand)
    rationales = []
    if override_rationale:
        rationales.append(override_rationale)
    if override_term != "M&M's" and "&" in override_term:
        rationales.append('Replace ampersand with "and".')
    return search_term, " ".join(rationales)


def build_brand_search_term_mapping(df: pd.DataFrame) -> pd.DataFrame:
    rows = []
    for brand in sorted_brands(df["brand_name"].dropna()):
        search_term, rationale = search_term_mapping_for_brand(brand)
        rows.append(
            {
                "raw_brand_name": brand,
                "search_term": search_term,
                "changed": brand != search_term,
                "mapping_rationale": rationale,
            }
        )
    return pd.DataFrame(rows)


def chunks(values: list[str], size: int) -> Iterable[list[str]]:
    for start in range(0, len(values), size):
        yield values[start : start + size]


def build_first_alphanumeric_bridge_mapping(df: pd.DataFrame) -> pd.DataFrame:
    rows = []
    for category in sorted(df["category_name"].dropna().unique()):
        brands = sorted_brands(df.loc[df["category_name"].eq(category), "brand_name"].dropna())
        if not brands:
            raise ValueError(f"No alphanumeric brands found for category: {category}")
        bridge_brand = brands[0]
        rows.append(
            {
                "raw_category_name": category,
                "bridge_brand": bridge_brand,
                "bridge_sort_key": alphanumeric_key(bridge_brand),
                "n_brands": len(brands),
                "selection_rule": "first brand after sorting by lowercase alphanumeric characters",
            }
        )
    return pd.DataFrame(rows)


def build_highest_minimum_bridge_mapping(
    df: pd.DataFrame, calibration_monthly: pd.DataFrame
) -> tuple[pd.DataFrame, pd.DataFrame]:
    required = {"raw_category_name", "interest"}
    missing = required - set(calibration_monthly.columns)
    if missing:
        raise ValueError(f"Calibration monthly file is missing columns: {sorted(missing)}")

    brand_column = "raw_brand_name" if "raw_brand_name" in calibration_monthly.columns else "term"

    valid_pairs = df[["category_name", "brand_name"]].dropna().drop_duplicates()
    valid_pairs = valid_pairs.rename(
        columns={"category_name": "raw_category_name", "brand_name": brand_column}
    )

    scores = (
        calibration_monthly.merge(valid_pairs, on=["raw_category_name", brand_column], how="inner")
        .groupby(["raw_category_name", brand_column], as_index=False)
        .agg(
            search_term=("term", "first"),
            min_interest=("interest", "min"),
            median_interest=("interest", "median"),
            mean_interest=("interest", "mean"),
            max_interest=("interest", "max"),
            n_observations=("interest", "size"),
            n_request_chunks=("request_id", "nunique"),
        )
    )
    scores["brand_sort_key"] = scores[brand_column].map(alphanumeric_key)
    scores = scores.sort_values(
        [
            "raw_category_name",
            "min_interest",
            "median_interest",
            "mean_interest",
            "brand_sort_key",
            brand_column,
        ],
        ascending=[True, False, False, False, True, True],
    )
    scores["rank_within_category"] = scores.groupby("raw_category_name").cumcount() + 1

    rows = []
    categories = sorted(df["category_name"].dropna().unique())
    scored_categories = set(scores["raw_category_name"])
    missing_categories = sorted(set(categories) - scored_categories)
    if missing_categories:
        raise ValueError(f"No calibration scores found for categories: {missing_categories}")

    for category in categories:
        brands = sorted_brands(df.loc[df["category_name"].eq(category), "brand_name"].dropna())
        chosen = scores.loc[scores["raw_category_name"].eq(category)].iloc[0]
        rows.append(
            {
                "raw_category_name": category,
                "bridge_brand": chosen[brand_column],
                "bridge_search_term": chosen["search_term"],
                "bridge_sort_key": alphanumeric_key(chosen[brand_column]),
                "n_brands": len(brands),
                "selection_rule": "highest minimum monthly interest in calibration pull",
                "calibration_min_interest": chosen["min_interest"],
                "calibration_median_interest": chosen["median_interest"],
                "calibration_mean_interest": chosen["mean_interest"],
                "calibration_n_observations": chosen["n_observations"],
                "calibration_n_request_chunks": chosen["n_request_chunks"],
            }
        )

    return pd.DataFrame(rows), scores


def build_request_plan(
    df: pd.DataFrame, bridge_mapping: pd.DataFrame
) -> tuple[pd.DataFrame, list[RequestSpec]]:
    bridge_lookup = dict(zip(bridge_mapping["raw_category_name"], bridge_mapping["bridge_brand"]))
    rows = []
    specs: list[RequestSpec] = []

    for category_number, category in enumerate(sorted(df["category_name"].dropna().unique()), start=1):
        brands = sorted_brands(df.loc[df["category_name"].eq(category), "brand_name"].dropna())
        bridge_brand = bridge_lookup[category]
        comparison_brands = [brand for brand in brands if brand != bridge_brand]

        for chunk_index, brand_chunk in enumerate(chunks(comparison_brands, 4), start=1):
            request_id = f"cat_{category_number:02d}__{slugify(category)}__chunk_{chunk_index:02d}"
            raw_terms = [bridge_brand] + brand_chunk
            terms = [search_term_for_brand(brand) for brand in raw_terms]
            if len(terms) != len(set(terms)):
                raise ValueError(f"Duplicate search terms in {request_id}: {terms}")
            spec = RequestSpec(
                request_id=request_id,
                raw_category_name=category,
                bridge_brand=bridge_brand,
                bridge_search_term=search_term_for_brand(bridge_brand),
                chunk_index=chunk_index,
                terms=terms,
            )
            specs.append(spec)

            for term_position, (raw_brand, term) in enumerate(zip(raw_terms, terms)):
                rows.append(
                    {
                        "request_id": request_id,
                        "raw_category_name": category,
                        "bridge_brand": bridge_brand,
                        "bridge_search_term": search_term_for_brand(bridge_brand),
                        "chunk_index": chunk_index,
                        "term_position": term_position,
                        "raw_brand_name": raw_brand,
                        "term": term,
                        "term_role": "bridge" if term_position == 0 else "brand",
                        "timeframe": TIMEFRAME,
                        "geo": GEO,
                    }
                )

    return pd.DataFrame(rows), specs


def specs_from_plan(plan: pd.DataFrame) -> list[RequestSpec]:
    specs = []
    for request_id, request_rows in plan.groupby("request_id", sort=False):
        request_rows = request_rows.sort_values("term_position")
        specs.append(
            RequestSpec(
                request_id=request_id,
                raw_category_name=request_rows["raw_category_name"].iloc[0],
                bridge_brand=request_rows["bridge_brand"].iloc[0],
                bridge_search_term=request_rows["bridge_search_term"].iloc[0]
                if "bridge_search_term" in request_rows
                else search_term_for_brand(request_rows["bridge_brand"].iloc[0]),
                chunk_index=int(request_rows["chunk_index"].iloc[0]),
                terms=request_rows["term"].tolist(),
            )
        )
    return specs


def write_setup_files(
    bridge_rule: str = "first-alphanumeric",
    calibration_monthly: pd.DataFrame | None = None,
    existing_bridge_mapping: pd.DataFrame | None = None,
) -> tuple[pd.DataFrame, list[RequestSpec]]:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    df = load_sample()
    brand_search_mapping = build_brand_search_term_mapping(df)
    brand_search_mapping.to_csv(BRAND_SEARCH_TERM_CSV, index=False)

    if existing_bridge_mapping is not None:
        bridge_mapping = existing_bridge_mapping
        bridge_mapping["bridge_search_term"] = bridge_mapping["bridge_brand"].map(search_term_for_brand)
    elif bridge_rule == "first-alphanumeric":
        bridge_mapping = build_first_alphanumeric_bridge_mapping(df)
    elif bridge_rule == "highest-minimum":
        if calibration_monthly is None:
            raise ValueError("--bridge-rule highest-minimum requires --calibration-monthly")
        bridge_mapping, calibration_scores = build_highest_minimum_bridge_mapping(
            df, calibration_monthly
        )
        calibration_scores.to_csv(BRIDGE_CALIBRATION_CSV, index=False)
    else:
        raise ValueError(f"Unknown bridge rule: {bridge_rule}")
    plan, specs = build_request_plan(df, bridge_mapping)
    bridge_mapping.to_csv(BRIDGE_CSV, index=False)
    plan.to_csv(PLAN_CSV, index=False)
    return plan, specs


def clear_outputs() -> None:
    if OUT_DIR.exists():
        shutil.rmtree(OUT_DIR)


def raw_path(request_id: str) -> Path:
    return RAW_DIR / f"{request_id}.csv"


def collect_one(pytrends: TrendReq, spec: RequestSpec) -> pd.DataFrame:
    pytrends.build_payload(spec.terms, cat=0, timeframe=TIMEFRAME, geo=GEO, gprop="")
    trends = pytrends.interest_over_time()
    if trends.empty:
        return pd.DataFrame()

    trends = trends.drop(columns=["isPartial"], errors="ignore")
    trends = trends.reset_index().rename(columns={"date": "week"})
    trends.insert(0, "request_id", spec.request_id)
    trends.insert(1, "raw_category_name", spec.raw_category_name)
    trends.insert(2, "bridge_brand", spec.bridge_brand)
    trends.insert(3, "bridge_search_term", spec.bridge_search_term)
    trends.insert(4, "chunk_index", spec.chunk_index)
    return trends


def collect(
    sleep_seconds: float,
    max_requests: int | None,
    force: bool,
    bridge_rule: str,
    calibration_monthly: pd.DataFrame | None,
    use_existing_plan: bool,
    request_ids: set[str] | None,
) -> None:
    if use_existing_plan:
        if not PLAN_CSV.exists():
            raise ValueError(f"--use-existing-plan requires {PLAN_CSV}")
        specs = specs_from_plan(pd.read_csv(PLAN_CSV))
    else:
        _, specs = write_setup_files(bridge_rule, calibration_monthly)
    if request_ids:
        specs = [spec for spec in specs if spec.request_id in request_ids]
    if max_requests is not None:
        specs = specs[:max_requests]

    pytrends = TrendReq(
        hl=HL,
        tz=TZ,
        timeout=(10, 30),
        retries=2,
        backoff_factor=1.5,
    )
    log_rows = []

    for index, spec in enumerate(specs, start=1):
        output_path = raw_path(spec.request_id)
        if output_path.exists() and not force:
            print(f"[{index}/{len(specs)}] skip existing {spec.request_id}")
            continue

        status = "ok"
        error = ""
        started = pd.Timestamp.utcnow().isoformat()
        try:
            print(f"[{index}/{len(specs)}] collect {spec.request_id}: {spec.terms}")
            trends = collect_one(pytrends, spec)
            trends.to_csv(output_path, index=False)
        except TooManyRequestsError as exc:
            status = "rate_limited"
            error = repr(exc)
            log_rows.append(log_entry(spec, started, status, error))
            write_log(log_rows)
            print("Rate limited by Google Trends. Sleeping 60 seconds before stopping.")
            time.sleep(60)
            break
        except Exception as exc:  # noqa: BLE001 - keep long batch resumable.
            status = "error"
            error = repr(exc)
            print(f"ERROR {spec.request_id}: {error}")
        finally:
            if status != "rate_limited":
                log_rows.append(log_entry(spec, started, status, error))
                write_log(log_rows)
                time.sleep(sleep_seconds)

    assemble_monthly()


def log_entry(spec: RequestSpec, started: str, status: str, error: str) -> dict[str, object]:
    return {
        "request_id": spec.request_id,
        "raw_category_name": spec.raw_category_name,
        "bridge_brand": spec.bridge_brand,
        "bridge_search_term": spec.bridge_search_term,
        "chunk_index": spec.chunk_index,
        "terms": "|".join(spec.terms),
        "started_utc": started,
        "status": status,
        "error": error,
    }


def write_log(rows: list[dict[str, object]]) -> None:
    if not rows:
        return
    current = pd.DataFrame(rows)
    if LOG_CSV.exists():
        previous = pd.read_csv(LOG_CSV)
        current = pd.concat([previous, current], ignore_index=True)
        current = current.drop_duplicates(["request_id", "started_utc"], keep="last")
    current.to_csv(LOG_CSV, index=False)


def assemble_monthly() -> None:
    if not PLAN_CSV.exists():
        return

    plan = pd.read_csv(PLAN_CSV)
    term_roles = plan[["request_id", "term", "raw_brand_name", "term_role"]].drop_duplicates()
    frames = []

    for path in sorted(RAW_DIR.glob("*.csv")):
        raw = pd.read_csv(path, parse_dates=["week"])
        if raw.empty:
            continue
        id_cols = [
            "request_id",
            "raw_category_name",
            "bridge_brand",
            "bridge_search_term",
            "chunk_index",
            "week",
        ]
        value_cols = [c for c in raw.columns if c not in id_cols]
        long = raw.melt(id_vars=id_cols, value_vars=value_cols, var_name="term", value_name="interest")
        frames.append(long)

    if not frames:
        return

    weekly = pd.concat(frames, ignore_index=True)
    weekly["month"] = weekly["week"].dt.to_period("M").dt.to_timestamp()
    monthly = (
        weekly.groupby(
            [
                "request_id",
                "raw_category_name",
                "bridge_brand",
                "bridge_search_term",
                "chunk_index",
                "month",
                "term",
            ],
            as_index=False,
        )["interest"]
        .mean()
        .round(6)
    )
    monthly = monthly.merge(term_roles, on=["request_id", "term"], how="left")

    bridge_monthly = monthly.loc[monthly["term_role"].eq("bridge")][
        ["request_id", "month", "interest"]
    ].rename(columns={"interest": "bridge_interest"})
    monthly = monthly.merge(bridge_monthly, on=["request_id", "month"], how="left")
    monthly["interest_per_bridge_point"] = monthly.apply(
        lambda row: row["interest"] / row["bridge_interest"]
        if pd.notna(row["bridge_interest"]) and row["bridge_interest"] != 0
        else pd.NA,
        axis=1,
    )
    monthly.to_csv(MONTHLY_CSV, index=False)
    write_bridge_diagnostics(monthly)
    print(f"Wrote {MONTHLY_CSV} ({len(monthly):,} rows)")
    print(f"Wrote {BRIDGE_DIAGNOSTICS_CSV}")


def write_bridge_diagnostics(monthly: pd.DataFrame) -> None:
    bridge_rows = monthly.loc[monthly["term_role"].eq("bridge")].copy()
    if bridge_rows.empty:
        return

    diagnostics = (
        bridge_rows.groupby(
            ["raw_category_name", "bridge_brand", "bridge_search_term", "request_id"],
            as_index=False,
        )
        .agg(
            n_month_observations=("interest", "size"),
            zero_months=("interest", lambda values: int((values == 0).sum())),
            mean_interest=("interest", "mean"),
            median_interest=("interest", "median"),
            min_interest=("interest", "min"),
            max_interest=("interest", "max"),
        )
        .round(6)
    )
    diagnostics["zero_month_share"] = (
        diagnostics["zero_months"] / diagnostics["n_month_observations"]
    ).round(6)
    diagnostics.to_csv(BRIDGE_DIAGNOSTICS_CSV, index=False)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--setup", action="store_true", help="Write bridge mapping and request plan only.")
    parser.add_argument("--collect", action="store_true", help="Collect Google Trends data.")
    parser.add_argument("--clear", action="store_true", help="Delete existing Google Trends outputs first.")
    parser.add_argument(
        "--bridge-rule",
        choices=["first-alphanumeric", "highest-minimum"],
        default="first-alphanumeric",
        help="Rule used to choose each category's bridge brand.",
    )
    parser.add_argument(
        "--calibration-monthly",
        type=Path,
        default=None,
        help="Prior monthly Trends output used by --bridge-rule highest-minimum.",
    )
    parser.add_argument("--sleep", type=float, default=8.0, help="Seconds between requests.")
    parser.add_argument("--max-requests", type=int, default=None, help="Optional cap for smoke tests.")
    parser.add_argument("--force", action="store_true", help="Re-fetch existing raw chunks.")
    parser.add_argument(
        "--request-id",
        action="append",
        default=None,
        help="Collect only this request_id. Can be passed more than once.",
    )
    parser.add_argument(
        "--use-existing-plan",
        action="store_true",
        help="Collect using the already-written request plan without regenerating setup files.",
    )
    parser.add_argument(
        "--use-existing-bridge-mapping",
        action="store_true",
        help="Rebuild setup files using the already-written bridge mapping.",
    )
    args = parser.parse_args()

    calibration_monthly = None
    existing_bridge_mapping = None
    if args.bridge_rule == "highest-minimum" and not args.use_existing_plan:
        if args.use_existing_bridge_mapping:
            existing_bridge_mapping = pd.read_csv(BRIDGE_CSV)
        elif args.calibration_monthly is None:
            raise ValueError("--bridge-rule highest-minimum requires --calibration-monthly")
        else:
            calibration_monthly = pd.read_csv(args.calibration_monthly)

    if args.clear:
        clear_outputs()

    if args.use_existing_plan:
        plan = pd.read_csv(PLAN_CSV)
    else:
        plan, _ = write_setup_files(args.bridge_rule, calibration_monthly, existing_bridge_mapping)
    print(f"Wrote {BRIDGE_CSV}")
    print(f"Wrote {BRAND_SEARCH_TERM_CSV}")
    if (
        args.bridge_rule == "highest-minimum"
        and not args.use_existing_plan
        and not args.use_existing_bridge_mapping
    ):
        print(f"Wrote {BRIDGE_CALIBRATION_CSV}")
    print(f"Wrote {PLAN_CSV} ({plan['request_id'].nunique()} requests)")

    if args.collect:
        collect(
            args.sleep,
            args.max_requests,
            args.force,
            args.bridge_rule,
            calibration_monthly,
            args.use_existing_plan,
            set(args.request_id) if args.request_id else None,
        )
    elif not args.setup:
        print("No collection requested. Use --collect to call Google Trends.")


if __name__ == "__main__":
    main()
