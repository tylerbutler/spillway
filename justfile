# Type-safe Fluid Framework protocol logic (Gleam)

# === ALIASES ===
alias b := build
alias t := test
alias f := format
alias l := format-check
alias lint := format-check
alias c := clean

# Default recipe
default:
    @just --list

# === STANDARD RECIPES ===

# Compile the project
build:
    trellis run build --target all

# Run tests
test:
    trellis run test --target all

# Type-check both targets
check:
    trellis run check --target all

# Generate Gleam API documentation
docs:
    trellis run docs

# Run shared contracts in a real browser (install Chromium first)
test-browser:
    pnpm run test:browser

# Format code
format:
    trellis run format

# Check formatting
format-check:
    trellis run format --check

# Remove build artifacts
clean:
    rm -rf build

# Full validation workflow
ci: format-check check test build test-browser

alias pr := ci

# === SITE ===

# Build the Astro site
site-build:
    pnpm run build

# Run the Astro dev server
site-dev:
    pnpm run dev

# Preview the built site
site-preview:
    pnpm run preview
