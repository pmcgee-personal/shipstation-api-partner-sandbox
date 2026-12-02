# ShipStation API Partner Sandbox Demo

This bash script exercises the full partner-to-seller flow against the ShipStation API using a sandbox partner account.

### What it does:

1. Creates a new sub-account (seller) under a Partner API key.
2. Creates a primary warehouse with test addresses.
3. Registers three carriers for the seller: Stamps.com (USPS), DHL Express and UPS.
4. Generates domestic and international rates.
5. Generates test shipping labels for the selected rates.
6. (Optional) Attaches the seller's SpeedShip (WWEX) freight account to the new sub-account and requests an LTL freight quote.
7. Re-run the script to add additional sub-accounts.

### Prerequisites

- `jq` must be installed on your machine (e.g. `brew install jq`).
- A valid ShipStation API Partner Sandbox API Key (e.g. TEST_XXXXXX)
- **Optional, for freight only:** a SpeedShip (WWEX) OAuth `client_id` and `client_secret`, and `python3` (used to calculate the next weekday ship date). Not every account has freight, so this step is skipped if you don't provide credentials.

### How to Run Locally

Provide your sandbox API key as an environment variable when executing the script:

```bash
chmod +x partner-sandbox-demo.sh
export PARTNER_API_KEY="your_partner_sandbox_key"
./partner-sandbox-demo.sh
```

### Adding Freight (Optional)

After the parcel flow completes, the script can connect a SpeedShip freight account to the seller it just created and request a test LTL quote. There are two ways to enable it.

**Interactive:** run the script in a terminal. When the parcel steps finish it asks `Connect a freight (LTL) account too? [y/N]`. Answer `y` and enter your client ID and client secret (the secret is hidden as you type). Press Enter to skip.

**Non-interactive:** set the credentials as environment variables and the freight step runs automatically:

```bash
export PARTNER_API_KEY="your_partner_sandbox_key"
export FREIGHT_CLIENT_ID="your_speedship_client_id"
export FREIGHT_CLIENT_SECRET="your_speedship_client_secret"
./partner-sandbox-demo.sh
```

If no freight credentials are set and the script isn't running in a terminal (for example in CI), freight is skipped and the rest of the script is unaffected. If you provide credentials and the connect or quote call fails, the script reports it and exits with an error.

When freight succeeds, the final summary includes a `SpeedShip Acct ID`. Use that value as `freight_provider_account_id` in `/v2/freight/quotes` requests, then book one of the returned `offer_id`s.

> **Note:** Don't run the script with `bash -x` or `set -x`. It would print your client secret to the terminal.

### How to Run in Docker

Build and run the container:

```bash
docker build -t shipstation-partner-sandbox .
docker run --rm -e PARTNER_API_KEY="your_partner_sandbox_key" shipstation-partner-sandbox
```

To be asked about freight at the end, run the container with a terminal attached (`-it`):

```bash
docker run --rm -it -e PARTNER_API_KEY="your_partner_sandbox_key" shipstation-partner-sandbox
```

To include freight without being prompted, pass the credentials as environment variables. Using `-e NAME` with no value forwards the variable from your shell, so the secret doesn't end up in your command history:

```bash
export FREIGHT_CLIENT_ID="your_speedship_client_id"
export FREIGHT_CLIENT_SECRET="your_speedship_client_secret"
docker run --rm \
  -e PARTNER_API_KEY="your_partner_sandbox_key" \
  -e FREIGHT_CLIENT_ID \
  -e FREIGHT_CLIENT_SECRET \
  shipstation-partner-sandbox
```

> **Note:** Without `-it` and without the `FREIGHT_*` variables, the freight step is skipped silently (`=== Freight: skipped`).

### Acknowledgements

- Original script provided by Auctane Co-Worker for testing the ShipStation API Partner Sandbox flow.
- Maintained by Peter McGee.
