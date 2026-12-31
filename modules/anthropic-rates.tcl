# anthropic-rates.tcl - Claude model token rates, as a tallyman rates dict.
#
# DERIVED from the anthropic-rates.csv table in the questlog repository's
# data/, the source of truth for these figures. There is no generator
# script: when a rate changes there, the dict below is retyped from the
# table by hand, and copies vendored beside coachman elsewhere are
# refreshed from this file, then diffed. Do not edit a rate here alone:
# a figure that disagrees with the CSV is a silent mispricing.
#
# Shape: model -> sorted list of {effective_from input output cache_write
# cache_read prompt_min ?cache_write_1h?}, each rate a price per million
# tokens. The rows sharing a model's latest effective_from at or before a
# request's date are the era that billed it; prompt_min, the smallest prompt
# length (one request's input + cache-write + cache-read tokens) a row prices,
# splits an era into cards for a model billed by prompt length, 0 for a model
# with one price; cache_write_1h is the price of a cache write kept for an
# hour, twice the input price on every model Anthropic's pricing page lists,
# absent for a model that predates prompt caching, and then every write
# bills at cache_write. A model's fast-mode prices are the entry named for it
# with -fast on the end. This table needs tallyman 2.3 or later to price as
# written: from 1.6 a request in fast mode is priced at the standard rate, and
# before 1.6 every request on the era's last row at the five-minute rate.
# `source` this file to obtain the dict:
#     set rates [source [file join $vendor anthropic-rates.tcl]]

dict create \
    claude-2.0                   {{2023-07-11 8 24 10.00 0.80 0}} \
    claude-2.1                   {{2023-11-21 8 24 10.00 0.80 0}} \
    claude-3-5-haiku-20241022    {{2024-11-04 0.80 4 1.00 0.08 0 1.60}} \
    claude-3-5-sonnet-20240620   {{2024-06-20 3 15 3.75 0.30 0 6}} \
    claude-3-5-sonnet-20241022   {{2024-10-22 3 15 3.75 0.30 0 6}} \
    claude-3-7-sonnet-20250219   {{2025-02-19 3 15 3.75 0.30 0 6}} \
    claude-3-haiku-20240307      {{2024-03-07 0.25 1.25 0.30 0.03 0 0.50}} \
    claude-3-opus-20240229       {{2024-02-29 15 75 18.75 1.50 0 30}} \
    claude-3-sonnet-20240229     {{2024-02-29 3 15 3.75 0.30 0}} \
    claude-fable-5               {{2026-06-09 10 50 12.50 1.00 0 20}} \
    claude-fable-5-1             {{2026-09-01 10 50 12.50 0.25 0 20}} \
    claude-fable-5-2             {{2026-11-09 8 40 10.00 0.20 0 16}} \
    claude-fable-5-2-fast        {{2026-11-09 16 80 20.00 0.40 0 32}} \
    claude-haiku-3-5             {{2024-11-04 0.80 4 1.00 0.08 0 1.60}} \
    claude-haiku-4-5             {{2025-10-15 1 5 1.25 0.10 0 2}} \
    claude-haiku-4-5-20251001    {{2025-10-15 1 5 1.25 0.10 0 2}} \
    claude-haiku-5-5             {{2026-10-07 0.10 0.50 0.125 0.01 0 0.20} {2026-10-07 0.50 2.50 0.625 0.05 100001 1.00}} \
    claude-instant-1.2           {{2023-08-09 0.80 2.40 1.00 0.08 0}} \
    claude-mythos-5              {{2026-06-09 10 50 12.50 1.00 0 20}} \
    claude-mythos-5-1            {{2026-09-01 10 50 12.50 0.25 0 20}} \
    claude-mythos-5-2            {{2026-11-09 8 40 10.00 0.20 0 16}} \
    claude-mythos-5-2-fast       {{2026-11-09 16 80 20.00 0.40 0 32}} \
    claude-opus-4-0              {{2025-05-14 15 75 18.75 1.50 0 30}} \
    claude-opus-4-1              {{2025-08-05 15 75 18.75 1.50 0 30}} \
    claude-opus-4-1-20250805     {{2025-08-05 15 75 18.75 1.50 0 30}} \
    claude-opus-4-20250514       {{2025-05-14 15 75 18.75 1.50 0 30}} \
    claude-opus-4-5              {{2025-11-24 5 25 6.25 0.50 0 10}} \
    claude-opus-4-5-20251101     {{2025-11-24 5 25 6.25 0.50 0 10}} \
    claude-opus-4-6              {{2026-02-05 5 25 6.25 0.50 0 10}} \
    claude-opus-4-7              {{2026-04-16 5 25 6.25 0.50 0 10}} \
    claude-opus-4-8              {{2026-05-28 5 25 6.25 0.50 0 10}} \
    claude-opus-4-8-fast         {{2026-05-28 10 50 12.50 1.00 0 20}} \
    claude-opus-5                {{2026-07-24 5 25 6.25 0.50 0 10}} \
    claude-opus-5-fast           {{2026-07-24 10 50 12.50 1.00 0 20}} \
    claude-opus-5-5              {{2026-09-22 4 20 5.00 0.20 0 8}} \
    claude-opus-5-5-fast         {{2026-09-22 8 40 10.00 0.40 0 16}} \
    claude-opus-5-6              {{2026-12-21 4 20 5.00 0.20 0 8}} \
    claude-opus-5-6-fast         {{2026-12-21 8 40 10.00 0.40 0 16}} \
    claude-sonnet-4-0            {{2025-05-14 3 15 3.75 0.30 0 6}} \
    claude-sonnet-4-20250514     {{2025-05-14 3 15 3.75 0.30 0 6}} \
    claude-sonnet-4-5            {{2025-09-29 3 15 3.75 0.30 0 6}} \
    claude-sonnet-4-5-20250929   {{2025-09-29 3 15 3.75 0.30 0 6}} \
    claude-sonnet-4-6            {{2026-02-17 3 15 3.75 0.30 0 6}} \
    claude-sonnet-5              {{2026-06-30 2 10 2.50 0.20 0 4}} \
    claude-sonnet-5-5            {{2026-09-28 2 10 2.50 0.10 0 4}} \
    claude-sonnet-5-6            {{2026-12-21 2 10 2.50 0.10 0 4}}
