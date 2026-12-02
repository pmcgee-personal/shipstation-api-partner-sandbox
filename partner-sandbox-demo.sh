#!/usr/bin/env bash
#
# Partner Sandbox Demo
#
# This script demonstrates the complete flow to reach the point where you can
# request shipping rates and create labels in the ShipStation partner API.
#
# FLOW:
#   1. Create a seller account
#   2. Create a warehouse (with origin address)
#   3. Register shipping carriers (enable rating/label services)
#   4. Request rates and create labels using the registered carriers
#   5. (Optional) Attach a freight (LTL) account to the seller and get a quote
#
# The script exercises this flow against the ShipStation API using a partner sandbox
# account. Note: the sandbox environment has eventual consistency delays
# and may not perfectly reflect production behavior. Additionally, sandbox does not support all features and functions of ShipStation API
#
# Required env vars:
#   PARTNER_API_KEY  - API key for the sandbox partner account
#
# Optional env vars:
#   BASE_URL              - API base URL (default: https://api.shipengine.com)
#
# Optional env vars (freight / LTL). Not every integrator has a freight account.
# If none are set and the script is run in a terminal, you will be asked at the
# end whether you want to add freight. With no terminal (CI), freight is skipped.
#   FREIGHT_CLIENT_ID     - OAuth client ID issued by the freight provider (speedship / WWEX)
#   FREIGHT_CLIENT_SECRET - OAuth client secret issued by the freight provider (speedship / WWEX)
#
# Do not run this script with `bash -x` / `set -x`: it would print the secret.

set -euo pipefail

if [[ -z "${PARTNER_API_KEY:-}" ]]; then
  echo "ERROR: PARTNER_API_KEY environment variable is required"
  exit 1
fi

BASE_URL="${BASE_URL:-https://api.shipengine.com}"
BASE_URL="${BASE_URL%/}"

# Addresses
read -r -d '' TEST_ADDRESS << 'EOF' || true
{
  "name": "John Doe",
  "phone": "512-555-1234",
  "company_name": "Example Corp",
  "address_line1": "4009 Marathon Blvd",
  "address_line2": "Suite 300",
  "city_locality": "Austin",
  "state_province": "TX",
  "postal_code": "78756",
  "country_code": "US"
}
EOF

read -r -d '' DEST_ADDRESS << 'EOF' || true
{
  "name": "Jane Smith",
  "phone": "213-555-5678",
  "company_name": "Receiving Inc",
  "address_line1": "525 S Virgil Ave",
  "city_locality": "Los Angeles",
  "state_province": "CA",
  "postal_code": "90020",
  "country_code": "US"
}
EOF

read -r -d '' INTL_DEST_ADDRESS << 'EOF' || true
{
  "name": "James Wilson",
  "phone": "+44-20-7946-0958",
  "company_name": "UK Imports Ltd",
  "address_line1": "10 Downing Street",
  "city_locality": "London",
  "state_province": "England",
  "postal_code": "SW1A 2AA",
  "country_code": "GB"
}
EOF

read -r -d '' PACKAGE << 'EOF' || true
{
  "weight": {"value": 1.0, "unit": "pound"},
  "dimensions": {"length": 6.0, "width": 4.0, "height": 3.0, "unit": "inch"},
  "products": [
    {
      "description": "Test item",
      "quantity": 1,
      "value": {"amount": 25.00, "currency": "USD"},
      "country_of_origin": "US",
      "harmonized_tariff_code": "6204620000",
      "sku": "TEST-SKU-001"
    }
  ]
}
EOF

read -r -d '' CUSTOMS << 'EOF' || true
{
  "contents": "merchandise",
  "non_delivery": "return_to_sender"
}
EOF

# Helper: POST as partner (no on-behalf-of)
partner_post() {
  local url="$1"
  local body="$2"

  echo ""
  echo "=== POST ${url}"
  RESPONSE=$(curl -s -w "\n%{http_code}" -X POST "$url" \
    -H "Content-Type: application/json" \
    -H "api-key: ${PARTNER_API_KEY}" \
    -d "$body")

  HTTP_CODE=$(echo "$RESPONSE" | tail -1)
  BODY=$(echo "$RESPONSE" | sed '$d')

  if [[ "$HTTP_CODE" -lt 200 || "$HTTP_CODE" -ge 300 ]]; then
    echo "  FAILED: ${HTTP_CODE} ${BODY}"
    exit 1
  fi
  echo "  ${HTTP_CODE} OK"
}

# Helper: POST as seller (with on-behalf-of)
seller_post() {
  local url="$1"
  local body="$2"

  echo ""
  echo "=== POST ${url}"
  RESPONSE=$(curl -s -w "\n%{http_code}" -X POST "$url" \
    -H "Content-Type: application/json" \
    -H "api-key: ${PARTNER_API_KEY}" \
    -H "on-behalf-of: ${ACCOUNT_ID}" \
    -d "$body")

  HTTP_CODE=$(echo "$RESPONSE" | tail -1)
  BODY=$(echo "$RESPONSE" | sed '$d')

  if [[ "$HTTP_CODE" -lt 200 || "$HTTP_CODE" -ge 300 ]]; then
    echo "  FAILED: ${HTTP_CODE} ${BODY}"
    return 1
  fi
  echo "  ${HTTP_CODE} OK"
}

# --- Freight helpers (optional step 7) ---

FREIGHT_ACCOUNT_ID=""

# Like seller_post, but the body is sent on stdin so the client secret never
# shows up in the process list (`ps`).
seller_post_stdin() {
  local url="$1"
  local body="$2"

  echo ""
  echo "=== POST ${url}"
  RESPONSE=$(printf '%s' "$body" | curl -s -w "\n%{http_code}" -X POST "$url" \
    -H "Content-Type: application/json" \
    -H "api-key: ${PARTNER_API_KEY}" \
    -H "on-behalf-of: ${ACCOUNT_ID}" \
    --data-binary @-)

  HTTP_CODE=$(echo "$RESPONSE" | tail -1)
  BODY=$(echo "$RESPONSE" | sed '$d')

  if [[ "$HTTP_CODE" -lt 200 || "$HTTP_CODE" -ge 300 ]]; then
    echo "  FAILED: ${HTTP_CODE} ${BODY}"
    return 1
  fi
  echo "  ${HTTP_CODE} OK"
}

# Ask the user for freight credentials. Returns 1 (and sets nothing) if there is
# no terminal or the user declines.
prompt_freight_credentials() {
  [[ -t 0 ]] || return 1
  local ans
  read -r -p "Connect a freight (LTL) account too? [y/N] " ans
  [[ "$ans" =~ ^[Yy] ]] || return 1
  read -r -p "Client ID: " FREIGHT_CLIENT_ID
  read -r -s -p "Client secret (hidden): " FREIGHT_CLIENT_SECRET
  echo
}

# Step 7a: attach the seller's own freight account. Step 7b: request a quote.
connect_freight_and_quote() {
  local provider="speedship"   # freight provider is always speedship (WWEX)

  # 7a. Connect. The provider verifies the credentials before they are stored,
  # so a 201 means the account can be quoted against immediately.
  local connect_body
  connect_body=$(jq -n \
    --arg code "$provider" \
    --arg id "$FREIGHT_CLIENT_ID" \
    --arg secret "$FREIGHT_CLIENT_SECRET" \
    --arg nick "freight-${UNIQUE}" \
    '{freight_provider_code: $code, client_id: $id, client_secret: $secret, nickname: $nick}')

  seller_post_stdin "${BASE_URL}/v2/freight/provider_accounts" "$connect_body" || {
    echo "  Freight: CONNECT FAILED"
    ANY_FAILED=true
    return
  }
  FREIGHT_ACCOUNT_ID=$(echo "$BODY" | jq -r '.freight_provider_account_id')
  echo "  Freight Provider Carrier ID: ${FREIGHT_ACCOUNT_ID}"

  # 7b. Quote. The ship date must not be in the past (carriers reject it with
  # "A field value is outside the allowed range"), so use the next weekday.
  local ship_date
  ship_date=$(python3 -c 'import datetime as d
x = d.date.today() + d.timedelta(1)
while x.weekday() > 4:
    x += d.timedelta(1)
print(x.isoformat() + "T00:00:00Z")')

  local quote_body
  quote_body=$(jq -n \
    --arg acct "$FREIGHT_ACCOUNT_ID" \
    --arg date "$ship_date" \
    --argjson from "$TEST_ADDRESS" \
    --argjson to "$DEST_ADDRESS" '
    {
      freight_provider_account_id: $acct,
      shipment_date: $date,
      ship_from: ($from + {location_type: "commercial"}),
      ship_to:   ($to   + {location_type: "commercial"}),
      handling_units: [{
        type: "pallet", quantity: 2, length: 48, width: 40, height: 52,
        dimension_unit: "inch", stackable: false,
        commodities: [{
          description: "Test goods", quantity: 24, weight: 310,
          weight_unit: "pound", freight_class: "125", packaging_type: "carton"
        }]
      }],
      accessorials: {liftgate_delivery: true, notify_before_delivery: true}
    }')

  seller_post_stdin "${BASE_URL}/v2/freight/quotes" "$quote_body" || {
    echo "  Freight: QUOTE FAILED"
    ANY_FAILED=true
    return
  }

  if [[ "$(echo "$BODY" | jq '.quotes // [] | length')" -eq 0 ]]; then
    echo "  No carrier can serve this lane with this account"
    return
  fi
  echo "$BODY" | jq -r '.quotes[] | "  \(.carrier_name) / \(.service_name): $\(.total_charges) (\(.transit_days)d) offer_id=\(.offer_id)"'
  echo "  Freight: OK"
}

# --- Step 1: Create a seller account ---
#
# A seller account is the foundation for all subsequent operations. This
# represents a customer who will use ShipStation to ship packages. The
# partner creates accounts on behalf of their sellers, and then uses the
# account_id or api key to perform operations as that seller (via on-behalf-of header).
#

UNIQUE=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
partner_post "${BASE_URL}/v1/partners/accounts" \
  "{
    \"first_name\": \"Test\",
    \"last_name\": \"Seller\",
    \"email\": \"test-seller-${UNIQUE}@example.com\",
    \"company_name\": \"Test Seller Co ${UNIQUE}\",
    \"origin_country_code\": \"US\"
  }"

ACCOUNT_ID=$(echo "$BODY" | jq -r '.account_id')
echo "  Account ID: ${ACCOUNT_ID}"

echo ""
echo "=== Waiting 30 seconds for account propagation..."
echo "  (Sandbox has eventual consistency; we wait for the account to be"
echo "   fully initialized before proceeding.)"
sleep 30
echo "  Done waiting."

# --- Step 2: Create a warehouse ---
#
# A warehouse represents a physical location from which packages are shipped.
# It defines the origin address used for rating and labeling. From this point
# forward, all requests use the on-behalf-of header to act as the seller.
#

seller_post "${BASE_URL}/v1/warehouses" \
  "{
    \"name\": \"Primary Warehouse\",
    \"origin_address\": ${TEST_ADDRESS},
    \"return_address\": ${TEST_ADDRESS}
  }" || exit 1

WAREHOUSE_ID=$(echo "$BODY" | jq -r '.warehouse_id')
echo "  Warehouse ID: ${WAREHOUSE_ID}"

# --- Steps 3-5: Register shipping carriers ---
#
# Carriers are the shipping services (USPS, UPS, DHL, etc.) that will provide
# rates and print labels for the seller. Before you can request rates, you must
# register at least one carrier. Each carrier returns a carrier_id that you use
# in rate and label requests.
#

# Step 3: Register Stamps.com (provides USPS services)

UNIQUE=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
seller_post "${BASE_URL}/v1/registration/stamps_com" \
  "{
    \"nickname\": \"stamps-${UNIQUE}\",
    \"email\": \"stamps-${UNIQUE}@example.com\",
    \"agree_to_carrier_terms\": true,
    \"address\": ${TEST_ADDRESS}
  }" || exit 1

STAMPS_CARRIER_ID=$(echo "$BODY" | jq -r '.carrier_id')
echo "  Carrier ID: ${STAMPS_CARRIER_ID}"

# Step 4: Register DHL Express

UNIQUE=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
seller_post "${BASE_URL}/v1/registration/dhl_express_walleted" \
  "{\"nickname\": \"dhl-${UNIQUE}\"}" || exit 1

DHL_CARRIER_ID=$(echo "$BODY" | jq -r '.carrier_id')
echo "  Carrier ID: ${DHL_CARRIER_ID}"

# Step 5: Register UPS

UNIQUE=$(uuidgen | tr '[:upper:]' '[:lower:]' | cut -c1-8)
seller_post "${BASE_URL}/v1/registration/ups" \
  "{
    \"nickname\": \"ups-${UNIQUE}\",
    \"email\": \"ups-${UNIQUE}@example.com\",
    \"address\": ${TEST_ADDRESS},
    \"accepted_terms\": [
      {\"term_type\": \"ups_technology_agreement\", \"version\": \"1\"},
      {\"term_type\": \"ups_prohibited_items\", \"version\": \"1\"}
    ],
    \"end_user_ip_address\": \"127.0.0.1\"
  }" || exit 1

UPS_CARRIER_ID=$(echo "$BODY" | jq -r '.carrier_id')
echo "  Carrier ID: ${UPS_CARRIER_ID}"

# --- Step 6: Request rates and create labels ---
#
# Now that you have registered carriers, you can request shipping rates by
# passing a carrier_id, and create labels using the selected rate. This is
# the endpoint of the flow—from here you have everything needed to integrate
# shipping into your application.
#

ANY_FAILED=false

get_rates_and_label() {
  local carrier_name="$1"
  local carrier_id="$2"
  local dest_address="$3"
  local is_international="$4"

  # Build rate shipment
  local shipment
  if [[ "$is_international" == "true" ]]; then
    shipment=$(jq -n \
      --argjson ship_from "$TEST_ADDRESS" \
      --argjson ship_to "$dest_address" \
      --argjson packages "[$PACKAGE]" \
      --argjson customs "$CUSTOMS" \
      '{ship_from: $ship_from, ship_to: $ship_to, packages: $packages, customs: $customs}')
  else
    shipment=$(jq -n \
      --argjson ship_from "$TEST_ADDRESS" \
      --argjson ship_to "$dest_address" \
      --argjson packages "[$PACKAGE]" \
      '{ship_from: $ship_from, ship_to: $ship_to, packages: $packages}')
  fi

  local rate_body
  rate_body=$(jq -n \
    --argjson shipment "$shipment" \
    --argjson carrier_ids "[\"$carrier_id\"]" \
    '{shipment: $shipment, rate_options: {carrier_ids: $carrier_ids}, rate_type: "quick"}')

  seller_post "${BASE_URL}/v1/rates" "$rate_body" || {
    echo "  ${carrier_name}: RATES FAILED"
    ANY_FAILED=true
    return
  }

  local rates rate_count
  rates=$(echo "$BODY" | jq '.rate_response.rates')
  rate_count=$(echo "$rates" | jq 'length')

  # Print errors if any
  echo "$BODY" | jq -r '.rate_response.errors[]?.message // empty' | while read -r msg; do
    echo "  Rate error: ${msg}"
  done

  if [[ "$rate_count" -eq 0 ]]; then
    echo "  No rates returned"
    echo "$BODY" | jq -r '.rate_response.invalid_rates[]? | "    \(.service_code): \(.error_messages | join("; "))"'
    echo "  ${carrier_name}: NO RATES"
    ANY_FAILED=true
    return
  fi

  echo "$rates" | jq -r '.[] | "  \(.service_code) [\(.package_type)] @ $\(.shipping_amount.amount)"'

  local selected_service selected_carrier_id
  selected_service=$(echo "$rates" | jq -r '.[0].service_code')
  selected_carrier_id=$(echo "$rates" | jq -r '.[0].carrier_id')
  echo "  Selected: ${selected_service}"

  # Build label shipment
  local label_shipment
  if [[ "$is_international" == "true" ]]; then
    label_shipment=$(jq -n \
      --arg carrier_id "$selected_carrier_id" \
      --arg service_code "$selected_service" \
      --argjson ship_from "$TEST_ADDRESS" \
      --argjson ship_to "$dest_address" \
      --argjson packages "[$PACKAGE]" \
      --argjson customs "$CUSTOMS" \
      '{carrier_id: $carrier_id, service_code: $service_code, ship_from: $ship_from, ship_to: $ship_to, packages: $packages, customs: $customs}')
  else
    label_shipment=$(jq -n \
      --arg carrier_id "$selected_carrier_id" \
      --arg service_code "$selected_service" \
      --argjson ship_from "$TEST_ADDRESS" \
      --argjson ship_to "$dest_address" \
      --argjson packages "[$PACKAGE]" \
      '{carrier_id: $carrier_id, service_code: $service_code, ship_from: $ship_from, ship_to: $ship_to, packages: $packages}')
  fi

  local label_body
  label_body=$(jq -n --argjson shipment "$label_shipment" '{shipment: $shipment}')

  seller_post "${BASE_URL}/v1/labels" "$label_body" || {
    echo "  ${carrier_name}: LABEL FAILED"
    ANY_FAILED=true
    return
  }

  echo "  Label ID: $(echo "$BODY" | jq -r '.label_id')"
  local pdf_url
  pdf_url=$(echo "$BODY" | jq -r '.label_download.pdf // empty')
  if [[ -n "$pdf_url" ]]; then
    echo "  PDF: ${pdf_url}"
  fi
  echo "  ${carrier_name}: OK"
}

get_rates_and_label "USPS (via Stamps.com)" "$STAMPS_CARRIER_ID" "$DEST_ADDRESS" "false"
get_rates_and_label "DHL Express" "$DHL_CARRIER_ID" "$INTL_DEST_ADDRESS" "true"
get_rates_and_label "UPS" "$UPS_CARRIER_ID" "$DEST_ADDRESS" "false"

# --- Step 7 (optional): freight ---
#
# Attach the seller's own freight account (provider OAuth client_id/secret) to the
# account created in Step 1, then request an LTL quote. Credentials come from the
# FREIGHT_* env vars, or are prompted for when run in a terminal. Integrators
# without a freight account just decline and nothing else changes.
#

if [[ -z "${FREIGHT_CLIENT_ID:-}" && -z "${FREIGHT_CLIENT_SECRET:-}" ]]; then
  prompt_freight_credentials || true
fi

if [[ -n "${FREIGHT_CLIENT_ID:-}" && -n "${FREIGHT_CLIENT_SECRET:-}" ]]; then
  connect_freight_and_quote
elif [[ -n "${FREIGHT_CLIENT_ID:-}${FREIGHT_CLIENT_SECRET:-}" ]]; then
  echo ""
  echo "WARNING: set both FREIGHT_CLIENT_ID and FREIGHT_CLIENT_SECRET; skipping freight"
else
  echo ""
  echo "=== Freight: skipped"
fi

# --- Summary ---

if [[ "$ANY_FAILED" == "true" ]]; then
  echo ""
  echo "Some carriers failed."
  exit 1
fi
echo ""
echo "=== All steps completed successfully ==="
echo ""
echo "You now have:"
echo "  Account ID:      ${ACCOUNT_ID}"
echo "  Warehouse ID:    ${WAREHOUSE_ID}"
echo "  USPS Carrier ID: ${STAMPS_CARRIER_ID}"
echo "  DHL Carrier ID:  ${DHL_CARRIER_ID}"
echo "  UPS Carrier ID:  ${UPS_CARRIER_ID}"
if [[ -n "$FREIGHT_ACCOUNT_ID" ]]; then
  echo "  SpeedShip Carrier ID: ${FREIGHT_ACCOUNT_ID}"
fi
echo ""
echo "Next steps:"
echo "  - Use these carrier IDs in /v1/rates requests to get available services"
echo "  - Pass a selected rate to /v1/labels to create a shipping label"
if [[ -n "$FREIGHT_ACCOUNT_ID" ]]; then
  echo "  - Use the freight_provider_account_id with /v2/freight/quotes, then book an offer_id"
fi
echo "  - Use the Partner API documentation to explore managing seller accounts (https://docs.shipstation.com/apis/shipengine/docs/partners/partner-integration-guide)"
echo "  - Use the ShipStation API documentation to explore managing shipments, labels, tracking and more (https://docs.shipstation.com/apis/shipengine/docs/getting-started/get-started)"