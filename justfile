set shell := ["bash", "-euo", "pipefail", "-c"]
set dotenv-load := true

default:
    @just --list

check:
    moon check --deny-warn

fmt:
    moon fmt
    moon info

build:
    moon build

test:
    moon test
    just cram

# Install the native pim binary from this checkout.
install:
    moon install ./cmd/pim

# Replay the offline fixture in Toad and regenerate the README image.
screenshot:
    python3 scripts/screenshot/capture.py

cram:
    moon build
    moon cram test --work-directory . tests/cram

eval:
    moon build && moon cram test --work-directory . tests/live
