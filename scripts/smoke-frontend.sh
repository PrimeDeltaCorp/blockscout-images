#!/usr/bin/env bash
set -euo pipefail
image=${1:?frontend image}
backend_image=${2:?backend image}
out=${3:-./smoke-out-frontend}
root=$(cd "$(dirname "$0")/.." && pwd)
hook=${POSTSTART_HOOK-$root/test/fixtures/frontend-poststart-hook.sh}
footer_links=$(cat "${FOOTER_LINKS_FILE:-$root/test/fixtures/frontend-footer-links.txt}")
pg_image=${PG_IMAGE:-postgres:17-alpine@sha256:69bacad2d537e24ac7f3e54cf875c3f0c2e8a985a40db3f63d27ab777748cd67}
chain_image=${CHAIN_IMAGE:-ghcr.io/foundry-rs/foundry@sha256:043752653d5be351c71709091b3db97c4421c907eb40ea294195e7f532aadf46}
p=pdsmoke-fe-$$
mkdir -p "$out"

cleanup() {
  docker logs "$p-fe" > "$out/frontend.log" 2>&1 || true
  docker logs "$p-api" > "$out/backend.log" 2>&1 || true
  docker rm -f -v "$p-fe" "$p-api" "$p-db" "$p-chain" >/dev/null 2>&1 || true
  docker network rm "$p" "$p-pub" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker network create --internal "$p" >/dev/null
pw=$(openssl rand -hex 16)
docker run -d --name "$p-db" --network "$p" \
  -e POSTGRES_USER=blockscout -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB=blockscout "$pg_image" >/dev/null
docker run -d --name "$p-chain" --network "$p" --entrypoint anvil "$chain_image" \
  --host 0.0.0.0 --chain-id 2028 --block-time 1 >/dev/null
for _ in $(seq 60); do docker exec "$p-db" pg_isready -U blockscout >/dev/null 2>&1 && break; sleep 1; done

be_env=(
  -e DATABASE_URL="postgresql://blockscout:$pw@$p-db:5432/blockscout"
  -e SECRET_KEY_BASE="$(openssl rand -hex 64)"
  -e ECTO_USE_SSL=false -e PORT=4000 -e CHAIN_ID=2028
  -e ETHEREUM_JSONRPC_VARIANT=anvil -e ETHEREUM_JSONRPC_HTTP_URL="http://$p-chain:8545"
  -e ETHEREUM_JSONRPC_TRACE_URL="http://$p-chain:8545" -e DISABLE_MARKET=true
  -e MICROSERVICE_SC_VERIFIER_ENABLED=false -e MICROSERVICE_SIG_PROVIDER_ENABLED=false
  -e INDEXER_DISABLE_BLOCK_REWARD_FETCHER=true -e INDEXER_DISABLE_WITHDRAWALS_FETCHER=true
)
docker run --rm --network "$p" "${be_env[@]}" "$backend_image" \
  /bin/sh -c 'bin/blockscout eval "Elixir.Explorer.ReleaseTasks.create_and_migrate()"' >/dev/null 2>&1
docker run -d --name "$p-api" --network "$p" "${be_env[@]}" "$backend_image" /bin/sh -c 'bin/blockscout start' >/dev/null
for _ in $(seq 120); do
  docker exec "$p-api" curl -fsS http://localhost:4000/api/health/liveness >/dev/null 2>&1 && break; sleep 2
done
docker exec "$p-chain" cast send --unlocked --from 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 \
  --rpc-url http://localhost:8545 0x70997970C51812dc3A010C7d01b0d6d78Dc4dF0d --value 1ether > /dev/null

icon='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="12" fill="#1f6feb"/></svg>'
fe_env=(
  -e NEXT_PUBLIC_NETWORK_ID=2028 -e NEXT_PUBLIC_NETWORK_NAME=PrimeDelta -e NEXT_PUBLIC_NETWORK_SHORT_NAME=PrimeDelta
  -e NEXT_PUBLIC_NETWORK_CURRENCY_NAME=DEL -e NEXT_PUBLIC_NETWORK_CURRENCY_SYMBOL=DEL
  -e NEXT_PUBLIC_NETWORK_CURRENCY_DECIMALS=18 -e NEXT_PUBLIC_IS_TESTNET=true
  -e NEXT_PUBLIC_API_HOST="$p-api" -e NEXT_PUBLIC_API_PORT=4000 -e NEXT_PUBLIC_API_PROTOCOL=http
  -e NEXT_PUBLIC_API_WEBSOCKET_PROTOCOL=ws -e NEXT_PUBLIC_API_BASE_PATH=/
  -e NEXT_PUBLIC_APP_HOST=localhost -e NEXT_PUBLIC_APP_PORT=3000 -e NEXT_PUBLIC_APP_PROTOCOL=http
  -e "NEXT_PUBLIC_HOMEPAGE_CHARTS=['daily_txs']" -e NEXT_PUBLIC_AD_BANNER_PROVIDER=none
  -e NEXT_PUBLIC_AD_TEXT_PROVIDER=none -e NEXT_PUBLIC_GAS_TRACKER_ENABLED=false
  -e NEXT_PUBLIC_HAS_BEACON_CHAIN=false -e NEXT_PUBLIC_HELIA_VERIFIED_FETCH_ENABLED=false
  -e NEXT_PUBLIC_HOMEPAGE_PLATE_BACKGROUND=none -e NEXT_PUBLIC_NETWORK_RPC_URL="http://$p-chain:8545"
  -e NEXT_PUBLIC_API_SPEC_URL=https://raw.githubusercontent.com/blockscout/blockscout-api-v2-swagger/main/swagger.yaml
  -e NEXT_PUBLIC_NETWORK_LOGO=https://mint.testnet.primedelta.io/images/explorer-logo-dark.svg
  -e NEXT_PUBLIC_NETWORK_LOGO_DARK=https://mint.testnet.primedelta.io/images/explorer-logo-light.svg
  -e NEXT_PUBLIC_NETWORK_ICON=https://mint.testnet.primedelta.io/images/explorer-icon-dark.svg
  -e NEXT_PUBLIC_NETWORK_ICON_DARK=https://mint.testnet.primedelta.io/images/explorer-icon-light.svg
  -e FAVICON_MASTER_URL="data:image/svg+xml;base64,$(printf '%s' "$icon" | base64 -w0)"
  -e NEXT_PUBLIC_FOOTER_LINKS="$footer_links"
)
docker run -d --name "$p-fe" --network "$p" --user 1001:65533 "${fe_env[@]}" "$image" >/dev/null
base="http://$(docker exec "$p-fe" hostname):3000"
ready=0
for _ in $(seq 120); do
  docker exec "$p-fe" curl -fsS "$base/api/healthz" >/dev/null 2>&1 && { ready=1; break; }
  sleep 2
done
[ "$ready" = 1 ] || { echo "frontend never became ready"; exit 1; }

fe() { docker exec "$p-fe" curl -s -o /dev/null -w '%{http_code}' --max-time 60 "$@"; }
fail() { echo "FAIL: $*"; exit 1; }
count_files() { docker exec "$p-fe" sh -c 'grep -lF "$0" /app/.next/static/chunks/pages/_app-*.js | wc -l' "$1"; }

if [ -n "$hook" ]; then
  before=$(count_files 'width:{base:"120px",lg:!1===t?"120px":"30px",xl:t?"30px":"120px"}')
  echo "logo pattern files before hook: $before"
  [ "$before" -gt 0 ] || fail "the logo pattern the hook rewrites is not in the bundle"
  docker exec -i "$p-fe" /bin/sh -s < "$hook" | sed 's/^/hook: /'
  width=$(count_files 'width:{base:"180px",lg:!1===t?"180px":"36px",xl:t?"36px":"180px"}')
  height=$(count_files 'height:{base:"36px",lg:!1===t?"36px":"36px",xl:t?"36px":"36px"}')
  echo "logo pattern files after hook: width=$width height=$height"
  [ "$width" -gt 0 ] && [ "$height" -gt 0 ] || fail "the hook's sed did not patch the logo size"
fi

proxy=$(fe -H "x-endpoint: http://$p-api:4000" "$base/node-api/proxy/api/v2/stats")
media_type=$(docker exec "$p-fe" curl -s --max-time 30 "$base/node-api/media-type?url=x")
echo "$proxy /node-api/proxy"
echo "media-type body: $media_type"
if [ -n "$hook" ]; then
  [ "$proxy" = 404 ] || fail "/node-api/proxy returned $proxy, expected 404 after the postStart hook"
  [ "$media_type" = "{}" ] || fail "/node-api/media-type returned $media_type, expected {} after the postStart hook"
fi

tx=$(docker exec "$p-api" curl -fsS "http://localhost:4000/api/v2/transactions?filter=validated" \
  | python3 -I -c 'import json,sys; i=json.load(sys.stdin)["items"]; print(i[0]["hash"] if i else "0x0")')
for path in /api/healthz / /blocks /txs /block/1 "/tx/$tx" /address/0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 \
            /tokens /api-docs /verified-contracts /assets/envs.js /robots.txt /sitemap.xml \
            /assets/favicon/favicon-32x32.png "/_next/image?url=%2Fstatic%2Fduck.png&w=640&q=75"; do
  echo "$(fe "$base$path") $path"
done | tee "$out/pages.txt"
if grep -qv '^200 ' "$out/pages.txt"; then
  fail "page check failed"
fi

docker exec "$p-fe" cat /app/public/assets/envs.js > "$out/envs.js"
grep -c NEXT_PUBLIC_ "$out/envs.js" | sed 's/^/envs.js NEXT_PUBLIC_ entries: /'
favicons=$(docker exec "$p-fe" sh -c 'ls /app/public/assets/favicon | wc -l')
echo "favicon files: $favicons"
[ "$favicons" -gt 0 ] || fail "no favicons generated"
docker exec "$p-fe" cat /app/public/assets/configs/footer_links.json > "$out/footer_links.json"
python3 -I - "$out/footer_links.json" <<'PY'
import json, sys
links = [l["url"] for g in json.load(open(sys.argv[1])) for l in g["links"]]
assert "https://github.com/PrimeDeltaCorp/blockscout-images" in links, links
print("footer links:", links)
PY
if grep -q '⨯' < <(docker logs "$p-fe" 2>&1); then
  docker logs "$p-fe" 2>&1 | grep '⨯' | sort | uniq -c
  fail "server errors in the frontend log"
fi
docker logs "$p-fe" 2>&1 | grep -E 'Favicons bundle|Already up-to-date|FOOTER_LINKS' | head -10 || true
