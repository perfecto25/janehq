# janehq

The JaneHQ master repo

## Installation





## Building

crystal build src/server.cr -o bin/janehq

## Usage


by default, JaneHQ will start its UI/Console on port 8086 and its ingestion services on TCP port 25900 and UDP port 25901.
Agents send the same msgpack report over either transport; use TCP unless a report could exceed one UDP
datagram (~64 KB), which UDP would silently drop. Open both ports in your firewall if you use both.

To run JaneHQ on custom ports, start JaneHQ service with these shell variables


```
# JaneHQ UI/console
JANEHQ_UI_PORT=8080

# JaneHQ ingest ports - where agents send their data to
JANEHQ_TCP_INGEST_PORT=25900
JANEHQ_UDP_INGEST_PORT=25901

# optional: days of metric history (CPU/memory/swap/load and top processes) to keep; older data is
# deleted from the database. Default 360.
JANEHQ_METRICS_RETENTION=360

# for Google OAUTH authentication
JANEHQ_BASE_URL=https://janehq.example.com
JANEHQ_GOOGLE_CLIENT_ID=<client id>.apps.googleusercontent.com
JANEHQ_GOOGLE_CLIENT_SECRET=<client secret>
# optional: only allow this Workspace domain
JANEHQ_GOOGLE_DOMAIN=example.com
```

## Documentation

- [Sign in with Google (Workspace)](docs/google-oauth.md)
- [Reset a lost superuser password](docs/reset-superuser.md)
- [Database migrations & upgrades](docs/database-migrations.md)

## Development
    
    
    shards install
    sudo dnf install sqlite-devel

## Contributing

1. Fork it (<https://github.com/your-github-user/janehq/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [mreider](https://github.com/your-github-user) - creator and maintainer
