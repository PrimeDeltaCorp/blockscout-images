#!/usr/bin/env bash
set -euo pipefail
image=${1:?backend image}
out=${2:-./smoke-out}
pg_image=${PG_IMAGE:-postgres:17-alpine@sha256:69bacad2d537e24ac7f3e54cf875c3f0c2e8a985a40db3f63d27ab777748cd67}
chain_image=${CHAIN_IMAGE:-ghcr.io/foundry-rs/foundry@sha256:043752653d5be351c71709091b3db97c4421c907eb40ea294195e7f532aadf46}
ws_client_image=${WS_CLIENT_IMAGE:-node:22.24.0-alpine3.24@sha256:c61d3350ca158f233d0089b94230c2225bbad04cf25d7c7b9f7dd1a113ff8a75}
p=pdsmoke-be-$$
mkdir -p "$out"

cleanup() {
  docker logs "$p-api" > "$out/backend.log" 2>&1 || true
  docker rm -f -v "$p-api" "$p-db" "$p-chain" >/dev/null 2>&1 || true
  docker network rm "$p" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker network create --internal "$p" >/dev/null
pw=$(openssl rand -hex 16)
docker run -d --name "$p-db" --network "$p" \
  -e POSTGRES_USER=blockscout -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB=blockscout \
  "$pg_image" >/dev/null
docker run -d --name "$p-chain" --network "$p" --entrypoint anvil "$chain_image" \
  --host 0.0.0.0 --chain-id 2028 --block-time 1 >/dev/null

for _ in $(seq 60); do
  docker exec "$p-db" pg_isready -U blockscout -d blockscout >/dev/null 2>&1 && break
  sleep 1
done

envs=(
  -e DATABASE_URL="postgresql://blockscout:$pw@$p-db:5432/blockscout"
  -e SECRET_KEY_BASE="$(openssl rand -hex 64)"
  -e ECTO_USE_SSL=false -e PORT=4000 -e CHAIN_ID=2028
  -e ETHEREUM_JSONRPC_VARIANT=anvil -e ETHEREUM_JSONRPC_TRANSPORT=http
  -e ETHEREUM_JSONRPC_HTTP_URL="http://$p-chain:8545" -e ETHEREUM_JSONRPC_TRACE_URL="http://$p-chain:8545"
  -e DISABLE_MARKET=true -e ACCOUNT_ENABLED=false -e NFT_MEDIA_HANDLER_ENABLED=false
  -e MICROSERVICE_SC_VERIFIER_ENABLED=false -e MICROSERVICE_SIG_PROVIDER_ENABLED=false
  -e MICROSERVICE_VISUALIZE_SOL2UML_ENABLED=false -e RE_CAPTCHA_DISABLED=true
  -e INDEXER_DISABLE_BLOCK_REWARD_FETCHER=true -e INDEXER_DISABLE_WITHDRAWALS_FETCHER=true
)

docker run --rm --network "$p" "${envs[@]}" "$image" \
  /bin/sh -c 'bin/blockscout eval "Elixir.Explorer.ReleaseTasks.create_and_migrate()"' > "$out/migrate.log" 2>&1
echo "migrate: ok"

docker exec "$p-db" psql -U blockscout -d blockscout -Atc \
  "select version from schema_migrations order by version" > "$out/schema_migrations.txt"
docker exec "$p-db" pg_dump -U blockscout -d blockscout --schema-only --no-owner --no-privileges \
  | grep -vE '^(--|SET |SELECT pg_catalog.set_config|\\restrict|\\unrestrict)' > "$out/schema.sql"
echo "schema_migrations: $(wc -l < "$out/schema_migrations.txt")"

docker run -d --name "$p-api" --network "$p" "${envs[@]}" "$image" /bin/sh -c 'bin/blockscout start' >/dev/null

api() { docker exec "$p-api" curl -fsS --max-time 10 "http://localhost:4000$1"; }
for _ in $(seq 120); do api /api/health/liveness >/dev/null 2>&1 && break; sleep 2; done
api /api/health/liveness > "$out/liveness.json"
echo "liveness: $(cat "$out/liveness.json")"

docker exec "$p-chain" cast send --unlocked --from 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 \
  --rpc-url http://localhost:8545 0x70997970C51812dc3A010C7d01b0d6d78Dc4dF0d --value 1ether >/dev/null
docker exec "$p-chain" cast send --unlocked --from 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 \
  --rpc-url http://localhost:8545 --create 0x6080604052348015600f57600080fd5b50603f80601d6000396000f3fe6080604052600080fdfea164736f6c6343000818000a >/dev/null

for _ in $(seq 90); do
  n=$(api "/api/v2/transactions?filter=validated" 2>/dev/null | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)["items"]))' 2>/dev/null || echo 0)
  [ "$n" -ge 2 ] && break
  sleep 2
done
for path in /api/health/readiness /api/v2/stats "/api/v2/blocks?type=block" "/api/v2/transactions?filter=validated" \
            /api/v2/config/backend-version "/api?module=block&action=eth_block_number"; do
  code=$(docker exec "$p-api" curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://localhost:4000$path")
  echo "$code $path"
done | tee "$out/endpoints.txt"
if grep -qv '^200 ' "$out/endpoints.txt"; then
  echo "endpoint check failed"
  exit 1
fi
api /api/v2/config/backend-version > "$out/backend-version.json"
api "/api/v2/transactions?filter=validated" > "$out/transactions.json"
python3 -I - "$out" <<'PY'
import json, sys, os
o = sys.argv[1]
txs = json.load(open(os.path.join(o, "transactions.json")))["items"]
print("backend-version:", json.load(open(os.path.join(o, "backend-version.json"))))
print("indexed txs:", len(txs), [t.get("result") for t in txs][:5])
assert len(txs) >= 2, "transactions not indexed"
PY
addr=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
gql() {
  docker exec "$p-api" curl -fsS --max-time 15 -H 'content-type: application/json' \
    --data "{\"query\":\"{ address(hash: \\\"$addr\\\") { hash transactions(first: 1$1) { edges { cursor node { hash } } pageInfo { hasNextPage endCursor } } } }\"}" \
    http://localhost:4000/api/v1/graphql
}
gql "" > "$out/graphql-page1.json"
cursor=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["data"]["address"]["transactions"]["pageInfo"]["endCursor"])' "$out/graphql-page1.json")
gql ", after: \\\"$cursor\\\"" > "$out/graphql-page2.json"
python3 -I - "$out" <<'PY'
import json, sys, os
o = sys.argv[1]
p1 = json.load(open(os.path.join(o, "graphql-page1.json")))
p2 = json.load(open(os.path.join(o, "graphql-page2.json")))
assert "errors" not in p1 and "errors" not in p2, (p1, p2)
e1 = p1["data"]["address"]["transactions"]["edges"]
e2 = p2["data"]["address"]["transactions"]["edges"]
assert len(e1) == 1 and len(e2) == 1 and e1[0]["node"]["hash"] != e2[0]["node"]["hash"]
assert p1["data"]["address"]["transactions"]["pageInfo"]["hasNextPage"] is True
print("graphql relay pagination: ok")
PY

docker run --rm --network "$p" --entrypoint node "$ws_client_image" -e '
const ws = new WebSocket(process.argv[1]);
let joined = false;
ws.onopen = () => ws.send(JSON.stringify(["1", "1", "blocks:new_block", "phx_join", {}]));
ws.onmessage = (e) => {
  const [, , , event, payload] = JSON.parse(e.data);
  if (event === "phx_reply" && payload.status === "ok") joined = true;
  if (event === "new_block" && joined) { console.log("websocket channel join + new_block push: ok"); process.exit(0); }
};
ws.onerror = (e) => { console.log("websocket error", e.message); process.exit(1); };
setTimeout(() => { console.log("websocket: no new_block within 60s, joined=" + joined); process.exit(1); }, 60000);
' "ws://$p-api:4000/socket/v2/websocket?vsn=2.0.0" | tee "$out/websocket.txt"

sleep 5
if grep -qiE '\[error\]|\*\* \(|crash' <(docker logs "$p-api" 2>&1); then
  echo "errors in backend log:"; docker logs "$p-api" 2>&1 | grep -iE '\[error\]|\*\* \(|crash' | sort | uniq -c | sort -rn | head -20
  exit 1
fi
