# JOEYY docs

Cross-cutting documentation for the JOEYY monorepo. Docs that belong to one part live next to it.

| Document | What it covers |
| --- | --- |
| [backend-spec.md](backend-spec.md) | The shared backend specification: data model, routes, sign-in, images, and open decisions |
| [design.md](design.md) | The iOS app's shared design system: colors, components, motion, and interaction rules |
| [architecture/](architecture/) | Architecture diagrams ([shared backend](architecture/shared-backend.svg), with `.excalidraw` sources) |
| [setup/dev-database.md](setup/dev-database.md) | Run the API and a Postgres database on your Mac |
| [setup/tap-opens-app.md](setup/tap-opens-app.md) | How tapping an NFC chip opens the iOS app and adds the stamp: the three pieces, what the website must publish, how to test |
| [azure-architecture.html](azure-architecture.html) | Interactive tour of how a scan flows through Azure, plus a tab on the ASP.NET api, containers, the Dockerfile, settings and deploys (open the file in a browser) |
| [azure-architecture-explained.md](azure-architecture-explained.md) | The same Azure architecture as a plain-English essay |
| [how-to-update.md](how-to-update.md) | How to update the app, the containers and the database, step by step |
| [environments.md](environments.md) | Dev and prod: the two apps, the two Azure environments, how a change reaches customers, and what's left to do |
| [node-to-dotnet-cutover.md](node-to-dotnet-cutover.md) | The plan for switching off the Node backend: what's left to port, the dates, the risks, and what gets deleted |

## Elsewhere

| Document | What it covers |
| --- | --- |
| [apps/ios/README.md](../apps/ios/README.md) | iOS app features, build, tests, sideloading, and launch arguments |
| [apps/web/README.md](../apps/web/README.md) | Web page: demo and production builds, Wallet passes |
| [apps/web/DESIGN_LOG.md](../apps/web/DESIGN_LOG.md) | Web design iterations with screenshots |
| [apps/web/docs/](../apps/web/docs/) | Web identity and API notes, business site API |
| [services/api/README.md](../services/api/README.md) | API setup, database connection, migrations, images, sign-in |
