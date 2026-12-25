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

sync-codemode-prelude:
    node scripts/extract-codemode-prelude.mjs
    moon tool embed --text --name prelude_source -i sdk/codemode/embedded/prelude.js -o sdk/codemode/embedded/prelude_gen.mbt

cram:
    moon build
    moon cram test --work-directory . tests/cram

eval:
    moon build && moon cram test --work-directory . tests/live
