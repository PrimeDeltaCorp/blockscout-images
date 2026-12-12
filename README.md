# blockscout-images

Container images of the Blockscout explorer, built from source by PrimeDelta.

Blockscout stopped publishing public images after backend `9.0.2` and frontend `v2.3.5`. This repository rebuilds exactly those
releases on current, patched base images, with dependency security updates and no feature changes. These are unofficial builds;
this project is not affiliated with Blockscout.

| Image | Upstream source | Tag |
|---|---|---|
| `primedelta-blockscout` | https://github.com/blockscout/blockscout/tree/v9.0.2 (`ed93c12dc1835ec0e7fb3e4be3504ceb7061610e`) | `9.0.2-pd1` |
| `primedelta-blockscout-frontend` | https://github.com/blockscout/frontend/tree/v2.3.5 (`95feb0ba3245c67b1ced38e71a38569951add266`) | `v2.3.5-pd1` |

`versions.env` pins the upstream tags, their commit SHAs and the base images by digest.

## Patches

Applied in order on top of the upstream tag:

- `backend/patches/0001-patched-base-image.patch`: Elixir 1.17.3 / Erlang OTP 27.3.4.21 / Alpine 3.24.4 base image (passed as a
  build argument), `apk upgrade` in the runtime stage.
- `backend/patches/0002-elixir-dependency-security-updates.patch`: Hex dependency updates for the critical and high advisories:
  absinthe 1.10.2, absinthe_relay 2.0.0, brotli 0.3.4, cowboy 2.15.0, cowlib 2.22.0, db_connection 2.10.3, ex_aws 2.8.0,
  ex_aws_s3 2.6.0, hackney 4.9.0, httpoison 3.0.0, hpax 1.0.4, jose 1.11.13, mint 1.10.2, nimble_csv 1.3.1, phoenix 1.5.17,
  plug 1.18.3, plug_cowboy 2.8.1, postgrex 0.22.2, req 0.6.1, ssl_verify_fun 1.1.9, tesla 1.18.3, tzdata 1.1.5. Packages that
  move with them: certifi 2.18.0, finch 0.21.0, idna 7.1.0, mimerl 1.5.0, parse_trans 3.4.2, and h2 0.12.7, quic 2.1.4 and
  webtransport 0.4.8, which are new dependencies of hackney 4; metrics and unicode_util_compat are no longer needed. Test-only:
  wallaby 0.31.0 and web_driver_client 0.3.0, and `exvcr` is dropped because no release supports httpoison 3; the upstream test
  suite is not run here.
- `backend/patches/0003-deps-get-check-locked.patch`: `mix deps.get --check-locked` in the Docker build, so a lockfile that does
  not match the `mix.exs` requirements fails the build instead of being re-resolved.
- `frontend/patches/0001-patched-base-next-15.5-and-deps.patch`: Node 22.24.0 / Alpine 3.24.4 base image, Next.js 15.5.29,
  in-range lockfile updates for vulnerable transitive packages, `ws` pinned per major line, npm removed from the runtime image.

Database migrations are unchanged: the migration files in the backend image are byte-identical to upstream `9.0.2`.

Known advisories left open:

- phoenix GHSA-p8f7-22gq-m7j9 (`check_origin` wildcards): fixed only in Phoenix 1.6, which needs application code changes.
- ecto EEF-CVE-2026-118391: fixed only in Ecto 3.14, which requires Decimal 3.
- cloak EEF-CVE-2026-95105: no fixed release; it concerns the AES-CTR cipher, while Blockscout uses AES-GCM.
- `.trivyignore`: frontend packages that need a major version or an upstream-pinned version to change; the entries expire.

## Build

```sh
scripts/fetch-source.sh backend src/backend
scripts/build.sh backend src/backend --load
docker save primedelta-blockscout:9.0.2-pd1 -o images/backend.tar
scripts/fetch-source.sh frontend src/frontend
scripts/build.sh frontend src/frontend --load
docker save primedelta-blockscout-frontend:v2.3.5-pd1 -o images/frontend.tar
scripts/scan.sh images/backend.tar scan-out backend
scripts/scan.sh images/frontend.tar scan-out frontend
scripts/smoke-backend.sh primedelta-blockscout:9.0.2-pd1 smoke-out/backend
scripts/smoke-frontend.sh primedelta-blockscout-frontend:v2.3.5-pd1 primedelta-blockscout:9.0.2-pd1 smoke-out/frontend
```

- `fetch-source.sh` refuses an upstream tag that no longer points at the pinned commit.
- `scan.sh` runs a digest-pinned Trivy on the saved image archive (`--input`), without access to the Docker daemon.
- The smoke tests run on an internal Docker network with a throwaway PostgreSQL and a local anvil chain. They check migrations on a
  fresh schema, health checks, REST, GraphQL and WebSocket APIs, block and transaction indexing, and the frontend pages.
- The frontend smoke test applies the explorer's Kubernetes postStart hook (`test/fixtures/frontend-poststart-hook.sh`) and the
  footer configuration (`test/fixtures/frontend-footer-links.txt`). It fails unless the hook's logo rewrite matches and
  `/node-api/proxy` answers 404. Both fixtures are copies of the explorer values in the deployment repository;
  `scripts/check-gitops-sync.sh <values.yaml>...` reports any difference.

## CI

`.github/workflows/build.yml` has two jobs:

- `build` (pull requests and `main`, no cloud credentials): builds both images for `linux/amd64`, fails on fixable critical or
  high findings, runs the smoke tests, and on `main` uploads the saved images as an artifact.
- `push` (`main` only): loads that artifact and pushes it to Amazon ECR with a role that can only push these two repositories.
  ECR tags are immutable. If a tag already exists, `scripts/push.sh` compares the image config digest and fails unless the
  content is identical; a changed build needs a new `pdN` revision in `versions.env`.

## Licence and source

Blockscout `9.0.2` and frontend `v2.3.5` are licensed under the GNU General Public License v3.0, and so is this repository
(see `LICENSE`). The Corresponding Source of the images built here, including the explorer frontends served at
https://explorer.primedelta.io and https://explorer.testnet.primedelta.io, is the upstream source at the tags above together
with the patches and build scripts in this repository, available at no charge from
https://github.com/PrimeDeltaCorp/blockscout-images. The images carry this URL in their `org.opencontainers.image.source`
label, and the explorer footer links to it (`test/fixtures/frontend-footer-links.txt`).
