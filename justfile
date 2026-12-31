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
    just integration
    just acp-tck
    just acpx

# Install the native pim binary from this checkout.
install:
    moon install ./cmd/pim

sync-codemode-prelude:
    node scripts/extract-codemode-prelude.mjs
    moon tool embed --text --name prelude_source -i sdk/codemode/embedded/prelude.js -o sdk/codemode/embedded/prelude_gen.mbt

cram:
    moon build
    moon cram test tests/cram

integration:
    moon build
    PIM_E2E=1 moon test tests/integration

acp-tck:
    moon build
    node scripts/test-acp-tck.mjs

acpx:
    moon build
    node scripts/test-acpx.mjs

eval:
    moon build && moon cram test tests/live
