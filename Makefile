SHELL := /bin/bash -euo pipefail

SRC := $(shell find src -name "*.rs")
TARGET_DEV := target/debug/mdslw
TARGET_PROD := target/x86_64-unknown-linux-musl/release/mdslw

default: build-dev

build-dev: $(TARGET_DEV)

$(TARGET_DEV): Cargo.lock Cargo.toml $(SRC)
	cargo build

.PHONY: install-toolchains
install-toolchains:
	rustup target add x86_64-unknown-linux-musl
	rustup target add armv7-unknown-linux-gnueabihf
	rustup target add x86_64-pc-windows-gnu

build-prod: $(TARGET_PROD)

# Build prod for the dev system.
$(TARGET_PROD): Cargo.lock Cargo.toml $(SRC)
	RUSTFLAGS='-Dwarnings -C link-arg=-s -C relocation-model=static' \
	cargo build -j "$$(nproc --all)" --release --target=x86_64-unknown-linux-musl

.PHONY: build-prod-all
build-prod-all:
	echo ==== x86_64-unknown-linux-musl ====
	$(MAKE) --always-make build-prod
	echo ==== armv7-unknown-linux-gnueabihf ====
	RUSTFLAGS='-Dwarnings -C link-arg=-s' \
	cargo build -j "$$(nproc --all)" --release --target=armv7-unknown-linux-gnueabihf
	echo ==== x86_64-pc-windows-gnu ====
	RUSTFLAGS='-Dwarnings -C link-arg=-s' \
	cargo build -j "$$(nproc --all)" --release --target x86_64-pc-windows-gnu

.PHONY: copy-relese-binaries
copy-relese-binaries:
	rm -rf ./dist
	mkdir -p ./dist
	cp target/x86_64-unknown-linux-musl/release/mdslw ./dist/mdslw_x86_64-unknown-linux-musl
	cp target/armv7-unknown-linux-gnueabihf/release/mdslw ./dist/mdslw_armv7-unknown-linux-gnueabihf
	cp target/x86_64-pc-windows-gnu/release/mdslw.exe ./dist/mdslw_x86_64-pc-windows-gnu.exe

.PHONY: test
test:
	RUSTFLAGS="-Dwarnings" cargo test
	$(MAKE) test-features test-langs test-default-config assert-version-tag test-envs-match-flags test-stdin-equals-file test-utf8-not-truncated

FEATURES := $(shell grep "/// {n}   \* [a-z-]* => " src/cfg.rs | awk '{print $$4}' | tr '\n' ',' | sed 's/,$$//')

.PHONY: test-features
test-features:
	[[ -n "$(FEATURES)" ]]
	RUSTFLAGS="-Dwarnings" cargo run -- --features="$(FEATURES)" <<< "markdown"

.PHONY: assert-version-tag
assert-version-tag:
	# Extract tag and compare it to the version known by mdslw. When not run on a
	# tag, this target checks that the version known by the tool is not identical
	# to any existing tag. When run on a tag, it checks that the version known is
	# identical to the current tag.
	echo >&2 "Tags: $$(git tag --list | tr '\n' ' ')"
	version=$$(RUSTFLAGS="-Dwarnings" cargo run -- --version | awk '{print $$2'}) && \
	echo >&2 "Version: $${version}" && \
	tag=$$(git describe --exact-match --tags | sed 's/^v//' || :) && \
	if [[ -n "$${tag}" ]]; then \
		if [[ "$${tag}" != "$${version}" ]]; then \
			echo >&2 "Version tag $${tag} does not match tool version $${version}."; \
			exit 1; \
		fi; \
	else \
		tags=$$(git tag --list) && match= && \
		for t in $${tags}; do \
			if [[ "$${version}" == "$$t" ]]; then match="$$t"; fi; \
		done && \
		if [[ -n "$${match-}" ]]; then \
			echo >&2 "Found an existing matching git version tag: $$match"; \
			exit 1; \
		fi; \
	fi

.PHONY: test-envs-match-flags
test-envs-match-flags:
	flags=($$(cargo run -- --help | grep -E "^ +-" | grep -E -o -- "--[0-9a-zA-Z-]+" | grep -vE -- '--(help|verbose|version)' | sort -fu)) && \
	envs=($$(cargo run -- --help | grep -o '\[env: [^=]*=' | sed 's/^\[env: //;s/=$$//' | sort -fu)) && \
	echo FLAGS: "$${flags[@]}" && echo ENVS: "$${envs[@]}" && \
	[[ "$${#flags[@]}" == "$${#envs[@]}" ]] && \
	for idx in "$${!flags[@]}"; do \
		flag="$${flags[$${idx}]}" && env="$${envs[$${idx}]}" && \
		if [[ -n "$$(tr -d '[:upper:]_' <<< $$env)" || -n "$$(tr -d '[:lower:]-' <<< $$flag)" ]]; then \
			echo >&2 "Malformed env or flag: $${env} || $${flag}"; exit 1; \
		fi; \
		if [[ "mdslw_$$(sed 's/^__//' <<< $${flag//-/_})" != "$${env,,}" ]]; then \
			echo >&2 "Env/flag mismatch: $${env} != $${flag}"; exit 1; \
		fi; \
	done

.PHONY: lint
lint:
	rustup component add clippy
	RUSTFLAGS="-Dwarnings" cargo check --all-features --all-targets
	RUSTFLAGS="-Dwarnings" cargo clippy --all-features --all-targets --no-deps

# Extract languages requested by the code to keep them in sync.
LANGS := $(shell grep -o '/// Supported languages are:\( *[a-z][a-z]\)* *' ./src/cfg.rs | awk -F: '{print $$2}' | tr -s '[:space:]')

.PHONY: test-langs
test-langs:
	[[ -n "$(LANGS)" ]]
	RUSTFLAGS="-Dwarnings" cargo run -- --lang="$(LANGS) ac" <<< "markdown"

.PHONY: test-default-config
test-default-config:
	from_readme=$$( \
		state=0; while read -r line; do \
		if [[ "$${line}" == "<!-- cfg-end -->" ]]; then state=0; fi; \
		if [[ "$${state}" -eq 1 ]]; then echo "$${line}"; fi; \
		if [[ "$${line}" == "<!-- cfg-start -->" ]]; then state=1; fi; \
		done < README.md | sed '/^$$/d' | grep -v '^```'\
	) && \
	from_tool=$$(RUSTFLAGS="-Dwarnings" cargo run -- --default-config) && \
	[[ "$${from_tool}" == "$${from_readme}" ]]

.PHONY: test-stdin-equals-file
test-stdin-equals-file:
	# Make sure that neither reading from a file nor reading from stdin strips
	# a trailing newline character. Furthermore, if there is no trailing newline
	# character, one will be added in all cases. The "printf LINE" calls are
	# used because bash strips trailing newline characters during command
	# substitution but we want to keep them. Thus, we have to append to the
	# string.
	export RUSTFLAGS="-Dwarnings" && \
	f() { printf 'hello\nworld'; } && \
	f > .test-stdin-equals-file && \
	trap 'rm -f .test-stdin-equals-file' EXIT && \
	cargo run -- .test-stdin-equals-file && \
	# The same text from stdin and from a file are equal. \
	[[ $$(f | cargo run && printf '\nLINE\n') == \
		$$(cat .test-stdin-equals-file && printf '\nLINE\n') ]] && \
	# Reading text without a trailing newline from stdin will append one. \
	[[ $$(f | cargo run && printf '\nLINE\n') == $$'hello world\n\nLINE' ]] && \
	f() { printf 'hello\nworld\n'; } && \
	# Reading text a trailing newline from stdin will keep it. \
	[[ $$(f | cargo run && printf '\nLINE\n') == $$'hello world\n\nLINE' ]]

.PHONY: test-utf8-not-truncated
test-utf8-not-truncated:
	export RUSTFLAGS="-Dwarnings" && \
	f() { printf 'hello\xff\xffworld'; } && \
	# The following cargo run command is expected to fail, hence the "!". \
	f | { ! cargo run; }

MIN_COV_PERCENT := 80

.PHONY: coverage
coverage:
	cargo install cargo-llvm-cov
	cargo llvm-cov clean
	cargo llvm-cov test --fail-under-lines 80 --html
	if [[ -t 1 ]]; then cargo llvm-cov report --html --open ; fi
