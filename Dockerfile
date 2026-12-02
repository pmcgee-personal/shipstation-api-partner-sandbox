# Lightweight Linux base with bash and curl (3.18 is end-of-life, so use a supported release)
FROM alpine:3.22

WORKDIR /app

# Runtime dependencies:
# - bash:       runs the script
# - curl, jq:   API calls and JSON parsing
# - util-linux: provides uuidgen
# - python3:    used by the freight step to compute the next weekday ship date
RUN apk add --no-cache bash curl jq util-linux python3

# Copy only the script, not the whole repo (keeps .git, .env etc. out of the image)
COPY partner-sandbox-demo.sh .
RUN chmod +x partner-sandbox-demo.sh

# Run as a non-root user
RUN adduser -D demo
USER demo

# Credentials are NOT baked into the image. Pass them at runtime:
#   PARTNER_API_KEY                           (required)
#   FREIGHT_CLIENT_ID / FREIGHT_CLIENT_SECRET (optional, enables the freight step)
ENTRYPOINT ["./partner-sandbox-demo.sh"]