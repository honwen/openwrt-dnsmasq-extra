# AGENTS.md

## Repository layout

- This feed targets OpenWrt 24.10 and newer. Build packages from an OpenWrt SDK using the feed setup in the [README](README.md).
- Active packages are `dnsmasq-extra`, `aiodns`, `dnsproxy`, `smartdns`, `dcompass`, and `dnsFtcp`. Archived packages live under `.deprecated/`.
- A package's `Makefile` defines its upstream version and install paths. Its `files/` directory holds the init scripts and default UCI configuration shipped on the router.

## Router code

- Keep init scripts and UCI defaults compatible with BusyBox `ash`. The maintainer scripts `update.sh`, `is_in_chn.sh`, and `dnsmasq-extra/generate.sh` use Bash.
- Check service arguments against the version pinned in the package Makefile. Exercise changes through the init entry point with temporary configuration and stubbed service commands when testing on a host.
- Keep the system resolvers and direct-domain rules available when `overwrite_resolve` has no selected replacement listening on its expected local UDP port.
- When editing `dnsmasq-extra/files/dnsmasq-extra.init`, regenerate its companion checksum from the `files/` directory.

  ```sh
  (cd dnsmasq-extra/files && md5sum dnsmasq-extra.init > dnsmasq-extra.init.md5sum)
  ```

## Data and updates

- Read the [DNS list generation guide](dnsmasq-extra/agents.md) before editing the generator or lists. Preserve the order of the manually maintained `direct` prefix and keep the plain lists, gzip archives, and checksums in sync.
- `generate.sh` fetches upstream lists and rewrites the tracked data, Shadowrocket exports, and package date. Test generation in a temporary checkout.
- `./update.sh` checks for updates by default. `--update` rewrites package files or regenerates data, and `--commit` can include existing staged changes.

## Verification

Run the checks relevant to the changed files from the feed root.

```sh
git diff --check
git ls-files -z '*.init' '*/uci-defaults' | xargs -0 -n1 busybox ash -n
for script in update.sh is_in_chn.sh dnsmasq-extra/generate.sh; do
    bash -n "$script" || exit 1
done
(cd dnsmasq-extra/files && md5sum -c dnsmasq-extra.init.md5sum)
(cd dnsmasq-extra/files/data && md5sum -c -- *.md5sum)
```

- For changes to generated dnsmasq directives, run `dnsmasq --test` against the generated configuration. Include both full and lite list variants when changing shared rule generation.
- For package changes, build the affected package in the SDK. For example, run `make package/feeds/openwrt-dnsmasq-extra/dnsmasq-extra/compile V=99` from the SDK root.
